// Integration testbench: everything built so far, joined together.
//
//   memory -> InstructionFetcher (+ BranchPredictor) -> InstructionBuffer
//          -> PrfDispatcher (+ Decoder) -> [testbench: issue queue, write-back, commit]
//
// There is no CorePrf module yet, so this testbench is the top level. It holds
// a 64-instruction program in a memory with the same one-cycle latency as the
// fetcher's own testbench. The program is random RV32I (ALU, loads, stores,
// forward branches, jal, jalr, lui, auipc), and the last instruction is a
// backward branch to address 4, which the static predictor takes, so the
// program loops forever and the run stops after CYCLES cycles.
//
// The testbench plays the parts that don't exist yet:
//   - issue queue: issue_full is randomly high (backpressure);
//   - write-back: each cycle, maybe one in-flight register is written, in any
//     order;
//   - ROB and commit: it stores the dispatcher's rob_entry for every popped
//     instruction and, in program order, hands it back as commit_entry once
//     the result is written (an instruction without a destination at once).
//
// Every cycle it checks, against its own reference model:
//   - the instruction at the dispatcher is the next one in fetch order (address
//     and bits), so nothing is lost, repeated or reordered on the way;
//   - pop0, ps1, ps2, the ready bits, that pd is free, and unit;
//   - rob_entry (rd, old_pd, write), and the committed RAT and free list;
//   - rob_idx (the ROB stand-in's tail) in issue_entry, and the payload RAM
//     write (wdata = entry0, we = pop0);
//   - that the pipeline never stops for good.
// The dispatcher's RAT is block RAM, read on the falling edge, so the checks
// run just after it.
// The first instructions are printed as a trace.
module tb_PrfPipeline;
    import cpu_pkg::*;

    localparam int CYCLES = 20000;
    localparam int NPROG  = 64;          // instructions in the program
    localparam int TRACE  = 40;          // dispatched instructions to print
    localparam int NPHYS  = 40;

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    // ---------------- Memory ----------------
    logic [31:0] prog [NPROG];
    string       prog_text [NPROG];
    logic [63:0] mem_data;
    logic [31:0] iaddr;
    always_ff @(posedge clk)
        mem_data <= {prog[iaddr[7:2] + 1], prog[iaddr[7:2]]};

    // ---------------- Front end ----------------
    instruction_entry_t iA, iB, entry0, entry1;
    logic iA_valid, iB_valid, buf_stall;
    logic [2:0] count;

    InstructionFetcher fetch (
        .fetchedInstruction(mem_data),
        .clk(clk),
        .stall(buf_stall),
        .rst(rst),
        .redirect_pc(32'h0),
        .redirect_valid(1'b0),
        .instructionAddress(iaddr),
        .instructionA(iA),
        .instructionB(iB),
        .instructionA_valid(iA_valid),
        .instructionB_valid(iB_valid)
    );

    logic pop0;

    InstructionBuffer ibuf (
        .clk(clk),
        .rst(rst),
        .instructionA(iA),
        .instructionB(iB),
        .instructionA_valid(iA_valid),
        .instructionB_valid(iB_valid),
        .stall(buf_stall),
        .pop0(pop0),
        .pop1(1'b0),
        .flush(1'b0),
        .entry0(entry0),
        .entry1(entry1),
        .count(count)
    );

    // ---------------- Dispatcher ----------------
    prf_issue_entry_t issue_entry;
    logic issue_full = 0, wb_valid = 0, commit = 0;
    logic disp_flush = 0;     // no flushes here: they need a redirect of the front end too
    logic rob_full = 0;       // the ROB stand-in holds 8, like the real one
    logic [5:0] wb_pd = 0;
    prf_rob_entry_t rob_entry, commit_entry = '0;
    logic [2:0] rob_idx = 0;                  // the ROB stand-in's tail
    instruction_entry_t payload_wdata;
    logic payload_we;

    PrfDispatcher disp (
        .clk(clk),
        .rst(rst),
        .entry0(entry0),
        .count(count),
        .pop0(pop0),
        .flush(disp_flush),
        .rob_full(rob_full),
        .issue_entry(issue_entry),
        .issue_full(issue_full),
        .wb_valid(wb_valid),
        .wb_pd(wb_pd),
        .rob_entry(rob_entry),
        .commit_entry(commit_entry),
        .rob_idx(rob_idx),
        .wdata(payload_wdata),
        .we(payload_we),
        .commit(commit)
    );

    // ---------------- Program ----------------
    localparam logic [6:0] OP = 7'b0110011, OP_IMM = 7'b0010011, LOAD = 7'b0000011,
                           STORE = 7'b0100011, BRANCH = 7'b1100011, JAL = 7'b1101111,
                           JALR = 7'b1100111, AUIPC = 7'b0010111, LUI = 7'b0110111;

    // Registers mostly from x0-x7, so instructions depend on each other often
    function automatic logic [4:0] pick_reg();
        int r = $urandom % 16;
        if (r == 0) return 5'd0;
        if (r < 13) return 5'(1 + $urandom % 7);
        return 5'($urandom);
    endfunction

    task automatic make_program();
        for (int i = 0; i < NPROG - 1; i++) begin
            logic [4:0] rd, rs1, rs2;
            logic [11:0] imm;
            rd = pick_reg(); rs1 = pick_reg(); rs2 = pick_reg();
            imm = 12'($urandom);
            case ($urandom % 19)
                0:  begin prog[i] = {7'b0000000, rs2, rs1, 3'b000, rd, OP}; prog_text[i] = $sformatf("add  x%0d, x%0d, x%0d", rd, rs1, rs2); end
                1:  begin prog[i] = {7'b0100000, rs2, rs1, 3'b000, rd, OP}; prog_text[i] = $sformatf("sub  x%0d, x%0d, x%0d", rd, rs1, rs2); end
                2:  begin prog[i] = {7'b0000000, rs2, rs1, 3'b100, rd, OP}; prog_text[i] = $sformatf("xor  x%0d, x%0d, x%0d", rd, rs1, rs2); end
                3:  begin prog[i] = {7'b0000000, rs2, rs1, 3'b001, rd, OP}; prog_text[i] = $sformatf("sll  x%0d, x%0d, x%0d", rd, rs1, rs2); end
                4:  begin prog[i] = {7'b0000000, rs2, rs1, 3'b010, rd, OP}; prog_text[i] = $sformatf("slt  x%0d, x%0d, x%0d", rd, rs1, rs2); end
                5:  begin prog[i] = {imm, rs1, 3'b000, rd, OP_IMM}; prog_text[i] = $sformatf("addi x%0d, x%0d, %0d", rd, rs1, $signed(imm)); end
                6:  begin prog[i] = {imm, rs1, 3'b111, rd, OP_IMM}; prog_text[i] = $sformatf("andi x%0d, x%0d, %0d", rd, rs1, $signed(imm)); end
                7:  begin prog[i] = {7'b0000000, imm[4:0], rs1, 3'b001, rd, OP_IMM}; prog_text[i] = $sformatf("slli x%0d, x%0d, %0d", rd, rs1, imm[4:0]); end
                8:  begin prog[i] = {7'b0100000, imm[4:0], rs1, 3'b101, rd, OP_IMM}; prog_text[i] = $sformatf("srai x%0d, x%0d, %0d", rd, rs1, imm[4:0]); end
                9:  begin prog[i] = {imm, rs1, 3'b010, rd, LOAD}; prog_text[i] = $sformatf("lw   x%0d, %0d(x%0d)", rd, $signed(imm), rs1); end
                10: begin prog[i] = {imm, rs1, 3'b100, rd, LOAD}; prog_text[i] = $sformatf("lbu  x%0d, %0d(x%0d)", rd, $signed(imm), rs1); end
                11: begin prog[i] = {imm[11:5], rs2, rs1, 3'b010, imm[4:0], STORE}; prog_text[i] = $sformatf("sw   x%0d, %0d(x%0d)", rs2, $signed(imm), rs1); end
                12: begin prog[i] = {imm[11:5], rs2, rs1, 3'b000, imm[4:0], STORE}; prog_text[i] = $sformatf("sb   x%0d, %0d(x%0d)", rs2, $signed(imm), rs1); end
                // Forward branches: the static predictor says not taken
                13: begin prog[i] = {1'b0, 6'd0, rs2, rs1, 3'b000, 4'd4, 1'b0, BRANCH}; prog_text[i] = $sformatf("beq  x%0d, x%0d, +8", rs1, rs2); end
                14: begin prog[i] = {1'b0, 6'd0, rs2, rs1, 3'b001, 4'd8, 1'b0, BRANCH}; prog_text[i] = $sformatf("bne  x%0d, x%0d, +16", rs1, rs2); end
                15: begin prog[i] = {imm, 8'($urandom), rd, LUI}; prog_text[i] = $sformatf("lui  x%0d, ...", rd); end
                16: begin prog[i] = {imm, 8'($urandom), rd, AUIPC}; prog_text[i] = $sformatf("auipc x%0d, ...", rd); end
                // jal is not predicted yet, so fetch just continues
                17: begin rd = ($urandom % 2) ? 5'd1 : 5'd0;
                          prog[i] = {1'b0, 10'd4, 1'b0, 8'd0, rd, JAL}; prog_text[i] = $sformatf("jal  x%0d, +8", rd); end
                default: begin rd = ($urandom % 2) ? 5'd1 : 5'd0;
                          prog[i] = {12'd0, rs1, 3'b000, rd, JALR}; prog_text[i] = $sformatf("jalr x%0d, 0(x%0d)", rd, rs1); end
            endcase
        end
        // Last: beq x0, x0, back to address 4 (predicted taken: a loop)
        begin
            logic [12:0] off;
            off = 13'(4 - 4 * (NPROG - 1));
            prog[NPROG - 1] = {off[12], off[10:5], 5'd0, 5'd0, 3'b000, off[4:1], off[11], BRANCH};
            prog_text[NPROG - 1] = $sformatf("beq  x0, x0, 0x4 (loop)");
        end
    endtask

    // Fetch order: sequential, except the backward branch at the end
    function automatic int next_index(input int i);
        return (i == NPROG - 1) ? 1 : i + 1;
    endfunction

    // ---------------- Reference decode ----------------
    function automatic void ref_decode(input logic [31:0] ins, output logic wr,
                                       output execution_units_e u);
        case (ins[6:0])
            OP, OP_IMM, AUIPC, LUI: begin u = ALU1; wr = 1; end
            LOAD:                   begin u = LSU;  wr = 1; end
            STORE:                  begin u = LSU;  wr = 0; end
            BRANCH:                 begin u = BRU;  wr = 0; end
            JAL, JALR:              begin u = BRU;  wr = 1; end
            default:                begin u = NONE; wr = 0; end
        endcase
        if (ins[11:7] == 0) wr = 0;
    endfunction

    // ---------------- Reference model ----------------
    logic [5:0]  m_rat [32], m_crat [32];
    logic [39:0] m_free, m_busy, m_cfree;
    int q_rob [$];      // rob_entry of each dispatched instruction, in program order

    int errors = 0, checks = 0, dispatched = 0, idle_run = 0, max_idle = 0;
    int n_empty = 0, n_iq_full = 0, n_no_reg = 0, n_fetch_stall = 0, n_bypass = 0,
        n_commits = 0, n_wraps = 0, n_rob_full = 0;
    int expect_idx = 0;

    // The committed mapping the dispatcher would use: the committed RAT row
    // (copy 0 = rs1, 1 = rs2, 2 = rd) if old_pd_valid is set, else xN -> pN
    function logic [5:0] crat_of(input int r, input int copy);
        logic [5:0] row;
        if (copy == 0)      row = disp.commited_rat_rs1[r];
        else if (copy == 1) row = disp.commited_rat_rs2[r];
        else                row = disp.commited_rat_rd[r];
        crat_of = disp.old_pd_valid[r] ? row : 6'(r);
    endfunction

    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    initial begin
        logic [31:0] ins;
        logic [4:0]  rd, rs1, rs2;
        logic        wr, exp_pop, exp_r1, exp_r2, do_wb, do_cmt;
        logic [5:0]  pd_seen, wbpd;
        prf_rob_entry_t cmte, head, e_seen;
        execution_units_e u, got_u;
        int seed;

        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfPipeline);

        seed = 1;
        void'($urandom(seed));
        make_program();

        for (int i = 0; i < 32; i++) begin m_rat[i] = 6'(i); m_crat[i] = 6'(i); end
        m_free = 40'hFF_0000_0000;
        m_cfree = 40'hFF_0000_0000;
        m_busy = '0;

        repeat (3) @(posedge clk);
        #1 rst = 0;

        $display("-- trace of the first %0d dispatched instructions", TRACE);
        for (int cyc = 0; cyc < CYCLES; cyc++) begin
            // Back-end stand-in: inputs for this cycle
            issue_full = ($urandom % 8 == 0);

            do_wb = 0; wbpd = 0;
            if (m_busy != 0 && $urandom % 2) begin
                int k;
                do k = $urandom % NPHYS; while (!m_busy[k]);
                do_wb = 1; wbpd = 6'(k);
            end
            wb_valid = do_wb; wb_pd = wbpd;

            // Commit in order: the head, once its result is written
            do_cmt = 0; cmte = '0;
            if (q_rob.size() > 0) begin
                head = prf_rob_entry_t'(q_rob[0]);
                if ((!head.write || !m_busy[head.pd]) && $urandom % 3 != 0) begin
                    do_cmt = 1; cmte = head;
                end
            end
            commit = do_cmt; commit_entry = cmte;
            rob_full = (q_rob.size() >= 8);
            @(negedge clk);                       // the dispatcher reads its RAT here
            #1;

            // Checks
            if (buf_stall) n_fetch_stall++;
            if (count > 4) fail($sformatf("buffer count = %0d", count));

            exp_pop = 0;
            if (count == 0) begin
                n_empty++;
            end else begin
                ins = entry0.instruction;
                rd = ins[11:7]; rs1 = ins[19:15]; rs2 = ins[24:20];
                ref_decode(ins, wr, u);

                checks++;
                if (entry0.address !== 32'(4 * expect_idx) || ins !== prog[expect_idx])
                    fail($sformatf("dispatcher sees %h at 0x%h, expected %h at 0x%h (instruction lost, repeated or out of order)",
                                   ins, entry0.address, prog[expect_idx], 4 * expect_idx));

                exp_pop = !issue_full && !rob_full && (!wr || m_free != 0);
                exp_r1 = !m_busy[m_rat[rs1]] || (do_wb && wbpd == m_rat[rs1]);
                exp_r2 = !m_busy[m_rat[rs2]] || (do_wb && wbpd == m_rat[rs2]);
                got_u = issue_entry.unit;
                if (issue_full) n_iq_full++;
                else if (rob_full) n_rob_full++;
                else if (wr && m_free == 0) n_no_reg++;
                if (do_wb && (wbpd == m_rat[rs1] || wbpd == m_rat[rs2])) n_bypass++;

                checks += 6;
                if (pop0 !== exp_pop)            fail($sformatf("pop0 = %0d, expected %0d", pop0, exp_pop));
                if (issue_entry.ps1 !== m_rat[rs1]) fail($sformatf("ps1 = p%0d, expected p%0d", issue_entry.ps1, m_rat[rs1]));
                if (issue_entry.ps2 !== m_rat[rs2]) fail($sformatf("ps2 = p%0d, expected p%0d", issue_entry.ps2, m_rat[rs2]));
                if (issue_entry.ready1 !== exp_r1)  fail($sformatf("ready1 = %0d, expected %0d", issue_entry.ready1, exp_r1));
                if (issue_entry.ready2 !== exp_r2)  fail($sformatf("ready2 = %0d, expected %0d", issue_entry.ready2, exp_r2));
                if (got_u !== u)                    fail($sformatf("unit = %s, expected %s", got_u.name(), u.name()));
                if (exp_pop && wr) begin
                    checks++;
                    if (issue_entry.pd == 0 || issue_entry.pd >= NPHYS || !m_free[issue_entry.pd])
                        fail($sformatf("pd = p%0d is not a free register", issue_entry.pd));
                end
                checks += 3;
                if (issue_entry.rob_idx !== rob_idx) fail($sformatf("issue_entry.rob_idx = %0d, expected %0d", issue_entry.rob_idx, rob_idx));
                if (payload_wdata !== entry0)         fail("payload wdata differs from entry0");
                if (payload_we !== exp_pop)           fail($sformatf("payload we = %0d, expected %0d", payload_we, exp_pop));
                checks += 4;
                if (rob_entry.rd !== rd)              fail($sformatf("rob_entry.rd = x%0d, expected x%0d", rob_entry.rd, rd));
                if (rob_entry.write !== wr)           fail($sformatf("rob_entry.write = %0d, expected %0d", rob_entry.write, wr));
                if (rob_entry.pd !== issue_entry.pd)  fail("rob_entry.pd differs from issue_entry.pd");
                if (wr && rob_entry.old_pd !== m_rat[rd])
                    fail($sformatf("rob_entry.old_pd = p%0d, expected p%0d", rob_entry.old_pd, m_rat[rd]));

                if (exp_pop && dispatched < TRACE)
                    $display("  0x%h  %-22s ps1 p%-2d%s ps2 p%-2d%s %s",
                             entry0.address, prog_text[expect_idx],
                             issue_entry.ps1, issue_entry.ready1 ? " " : "*",
                             issue_entry.ps2, issue_entry.ready2 ? " " : "*",
                             wr ? $sformatf("pd p%0d (x%0d was p%0d)", issue_entry.pd, rd, m_rat[rd]) : "no destination");
            end
            pd_seen = issue_entry.pd;
            e_seen = rob_entry;

            @(posedge clk);

            // Model: the same updates as the edge
            if (exp_pop) begin
                q_rob.push_back(int'(e_seen));
                rob_idx = rob_idx + 1;
                if (wr) begin
                    m_rat[rd] = pd_seen;
                    m_free[pd_seen] = 0;
                    m_busy[pd_seen] = 1;
                end
                dispatched++;
                if (expect_idx == NPROG - 1) n_wraps++;
                expect_idx = next_index(expect_idx);
                idle_run = 0;
            end else begin
                idle_run++;
                if (idle_run > max_idle) max_idle = idle_run;
            end
            if (do_cmt) begin
                if (cmte.write) begin
                    m_free[cmte.old_pd] = 1;
                    m_cfree[cmte.old_pd] = 1;
                    m_cfree[cmte.pd] = 0;
                    m_crat[cmte.rd] = cmte.pd;
                    n_commits++;
                end
                void'(q_rob.pop_front());
            end
            if (do_wb) m_busy[wbpd] = 0;
            #1;

            checks++;
            if (disp.commited_free !== m_cfree) fail("committed free list differs from the model");
            for (int r = 0; r < 32; r++) begin
                checks++;
                if (crat_of(r, 0) !== m_crat[r] || crat_of(r, 1) !== m_crat[r]
                        || crat_of(r, 2) !== m_crat[r])
                    fail($sformatf("committed RAT x%0d = p%0d/p%0d/p%0d (3 copies), expected p%0d", r,
                                   crat_of(r, 0), crat_of(r, 1),
                                   crat_of(r, 2), m_crat[r]));
            end

            if (idle_run == 200) fail("nothing dispatched for 200 cycles: the pipeline is stuck");
        end

        $display("-- %0d cycles: %0d instructions dispatched (%0d times around the loop), %0d committed writers",
                 CYCLES, dispatched, n_wraps, n_commits);
        $display("   no pop because: buffer empty %0d cycles, issue queue full %0d, ROB full %0d, no free register %0d",
                 n_empty, n_iq_full, n_rob_full, n_no_reg);
        $display("   fetch stalled by a full buffer %0d cycles; same-cycle write-back of a source %0d times; longest gap %0d cycles",
                 n_fetch_stall, n_bypass, max_idle);
        $display("   (* = source not ready yet)");
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
