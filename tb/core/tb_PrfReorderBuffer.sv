// Self-checking testbench for the one-width-prf reorder buffer.
//
// Timing:
//   - rob_push stores rob_entry at rob_idx (the tail) at the rising edge;
//   - wb_done marks wb_rob_idx finished at the rising edge, so it can commit
//     from the next cycle;
//   - commit, commit_entry and flush are combinational: they describe the head
//     entry in the cycle it commits, and the head moves on at the edge.
//
// A flush comes with the commit of the flagged instruction, and the ROB is
// empty after that edge. Where head and tail then point is up to the DUT, as
// long as they are equal: the model follows it.
//
// As in the real back end, nothing is pushed while the ROB is full or flushing.
module tb_PrfReorderBuffer;
    import cpu_pkg::*;

    localparam int CYCLES = 50000;

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    logic       wb_done = 0, wb_flush = 0;
    logic [ROB_BITS-1:0] wb_rob_idx = 0;
    prf_rob_entry_t rob_entry = '0, commit_entry;
    logic       rob_push = 0;
    logic [ROB_BITS-1:0] rob_idx, rob_head;
    logic       flush, rob_full, commit;

    PrfReorderBuffer dut (.*);

    // ---------------- Model ----------------
    logic [17:0] m_entry [ROB_SIZE];
    logic        m_done [ROB_SIZE], m_flush [ROB_SIZE];
    int          head = 0, count = 0;

    int errors = 0, checks = 0;
    int hit_full = 0, hit_empty = 0, hit_flush = 0, hit_flush_wb = 0, hit_both = 0, hit_ooo = 0,
        commits = 0;

    function automatic int tail();
        tail = (head + count) % ROB_SIZE;
    endfunction

    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    task automatic expect_eq(input string what, input int got, input int exp);
        checks++;
        if (got !== exp) fail($sformatf("%s = %0d, expected %0d", what, got, exp));
    endtask

    task automatic expect_bit(input string what, input logic got, input logic exp);
        checks++;
        if (got !== exp) fail($sformatf("%s = %b, expected %b", what, got, exp));
    endtask

    logic r_commit, r_flush;        // what the model expected in the last cycle
    logic [17:0] r_entry;           // what the DUT committed

    // One clock cycle: drive, check the outputs, take the edge, update the model
    task automatic cycle(input logic push = 0, input logic [17:0] e = '0,
                         input logic wb = 0, input int wbi = 0, input logic wbf = 0);
        logic exp_commit, exp_flush;
        rob_push = push; rob_entry = prf_rob_entry_t'(e);
        wb_done = wb; wb_rob_idx = ROB_BITS'(wbi); wb_flush = wbf;
        #1;
        exp_commit = (count > 0) && m_done[head];
        exp_flush  = exp_commit && m_flush[head];
        expect_bit("commit", commit, exp_commit);
        expect_bit("flush", flush, exp_flush);
        expect_bit("rob_full", rob_full, count == ROB_SIZE);
        checks += 2;
        if (rob_idx !== ROB_BITS'(tail()))
            fail($sformatf("rob_idx = %0d, expected %0d (the tail: next free entry)", rob_idx, tail()));
        if (rob_head !== ROB_BITS'(head)) fail($sformatf("rob_head = %0d, expected %0d", rob_head, head));
        if (exp_commit) begin
            checks++;
            if (commit_entry !== m_entry[head])
                fail($sformatf("commit_entry = %h, expected %h (entry %0d)", commit_entry, m_entry[head], head));
        end
        r_commit = exp_commit; r_flush = exp_flush; r_entry = commit_entry;

        @(posedge clk);
        if (push) begin
            m_entry[tail()] = e; m_done[tail()] = 0; m_flush[tail()] = 0;
        end
        if (wb) begin m_done[wbi] = 1; m_flush[wbi] = wbf; end
        if (push) count++;
        if (exp_commit) begin head = (head + 1) % ROB_SIZE; count--; commits++; end
        #1;
        if (exp_flush) begin
            count = 0;
            checks++;
            if ((rob_idx === rob_head) && !$isunknown(rob_idx)) head = rob_idx;
            else fail($sformatf("after a flush head = %0d, tail = %0d: not empty", rob_head, rob_idx));
        end
    endtask

    task automatic do_reset();
        rst = 1; rob_push = 0; wb_done = 0; wb_flush = 0;
        @(posedge clk); #1;
        rst = 0;
        count = 0; head = 0;
        checks++;
        if (rob_idx === rob_head && !$isunknown(rob_idx)) head = rob_idx;
        else fail($sformatf("after reset head = %0d, tail = %0d: not empty", rob_head, rob_idx));
    endtask

    task automatic section(input string name);
        $display("-- %s", name);
    endtask

    // An entry whose fields all differ from the others'
    function automatic logic [17:0] entry(input int n);
        entry = {5'(n + 1), 6'(39 - n), 6'(n + 10), 1'(n)};
    endfunction

    int a, b, c, d;

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfReorderBuffer);

        section("reset: empty, nothing commits");
        do_reset();
        cycle(); cycle();

        section("one instruction: waits for its result, then commits once");
        a = tail(); cycle(1, entry(1));
        cycle(); expect_bit("not done yet", r_commit, 0);
        cycle(0, , 1, a); expect_bit("not in the write-back cycle", r_commit, 0);
        cycle(); expect_bit("commits the cycle after", r_commit, 1);
        cycle(); expect_bit("only once", r_commit, 0);
        cycle();

        section("results out of order, commits in order");
        a = tail(); cycle(1, entry(2));
        b = tail(); cycle(1, entry(3));
        c = tail(); cycle(1, entry(4));
        cycle(0, , 1, c);
        cycle(0, , 1, b);
        cycle(); expect_bit("the oldest isn't done", r_commit, 0);
        cycle(0, , 1, a);
        cycle(); checks++; if (r_entry !== entry(2)) fail("first commit isn't the oldest");
        cycle(); checks++; if (r_entry !== entry(3)) fail("second commit is wrong");
        cycle(); checks++; if (r_entry !== entry(4)) fail("third commit is wrong");
        cycle(); expect_bit("empty", r_commit, 0);

        section("wb_done = 0: wb_rob_idx and wb_flush mean nothing");
        a = tail(); cycle(1, entry(5));
        cycle(0, , 0, a, 1);
        cycle(); expect_bit("still waiting", r_commit, 0);
        cycle(0, , 1, a); cycle();
        expect_bit("commits without a flush", r_flush, 0);

        section($sformatf("full after %0d, and the indexes wrap", ROB_SIZE));
        do_reset();
        for (int i = 0; i < ROB_SIZE; i++) begin
            expect_bit("not full yet", rob_full, 0);
            cycle(1, entry(i));
        end
        expect_bit("full", rob_full, 1);
        cycle();
        for (int i = ROB_SIZE - 1; i >= 0; i--) cycle(0, , 1, (head + i) % ROB_SIZE);
        for (int i = 0; i < ROB_SIZE; i++) begin
            cycle();
            checks++; if (r_entry !== entry(i)) fail($sformatf("commit %0d is wrong", i));
        end
        expect_bit("not full any more", rob_full, 0);
        cycle(); cycle();
        expect_bit("old done bits don't commit an empty ROB", r_commit, 0);

        section("a reused entry starts as not done");
        a = tail(); cycle(1, entry(6));
        cycle(); cycle(); expect_bit("waits for its own result", r_commit, 0);
        cycle(0, , 1, a); cycle();

        section("push and commit in the same cycle keep the count");
        do_reset();
        for (int i = 0; i < ROB_SIZE - 1; i++) cycle(1, entry(i));
        for (int i = 0; i < ROB_SIZE - 1; i++) cycle(0, , 1, i == 0 ? (head + ROB_SIZE - 2) % ROB_SIZE : (head + i - 1) % ROB_SIZE);
        cycle(1, entry(ROB_SIZE - 1)); cycle();

        section("a mispredict commits, flushes, and empties the ROB");
        do_reset();
        a = tail(); cycle(1, entry(1));
        b = tail(); cycle(1, entry(2));
        c = tail(); cycle(1, entry(3));
        cycle(0, , 1, c);                              // younger, done, wrong path
        cycle(0, , 1, b, 1);                           // the branch: wrong
        cycle(); expect_bit("no flush before it is the oldest", r_flush, 0);
        cycle(0, , 1, a);
        cycle(); expect_bit("the older one commits, no flush", r_flush, 0);
        cycle(); expect_bit("the branch commits and flushes", r_flush, 1);
        checks++; if (r_entry !== entry(2)) fail("the flush didn't commit the branch");
        cycle(); expect_bit("the wrong path never commits", r_commit, 0);
        cycle(); cycle();

        section("a flush with a full ROB; the flush bit doesn't stick to the entry");
        do_reset();
        a = tail();
        for (int i = 0; i < ROB_SIZE; i++) cycle(1, entry(i));
        cycle(0, , 1, a, 1);
        cycle(); expect_bit("flush", r_flush, 1);
        expect_bit("not full", rob_full, 0);
        for (int i = 0; i < ROB_SIZE; i++) begin
            a = tail(); cycle(1, entry(i)); cycle(0, , 1, a); cycle();
            expect_bit("commits", r_commit, 1);
            expect_bit("doesn't flush again", r_flush, 0);
        end

        section("reset in the middle empties it");
        for (int i = 0; i < ROB_SIZE - 1; i++) cycle(1, entry(i));
        cycle(0, , 1, head);
        do_reset();
        cycle(); cycle();

        section($sformatf("random: %0d cycles", CYCLES));
        do_reset();
        begin
            int rate_push, rate_wb, k, w, e;
            logic push, wb, wbf;
            for (int n = 0; n < CYCLES; n++) begin
                if (n % 200 == 0) begin                // busy and quiet stretches
                    rate_push = 1 + $urandom % 9; rate_wb = 1 + $urandom % 9;
                end
                w = -1; k = $urandom % ROB_SIZE;
                for (int i = 0; i < count; i++) begin
                    e = (head + (i + k) % count) % ROB_SIZE;
                    if (!m_done[e]) w = e;
                end
                wb = (w >= 0) && ($urandom % 10 < rate_wb);
                wbf = wb ? ($urandom % 25 == 0) : 1'($urandom);
                push = (count < ROB_SIZE) && ($urandom % 10 < rate_push)
                       && !(count > 0 && m_done[head] && m_flush[head]);

                if (count == ROB_SIZE) hit_full++;
                if (count == 0) hit_empty++;
                if (count > 0 && m_done[head] && m_flush[head]) begin
                    hit_flush++; if (wb) hit_flush_wb++;
                end else if (count > 0 && m_done[head] && push) hit_both++;
                if (wb && w != head && !m_done[head]) hit_ooo++;

                cycle(push, 18'($urandom), wb, wb ? w : $urandom % ROB_SIZE, wbf);
            end
        end
        checks++;
        if (commits < CYCLES / 10) fail($sformatf("only %0d commits", commits));

        $display("edge cases: full %0d, empty %0d, flush %0d (with a write-back %0d),",
                 hit_full, hit_empty, hit_flush, hit_flush_wb);
        $display("  push + commit %0d, finished out of order %0d; %0d commits", hit_both, hit_ooo, commits);
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
