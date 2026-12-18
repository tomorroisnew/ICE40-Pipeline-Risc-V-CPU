// Self-checking testbench for the one-width-prf result bus: a combinational
// multiplexer that sends one unit's result per cycle to the PRF, ROB, issue
// queue and dispatcher. Priority: LSU, then BRU, then ALU1.
//
// taken has one bit per unit, indexed by execution_units_e: its result went out
// this cycle. A unit that is done but not taken must hold its result.
//
// 1. Every combination of done bits, with different packets.
// 2. Every packet bit of every unit reaches its output.
// 3. Random packets against a model.
// 4. Units that behave like the real ones: each holds its result until it is
//    taken. Every result must come out exactly once, unchanged, and in order
//    for its unit.
//
// While nothing is done, only wb_done and taken are checked: the listeners
// ignore the other fields.
module tb_PrfResultBus;
    import cpu_pkg::*;

    localparam int RANDOM = 20000;
    localparam int CYCLES = 20000;
    localparam int W      = $bits(prf_exec_result_t);

    prf_exec_result_t ALU1 = '0, BRU = '0, LSU = '0;
    logic [7:0]  taken;
    logic        wb_done, wb_flush;
    logic [2:0]  wb_rob_idx;
    logic [5:0]  wb_pd;
    logic [31:0] wb_value;

    PrfResultBus dut (.*);

    int errors = 0, checks = 0;
    int hit_idle = 0, hit_one = 0, hit_two = 0, hit_three = 0;

    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    function automatic prf_exec_result_t random_packet(input logic done);
        prf_exec_result_t p;
        p.done    = done;
        p.rob_idx = 3'($urandom);
        p.flush   = 1'($urandom);
        p.pd      = 6'($urandom);
        p.value   = $urandom;
        return p;
    endfunction

    // Check the outputs against the packets on the inputs
    task automatic check(input string when);
        prf_exec_result_t e;
        logic [7:0] exp_taken;
        #1;
        e = '0; exp_taken = '0;
        if (LSU.done)       begin e = LSU;  exp_taken[cpu_pkg::LSU]  = 1; end
        else if (BRU.done)  begin e = BRU;  exp_taken[cpu_pkg::BRU]  = 1; end
        else if (ALU1.done) begin e = ALU1; exp_taken[cpu_pkg::ALU1] = 1; end

        case (LSU.done + BRU.done + ALU1.done)
            0: hit_idle++;
            1: hit_one++;
            2: hit_two++;
            default: hit_three++;
        endcase

        checks += 2;
        if (wb_done !== e.done)
            fail($sformatf("%s: wb_done = %b, expected %b", when, wb_done, e.done));
        if (taken !== exp_taken)
            fail($sformatf("%s: taken = %b, expected %b", when, taken, exp_taken));
        if (e.done) begin
            checks += 4;
            if (wb_rob_idx !== e.rob_idx)
                fail($sformatf("%s: wb_rob_idx = %0d, expected %0d", when, wb_rob_idx, e.rob_idx));
            if (wb_flush !== e.flush)
                fail($sformatf("%s: wb_flush = %b, expected %b", when, wb_flush, e.flush));
            if (wb_pd !== e.pd)
                fail($sformatf("%s: wb_pd = p%0d, expected p%0d", when, wb_pd, e.pd));
            if (wb_value !== e.value)
                fail($sformatf("%s: wb_value = %h, expected %h", when, wb_value, e.value));
        end
    endtask

    task automatic section(input string name);
        $display("-- %s", name);
    endtask

    // ---------------- Units that hold their result until taken ----------------
    // Unit u's result number n, recognisable in the fields that can carry it
    logic [W-1:0] held [3];
    int  next_n [3];                          // the next result each unit makes
    int  next_out [3];                        // the next one that must come out
    int  hit_hold = 0, unit;
    logic [2:0] unit_taken;                   // taken, in the order of held
    assign unit_taken = {taken[cpu_pkg::LSU], taken[cpu_pkg::BRU], taken[cpu_pkg::ALU1]};

    function automatic logic [W-1:0] numbered(input int u, input int n);
        prf_exec_result_t p;
        p.done    = 1'b1;
        p.rob_idx = 3'(n);
        p.flush   = 1'(n >> 3);
        p.pd      = 6'(n * 7 + u);
        p.value   = {2'(u), 30'(n)};
        return p;
    endfunction

    task automatic unit_cycle(input logic make_new);
        // A unit without a result may finish a new one
        for (int u = 0; u < 3; u++)
            if (!held[u][W-1] && make_new && $urandom % 2) begin
                held[u] = numbered(u, next_n[u]);
                next_n[u]++;
            end
        ALU1 = held[0]; BRU = held[1]; LSU = held[2];
        check("holding units");

        if (wb_done) begin
            unit = int'(wb_value[31:30]);
            checks++;
            if (unit > 2) fail("a result from no unit");
            else begin
                if ({wb_done, wb_rob_idx, wb_flush, wb_pd, wb_value} !== numbered(unit, next_out[unit]))
                    fail($sformatf("unit %0d: expected its result %0d (lost, repeated or mixed up)",
                                   unit, next_out[unit]));
                next_out[unit]++;
            end
        end
        for (int u = 0; u < 3; u++) begin
            if (held[u][W-1] && !unit_taken[u]) hit_hold++;
            if (unit_taken[u]) held[u] = '0;       // the unit is free again
        end
    endtask

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfResultBus);

        // ------------------------------------------------------------
        section("every combination of done bits");
        for (int d = 0; d < 8; d++) begin
            ALU1 = random_packet(d[0]);
            BRU  = random_packet(d[1]);
            LSU  = random_packet(d[2]);
            check($sformatf("done LSU/BRU/ALU1 = %3b", 3'(d)));
        end

        section("a result is gone once its unit is no longer done");
        LSU = random_packet(1); BRU = random_packet(0); ALU1 = random_packet(0);
        check("LSU done");
        LSU.done = 0;
        check("LSU no longer done");

        // ------------------------------------------------------------
        section("every packet bit of every unit gets through");
        for (int u = 0; u < 3; u++)
            for (int b = 0; b < W - 1; b++) begin
                logic [W-1:0] p;
                p = (W'(1) << b) | (W'(1) << (W - 1));        // one bit, plus done
                ALU1 = (u == 0) ? p : ~p & ~(W'(1) << (W - 1));
                BRU  = (u == 1) ? p : ~p & ~(W'(1) << (W - 1));
                LSU  = (u == 2) ? p : ~p & ~(W'(1) << (W - 1));
                check($sformatf("unit %0d, bit %0d", u, b));
            end

        // ------------------------------------------------------------
        section($sformatf("random: %0d cases against the model", RANDOM));
        for (int n = 0; n < RANDOM; n++) begin
            ALU1 = random_packet(1'($urandom));
            BRU  = random_packet(1'($urandom));
            LSU  = random_packet(1'($urandom));
            check("random");
        end

        // ------------------------------------------------------------
        section($sformatf("units that hold their result until taken: %0d cycles", CYCLES));
        for (int u = 0; u < 3; u++) begin held[u] = '0; next_n[u] = 0; next_out[u] = 0; end
        for (int n = 0; n < CYCLES; n++) unit_cycle(1);
        for (int n = 0; n < 3; n++) unit_cycle(0);            // let the last ones out
        for (int u = 0; u < 3; u++) begin
            checks++;
            if (next_out[u] != next_n[u])
                fail($sformatf("unit %0d made %0d results, %0d came out", u, next_n[u], next_out[u]));
        end
        $display("results out: ALU1 %0d, BRU %0d, LSU %0d; a unit had to wait %0d times",
                 next_out[0], next_out[1], next_out[2], hit_hold);

        $display("units done at once: none %0d, one %0d, two %0d, three %0d",
                 hit_idle, hit_one, hit_two, hit_three);
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
