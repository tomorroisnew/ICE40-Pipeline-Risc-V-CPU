// Self-checking testbench for PrfDispatcherV3, with the real Decoder.
//
// The testbench is everything around it: the instruction buffer (entry0 stays the same until
// pop0), the issue queue, write-back, and the ROB, which hands back every rob_entry in order.
//
// The model has one instruction in the dispatch stage, and its own RAT, free list, busy table
// and committed copies. It renames when an instruction leaves the dispatch stage, so it
// doesn't know about RAMs or the bypass. In every cycle it checks pop0, rob_push and we, and
// for the instruction in the dispatch stage everything it sends. It doesn't assume which
// free register the module picks, only that it is free. A reset keeps the committed state.
//
// Half of the random programs use only x0 to x3, so most instructions need the result of the
// one before. At the end, every difficult case must have come up.
module tb_PrfDispatcherV3;
    import cpu_pkg::*;

    localparam int CYCLES = 20000;         // per random part

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    instruction_entry_t entry0 = '0, wdata;
    logic [2:0] count = 0;
    logic pop0, rob_push, we;
    logic issue_full = 0, rob_full = 0, flush = 0;
    logic wb_valid = 0, commit = 0;
    logic [5:0] wb_pd = 0;
    logic [ROB_BITS-1:0] rob_idx = 0;
    prf_issue_entry_t issue_entry;
    prf_rob_entry_t rob_entry, commit_entry = '0;

    PrfDispatcherV3 dut (.*);

    logic [5:0] ps1, ps2, pd;
    logic ready1, ready2;
    assign ps1    = issue_entry.ps1;
    assign ps2    = issue_entry.ps2;
    assign pd     = issue_entry.pd;
    assign ready1 = issue_entry.ready1;
    assign ready2 = issue_entry.ready2;

    int errors = 0, checks = 0;
    task automatic fail(input string msg);
        errors++;
        if (errors <= 15) $display("FAIL t=%0t: %s", $time, msg);
    endtask
    task automatic expect_eq(input string what, input int got, input int expected);
        checks++;
        if (got !== expected) fail($sformatf("%s = %0d, expected %0d", what, got, expected));
    endtask

    // ---------------- Instructions ----------------
    typedef enum int { ADD, SW, BEQ } kind_e;      // Only an ADD writes a register

    function automatic logic [31:0] encode(input kind_e k, input logic [4:0] rd, rs1, rs2);
        case (k)
            ADD:     return {7'b0, rs2, rs1, 3'b000, rd, 7'h33};
            SW:      return {7'b0, rs2, rs1, 3'b010, rd, 7'h23};
            default: return {7'b0, rs2, rs1, 3'b000, rd, 7'h63};
        endcase
    endfunction

    // ---------------- Model ----------------
    logic [5:0]  m_rat [32], m_crat [32];
    logic [39:0] m_free, m_busy, m_cfree;
    logic [39:0] ring_free, ring_cfree;     // The same, rebuilt from the ring in the module
    logic        m_valid;                          // The instruction in the dispatch stage
    instruction_entry_t m_entry;
    int q_rob [$];                                 // Every rob_entry, oldest first

    // How often each difficult case came up
    int hit_after1 = 0, hit_after2 = 0, hit_after_rd = 0, hit_after_wait = 0, hit_wait = 0,
        hit_no_free = 0, hit_flush = 0, hit_flush_commit = 0, hit_flush_after = 0,
        hit_wb_now = 0, hit_commit_now = 0, hit_reset = 0, hit_reset_commit = 0;
    logic previous_wrote; logic [4:0] previous_rd; // The instruction just before this one
    logic waited, flushed_writer; logic [4:0] flushed_rd;

    task automatic power_on();
        for (int i = 0; i < 32; i++) m_crat[i] = 6'(i);
        m_cfree = 40'hFF_0000_0000;
    endtask

    // The inputs keep their values in the first cycle: on the board, a reset comes at any time
    task automatic do_reset();
        rst = 1;
        @(posedge clk);
        #1 count = 0; commit = 0; wb_valid = 0; flush = 0; issue_full = 0; rob_full = 0;
        @(posedge clk);
        #1 rst = 0;
        for (int i = 0; i < 32; i++) m_rat[i] = m_crat[i];
        m_free = m_cfree; m_busy = '0;
        m_valid = 0; rob_idx = 0; q_rob.delete();
        previous_wrote = 0; waited = 0; flushed_writer = 0;
    endtask

    task automatic set_entry(input kind_e k, input logic [4:0] rd, rs1, rs2);
        count = 3'(1 + $urandom % 2);
        entry0.instruction = encode(k, rd, rs1, rs2);
        entry0.address     = $urandom;
        entry0.pred_taken  = 1'($urandom);
    endtask

    // What happened in the last cycle, for the directed tests
    logic r_pop, r_push;
    logic [5:0] r_ps1, r_ps2, r_pd;

    // One cycle with the inputs as they are now: check the outputs, then update the model
    task automatic cycle();
        logic exp_pop, exp_push, write;
        logic [4:0] rs1, rs2, rd;
        logic [31:0] ins;
        execution_units_e unit;
        prf_rob_entry_t e, c;
        @(negedge clk);
        ins   = m_entry.instruction;
        rd    = ins[11:7]; rs1 = ins[19:15]; rs2 = ins[24:20];
        write = ins[6:0] == 7'h33 && rd != 0;
        if (ins[6:0] == 7'h33)      unit = ALU1;
        else if (ins[6:0] == 7'h23) unit = LSU;
        else                        unit = BRU;

        exp_push = m_valid && (!write || m_free != 0) && !issue_full && !rob_full && !flush;
        exp_pop  = count != 0 && !flush && (!m_valid || exp_push);
        expect_eq("pop0", pop0, exp_pop);
        expect_eq("rob_push", rob_push, exp_push);
        expect_eq("we", we, exp_push);

        if (m_valid) begin
            checks++;
            if (wdata !== m_entry) fail("wdata isn't the instruction in the dispatch stage");
            expect_eq("unit", issue_entry.unit, unit);
            expect_eq("rob_idx", issue_entry.rob_idx, rob_idx);
            expect_eq("ps1", ps1, m_rat[rs1]);
            expect_eq("ps2", ps2, m_rat[rs2]);
            expect_eq("ready1", ready1, !m_busy[m_rat[rs1]] || (wb_valid && wb_pd == m_rat[rs1]));
            expect_eq("ready2", ready2, !m_busy[m_rat[rs2]] || (wb_valid && wb_pd == m_rat[rs2]));
            expect_eq("rob_entry.write", rob_entry.write, write);
            expect_eq("rob_entry.pd", rob_entry.pd, pd);
            if (write) begin
                expect_eq("rob_entry.rd", rob_entry.rd, rd);
                expect_eq("rob_entry.old_pd", rob_entry.old_pd, m_rat[rd]);
                checks++;
                if (exp_push && (pd == 0 || pd >= 40 || !m_free[pd]))
                    fail($sformatf("pd = p%0d is not a free register", pd));
            end else expect_eq("pd of an instruction that writes nothing", pd, 0);

            // Which cases is this?
            if (previous_wrote && previous_rd == rs1) hit_after1++;
            if (previous_wrote && previous_rd == rs2) hit_after2++;
            if (previous_wrote && previous_rd == rd && write) hit_after_rd++;
            if (previous_wrote && previous_rd == rs1 && waited) hit_after_wait++;
            if (flushed_writer && (flushed_rd == rs1 || flushed_rd == rs2)) hit_flush_after++;
            if (!exp_push && !flush) hit_wait++;
            if (write && m_free == 0) hit_no_free++;
            if (wb_valid && wb_pd == m_rat[rs1]) hit_wb_now++;
            if (commit && commit_entry.write && commit_entry.rd == rs1) hit_commit_now++;
        end
        if (flush && m_valid) hit_flush++;
        if (flush && commit)  hit_flush_commit++;
        e = rob_entry; c = commit_entry;
        r_pop = pop0; r_push = rob_push; r_ps1 = ps1; r_ps2 = ps2; r_pd = pd;

        @(posedge clk);
        if (exp_push) begin
            q_rob.push_back(int'(e));
            rob_idx = rob_idx + 1'b1;
            if (write) begin m_rat[rd] = e.pd; m_free[e.pd] = 0; m_busy[e.pd] = 1; end
            previous_wrote = write && exp_pop;     // The next one read the RAT on this edge
            previous_rd = rd;
            flushed_writer = 0;
        end
        waited = m_valid && !exp_push;
        if (commit && c.write) begin
            m_free[c.old_pd] = 1; m_cfree[c.old_pd] = 1; m_cfree[c.pd] = 0;
            m_crat[c.rd] = c.pd;
        end
        if (wb_valid) m_busy[wb_pd] = 0;
        if (exp_pop) begin m_valid = 1; m_entry = entry0; end
        else if (exp_push) m_valid = 0;
        if (flush) begin
            for (int i = 0; i < 32; i++) m_rat[i] = m_crat[i];
            m_free = m_cfree; m_busy = '0; m_valid = 0;
            rob_idx = rob_idx - ROB_BITS'(q_rob.size());
            q_rob.delete();
            flushed_writer = previous_wrote; flushed_rd = previous_rd;
            previous_wrote = 0; waited = 0;
        end
        #1;
        if (exp_pop || flush) count = 0;           // The buffer shows a new instruction or none
        commit = 0; wb_valid = 0; flush = 0; issue_full = 0; rob_full = 0;
    endtask

    // Hand the oldest instruction back from the ROB in the next cycle
    task automatic commit_oldest();
        commit = 1;
        commit_entry = prf_rob_entry_t'(q_rob.pop_front());
    endtask

    // The free lists and the committed RAT, all three copies
    task automatic check_tables(input string when);
        logic [5:0] a, b, c;
        logic [3:0] taken;
        checks += 3;
        // All 8 places are free in the committed state, those from give up to take are taken now
        taken = 4'(dut.take - dut.give);
        ring_free = '0; ring_cfree = '0;
        for (int i = 0; i < 8; i++) begin
            ring_cfree[dut.free_ring[i]] = 1;
            if (3'(i - dut.give) >= taken) ring_free[dut.free_ring[i]] = 1;
        end
        if (taken != 8 - $countones(m_free)) fail({"the number of taken registers is wrong ", when});
        if (ring_free !== m_free)            fail({"the free list is wrong ", when});
        if (ring_cfree !== m_cfree)          fail({"the committed free list is wrong ", when});
        for (int r = 0; r < 32; r++) begin
            a = dut.commited_rat_rs1[r];
            b = dut.commited_rat_rs2[r];
            c = dut.commited_rat_rd[r];
            checks++;
            if (a !== m_crat[r] || b !== m_crat[r] || c !== m_crat[r])
                fail($sformatf("committed x%0d = p%0d/p%0d/p%0d, expected p%0d %s", r, a, b, c, m_crat[r], when));
        end
    endtask

    task automatic random_part(input string title, input int registers, input int writers = 60);
        int k, pushes;
        $display("-- %s", title);
        do_reset();
        pushes = 0;
        for (int n = 0; n < CYCLES; n++) begin
            if (count == 0 && $urandom % 8 != 0)
                set_entry(kind_e'($urandom % 100 < writers ? ADD : $urandom % 2 ? SW : BEQ),
                          5'($urandom % registers), 5'($urandom % registers), 5'($urandom % registers));
            issue_full = $urandom % 8 == 0;
            rob_full   = q_rob.size() == ROB_SIZE;
            if (m_busy != 0 && $urandom % 3 != 0) begin
                do k = $urandom % 40; while (!m_busy[k]);
                wb_valid = 1; wb_pd = 6'(k);
            end
            if (q_rob.size() != 0) begin           // The oldest commits when it has its result
                prf_rob_entry_t head;
                head = prf_rob_entry_t'(q_rob[0]);
                // Sometimes nothing commits for a while, so the free registers run out
                if ((!head.write || !m_busy[head.pd]) && (n / 64) % 4 != 0 && $urandom % 4 != 0) begin
                    commit_oldest();
                    flush = $urandom % 12 == 0;
                end
            end
            if ($urandom % 100 == 0) begin
                hit_reset++;
                if (commit && commit_entry.write) hit_reset_commit++;
                do_reset();
                check_tables("after a reset");
            end else begin
                cycle();
                pushes += r_push;
                if (n % 16 == 0) check_tables("in a random run");
            end
        end
        $display("   %0d instructions", pushes);
    endtask

    logic [5:0] a, b;
    int pushes;

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfDispatcherV3);
        power_on();
        do_reset();
        check_tables("after power-on");

        $display("-- one instruction: renamed in one cycle, dispatched in the next");
        set_entry(ADD, 1, 2, 3); cycle();
        expect_eq("taken at once", r_pop, 1);
        expect_eq("not sent yet", r_push, 0);
        cycle();
        expect_eq("sent one cycle later", r_push, 1);
        expect_eq("x2 is p2", r_ps1, 2);
        a = r_pd;

        $display("-- each one needs the one before: one per cycle, through the bypass");
        do_reset();
        set_entry(ADD, 1, 1, 1); cycle();
        for (int i = 0; i < 6; i++) begin
            set_entry(ADD, 1, 1, 1); cycle();
            expect_eq("sent", r_push, 1);
            if (i > 0) begin
                expect_eq("ps1 is the last pd", r_ps1, a);
                expect_eq("ps2 is the last pd", r_ps2, a);
            end
            a = r_pd;
        end

        $display("-- the bypassed one waits in the dispatch stage and keeps its mapping");
        do_reset();
        set_entry(ADD, 5, 0, 0); cycle();
        set_entry(SW, 0, 5, 5);  cycle(); a = r_pd;
        repeat (3) begin
            set_entry(ADD, 6, 5, 5); issue_full = 1; cycle();
            expect_eq("waits", r_push, 0);
            expect_eq("and takes nothing", r_pop, 0);
            expect_eq("ps1 while waiting", r_ps1, a);
        end
        cycle(); expect_eq("ps1 when it leaves", r_ps1, a);
        cycle(); expect_eq("the next one reads the RAT", r_ps1, a);

        $display("-- a flush empties the dispatch stage and forgets the bypass");
        do_reset();
        set_entry(ADD, 7, 0, 0); cycle();
        set_entry(ADD, 8, 7, 7); cycle(); b = r_pd;     // x7 -> b, on the wrong path
        flush = 1; cycle();
        expect_eq("nothing sent during the flush", r_push, 0);
        cycle();
        expect_eq("nothing left after it", r_push, 0);
        set_entry(SW, 0, 7, 8); cycle(); cycle();
        expect_eq("x7 is p7 again", r_ps1, 7);
        expect_eq("x8 is p8 again", r_ps2, 8);
        check_tables("after a flush");

        $display("-- a commit in the cycle of the flush counts (a jal)");
        do_reset();
        set_entry(ADD, 9, 0, 0);  cycle();
        set_entry(ADD, 10, 0, 0); cycle(); a = r_pd;
        wb_valid = 1; wb_pd = a;  cycle();
        commit_oldest(); flush = 1; cycle();
        set_entry(SW, 0, 9, 10); cycle(); cycle();
        expect_eq("x9 has its committed register", r_ps1, a);
        expect_eq("x10 is p10 again", r_ps2, 10);
        check_tables("after a commit with a flush");

        random_part("random, all registers", 32);
        random_part("random, only x0 to x3", 4);
        random_part("random, almost all write a register, so all 8 are often taken", 32, 95);

        $display("-- cases: needs the one before %0d/%0d (rs1/rs2), %0d (rd), %0d while waiting",
                 hit_after1, hit_after2, hit_after_rd, hit_after_wait);
        $display("   waits %0d, no free register %0d, write-back now %0d, commit of rs1 now %0d",
                 hit_wait, hit_no_free, hit_wb_now, hit_commit_now);
        $display("   flushes %0d, with a commit %0d, then reading a flushed register %0d",
                 hit_flush, hit_flush_commit, hit_flush_after);
        $display("   resets %0d, with a commit %0d", hit_reset, hit_reset_commit);
        checks++;
        if (hit_after1 < 50 || hit_after2 < 50 || hit_after_rd < 50 || hit_after_wait < 50 || hit_wait < 50
                || (ROB_SIZE >= 8 && hit_no_free < 50) || hit_wb_now < 50 || hit_commit_now < 50 || hit_flush < 50
                || hit_flush_commit < 50 || hit_flush_after < 20 || hit_reset_commit < 50)
            fail("a case didn't come up often enough");

        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
