// Self-checking testbench for the one-width-prf dispatcher (rename: RAT, free
// list, busy table, and the committed RAT and free list).
//
// The shared Decoder has no logic yet, so this testbench drives the decoder's
// outputs inside the DUT with `force` (dut.rs1, dut.rs2, dut.rd,
// dut.write_register, dut.unit). The tests therefore check the dispatcher
// alone, and keep working when the Decoder is filled in. As the real decoder
// guarantees, write_register is never 1 when rd is x0.
//
// Timing: inputs change just after a rising edge. The RAT is block RAM, read
// on the falling edge, so the outputs (pop0, ps1, ps2, pd, ready1, ready2) are
// checked just after the falling edge, and the model takes the rising edge's
// updates.
//
// Reset: block RAM has no reset, so the committed RAT keeps old rows after a
// reset; old_pd_valid (cleared by reset) makes the dispatcher ignore them and use
// xN -> pN. Every test after a reset pops at once, and "reset in the middle"
// checks the mapping after a run that committed.
//
// The model keeps its own RAT, free list and busy table. It doesn't assume
// which free register the DUT picks: it checks that pd is free and not p0,
// then follows the DUT's choice.
//
// The testbench is also the ROB: it keeps every popped instruction's
// rob_entry in order and hands the oldest back as commit_entry. It checks
// rob_entry against the model, and the committed RAT and free list after every
// random cycle. Its tail (pushes counted mod ROB_SIZE) drives rob_idx; the testbench
// checks that issue_entry carries it, and that the payload RAM write (wdata,
// we) is entry0 and pop0.
//
// Flush, as the ROB will drive it: the RAT and free list come back from the
// committed copies, including a commit in the same cycle (a mispredicted jal
// commits and flushes at once), the ROB stand-in empties and its tail goes
// back to its head. Busy bits are only compared for registers in use: a busy
// bit left on a free register is harmless, since dispatch sets it again.
module tb_PrfDispatcher;
    import cpu_pkg::*;

    localparam int NPHYS  = 40;
    localparam int CYCLES = 20000;

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    instruction_entry_t entry0 = '0;
    logic [2:0]  count = 0;
    prf_rob_entry_t commit_entry = '0;
    prf_rob_entry_t rob_entry;
    logic        rob_push;
    logic        commit = 0;
    logic [ROB_BITS-1:0] rob_idx = 0;                 // the ROB stand-in's tail
    instruction_entry_t wdata;
    logic        we;
    logic        pop0;
    logic        flush = 0, rob_full = 0;
    prf_issue_entry_t issue_entry;
    // The issue-queue fields, unpacked for the checks
    execution_units_e unit;
    logic [5:0]  ps1, ps2, pd;
    logic [ROB_BITS-1:0] iq_rob_idx;
    logic        ready1, ready2;
    assign unit        = issue_entry.unit;
    assign ps1         = issue_entry.ps1;
    assign ps2         = issue_entry.ps2;
    assign pd          = issue_entry.pd;
    assign iq_rob_idx  = issue_entry.rob_idx;
    assign ready1      = issue_entry.ready1;
    assign ready2      = issue_entry.ready2;
    logic        issue_full = 0;
    logic        wb_valid = 0;
    logic [5:0]  wb_pd = 0;

    PrfDispatcher dut (.*);

    // Decoder stand-in
    logic [4:0] d_rs1 = 0, d_rs2 = 0, d_rd = 0;
    logic       d_wr = 0;
    execution_units_e d_unit = NONE;
    initial begin
        force dut.rs1 = d_rs1;
        force dut.rs2 = d_rs2;
        force dut.rd = d_rd;
        force dut.write_register = d_wr;
        force dut.unit = d_unit;
    end

    // ---------------- Model ----------------
    logic [5:0]  m_rat [32], m_crat [32];
    logic [39:0] m_free, m_busy, m_cfree;
    // The ROB stand-in: every popped instruction's rob_entry, oldest first.
    // Stored as ints: Icarus can't make queues of structs.
    int q_rob [$];

    int errors = 0, checks = 0;
    // How often each edge case came up in the random run
    int hit_stall_free = 0, hit_stall_iq = 0, hit_bypass = 0, hit_commit_alloc = 0,
        hit_nowrite_while_empty = 0, hit_commit_while_stalled = 0, hit_commit_nowrite = 0,
        hit_rob_full = 0, hit_flush = 0, hit_flush_commit = 0;

    task automatic model_reset();
        for (int i = 0; i < 32; i++) begin m_rat[i] = 6'(i); m_crat[i] = 6'(i); end
        m_free = 40'hFF_0000_0000;
        m_cfree = 40'hFF_0000_0000;
        m_busy = '0;
        q_rob.delete();
        rob_idx = 0;
    endtask

    // The committed mapping the dispatcher would use: the committed RAT row
    // (copy 0 = rs1, 1 = rs2, 2 = rd) if old_pd_valid is set, else xN -> pN
    function logic [5:0] crat_of(input int r, input int copy);
        logic [5:0] row;
        if (copy == 0)      row = dut.commited_rat_rs1[r];
        else if (copy == 1) row = dut.commited_rat_rs2[r];
        else                row = dut.commited_rat_rd[r];
        crat_of = dut.old_pd_valid[r] ? row : 6'(r);
    endfunction

    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    task automatic expect_eq(input string what, input int got, input int exp);
        checks++;
        if (got !== exp) fail($sformatf("%s = %0d, expected %0d", what, got, exp));
    endtask

    // Results of the last cycle, for the directed tests
    logic       r_pop, r_ready1, r_ready2;
    logic [5:0] r_ps1, r_ps2, r_pd;

    // One clock cycle. Drives every input, checks the outputs against the model,
    // then lets the edge happen and updates the model the same way.
    task automatic cycle(input int cnt,
                         input logic [4:0] rd, input logic [4:0] rs1, input logic [4:0] rs2,
                         input logic wr,
                         input logic iqfull = 0,
                         input logic wbv = 0, input logic [5:0] wbpd = 0,
                         input logic cmt = 0, input prf_rob_entry_t cmte = '0,
                         input execution_units_e u = ALU1,
                         input logic [31:0] instr = 32'h0,
                         input logic rfull = 0, input logic fl = 0);
        logic exp_pop, exp_r1, exp_r2;
        prf_rob_entry_t e;
        count = 3'(cnt);
        d_rd = rd; d_rs1 = rs1; d_rs2 = rs2; d_wr = wr; d_unit = u;
        entry0.instruction = instr;
        entry0.address = $urandom;
        entry0.pred_taken = 1'($urandom);
        issue_full = iqfull;
        wb_valid = wbv; wb_pd = wbpd;
        commit = cmt; commit_entry = cmte;
        rob_full = rfull; flush = fl;
        @(negedge clk);                               // the RAT read
        #1;

        exp_pop = (cnt >= 1) && (!wr || m_free != 0) && !iqfull && !rfull && !fl;
        expect_eq("pop0", pop0, exp_pop);
        expect_eq("unit", unit, u);
        expect_eq("issue_entry.rob_idx", iq_rob_idx, rob_idx);
        // The payload RAM write: entry0 as is, enabled by pop0
        checks++;
        if (wdata !== entry0) fail("wdata differs from entry0");
        expect_eq("we", we, exp_pop);
        expect_eq("rob_push", rob_push, exp_pop);

        if (cnt >= 1) begin
            exp_r1 = !m_busy[m_rat[rs1]] || (wbv && wbpd == m_rat[rs1]);
            exp_r2 = !m_busy[m_rat[rs2]] || (wbv && wbpd == m_rat[rs2]);
            expect_eq("ps1", ps1, m_rat[rs1]);
            expect_eq("ps2", ps2, m_rat[rs2]);
            expect_eq("ready1", ready1, exp_r1);
            expect_eq("ready2", ready2, exp_r2);
            if (exp_pop && wr) begin
                checks++;
                if (pd == 0 || pd >= NPHYS || !m_free[pd])
                    fail($sformatf("pd = p%0d is not a free register", pd));
            end
            // What the ROB gets
            expect_eq("rob_entry.rd", rob_entry.rd, rd);
            expect_eq("rob_entry.write", rob_entry.write, wr);
            expect_eq("rob_entry.old_pd", rob_entry.old_pd, m_rat[rd]);
            expect_eq("rob_entry.pd", rob_entry.pd, pd);
        end
        e = rob_entry;

        r_pop = pop0; r_ps1 = ps1; r_ps2 = ps2; r_pd = pd;
        r_ready1 = ready1; r_ready2 = ready2;

        @(posedge clk);
        // Model: the same updates as the edge
        if (exp_pop) begin
            q_rob.push_back(int'(e));
            rob_idx = rob_idx + 1;                    // the tail moves on a push
        end
        if (exp_pop && wr) begin
            m_rat[rd] = pd;
            m_free[pd] = 0;
            m_busy[pd] = 1;
        end
        if (cmt && cmte.write) begin
            m_free[cmte.old_pd] = 1;
            m_cfree[cmte.old_pd] = 1;
            m_cfree[cmte.pd] = 0;
            m_crat[cmte.rd] = cmte.pd;
        end
        if (wbv) m_busy[wbpd] = 0;
        if (fl) begin
            // Back to the committed state, this cycle's commit included
            for (int i = 0; i < 32; i++) m_rat[i] = m_crat[i];
            m_free = m_cfree;
            m_busy = '0;
            rob_idx = rob_idx - ROB_BITS'(q_rob.size());     // tail back to head
            q_rob.delete();
        end
        #1;
    endtask

    // Helpers for the directed tests
    task automatic idle();
        cycle(0, 0, 0, 0, 0);
    endtask

    task automatic do_reset();
        rst = 1;
        idle();
        rst = 0;
        model_reset();
    endtask

    // Commit the oldest instruction in the ROB stand-in
    task automatic commit_oldest(input int cnt = 0, input logic [4:0] rd = 0,
                                 input logic [4:0] rs1 = 0, input logic [4:0] rs2 = 0,
                                 input logic wr = 0, input logic fl = 0);
        prf_rob_entry_t e;
        e = prf_rob_entry_t'(q_rob.pop_front());
        cycle(cnt, rd, rs1, rs2, wr, .cmt(1), .cmte(e), .fl(fl));
    endtask

    // The committed RAT and free list match the model
    task automatic check_committed(input string when);
        checks++;
        if (dut.commited_free !== m_cfree) fail({"committed free list differs from the model ", when});
        for (int r = 0; r < 32; r++) begin
            checks++;
            if (crat_of(r, 0) !== m_crat[r] || crat_of(r, 1) !== m_crat[r]
                    || crat_of(r, 2) !== m_crat[r])
                fail($sformatf("committed RAT x%0d = p%0d/p%0d/p%0d (3 copies), expected p%0d %s",
                               r, crat_of(r, 0), crat_of(r, 1),
                               crat_of(r, 2), m_crat[r], when));
        end
    endtask

    function automatic logic [5:0] old_of(input int q);
        prf_rob_entry_t e;
        e = prf_rob_entry_t'(q);
        return e.old_pd;
    endfunction

    task automatic section(input string name);
        $display("-- %s", name);
    endtask

    logic [5:0] a, b, c, held;
    int nfree;

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfDispatcher);

        do_reset();

        // ------------------------------------------------------------
        section("reset: xN -> pN, everything ready");
        for (int r = 0; r < 32; r++) begin
            cycle(1, 0, 5'(r), 5'(31 - r), 0);
            expect_eq("ps1 after reset", r_ps1, r);
            expect_eq("ps2 after reset", r_ps2, 31 - r);
            expect_eq("ready1 after reset", r_ready1, 1);
            expect_eq("ready2 after reset", r_ready2, 1);
        end

        // ------------------------------------------------------------
        section("unit, rob_idx and the payload write pass through");
        cycle(1, 0, 1, 2, 0, .u(LSU), .instr(32'hDEAD_BEEF));
        cycle(1, 0, 1, 2, 0, .u(MDU), .instr(32'h0123_4567));

        // ------------------------------------------------------------
        section("empty buffer: no pop, nothing changes");
        cycle(0, 3, 1, 2, 1);
        expect_eq("pop0 with count 0", r_pop, 0);
        cycle(1, 0, 3, 3, 0);       // x3 still p3, still ready
        expect_eq("x3 unchanged", r_ps1, 3);
        expect_eq("x3 ready", r_ready1, 1);
        cycle(4, 0, 3, 0, 0);       // count = 4 (full buffer) also pops
        expect_eq("pop0 with count 4", r_pop, 1);

        // ------------------------------------------------------------
        section("instruction that writes no register (store, branch, rd = x0)");
        nfree = $countones(m_free);
        cycle(1, 5, 6, 7, 0);       // rd field 5, but write_register = 0
        expect_eq("pops", r_pop, 1);
        cycle(1, 0, 5, 0, 0);
        expect_eq("x5 not renamed", r_ps1, 5);
        expect_eq("free list unchanged", $countones(m_free), nfree);

        // ------------------------------------------------------------
        section("add x1, x1, x1: reads the old x1, writes a new one");
        cycle(1, 1, 1, 1, 1);
        expect_eq("ps1 = old x1", r_ps1, 1);
        expect_eq("ps2 = old x1", r_ps2, 1);
        a = r_pd;
        cycle(1, 0, 1, 0, 0);
        expect_eq("next reader of x1 gets pd", r_ps1, a);
        expect_eq("and it is busy", r_ready1, 0);
        expect_eq("x0 is p0", r_ps2, 0);
        expect_eq("x0 is ready", r_ready2, 1);

        // ------------------------------------------------------------
        section("write after write: each write gets its own register");
        cycle(1, 2, 0, 0, 1); b = r_pd;
        cycle(1, 2, 0, 0, 1); c = r_pd;
        checks++;
        if (b == c) fail("two writes to x2 got the same pd");
        cycle(1, 0, 2, 0, 0);
        expect_eq("reader sees the newest x2", r_ps1, c);

        // ------------------------------------------------------------
        section("write-back clears busy");
        cycle(1, 0, 1, 0, 0);
        expect_eq("x1 busy before write-back", r_ready1, 0);
        cycle(0, 0, 0, 0, 0, .wbv(1), .wbpd(a));
        cycle(1, 0, 1, 0, 0);
        expect_eq("x1 ready after write-back", r_ready1, 1);

        // ------------------------------------------------------------
        section("write-back in the same cycle as the read counts as ready");
        cycle(1, 0, 2, 2, 0, .wbv(1), .wbpd(c));
        expect_eq("ready1 by bypass", r_ready1, 1);
        expect_eq("ready2 by bypass", r_ready2, 1);
        cycle(1, 0, 2, 0, 0);
        expect_eq("and stays ready", r_ready1, 1);
        cycle(1, 0, 2, 0, 0, .wbv(1), .wbpd(b));     // a different register
        expect_eq("still ready (unrelated write-back)", r_ready1, 1);

        section("write-back of an unrelated register doesn't wake a source");
        cycle(1, 4, 0, 0, 1); a = r_pd;               // x4 -> a, busy
        cycle(1, 0, 4, 0, 0, .wbv(1), .wbpd(b));
        expect_eq("x4 still busy", r_ready1, 0);

        section("write-back and allocation in the same cycle");
        cycle(1, 6, 4, 0, 1, .wbv(1), .wbpd(a));      // x4 written while x6 renamed
        expect_eq("x4 ready by bypass", r_ready1, 1);
        b = r_pd;
        cycle(1, 0, 4, 6, 0);
        expect_eq("x4 ready", r_ready1, 1);
        expect_eq("x6 busy", r_ready2, 0);
        expect_eq("x6 -> new pd", r_ps2, b);

        // ------------------------------------------------------------
        section("issue queue full: no pop, nothing changes");
        cycle(1, 7, 0, 0, 1, .iqfull(1));
        expect_eq("pop0 when issue queue full", r_pop, 0);
        cycle(1, 0, 7, 0, 0);
        expect_eq("x7 not renamed", r_ps1, 7);
        cycle(1, 7, 0, 0, 0, .iqfull(1));
        expect_eq("no pop even without a destination", r_pop, 0);

        // ------------------------------------------------------------
        section("free list runs out");
        do_reset();
        for (int i = 0; i < 8; i++) begin
            cycle(1, 5'(8 + i), 0, 0, 1);
            expect_eq("pop while registers are free", r_pop, 1);
        end
        expect_eq("free list empty", m_free, 0);
        cycle(1, 20, 0, 0, 1);
        expect_eq("writer stalls when none free", r_pop, 0);
        cycle(1, 20, 0, 0, 1);
        expect_eq("still stalled", r_pop, 0);
        cycle(1, 0, 8, 9, 0);
        expect_eq("an instruction that writes nothing still pops", r_pop, 1);
        cycle(1, 0, 20, 0, 0);
        expect_eq("x20 not renamed by the stalled writer", r_ps1, 20);

        section("commit while stalled frees a register, used the next cycle");
        held = old_of(q_rob[0]);                      // p8, freed by the oldest
        commit_oldest(1, 20, 0, 0, 1);
        expect_eq("no pop in the commit cycle (freed next cycle)", r_pop, 0);
        cycle(1, 20, 0, 0, 1);
        expect_eq("pops after the commit", r_pop, 1);
        expect_eq("gets the freed register", r_pd, held);
        cycle(1, 0, 20, 0, 0);
        expect_eq("x20 -> freed register", r_ps1, held);

        section("commit and allocation in the same cycle");
        commit_oldest();                              // one register free
        held = old_of(q_rob[0]);
        commit_oldest(1, 21, 0, 0, 1);                // allocates one, frees another
        expect_eq("pops", r_pop, 1);
        checks++;
        if (r_pd == held) fail("allocated the register being freed this cycle");
        cycle(1, 22, 0, 0, 1);
        expect_eq("the freed one is usable next cycle", r_pd, held);

        section("commit with an empty buffer still frees");
        nfree = $countones(m_free);
        commit_oldest();
        expect_eq("one more free", $countones(m_free), nfree + 1);

        // ------------------------------------------------------------
        section("committed copies: change only at commit, as a swap");
        do_reset();
        cycle(1, 5, 0, 0, 1); a = r_pd;               // x5 -> a
        cycle(1, 5, 0, 0, 1); b = r_pd;               // x5 -> b, old_pd a
        check_committed("after dispatch (nothing committed)");
        expect_eq("committed x5 still p5", crat_of(5, 2), 5);
        commit_oldest();
        check_committed("after the first commit");
        expect_eq("committed x5 -> first pd", crat_of(5, 2), a);
        expect_eq("first pd taken in the committed free list", dut.commited_free[a], 0);
        expect_eq("p5 freed in the committed free list", dut.commited_free[5], 1);
        expect_eq("p5 freed in the free list", dut.free[5], 1);
        commit_oldest();
        check_committed("after the second commit");
        expect_eq("committed x5 -> second pd", crat_of(5, 2), b);
        expect_eq("first pd freed again", dut.commited_free[a], 1);

        section("commit of an instruction that writes no register frees nothing");
        cycle(1, 7, 1, 2, 0);                         // e.g. a branch, rd field 7
        nfree = $countones(m_free);
        commit_oldest();
        expect_eq("free list unchanged", $countones(m_free), nfree);
        expect_eq("p0 never freed", dut.free[0], 0);
        expect_eq("p0 never free in the committed list", dut.commited_free[0], 0);
        expect_eq("committed x7 unchanged", crat_of(7, 2), 7);
        check_committed("after a non-writer commit");

        section("reset restores the committed copies too");
        cycle(1, 9, 0, 0, 1);
        commit_oldest();
        do_reset();
        check_committed("after reset");

        // ------------------------------------------------------------
        section("ROB full: no pop, nothing changes");
        do_reset();
        cycle(1, 5, 0, 0, 1, .rfull(1));
        expect_eq("writer doesn't pop when the ROB is full", r_pop, 0);
        cycle(1, 0, 1, 2, 0, .rfull(1));
        expect_eq("non-writer doesn't pop either", r_pop, 0);
        cycle(1, 0, 5, 0, 0);
        expect_eq("x5 not renamed", r_ps1, 5);

        // ------------------------------------------------------------
        section("flush: RAT and free list come back from the committed copies");
        do_reset();
        cycle(1, 5, 0, 0, 1); a = r_pd;               // x5 -> a
        cycle(1, 6, 0, 0, 1); b = r_pd;               // x6 -> b (will be wrong path)
        cycle(0, 0, 0, 0, 0, .wbv(1), .wbpd(a));      // x5's value written
        commit_oldest();                              // x5 -> a committed
        cycle(0, 0, 0, 0, 0, .fl(1));                 // flush (a trap at the head)
        expect_eq("ROB tail back to its head", rob_idx, 1);
        cycle(1, 0, 5, 6, 0);
        expect_eq("x5 keeps its committed register", r_ps1, a);
        expect_eq("x6 back to p6", r_ps2, 6);
        expect_eq("x5 ready", r_ready1, 1);
        expect_eq("x6 ready", r_ready2, 1);
        expect_eq("wrong-path register free again", dut.free[b], 1);
        expect_eq("committed register not free", dut.free[a], 0);
        checks++;                                     // 40 bits: too wide for expect_eq's int
        if (dut.free !== m_cfree) fail("free list differs from the committed free list after flush");

        section("flush blocks the pop in its cycle");
        cycle(1, 10, 0, 0, 1, .fl(1));
        expect_eq("no pop while flushing", r_pop, 0);
        cycle(1, 0, 10, 0, 0);
        expect_eq("x10 not renamed", r_ps1, 10);

        section("flush in the same cycle as a commit that writes (a mispredicted jal)");
        do_reset();
        cycle(1, 7, 0, 0, 1); a = r_pd;               // jal x7: x7 -> a
        cycle(1, 8, 0, 0, 1); b = r_pd;               // wrong path: x8 -> b
        cycle(0, 0, 0, 0, 0, .wbv(1), .wbpd(a));      // the jal's result written
        commit_oldest(.fl(1));                        // commits AND flushes
        cycle(1, 0, 7, 8, 0);
        expect_eq("x7 -> the jal's register", r_ps1, a);
        expect_eq("x8 back to p8", r_ps2, 8);
        expect_eq("the jal's register is not free", dut.free[a], 0);
        expect_eq("x7's old register p7 is free", dut.free[7], 1);
        expect_eq("wrong-path register free", dut.free[b], 1);
        check_committed("after commit + flush");

        // ------------------------------------------------------------
        section("reset in the middle restores everything");
        do_reset();
        for (int r = 0; r < 32; r++) begin
            cycle(1, 0, 5'(r), 0, 0);
            expect_eq("ps1 after second reset", r_ps1, r);
            expect_eq("ready after second reset", r_ready1, 1);
        end

        // ------------------------------------------------------------
        section($sformatf("random: %0d cycles against the model", CYCLES));
        do_reset();
        for (int n = 0; n < CYCLES; n++) begin
            int cnt, k;
            logic [4:0] rd, rs1, rs2;
            logic wr, iqf, wbv, cmt;
            logic [5:0] wbpd;
            prf_rob_entry_t cmte, head;
            logic rfull, fl;

            cnt = ($urandom % 4 == 0) ? 0 : 1 + $urandom % 4;
            rd  = 5'($urandom);
            wr  = (rd != 0) && ($urandom % 5 != 0);
            rs1 = 5'($urandom);
            rs2 = 5'($urandom);
            iqf = ($urandom % 8 == 0);

            // Write-back: any busy register
            wbv = 0; wbpd = 0;
            if (m_busy != 0 && $urandom % 2) begin
                do k = $urandom % NPHYS; while (!m_busy[k]);
                wbv = 1; wbpd = 6'(k);
            end

            // Commit in order: the oldest, once its value is written (a
            // non-writer can commit at once)
            cmt = 0; cmte = '0;
            if (q_rob.size() > 0) begin
                head = prf_rob_entry_t'(q_rob[0]);
                if ((!head.write || (!m_busy[head.pd] && !(wbv && wbpd == head.pd)))
                        && $urandom % 3 != 0) begin
                    cmt = 1;
                    cmte = head;
                end
            end

            // ROB full when 8 are in flight (counted before this cycle's
            // commit frees one), sometimes at random; flush now and then, with
            // or without a commit of the head in the same cycle
            rfull = (q_rob.size() >= ROB_SIZE) || ($urandom % 16 == 0);
            fl = ($urandom % 40 == 0);
            if (cnt >= 1 && rfull) hit_rob_full++;
            if (fl) hit_flush++;
            if (fl && cmt && cmte.write) hit_flush_commit++;

            // Count the edge cases
            if (cnt >= 1 && wr && m_free == 0 && !iqf) hit_stall_free++;
            if (cnt >= 1 && iqf) hit_stall_iq++;
            if (cnt >= 1 && wbv && (wbpd == m_rat[rs1] || wbpd == m_rat[rs2])) hit_bypass++;
            if (cnt >= 1 && wr && cmt && m_free != 0 && !iqf) hit_commit_alloc++;
            if (cnt >= 1 && !wr && m_free == 0 && !iqf) hit_nowrite_while_empty++;
            if (cnt >= 1 && wr && m_free == 0 && cmt && cmte.write) hit_commit_while_stalled++;
            if (cmt && !cmte.write) hit_commit_nowrite++;

            if (cmt) void'(q_rob.pop_front());
            cycle(cnt, rd, rs1, rs2, wr, iqf, wbv, wbpd, cmt, cmte,
                  execution_units_e'($urandom % 7), $urandom, rfull, fl);

            // The free list, the registers in use and p0 never overlap
            checks++;
            if (dut.free !== m_free) fail("free list differs from the model");
            checks++;
            if ((dut.busy & ~m_free) !== (m_busy & ~m_free))
                fail("busy table differs from the model (registers in use)");
            check_committed("(random)");
        end

        $display("edge cases in the random run: no free register %0d, issue queue full %0d,",
                 hit_stall_free, hit_stall_iq);
        $display("  same-cycle write-back %0d, commit + allocate %0d, non-writer while empty %0d,",
                 hit_bypass, hit_commit_alloc, hit_nowrite_while_empty);
        $display("  commit while stalled %0d, commit of a non-writer %0d,",
                 hit_commit_while_stalled, hit_commit_nowrite);
        $display("  ROB full %0d, flush %0d (with a commit that writes %0d)",
                 hit_rob_full, hit_flush, hit_flush_commit);
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
