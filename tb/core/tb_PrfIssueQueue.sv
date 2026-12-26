// Self-checking testbench for the one-width-prf issue queue.
//
// Timing:
//   - an entry offered with issue_valid is stored at the rising edge and can
//     issue from the next cycle;
//   - a write-back (wb_valid, wb_pd) wakes entries at the rising edge, so they
//     can issue from the next cycle, when the PRF holds the value;
//   - the issue outputs are combinational: execute_ready and execute_payload
//     show the chosen entry during the cycle it issues (the PRF and payload RAM
//     read at the rising edge that ends it), and its slot is free after that edge;
//   - unit_ready (one bit per unit, indexed by execution_units_e) is used in the
//     same cycle: an entry whose unit isn't ready stays, and the oldest of the
//     others issues.
//
// The model remembers the order entries went in, so it knows the oldest ready
// one without using rob_idx - rob_head. Which slot the DUT uses is its own
// business; only the outputs are checked. In a flush cycle execute_ready isn't
// checked (the units cancel too); after it the queue must be empty.
//
// In the random run the testbench is also the dispatcher (rename, busy table),
// the units (random latency, one result per cycle) and the ROB (commit in
// order, flush), so the inputs are what the real back end would send. Some
// instructions need no unit: they take a ROB entry but never enter the queue.
module tb_PrfIssueQueue;
    import cpu_pkg::*;

    localparam int CYCLES = 50000;

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    prf_issue_entry_t issue_entry = '0;
    logic       issue_valid = 0, issue_full, flush = 0;
    logic [ROB_BITS-1:0] rob_head = 0;
    logic       wb_valid = 0;
    logic [5:0] wb_pd = 0;
    logic [7:0] unit_ready = '1;
    logic       execute_ready;
    prf_issue_entry_t execute_payload;
    // Its fields, unpacked for the checks
    execution_units_e unit;
    logic [ROB_BITS-1:0] rob_idx;
    logic [5:0] ps1, ps2, pd;
    assign unit    = execute_payload.unit;
    assign rob_idx = execute_payload.rob_idx;
    assign ps1     = execute_payload.ps1;
    assign ps2     = execute_payload.ps2;
    assign pd      = execute_payload.pd;

    PrfIssueQueue dut (.*);

    // ---------------- Model: one row per ROB index ----------------
    logic       m_used [ROB_SIZE];
    logic       m_r1 [ROB_SIZE], m_r2 [ROB_SIZE];
    logic [5:0] m_ps1 [ROB_SIZE], m_ps2 [ROB_SIZE], m_pd [ROB_SIZE];
    logic [2:0] m_unit [ROB_SIZE];
    int         m_seq [ROB_SIZE];
    int         seq = 0;

    int errors = 0, checks = 0;

    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    task automatic expect_eq(input string what, input int got, input int exp);
        checks++;
        if (got !== exp) fail($sformatf("%s = %0d, expected %0d", what, got, exp));
    endtask

    function automatic int m_count();
        m_count = 0;
        for (int i = 0; i < ROB_SIZE; i++) if (m_used[i]) m_count++;
    endfunction

    // The oldest entry with both sources and its unit ready, or -1
    function automatic int m_pick();
        m_pick = -1;
        for (int i = 0; i < ROB_SIZE; i++)
            if (m_used[i] && m_r1[i] && m_r2[i] && unit_ready[m_unit[i]] && (m_unit[i] != CSR || i == int'(rob_head)) && (m_pick < 0 || m_seq[i] < m_seq[m_pick]))
                m_pick = i;
    endfunction

    function automatic prf_issue_entry_t entry(input int idx, input int s1, input logic r1,
                                               input int s2, input logic r2, input int d,
                                               input execution_units_e u = ALU1);
        entry.unit = u;
        entry.ps1 = 6'(s1); entry.ready1 = r1;
        entry.ps2 = 6'(s2); entry.ready2 = r2;
        entry.pd = 6'(d);   entry.rob_idx = ROB_BITS'(idx);
    endfunction

    int mid;
    int r_issued;       // ROB index issued in the last cycle, or -1

    // One clock cycle: drive, check the outputs, take the edge, update the model
    task automatic cycle(input logic ins = 0, input prf_issue_entry_t e = '0,
                         input logic wbv = 0, input logic [5:0] wbpd = 0,
                         input logic fl = 0);
        int p;
        issue_valid = ins; issue_entry = e;
        wb_valid = wbv; wb_pd = wbpd;
        flush = fl;
        #1;
        p = m_pick();
        checks++;
        if (issue_full !== (m_count() == ISSUE_QUEUE_SIZE))
            fail($sformatf("issue_full = %b with %0d entries", issue_full, m_count()));
        if (!fl) begin
            checks++;
            if (execute_ready !== (p >= 0))
                fail($sformatf("execute_ready = %b, expected %b", execute_ready, p >= 0));
            if (p >= 0) begin
                checks++;
                if (rob_idx !== ROB_BITS'(p))
                    fail($sformatf("issued rob_idx %0d, expected %0d (oldest ready)", rob_idx, p));
                else if (unit !== m_unit[p] || ps1 !== m_ps1[p] || ps2 !== m_ps2[p] || pd !== m_pd[p])
                    fail($sformatf("rob_idx %0d: unit %0d ps1 p%0d ps2 p%0d pd p%0d, expected %0d p%0d p%0d p%0d",
                                   p, unit, ps1, ps2, pd, m_unit[p], m_ps1[p], m_ps2[p], m_pd[p]));
            end
        end
        r_issued = fl ? -1 : p;

        @(posedge clk);
        if (fl) begin
            for (int i = 0; i < ROB_SIZE; i++) m_used[i] = 0;
        end else begin
            if (p >= 0) m_used[p] = 0;
            for (int i = 0; i < ROB_SIZE; i++) if (m_used[i] && wbv) begin
                if (m_ps1[i] == wbpd) m_r1[i] = 1;
                if (m_ps2[i] == wbpd) m_r2[i] = 1;
            end
            if (ins) begin
                m_used[e.rob_idx] = 1;
                m_ps1[e.rob_idx] = e.ps1; m_r1[e.rob_idx] = e.ready1;
                m_ps2[e.rob_idx] = e.ps2; m_r2[e.rob_idx] = e.ready2;
                m_pd[e.rob_idx] = e.pd;   m_unit[e.rob_idx] = e.unit;
                m_seq[e.rob_idx] = seq;   seq++;
            end
        end
        #1;
    endtask

    task automatic do_reset(input int head = 0);
        rst = 1;
        issue_valid = 0; wb_valid = 0; flush = 0;
        @(posedge clk); #1;
        rst = 0;
        rob_head = ROB_BITS'(head);
        for (int i = 0; i < ROB_SIZE; i++) m_used[i] = 0;
    endtask

    task automatic section(input string name);
        $display("-- %s", name);
    endtask

    // ---------------- Random run: rename, units and ROB ----------------
    logic [5:0]  rat [32], crat [32];
    logic [39:0] free, cfree, busy;
    logic        q_wr [ROB_SIZE], q_done [ROB_SIZE], q_flying [ROB_SIZE];
    logic [4:0]  q_rd [ROB_SIZE];
    logic [5:0]  q_pd [ROB_SIZE], q_old [ROB_SIZE];
    int          q_wait [ROB_SIZE];            // cycles until the unit has its result
    int          rob_count, tail;
    int hit_full = 0, hit_flush = 0, hit_older = 0, hit_wrap = 0, hit_same = 0, hit_both = 0,
        issued = 0, longest = 0, hit_skip = 0, hit_all_stuck = 0;

    task automatic random_run();
        int head, w, n, k, d, waited;
        logic ins, wbv, fl, wr, nounit, popped, stuck;
        logic [5:0] wbpd;
        logic [4:0] rd, rs1, rs2;
        prf_issue_entry_t e;
        do_reset();
        for (int i = 0; i < 32; i++) begin rat[i] = 6'(i); crat[i] = 6'(i); end
        free = 40'hFF_0000_0000; cfree = free; busy = '0;
        for (int i = 0; i < ROB_SIZE; i++) begin q_done[i] = 0; q_flying[i] = 0; end
        rob_count = 0; tail = 0; waited = 0;

        for (int n_cyc = 0; n_cyc < CYCLES; n_cyc++) begin
            head = rob_head;
            fl = ($urandom % 150 == 0);
            // Each unit is busy a quarter of the time
            unit_ready = 8'($urandom) | 8'($urandom);

            // One result per cycle, from any unit that is finished
            wbv = 0; wbpd = 0; w = -1;
            k = $urandom % ROB_SIZE;
            for (int i = 0; i < ROB_SIZE; i++)
                if (q_flying[(i + k) % ROB_SIZE] && q_wait[(i + k) % ROB_SIZE] == 0) w = (i + k) % ROB_SIZE;
            if (w >= 0) begin wbv = 1; wbpd = q_pd[w]; end
            else wbpd = 6'($urandom);           // not valid: must wake nothing

            // Dispatch one instruction, renamed as the dispatcher does
            rd = 5'($urandom % 8); rs1 = 5'($urandom % 8); rs2 = 5'($urandom % 8);
            wr = (rd != 0) && ($urandom % 5 != 0);
            nounit = ($urandom % 12 == 0);
            if (nounit) wr = 0;
            popped = ($urandom % 10 != 0) && !fl && rob_count < ROB_SIZE && (m_count() < ISSUE_QUEUE_SIZE)
                     && (!wr || free != 0);
            ins = popped && !nounit;
            d = 0;
            if (wr) for (int i = 0; i < 40; i++) if (free[i]) d = i;
            e = entry(tail, rat[rs1], !busy[rat[rs1]] || (wbv && wbpd == rat[rs1]),
                            rat[rs2], !busy[rat[rs2]] || (wbv && wbpd == rat[rs2]), d,
                            execution_units_e'(1 + $urandom % 6));

            // Count the edge cases
            if (m_count() == ISSUE_QUEUE_SIZE) hit_full++;
            if (fl && m_count() > 0) hit_flush++;
            if (m_pick() >= 0) begin
                n = 0;
                for (int i = 0; i < ROB_SIZE; i++) if (m_used[i] && m_r1[i] && m_r2[i]) n++;
                if (n > 1) begin
                    hit_older++;
                    for (int i = 0; i < m_pick(); i++) if (m_used[i] && m_r1[i] && m_r2[i]) begin
                        hit_wrap++; break;
                    end
                end
            end
            // An entry waiting only for its unit: something else issues, or nothing
            stuck = 0;
            for (int i = 0; i < ROB_SIZE; i++)
                if (m_used[i] && m_r1[i] && m_r2[i] && !unit_ready[m_unit[i]]
                        && (m_pick() < 0 || m_seq[i] < m_seq[m_pick()])) stuck = 1;
            if (stuck && m_pick() >= 0) hit_skip++;
            if (stuck && m_pick() < 0)  hit_all_stuck++;
            if (wbv) for (int i = 0; i < ROB_SIZE; i++) if (m_used[i] && !m_r1[i] && !m_r2[i]
                    && m_ps1[i] == wbpd && m_ps2[i] == wbpd) hit_both++;
            if (ins && m_pick() >= 0 && !fl) hit_same++;

            cycle(ins, e, wbv, wbpd, fl);

            // After the edge: units, ROB, rename tables
            for (int i = 0; i < ROB_SIZE; i++) if (q_flying[i] && q_wait[i] > 0) q_wait[i]--;
            if (w >= 0) begin q_flying[w] = 0; q_done[w] = 1; busy[q_pd[w]] = 0; end
            waited = (r_issued >= 0 || m_count() == 0) ? 0 : waited + 1;
            if (waited > longest) longest = waited;
            if (r_issued >= 0) begin
                issued++;
                q_flying[r_issued] = 1;
                q_wait[r_issued] = ($urandom % 6 == 0) ? 12 : $urandom % 3;
            end
            if (popped) begin
                q_wr[tail] = wr; q_rd[tail] = rd; q_pd[tail] = 6'(d); q_old[tail] = rat[rd];
                q_done[tail] = nounit; q_flying[tail] = 0;
                if (wr) begin rat[rd] = 6'(d); free[d] = 0; busy[d] = 1; end
                tail = (tail + 1) % ROB_SIZE; rob_count++;
            end
            if (fl) begin
                tail = head; rob_count = 0;
                for (int i = 0; i < 32; i++) rat[i] = crat[i];
                free = cfree; busy = '0;
                for (int i = 0; i < ROB_SIZE; i++) begin q_flying[i] = 0; q_done[i] = 0; end
            end else if (rob_count > 0 && q_done[head] && $urandom % 4 != 0) begin
                if (q_wr[head]) begin
                    free[q_old[head]] = 1; cfree[q_old[head]] = 1; cfree[q_pd[head]] = 0;
                    crat[q_rd[head]] = q_pd[head];
                end
                q_done[head] = 0;
                rob_head = rob_head + 1; rob_count--;
            end
        end
        unit_ready = '1;
        checks++;
        if (issued < CYCLES / 10) fail($sformatf("only %0d instructions issued", issued));
    endtask

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfIssueQueue);

        section("reset: empty, nothing issues");
        do_reset();
        cycle(); cycle();

        section("ready at dispatch: issues the next cycle, once");
        cycle(1, entry(0, 1, 1, 2, 1, 39, ALU1));
        expect_eq("not in the cycle it is inserted", r_issued, -1);
        cycle(); expect_eq("issues next", r_issued, 0);
        cycle(); expect_eq("only once", r_issued, -1);

        section("waits for each source; issues the cycle after its write-back");
        cycle(1, entry(1, 33, 0, 34, 0, 38));
        cycle(0, , 1, 6'd35);                       // someone else's register
        cycle(0, , 0, 6'd33);                       // right register, wb_valid = 0
        cycle(0, , 1, 6'd33);
        cycle(); expect_eq("still waiting for ps2", r_issued, -1);
        cycle(0, , 1, 6'd34);
        expect_eq("not in the write-back cycle", r_issued, -1);
        cycle(); expect_eq("issues the cycle after", r_issued, 1);

        section("both sources are the same register: one write-back wakes both");
        cycle(1, entry(2, 36, 0, 36, 0, 37));
        cycle(0, , 1, 6'd36);
        cycle(); expect_eq("issues", r_issued, 2);

        section("one write-back wakes several entries; the oldest goes first");
        do_reset();
        for (int i = 0; i < ISSUE_QUEUE_SIZE; i++) cycle(1, entry(i, 33, 0, i, 1, 36 + i));
        cycle(0, , 1, 6'd33);
        for (int i = 0; i < ISSUE_QUEUE_SIZE; i++) begin
            cycle(); expect_eq("in program order", r_issued, i);
        end

        section("a younger ready entry passes an older waiting one");
        do_reset();
        cycle(1, entry(0, 33, 0, 1, 1, 34));
        cycle(1, entry(1, 2, 1, 3, 1, 35));
        cycle(); expect_eq("the younger issues", r_issued, 1);
        cycle(0, , 1, 6'd33);
        cycle(); expect_eq("then the older", r_issued, 0);

        section("oldest first when ROB indexes wrap");
        do_reset(ROB_SIZE - 2);
        for (int i = 0; i < ISSUE_QUEUE_SIZE; i++) cycle(1, entry((ROB_SIZE - 2 + i) % ROB_SIZE, 33, 0, 1, 1, 34 + i));
        cycle(0, , 1, 6'd33);
        for (int i = 0; i < ISSUE_QUEUE_SIZE; i++) begin
            cycle(); expect_eq("in program order", r_issued, (ROB_SIZE - 2 + i) % ROB_SIZE);
        end

        section($sformatf("full after %0d entries; a freed slot is reused", ISSUE_QUEUE_SIZE));
        do_reset();
        mid = ISSUE_QUEUE_SIZE / 2;
        for (int i = 0; i < ISSUE_QUEUE_SIZE; i++) cycle(1, entry(i, 33 + i, 0, 1, 1, 37));
        expect_eq("issue_full", issue_full, 1);
        cycle(0, , 1, 6'(33 + mid));                // wakes one in the middle
        cycle(); expect_eq("the middle one issues", r_issued, mid);
        expect_eq("no longer full", issue_full, 0);
        cycle(1, entry(mid, 1, 1, 2, 1, 38));
        expect_eq("full again", issue_full, 1);
        cycle(); expect_eq("the new one issues", r_issued, mid);
        for (int i = ISSUE_QUEUE_SIZE - 1; i >= 0; i--) if (i != mid) begin
            cycle(0, , 1, 6'(33 + i));
            cycle(); expect_eq("the others weren't overwritten", r_issued, i);
        end

        if (ISSUE_QUEUE_SIZE > 2) begin             // it holds three at once
            section("insert, issue and write-back in the same cycle");
            do_reset();
            cycle(1, entry(0, 33, 0, 1, 1, 34));
            cycle(1, entry(1, 1, 1, 2, 1, 35));
            cycle(1, entry(2, 3, 1, 4, 1, 36), 1, 6'd33);
            expect_eq("1 issues meanwhile", r_issued, 1);
            cycle(); expect_eq("0 was woken", r_issued, 0);
            cycle(); expect_eq("2 was stored", r_issued, 2);
        end

        section("a busy unit: its instruction stays, a younger one for another unit goes");
        do_reset();
        unit_ready = '1; unit_ready[MDU] = 0;
        cycle(1, entry(0, 1, 1, 2, 1, 34, MDU));
        cycle(1, entry(1, 3, 1, 4, 1, 35, ALU1));
        expect_eq("the MDU is busy", r_issued, -1);
        cycle(); expect_eq("the younger ALU one issues", r_issued, 1);
        cycle(); expect_eq("still busy", r_issued, -1);
        unit_ready[MDU] = 1;
        cycle(); expect_eq("issues as soon as the MDU is ready", r_issued, 0);
        cycle(); expect_eq("only once", r_issued, -1);

        section("each unit number has its own bit");
        for (int u = 1; u <= 6; u++) begin
            do_reset(u % ROB_SIZE);
            unit_ready = ~(8'b1 << u);
            cycle(1, entry(u % ROB_SIZE, 1, 1, 2, 1, 34, execution_units_e'(u)));
            cycle(); expect_eq("only its own unit is busy", r_issued, -1);
            unit_ready = 8'b1 << u;
            cycle(); expect_eq("only its own unit is ready", r_issued, u % ROB_SIZE);
        end
        unit_ready = '1;

        section("woken while its unit is busy: the wake-up isn't lost");
        do_reset();
        unit_ready[LSU] = 0;
        cycle(1, entry(0, 33, 0, 2, 1, 34, LSU));
        cycle(0, , 1, 6'd33);
        cycle(); expect_eq("ready, but the LSU is busy", r_issued, -1);
        unit_ready[LSU] = 1;
        cycle(); expect_eq("issues", r_issued, 0);

        section("flush empties the queue");
        do_reset();
        for (int i = 0; i < ISSUE_QUEUE_SIZE; i++) cycle(1, entry(i, 33, 0, 34, 0, 36 + i));
        cycle(0, , 0, , 1);
        expect_eq("not full", issue_full, 0);
        cycle(0, , 1, 6'd33); cycle(0, , 1, 6'd34); cycle();
        expect_eq("flushed entries never issue", r_issued, -1);

        section("leftovers in a free slot don't wake a new entry");
        for (int i = 0; i < ISSUE_QUEUE_SIZE; i++) cycle(1, entry(i, 33, 0, 34, 0, 36 + i));
        cycle(0, , 0, , 1);                         // free slots still hold p33, p34
        cycle(1, entry(0, 35, 0, 1, 1, 36), 1, 6'd33);
        cycle(); expect_eq("ps1 = p35 isn't written yet", r_issued, -1);
        cycle(1, entry(1, 2, 1, 35, 0, 37), 1, 6'd34);
        cycle(); expect_eq("ps2 = p35 isn't written yet", r_issued, -1);
        cycle(0, , 1, 6'd35);
        cycle(); cycle();
        expect_eq("both issue after it is", r_issued, 1);

        section("reset empties a full queue");
        for (int i = 0; i < ISSUE_QUEUE_SIZE; i++) cycle(1, entry(i, 33, 0, 1, 1, 36 + i));
        do_reset();
        cycle(0, , 1, 6'd33); cycle();
        expect_eq("nothing left", r_issued, -1);

        section($sformatf("random: %0d cycles as the dispatcher, units and ROB", CYCLES));
        random_run();

        $display("edge cases: full %0d, flush with entries %0d, several ready %0d (wrapped %0d),",
                 hit_full, hit_flush, hit_older, hit_wrap);
        $display("  insert + issue %0d, both sources woken at once %0d; %0d issued, longest pause %0d",
                 hit_same, hit_both, issued, longest);
        $display("  unit busy: a younger one went instead %0d, nothing could go %0d", hit_skip, hit_all_stuck);
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
