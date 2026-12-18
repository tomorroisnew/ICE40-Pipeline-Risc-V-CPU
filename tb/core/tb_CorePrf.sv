// Self-checking testbench for the whole CPU (CorePrf: FrontEnd + PrfBackEnd).
// It tests PrfBackEnd too.
//
// Runs programs of ALU instructions from a memory with a one-cycle latency. At
// every commit it executes the same instruction in a simple reference model, one
// at a time and in program order, and compares the destination register and its
// value. After each program it compares all 32 registers.
//
// 1. A small hand-written program, printed as a commit trace.
// 2. Independent instructions: one commits every cycle.
// 3. A dependent chain: one commits every 3 cycles.
// 4. Random programs: all 21 ALU instructions, mostly x0-x7 so they depend on
//    each other often. Each starts with a reset in the middle of the last one.
//
// The PC isn't kept in the ROB, so the testbench notes it at dispatch.
module tb_CorePrf;
    import cpu_pkg::*;

    localparam int MEM_WORDS = 4096;
    localparam int PROGRAMS  = 20;
    localparam int LENGTH    = 2000;       // instructions per random program
    localparam logic [31:0] NOP = 32'h0000_0013;

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    logic [31:0] mem [MEM_WORDS];
    logic [31:0] instructionAddress;
    logic [63:0] fetchedInstruction;
    always_ff @(posedge clk)
        fetchedInstruction <= {mem[{instructionAddress[13:3], 1'b1}],
                               mem[{instructionAddress[13:3], 1'b0}]};

    CorePrf dut (.*);

    int errors = 0, checks = 0, total = 0, length = 0;

    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    // ---------------- Reference model ----------------
    logic [31:0] regs [32];

    function automatic logic [31:0] execute(input logic [31:0] ins, pc);
        logic [31:0] a, b, flip;
        a = regs[ins[19:15]];
        b = ins[5] ? regs[ins[24:20]] : {{20{ins[31]}}, ins[31:20]};
        flip = 32'h8000_0000;              // turns a signed compare into an unsigned one
        if (ins[6:0] == 7'h37) return {ins[31:12], 12'b0};
        if (ins[6:0] == 7'h17) return pc + {ins[31:12], 12'b0};
        case (ins[14:12])
            0: return (ins[5] && ins[30]) ? a - b : a + b;
            1: return a << b[4:0];
            2: return 32'((a ^ flip) < (b ^ flip));
            3: return 32'(a < b);
            4: return a ^ b;
            5: return (a >> b[4:0]) | ((ins[30] && a[31]) ? ~(32'hFFFF_FFFF >> b[4:0]) : 32'b0);
            6: return a | b;
            default: return a & b;
        endcase
    endfunction

    // ---------------- Programs ----------------
    function automatic logic [4:0] pick_reg();
        if ($urandom % 4 != 0) return 5'($urandom % 8);
        return 5'($urandom);
    endfunction

    function automatic logic [31:0] random_instruction();
        logic [31:0] i;
        logic sub_sra;
        i = $urandom;
        i[11:7] = pick_reg(); i[19:15] = pick_reg();
        case ($urandom % 8)
            0: i[6:0] = 7'h37;                                    // lui
            1: i[6:0] = 7'h17;                                    // auipc
            2, 3, 4: begin                                        // register
                i[6:0] = 7'h33; i[24:20] = pick_reg();
                sub_sra = 1'($urandom) && (i[14:12] == 0 || i[14:12] == 5);
                i[31:25] = {1'b0, sub_sra, 5'b0};
            end
            default: begin                                        // immediate
                i[6:0] = 7'h13;
                if (i[14:12] == 1) i[31:25] = 7'b0;
                if (i[14:12] == 5) i[31:25] = {1'b0, 1'($urandom), 5'b0};
            end
        endcase
        return i;
    endfunction

    function automatic logic [31:0] addi(input int rd, rs1, imm);
        return {12'(imm), 5'(rs1), 3'b000, 5'(rd), 7'h13};
    endfunction

    // ---------------- Run ----------------
    logic [31:0] pcs [$];                  // PC of every instruction in the ROB
    int first_commit, last_commit;         // cycles, the first after reset is 1

    task automatic run(input string name, input int n, input logic trace);
        logic [31:0] pc, ins, expected, got;
        prf_rob_entry_t e;
        int done, idle;
        pcs = {}; done = 0; idle = 0;

        rst = 1;
        repeat (2) @(posedge clk);
        #1;
        // The registers are undefined at reset: the model starts with what is there
        for (int r = 0; r < 32; r++) regs[r] = dut.back_end.prf.bram0[r];
        rst = 0;

        for (int cycle = 1; done < n; cycle++) begin
            @(negedge clk); #1;            // the dispatcher reads its RAT here
            checks++;
            if (dut.back_end.flush !== 1'b0) fail($sformatf("%s: flush = %b", name, dut.back_end.flush));
            if (dut.pop0 === 1'bx) fail($sformatf("%s: pop0 is unknown", name));

            idle++;
            if (dut.back_end.commit) begin
                idle = 0;
                if (done == 0) first_commit = cycle;
                last_commit = cycle;
                checks++;
                if (pcs.size() == 0) fail($sformatf("%s: a commit with an empty ROB", name));
                else begin
                    pc = pcs.pop_front();
                    ins = mem[pc[13:2]];
                    e = dut.back_end.commit_entry;
                    expected = execute(ins, pc);
                    checks += 3;
                    if (pc !== 32'(4 * done))
                        fail($sformatf("%s: pc %h committed, expected %h", name, pc, 4 * done));
                    if (e.write !== (ins[11:7] != 0) || e.rd !== ins[11:7])
                        fail($sformatf("%s: pc %h: write = %b, rd = x%0d", name, pc, e.write, e.rd));
                    if (e.write) begin
                        got = dut.back_end.prf.bram0[e.pd];
                        if (got !== expected || dut.back_end.prf.bram1[e.pd] !== expected)
                            fail($sformatf("%s: pc %h (%h): x%0d = %h, expected %h",
                                           name, pc, ins, e.rd, got, expected));
                        regs[e.rd] = expected;
                    end
                    if (trace) begin
                        if (e.write) $display("  cycle %2d  %h %h x%0d=%h", cycle, pc, ins, e.rd, got);
                        else         $display("  cycle %2d  %h %h", cycle, pc, ins);
                    end
                    done++;
                end
            end
            if (dut.pop0) pcs.push_back(dut.entry0.address);
            @(posedge clk); #1;

            if (idle == 100) begin
                fail($sformatf("%s: nothing committed for 100 cycles", name));
                return;
            end
        end

        // All registers, through the committed mapping
        for (int r = 1; r < 32; r++) begin
            logic [5:0] p;
            p = dut.back_end.dispatcher.commited_rat_rs1[r];
            if (!dut.back_end.dispatcher.old_pd_valid[r]) p = 6'(r);
            checks++;
            if (dut.back_end.prf.bram0[p] !== regs[r])
                fail($sformatf("%s: at the end x%0d = %h, expected %h", name, r,
                               dut.back_end.prf.bram0[p], regs[r]));
        end
        total += done;
    endtask

    task automatic clear_memory();
        for (int i = 0; i < MEM_WORDS; i++) mem[i] = NOP;
    endtask

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_CorePrf);

        // ------------------------------------------------------------
        $display("-- a small program");
        clear_memory();
        mem[0] = addi(1, 0, 5);                                   // addi x1, x0, 5
        mem[1] = addi(2, 0, 7);                                   // addi x2, x0, 7
        mem[2] = {7'h00, 5'd2, 5'd1, 3'b000, 5'd3, 7'h33};        // add  x3, x1, x2
        mem[3] = {7'h20, 5'd1, 5'd3, 3'b000, 5'd4, 7'h33};        // sub  x4, x3, x1
        mem[4] = addi(0, 4, 1);                                   // addi x0, x4, 1
        mem[5] = {20'h12345, 5'd5, 7'h37};                        // lui  x5, 0x12345
        mem[6] = addi(5, 5, 'h678);                               // addi x5, x5, 0x678
        mem[7] = {20'h00001, 5'd6, 7'h17};                        // auipc x6, 1
        run("small program", 8, 1);
        checks += 5;
        if (regs[3] != 12 || regs[4] != 7 || regs[5] != 32'h1234_5678 || regs[6] != 32'h0000_101C)
            fail("small program: wrong final values");
        if (first_commit != 7)
            fail($sformatf("the first instruction commits in cycle %0d, expected 7", first_commit));

        // ------------------------------------------------------------
        clear_memory();
        // The immediate's low 5 bits are 0. They sit where rs2 would be, and the
        // dispatcher looks rs2 up for every instruction, so other values can make an
        // addi wait for a register it doesn't use.
        for (int i = 0; i < 200; i++) mem[i] = addi(1 + i % 31, 0, 32 * (i % 60));
        run("independent", 200, 0);
        $display("-- 200 independent instructions: %0d cycles from first to last commit", last_commit - first_commit);
        checks++;
        if (last_commit - first_commit != 199) fail("independent instructions: expected one per cycle (199)");

        clear_memory();
        for (int i = 0; i < 200; i++) mem[i] = addi(1, 1, 1);
        run("dependent chain", 200, 0);
        $display("-- 200 dependent instructions: %0d cycles from first to last commit", last_commit - first_commit);
        checks++;
        if (last_commit - first_commit != 3 * 199) fail("dependent chain: expected one per 3 cycles (597)");

        // ------------------------------------------------------------
        for (int p = 0; p < PROGRAMS; p++) begin
            clear_memory();
            for (int i = 0; i < LENGTH + 100; i++) mem[i] = random_instruction();
            run($sformatf("random program %0d", p), LENGTH, 0);
            length += last_commit;
        end
        $display("-- %0d random programs: %0d instructions in %0d cycles", PROGRAMS, PROGRAMS * LENGTH, length);

        $display("checks %0d, errors %0d, instructions committed %0d", checks, errors, total);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
