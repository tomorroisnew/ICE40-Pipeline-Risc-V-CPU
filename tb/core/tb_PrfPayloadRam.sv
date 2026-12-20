// Self-checking testbench for the one-width-prf payload RAM: 8 rows (one per
// ROB entry), written at w_rob_idx and read at r_rob_idx, both on the
// rising edge.
//
// Timing, as in the core: inputs change just after a rising edge, and the next
// rising edge reads and writes. So a read sees every write from earlier cycles,
// but not the write of its own cycle. (The core never reads and writes one row
// on the same edge, and on the board the result would be undefined.) payload is
// a register: it holds for the whole cycle after the read.
//
// The model keeps its own 8 rows. A row that was never written is not checked
// (block RAM starts with no defined value, and the core never reads a row
// before dispatch wrote it).
module tb_PrfPayloadRam;
    import cpu_pkg::*;

    localparam int ROWS   = ROB_SIZE;
    localparam int CYCLES = 20000;

    logic clk = 0, rst = 0;
    always #5 clk = ~clk;

    logic               we = 0;
    instruction_entry_t wdata = '0;
    logic [ROB_BITS-1:0] w_rob_idx = 0, r_rob_idx = 0;
    instruction_entry_t payload;

    PrfPayloadRam dut (.*);

    // ---------------- Model ----------------
    // Rows stored as plain vectors, like the RAM itself
    logic [$bits(instruction_entry_t)-1:0] m_row [ROWS];
    logic [ROWS-1:0] m_written = '0;

    int errors = 0, checks = 0;
    int hit_same_row = 0, hit_both = 0, hit_reread = 0;

    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    function automatic instruction_entry_t random_entry();
        instruction_entry_t e;
        e.instruction = $urandom;
        e.address     = $urandom;
        e.pred_taken  = 1'($urandom);
        return e;
    endfunction

    // Last checked output, for the directed tests
    instruction_entry_t r_payload;

    // One clock cycle: drive the inputs, let the rising edge read and write, then
    // check the output and that it holds through the falling edge.
    task automatic cycle(input logic wen, input logic [ROB_BITS-1:0] widx,
                         input instruction_entry_t wd,
                         input logic [ROB_BITS-1:0] ridx);
        instruction_entry_t held;
        we = wen; w_rob_idx = widx; wdata = wd; r_rob_idx = ridx;

        // Read addresses are gone after the edge: payload must not depend on them
        @(posedge clk); #1;
        r_rob_idx = ~ridx; we = 0;
        #1;
        if (m_written[ridx]) begin
            checks++;
            if (payload !== instruction_entry_t'(m_row[ridx]))
                fail($sformatf("row %0d read %h, expected %h", ridx, payload, m_row[ridx]));
        end
        r_payload = payload;
        held = payload;

        // Model: the write at this edge
        if (wen) begin
            m_row[widx] = wd;
            m_written[widx] = 1;
        end
        // The execute stage uses payload for the whole cycle
        @(negedge clk); #4;
        checks++;
        if (payload !== held) fail("payload changed in the middle of the cycle");
    endtask

    task automatic section(input string name);
        $display("-- %s", name);
    endtask

    instruction_entry_t a, b;

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfPayloadRam);

        @(posedge clk); #1;

        // ------------------------------------------------------------
        section("write every row, read them back");
        for (int i = 0; i < ROWS; i++) cycle(1, ROB_BITS'(i), random_entry(), 0);
        for (int i = 0; i < ROWS; i++) cycle(0, 0, '0, ROB_BITS'(i));
        checks++;
        if (m_written != '1) fail("not every row was written");

        // ------------------------------------------------------------
        section("every field survives (instruction, address, pred_taken)");
        a.instruction = 32'hFFFF_FFFF; a.address = 32'hFFFF_FFFF; a.pred_taken = 1;
        b.instruction = 32'h0000_0000; b.address = 32'h0000_0000; b.pred_taken = 0;
        cycle(1, 1, a, 0);
        cycle(1, 2, b, 0);
        cycle(0, 0, '0, 1);
        checks++; if (r_payload !== a) fail("all-ones row came back different");
        cycle(0, 0, '0, 2);
        checks++; if (r_payload !== b) fail("all-zeros row came back different");
        a.instruction = 32'h1234_5678; a.address = 32'h0000_0FFE; a.pred_taken = 1;
        cycle(1, 2, a, 0);
        cycle(0, 0, '0, 2);
        checks++; if (r_payload.address !== 32'h0000_0FFE) fail("address bits [1:0] lost");

        // ------------------------------------------------------------
        section("we = 0 writes nothing");
        a = random_entry();
        cycle(1, 3, a, 0);
        cycle(0, 3, random_entry(), 0);
        cycle(0, 0, '0, 3);
        checks++; if (r_payload !== a) fail("row 3 changed with we = 0");

        // ------------------------------------------------------------
        section("a write changes only its own row");
        for (int i = 0; i < ROWS; i++) cycle(1, ROB_BITS'(i), random_entry(), 0);
        cycle(1, 2, random_entry(), 0);
        for (int i = 0; i < ROWS; i++) cycle(0, 0, '0, ROB_BITS'(i));

        // ------------------------------------------------------------
        section("write one row and read another in the same cycle");
        a = random_entry();
        cycle(1, ROWS - 1, a, 1);                         // dispatch the last row, issue row 1
        cycle(1, 0, random_entry(), ROWS - 1);               // next cycle: the last row is readable
        checks++; if (r_payload !== a) fail("the last row not readable the cycle after its write");

        // ------------------------------------------------------------
        section("same row written and read in one cycle: the read sees the old value");
        a = random_entry();
        b = random_entry();
        cycle(1, 2, a, 0);
        cycle(1, 2, b, 2);                            // read and write on the same edge
        checks++; if (r_payload !== a) fail("read saw the write of its own cycle");
        cycle(0, 0, '0, 2);
        checks++; if (r_payload !== b) fail("the write was lost");

        // ------------------------------------------------------------
        section("the output holds between reads");
        cycle(0, 0, '0, 1);
        a = r_payload;
        for (int i = 0; i < 4; i++) cycle(1, 1, random_entry(), ROB_BITS'(i));   // row 1 rewritten
        cycle(0, 0, '0, 1);
        checks++; if (r_payload === a) fail("row 1 still shows the old value after rewrites");

        // ------------------------------------------------------------
        section($sformatf("random: %0d cycles against the model", CYCLES));
        for (int n = 0; n < CYCLES; n++) begin
            logic wen;
            logic [ROB_BITS-1:0] widx, ridx;
            wen  = ($urandom % 4 != 0);
            widx = ROB_BITS'($urandom);
            ridx = ROB_BITS'($urandom);
            if (wen && widx == ridx) hit_same_row++;
            else if (wen) hit_both++;
            if (!wen) hit_reread++;
            cycle(wen, widx, random_entry(), ridx);
        end

        $display("random run: write + read of the same row %0d, of different rows %0d, read only %0d",
                 hit_same_row, hit_both, hit_reread);
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
