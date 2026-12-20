// Self-checking testbench for the one-width-prf execute register: it holds the
// issued instruction's unit, pd and rob_idx for one cycle, so they reach the
// unit together with the operands from the PRF and payload RAM.
//
// Timing: inputs change just after a rising edge. The next rising edge stores
// them, and the outputs show them for the whole cycle after it.
//
// unit_valid has one bit per unit (execution_units_e). At most one is 1: the
// unit of the instruction that issued in the last cycle. It is 0 after a cycle
// without an issue, with a flush, or with a reset. pd and rob_idx only matter
// while a unit_valid bit is 1, so they are only checked then.
module tb_PrfExecuteRegister;
    import cpu_pkg::*;

    localparam int CYCLES = 20000;

    logic clk = 0, rst = 1, flush = 0;
    always #5 clk = ~clk;

    logic execute_ready = 0;
    prf_issue_entry_t execute_payload = '0;
    logic [7:0] unit_valid;
    logic [5:0] pd;
    logic [ROB_BITS-1:0] rob_idx;

    PrfExecuteRegister dut (.*);

    int errors = 0, checks = 0;
    int hit_issue = 0, hit_idle = 0, hit_flush = 0, hit_reset = 0, hit_b2b = 0;
    logic last_issued = 0;

    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    task automatic check(input string when, input logic [7:0] exp_valid,
                         input prf_issue_entry_t e);
        checks++;
        if (unit_valid !== exp_valid)
            fail($sformatf("%s: unit_valid = %b, expected %b", when, unit_valid, exp_valid));
        if (exp_valid != 0) begin
            checks += 2;
            if (pd !== e.pd) fail($sformatf("%s: pd = p%0d, expected p%0d", when, pd, e.pd));
            if (rob_idx !== e.rob_idx)
                fail($sformatf("%s: rob_idx = %0d, expected %0d", when, rob_idx, e.rob_idx));
        end
    endtask

    function automatic prf_issue_entry_t random_entry(input execution_units_e u);
        prf_issue_entry_t e;
        e.unit = u;
        e.ps1 = 6'($urandom); e.ready1 = 1'($urandom);
        e.ps2 = 6'($urandom); e.ready2 = 1'($urandom);
        e.pd = 6'($urandom);
        e.rob_idx = ROB_BITS'($urandom);
        return e;
    endfunction

    // One cycle: drive the inputs, take the edge, check the outputs at the start
    // and at the end of the next cycle, with different inputs on the ports
    task automatic cycle(input string when, input logic ready, input prf_issue_entry_t e,
                         input logic fl = 0, input logic rs = 0);
        logic [7:0] exp_valid;
        execute_ready = ready; execute_payload = e; flush = fl; rst = rs;
        exp_valid = '0;
        if (ready && !fl && !rs) exp_valid[e.unit] = 1'b1;

        @(posedge clk); #1;
        // The issue queue already shows another instruction
        execute_payload = ~e; execute_ready = ~ready; flush = 0; rst = 0;
        #1 check(when, exp_valid, e);
        @(negedge clk); #4 check({when, ", late in the cycle"}, exp_valid, e);

        if (ready && fl)  hit_flush++;
        if (ready && rs)  hit_reset++;
        if (!ready)       hit_idle++;
        if (exp_valid != 0) hit_issue++;
        if (exp_valid != 0 && last_issued) hit_b2b++;
        last_issued = (exp_valid != 0);
    endtask

    task automatic section(input string name);
        $display("-- %s", name);
    endtask

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfExecuteRegister);

        section("reset: no unit is valid, even with an instruction on the input");
        cycle("reset", 1, random_entry(ALU1), 0, 1);
        cycle("after reset", 0, random_entry(ALU1));

        section("each unit gets only its own bit, for one cycle");
        for (int u = 1; u < 8; u++) begin
            cycle($sformatf("unit %0d", u), 1, random_entry(execution_units_e'(u)));
            cycle($sformatf("after unit %0d", u), 0, random_entry(execution_units_e'(u)));
        end

        section("back to back: a new instruction every cycle");
        for (int n = 0; n < 8; n++)
            cycle("back to back", 1, random_entry(execution_units_e'(1 + n % 6)));

        section("flush drops the instruction issuing in that cycle");
        cycle("before the flush", 1, random_entry(ALU1));
        cycle("flush", 1, random_entry(ALU1), 1);
        cycle("the next one after a flush", 1, random_entry(BRU));

        section($sformatf("random: %0d cycles", CYCLES));
        for (int n = 0; n < CYCLES; n++)
            cycle("random", $urandom % 4 != 0, random_entry(execution_units_e'(1 + $urandom % 6)),
                  $urandom % 20 == 0, $urandom % 100 == 0);

        $display("issued %0d (right after another %0d), no issue %0d, dropped by flush %0d, by reset %0d",
                 hit_issue, hit_b2b, hit_idle, hit_flush, hit_reset);
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
