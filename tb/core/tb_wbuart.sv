// Self-checking testbench for wbuart, with a simulated PC at the other end of the wires.
// The testbench is the bus master. wbuart has the same settings as in MemorySystem.
//
// 1. Sending: random bytes, written when there is room. All of them reach the PC.
// 2. The buffer says when it is full.
// 3. Receiving: random bytes from the PC, read slowly and quickly.
// 4. Both at once, with a PC that is 2% too slow or too fast.
// 5. Nobody reads: the 3 oldest bytes stay, the others are lost.
//
// In every cycle: one ACK for every request, two cycles later, and STALL is 0.
`include "tb/core/uart_terminal.svh"
module tb_wbuart;
    localparam int CLOCKS_PER_BIT = 104;
    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    logic CYC = 0, STB = 0, WE = 0;
    logic [3:0] ADR = 0, SEL = 0;
    logic [31:0] DAT_W = 0, DAT_R;
    logic ACK, STALL, to_pc, from_pc;

    wbuart #(.INITIAL_SETUP(31'(CLOCKS_PER_BIT)), .LGFLEN(4'd2), .HARDWARE_FLOW_CONTROL_PRESENT(1'b0)) dut (
        .i_clk(clk), .i_reset(rst),
        .i_wb_cyc(CYC), .i_wb_stb(STB), .i_wb_we(WE), .i_wb_addr(ADR[3:2]), .i_wb_data(DAT_W), .i_wb_sel(SEL),
        .o_wb_ack(ACK), .o_wb_data(DAT_R), .o_wb_stall(STALL),
        .i_uart_rx(from_pc), .o_uart_tx(to_pc), .i_cts_n(1'b0), .o_rts_n(),
        .o_uart_rx_int(), .o_uart_tx_int(), .o_uart_rxfifo_int(), .o_uart_txfifo_int()
    );
    UartTerminal #(.BIT_TIME(CLOCKS_PER_BIT * 10.0)) pc (.rx(to_pc), .tx(from_pc));

    localparam logic [3:0] STATUS = 4'h4, RECEIVE = 4'h8, SEND = 4'hC;

    int errors = 0, checks = 0;
    task automatic fail(input string msg);
        errors++;
        if (errors <= 10) $display("  FAIL t=%0t: %s", $time, msg);
    endtask

    // ACK exactly two cycles after each request
    logic [1:0] expect_ack = 0;
    always @(posedge clk) if (!rst) begin
        checks++;
        if (ACK !== expect_ack[1]) fail($sformatf("ACK = %b, expected %b", ACK, expect_ack[1]));
        if (STALL !== 0) fail("STALL must be 0");
        expect_ack = {expect_ack[0], CYC && STB};
    end

    task automatic request(input logic write, input logic [3:0] address, input logic [31:0] data,
                           output logic [31:0] answer);
        #1 CYC = 1; STB = 1; WE = write; ADR = address; DAT_W = data; SEL = write ? 4'b0001 : 4'b1111;
        @(posedge clk);
        #1 STB = 0;
        @(posedge clk);
        #2 answer = DAT_R;                  // together with the ACK
        @(posedge clk);
        #1 CYC = 0; WE = 0;
        @(posedge clk);
    endtask

    logic [31:0] ignored;
    logic [7:0] sent [$], pc_sent [$];

    // As a program does it: wait for room, then write
    task automatic send(input logic [7:0] value);
        logic [31:0] status;
        do request(0, STATUS, 0, status); while (!status[16]);
        request(1, SEND, {24'hABCDEF, value}, ignored);     // a byte store: the rest doesn't count
        sent.push_back(value);
    endtask

    task automatic receive_one(output logic [7:0] value);
        logic [31:0] data;
        int tries;
        tries = 0;
        do begin request(0, RECEIVE, 0, data); tries++; end while (data[8] && tries < 2000);
        if (tries == 2000) fail("no byte arrived");
        if (data[12]) fail("the error bit is 1");
        value = data[7:0];
    endtask

    task automatic pc_sends(input int n);
        for (int i = 0; i < n; i++) begin
            logic [7:0] b;
            b = 8'($urandom);
            pc_sent.push_back(b);
            pc.send(b);
            if ($urandom_range(3) == 0) #($urandom_range(3000));
        end
    endtask

    task automatic receive_all(input int n, input int slowest);
        for (int i = 0; i < n; i++) begin
            logic [7:0] b, want;
            receive_one(b);
            want = pc_sent.pop_front();
            checks++;
            if (b !== want) fail($sformatf("received %h, expected %h", b, want));
            repeat ($urandom_range(slowest)) @(posedge clk);
        end
    endtask

    task automatic check_sent();
        repeat (CLOCKS_PER_BIT * 60) @(posedge clk);        // until the buffer is empty
        checks++;
        if (pc.received.size() != sent.size())
            fail($sformatf("the PC got %0d bytes instead of %0d", pc.received.size(), sent.size()));
        while (sent.size() != 0 && pc.received.size() != 0) begin
            logic [7:0] got, want;
            got = pc.received.pop_front();
            want = sent.pop_front();
            checks++;
            if (got !== want) fail($sformatf("the PC got %h, expected %h", got, want));
        end
        sent.delete(); pc.received.delete();
    endtask

    // A UART that never has room would keep `send` waiting forever
    initial begin
        #10_000_000 fail("the test takes too long");
        $display("FAIL");
        $finish;
    end

    logic [31:0] status;
    logic [7:0] b;
    int written;
    initial begin
        repeat (5) @(posedge clk);
        #1 rst = 0;
        repeat (5) @(posedge clk);

        $display("1. Sending");
        for (int i = 0; i < 100; i++) send(8'($urandom));
        for (int i = 0; i < 20; i++) begin
            send(8'($urandom));
            repeat ($urandom_range(3000)) @(posedge clk);
        end
        check_sent();

        $display("2. The buffer gets full");
        written = 0;
        request(0, STATUS, 0, status);
        while (status[16] && written < 50) begin
            b = 8'($urandom);
            request(1, SEND, 32'(b), ignored);
            sent.push_back(b);
            written++;
            request(0, STATUS, 0, status);
        end
        $display("   after %0d bytes", written);
        if (written != 4) fail("expected 3 in the buffer and 1 on its way");
        check_sent();

        $display("3. Receiving");
        request(0, RECEIVE, 0, status);
        if (!status[8]) fail("there is a byte before the PC sent one");
        fork pc_sends(80); receive_all(80, 0); join
        fork pc_sends(80); receive_all(80, 900); join
        request(0, RECEIVE, 0, status);
        if (!status[8]) fail("there is a byte left");

        $display("4. Both at once, and a PC that isn't exact");
        for (int k = 0; k < 3; k++) begin
            pc.send_speed = 0.98 + 0.02 * k;
            fork
                pc_sends(40);
                for (int i = 0; i < 40; i++) begin          // one bus, so the master alternates
                    send(8'($urandom));
                    receive_all(1, 0);
                end
            join
            check_sent();
        end
        pc.send_speed = 1.0;

        $display("5. Nobody reads");
        pc_sends(8);
        repeat (20) @(posedge clk);
        for (int i = 0; i < 3; i++) begin
            request(0, RECEIVE, 0, status);
            b = pc_sent.pop_front();
            checks++;
            if (status[8] || status[7:0] !== b) fail($sformatf("received %h, expected %h", status[8:0], b));
        end
        request(0, RECEIVE, 0, status);
        if (!status[8]) fail("more than 3 bytes stayed");
        if (pc.complaint != "") fail({"the PC complains: ", pc.complaint});

        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
