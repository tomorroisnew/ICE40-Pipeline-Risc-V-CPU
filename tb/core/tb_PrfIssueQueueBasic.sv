// A first, small test for PrfIssueQueue: entries go in and come out, nothing
// else. No wake-up, no age across a ROB wrap: tb_PrfIssueQueue covers those.
// It doesn't care whether the outputs are registered or combinational: it only
// records what issues, and in which order.
//   make test MODULE=PrfIssueQueueBasic WAVES=0
module tb_PrfIssueQueueBasic;
    import cpu_pkg::*;

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    prf_issue_entry_t issue_entry = '0;
    logic       issue_valid = 0, issue_full, flush = 0;
    logic       wb_valid = 0;
    logic [5:0] wb_pd = 0;
    logic [ROB_BITS-1:0] rob_head = 0;
    prf_issue_entry_t execute_payload;
    execution_units_e unit;
    logic [ROB_BITS-1:0] rob_idx;
    assign unit    = execute_payload.unit;
    assign rob_idx = execute_payload.rob_idx;
    logic       execute_ready;
    logic [7:0] unit_ready = '1;        // every unit can always take one

    PrfIssueQueue dut (.clk, .rst, .issue_entry, .issue_valid, .issue_full, .flush,
                       .wb_valid, .wb_pd, .rob_head, .unit_ready, .execute_payload, .execute_ready);

    int errors = 0, n_out = 0;
    logic [ROB_BITS-1:0] out_rob [64];
    logic [2:0] out_unit [64];

    // Record everything that issues, just before each rising edge
    always @(negedge clk) begin
        #4;
        if (!rst && !flush) begin
            if (execute_ready === 1'bx) begin
                errors++; $display("  FAIL t=%0t: execute_ready is X", $time);
            end
            if (execute_ready === 1'b1 && n_out < 64) begin
                $display("  t=%0t: issued rob_idx %0d, unit %0d", $time, rob_idx, unit);
                out_rob[n_out] = rob_idx; out_unit[n_out] = unit; n_out++;
            end
        end
    end

    task automatic check(input string what, input int got, input int exp);
        if (got !== exp) begin
            errors++; $display("  FAIL: %s: got %0d, expected %0d", what, got, exp);
        end
    endtask

    task automatic insert(input int idx, input logic ready, input execution_units_e u);
        issue_entry = '0;
        issue_entry.unit = u;       issue_entry.rob_idx = ROB_BITS'(idx);
        issue_entry.ps1 = 6'd10;    issue_entry.ready1 = ready;
        issue_entry.ps2 = 6'd11;    issue_entry.ready2 = ready;
        issue_valid = 1;
        @(posedge clk); #1;
        issue_valid = 0;
    endtask

    task automatic idle(input int n);
        repeat (n) @(posedge clk);
        #1;
    endtask

    task automatic do_reset();
        rst = 1; idle(2); rst = 0; n_out = 0;
    endtask

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfIssueQueueBasic);

        $display("-- empty after reset: nothing issues, not full");
        do_reset(); idle(3);
        check("issued", n_out, 0);
        check("issue_full", issue_full, 0);

        $display("-- one ready instruction issues exactly once");
        do_reset(); insert(3, 1, MDU); idle(6);
        check("issued", n_out, 1);
        check("rob_idx", out_rob[0], 3);
        check("unit", out_unit[0], MDU);

        $display("-- the last rob_idx issues too");
        do_reset(); insert(ROB_SIZE - 1, 1, ALU1); idle(6);
        check("issued", n_out, 1);
        check("rob_idx", out_rob[0], ROB_SIZE - 1);

        $display("-- six in a row: each once, in order");
        do_reset();
        for (int i = 0; i < 6; i++) insert(i, 1, ALU1);
        idle(8);
        check("issued", n_out, 6);
        for (int i = 0; i < 6; i++) check($sformatf("issue number %0d", i), out_rob[i], i % ROB_SIZE);

        $display("-- not ready: they stay, and fill the queue");
        do_reset();
        for (int i = 0; i < ISSUE_QUEUE_SIZE - 1; i++) insert(i, 0, ALU1);
        idle(2); check("issue_full with one slot left", issue_full, 0);
        insert(ISSUE_QUEUE_SIZE - 1, 0, ALU1);
        idle(2); check("issue_full with none left", issue_full, 1);
        check("issued", n_out, 0);

        $display("-- flush empties it");
        flush = 1; idle(1); flush = 0; idle(2);
        check("issue_full", issue_full, 0);
        insert(1, 1, ALU1); idle(6);
        check("issued", n_out, 1);
        check("rob_idx", out_rob[0], 1);

        if (errors == 0) $display("PASS");
        else             $display("FAIL (%0d errors)", errors);
        $finish;
    end
endmodule
