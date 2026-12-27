// Self-checking testbench for Timer.
//
// 1. After a reset mtime starts at 0, and there is no interrupt.
// 2. Random requests, up to one per cycle, compared with a model in every cycle: ACK_O, the
//    data of a read, and interrupt. Writes to mtime change nothing. mtimecmp is often set close
//    to mtime, so the interrupt comes and goes.
// 3. The same while mtime goes from 32 to 33 bits, and with mtimecmp around that point.
// 4. Nothing happens without CYC_I or without STB_I, and STALL_O is always 0.
module tb_Timer;
    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    logic [31:0] ADR = 0, DAT_W = 0, DAT_R;
    logic CYC = 0, STB = 0, WE = 0, ACK, STALL, interrupt;

    Timer dut (
        .clk(clk), .rst(rst),
        .ADR_I(ADR[3:2]), .DAT_I(DAT_W), .CYC_I(CYC), .STB_I(STB), .WE_I(WE),
        .DAT_O(DAT_R), .ACK_O(ACK), .STALL_O(STALL), .interrupt(interrupt)
    );

    int errors = 0, checks = 0, interrupts = 0, changes = 0;
    task automatic fail(input string msg);
        errors++;
        if (errors <= 10) $display("  FAIL t=%0t: %s", $time, msg);
    endtask

    // What the outputs must be in this cycle, and the registers
    logic [63:0] now = 0, limit = '1;
    logic        want_ack = 0, want_read = 0, want_interrupt = 0;
    logic [31:0] want_data = 0;

    // One cycle: checks the answer to the last request, and sends a new one
    task automatic cycle(input logic c, s, w, input logic [1:0] register, input logic [31:0] d);
        CYC = c; STB = s; WE = w; ADR = {28'($urandom), register, 2'b00}; DAT_W = d;
        #2;
        checks += 3;
        if (STALL !== 0)                      fail("STALL_O isn't 0");
        if (ACK !== want_ack)                 fail($sformatf("ACK_O = %b, expected %b", ACK, want_ack));
        if (interrupt !== want_interrupt)
            fail($sformatf("interrupt = %b, expected %b, mtime %h, mtimecmp %h", interrupt, want_interrupt, now, limit));
        if (want_read) begin
            checks++;
            if (DAT_R !== want_data)          fail($sformatf("DAT_O = %h, expected %h", DAT_R, want_data));
        end
        interrupts += interrupt;

        // The next clock edge
        want_ack  = c && s;
        want_read = c && s && !w;
        case (register)
            0: want_data = now[31:0];
            1: want_data = now[63:32];
            2: want_data = limit[31:0];
            3: want_data = limit[63:32];
        endcase
        if (want_interrupt != (now >= limit)) changes++;
        want_interrupt = now >= limit;
        now++;
        if (c && s && w && register == 2) limit[31:0]  = d;
        if (c && s && w && register == 3) limit[63:32] = d;
        @(posedge clk);
        #1;
    endtask

    task automatic random_requests(input int count);
        logic [31:0] d;
        logic [1:0] register;
        for (int i = 0; i < count; i++) begin
            register = 2'($urandom);
            d = $urandom;
            if (register == 2 && $urandom_range(3) != 0) d = now[31:0] + $urandom_range(30) - 10;
            if (register == 3 && $urandom_range(3) != 0) d = now[63:32] + ($urandom_range(5) == 0);
            // Reads are more common, so that mtimecmp stays the same for a while
            cycle($urandom_range(9) != 0, $urandom_range(3) != 0, $urandom_range(9) == 0, register, d);
        end
    endtask

    initial begin
        repeat (3) @(posedge clk);
        #1 rst = 0;

        // 1.
        cycle(1, 1, 0, 0, 0);
        for (int i = 0; i < 100; i++) cycle(1, 1, 0, 2'(i), 0);

        // 2. and 4.
        random_requests(100000);

        // 3. A few times, just before the 33rd bit
        for (int i = 0; i < 200; i++) begin
            now = {32'(i), 32'hFFFF_FFFF - $urandom_range(300)};
            dut.mtime = now;
            random_requests(600);
        end
        if (now[63:32] != 200) fail("mtime didn't get a carry into its upper half");

        // A reset in the middle
        rst = 1;
        CYC = 0;
        repeat (2) @(posedge clk);
        #1 rst = 0;
        now = 0; limit = '1; want_ack = 0; want_read = 0; want_interrupt = 0;
        for (int i = 0; i < 100; i++) cycle(1, 1, 0, 2'(i), 0);

        if (changes < 1000) fail($sformatf("the interrupt changed only %0d times", changes));
        $display("checks %0d, errors %0d, interrupt changed %0d times", checks, errors, changes);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
