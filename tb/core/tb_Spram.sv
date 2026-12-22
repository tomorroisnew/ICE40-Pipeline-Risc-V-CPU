// Self-checking testbench for Spram, the 64 KB RAM on the Wishbone bus.
//
// 1. DAT_O is 32 bits wide.
// 2. Every row: write a different word to all 16384, then read them all back, one
//    request per cycle.
// 3. Byte writes: all 16 values of SEL_I change exactly the chosen bytes.
// 4. A read right after a write to the same row sees the new word.
// 5. Nothing happens without CYC_I or without STB_I.
// 6. Random requests, compared with a model of the memory.
//
// In every cycle: ACK_O is 1 exactly one cycle after each request, and STALL_O is 0.
module tb_Spram;
    logic clk = 0;
    always #5 clk = ~clk;

    logic ACK, STALL;
    logic [31:0] DAT_R;
    logic CYC = 0, STB = 0, WE = 0;
    logic [3:0] SEL = 0;
    logic [15:0] ADR = 0;
    logic [31:0] DAT_W = 0;

    Spram dut (
        .CLK_I(clk),
        .CYC_I(CYC), .STB_I(STB), .WE_I(WE), .SEL_I(SEL), .ADR_I(ADR), .DAT_I(DAT_W),
        .DAT_O(DAT_R), .ACK_O(ACK), .STALL_O(STALL)
    );

    int errors = 0, reads = 0, writes = 0;
    task automatic fail(input string msg);
        errors++;
        if (errors <= 10) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    logic [31:0] model [16384];

    // What the next cycle must show
    logic checking = 0, expect_ack = 0, expect_read = 0;
    logic [31:0] expected;
    logic [15:0] expected_address;

    // One clock cycle. Inputs change just after the clock edge; the answer to the request
    // of the cycle before is checked just before the next edge
    task automatic cycle(input logic cyc, stb, we, input logic [3:0] sel,
                         input logic [15:0] address, input logic [31:0] data);
        #1 CYC = cyc; STB = stb; WE = we; SEL = sel; ADR = address; DAT_W = data;
        #7;
        if (STALL !== 0) fail("STALL_O must be 0");
        if (checking && ACK !== expect_ack)
            fail($sformatf("ACK_O is %b, expected %b", ACK, expect_ack));
        if (expect_read && DAT_R !== expected)
            fail($sformatf("read %h: got %h, expected %h", expected_address, DAT_R, expected));

        expect_ack = cyc && stb;
        expect_read = cyc && stb && !we;
        expected = model[address[15:2]];
        expected_address = address;
        checking = 1;
        if (cyc && stb && we) begin
            for (int b = 0; b < 4; b++) if (sel[b]) model[address[15:2]][8*b +: 8] = data[8*b +: 8];
            writes++;
        end
        if (expect_read) reads++;
        @(posedge clk);
    endtask

    task automatic write(input logic [15:0] address, input logic [31:0] data, input logic [3:0] sel);
        cycle(1, 1, 1, sel, address, data);
    endtask
    task automatic read(input logic [15:0] address);
        cycle(1, 1, 0, 4'b1111, address, $urandom);
    endtask
    task automatic idle();
        cycle(0, 0, 0, 0, $urandom, $urandom);
    endtask

    int errors_before;
    task automatic done(input string what);
        idle(); idle();
        if (errors == errors_before) $display("ok: %s", what);
        errors_before = errors;
    endtask

    logic [15:0] a;
    initial begin
        errors_before = 0;
        @(posedge clk);
        idle();

        // 1.
        if ($bits(dut.DAT_O) != 32) fail($sformatf("DAT_O is %0d bit wide, expected 32", $bits(dut.DAT_O)));
        done("DAT_O is 32 bits");

        // 2.
        for (int i = 0; i < 16384; i++) write(16'(i * 4), {16'(i), ~16'(i)}, 4'b1111);
        for (int i = 0; i < 16384; i++) read(16'(i * 4));
        done("all 16384 rows, one request per cycle");

        // 3.
        for (int s = 0; s < 16; s++) begin
            write(16'h0100, 32'h1111_1111, 4'b1111);
            write(16'h0100, 32'hAABB_CCDD, 4'(s));
            read(16'h0100);
        end
        done("byte writes");

        // 4.
        for (int i = 0; i < 100; i++) begin
            a = $urandom;
            write(a, $urandom, 4'b1111); read(a);
            write(a, $urandom, 4'b1111); read(a);
        end
        done("a read right after a write");

        // 5.
        write(16'h0200, 32'h1234_5678, 4'b1111);
        cycle(1, 0, 1, 4'b1111, 16'h0200, 32'hDEAD_BEEF);
        cycle(0, 1, 1, 4'b1111, 16'h0200, 32'hDEAD_BEEF);
        read(16'h0200);
        done("no request without CYC_I and STB_I");

        // 6. Few rows, so that reads often hit a row that was just written
        for (int i = 0; i < 50000; i++) begin
            a = (i % 2) ? 16'($urandom) & 16'h003F : 16'($urandom);
            cycle($urandom_range(9) > 0, $urandom_range(3) > 0, 1'($urandom), 4'($urandom), a, $urandom);
        end
        done("random requests");

        if (errors == 0) $display("PASS: %0d reads, %0d writes", reads, writes);
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end
endmodule
