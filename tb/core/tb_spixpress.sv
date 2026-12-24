// Self-checking testbench for spixpress, the flash controller, with a simulated flash
// chip. The testbench is the bus master. spixpress is connected as in MemorySystem.
//
// 1. Single reads from random addresses.
// 2. Refills like the caches do them: 4 or 8 words in a row, one CYC.
// 3. CYC stays 1 while the address jumps, as when the arbiter changes the cache.
// 4. Writes get an ACK, and the chip doesn't notice them.
// 5. CYC without STB: traffic to another device. The chip doesn't notice it either.
// 6. Reset in the middle of a read.
//
// The chip checks every command. The clock is 18 MHz and the chip answers 6 ns late,
// as slow as the datasheet allows.
`timescale 1ns/1ps
`include "tb/core/flash_chip.svh"
module tb_spixpress;
    logic clk = 0, rst = 1;
    always #27.778 clk = ~clk;

    logic CYC = 0, STB = 0, WE = 0;
    logic [31:0] ADR = 0, DAT_W = 0, raw, DAT_R;
    logic ACK, STALL;
    logic cs_n, sck_on, sck, mosi, miso;

    spixpress #(.OPT_PIPE(1'b1), .OPT_CFG(1'b0)) dut (
        .i_clk(clk), .i_reset(rst),
        .i_wb_cyc(CYC), .i_wb_stb(STB), .i_cfg_stb(1'b0), .i_wb_we(WE),
        .i_wb_addr({1'b0, ADR[22:2]}), .i_wb_data(DAT_W),
        .o_wb_ack(ACK), .o_wb_data(raw), .o_wb_stall(STALL),
        .o_spi_cs_n(cs_n), .o_spi_sck(sck_on), .o_spi_mosi(mosi), .i_spi_miso(miso)
    );
    assign DAT_R = {raw[7:0], raw[15:8], raw[23:16], raw[31:24]};

    SckPin sck_pin (.clk(clk), .on(sck_on), .sck(sck));
    FlashChip #(.OUTPUT_DELAY(6.0)) chip (.cs_n(cs_n), .sck(sck), .mosi(mosi), .miso(miso));

    int errors = 0, checks = 0;
    task automatic fail(input string msg);
        errors++;
        if (errors <= 10) $display("  FAIL t=%0t: %s", $time, msg);
    endtask

    // ---------------- Every request, in order, and its answer ----------------
    logic [31:0] waiting_address [$];
    logic        waiting_write [$];
    logic [31:0] a;
    logic        w;
    always @(posedge clk) if (!rst) begin
        if (ACK === 1'bx || STALL === 1'bx) fail("ACK or STALL is unknown");
        if (ACK) begin
            checks++;
            if (waiting_address.size() == 0) fail("ACK without a request");
            else begin
                a = waiting_address.pop_front();
                w = waiting_write.pop_front();
                if (!w && DAT_R !== chip.read_word({1'b0, a[22:0]}))
                    fail($sformatf("read %h: got %h, expected %h", a, DAT_R, chip.read_word({1'b0, a[22:0]})));
            end
        end
        if (CYC && STB && !STALL) begin
            waiting_address.push_back(ADR);
            waiting_write.push_back(WE);
        end
    end

    // One request. Returns when it has been taken
    task automatic request(input logic [31:0] address, input logic write);
        CYC = 1; STB = 1; WE = write; ADR = address; DAT_W = $urandom;
        do @(posedge clk); while (STALL);
        #1 STB = 0;
    endtask

    // Wait for all answers
    task automatic finish_requests();
        int n;
        n = 0;
        while (waiting_address.size() != 0 && n < 1000) begin @(posedge clk); #1 n++; end
        if (n == 1000) begin
            fail("no ACK in 1000 cycles");
            waiting_address.delete(); waiting_write.delete();
        end
    endtask

    task automatic idle(input int cycles);
        CYC = 0; STB = 0; WE = 0;
        repeat (cycles) @(posedge clk);
        #1;
    endtask

    task automatic burst(input logic [31:0] address, input int words, output int cycles);
        realtime start;
        start = $realtime;
        for (int i = 0; i < words; i++) request(address + 4 * i, 0);
        finish_requests();
        cycles = int'(($realtime - start) / 62.5);
        idle($urandom_range(3) + 1);
    endtask

    function automatic logic [31:0] flash_address();
        return {5'b0, cpu_pkg::FLASH_BASE, 21'($urandom), 2'b00};
    endfunction

    int cycles, commands_before;
    logic [31:0] base;
    initial begin
        for (int i = 0; i < 65536; i++) chip.program_bytes[i] = 8'($urandom);
        repeat (3) @(posedge clk);
        #1 rst = 0;
        idle(3);

        $display("1. Single reads");
        for (int i = 0; i < 500; i++) burst(flash_address(), 1, cycles);
        $display("   %0d cycles each", cycles);

        $display("2. Refills");
        for (int i = 0; i < 300; i++) begin
            burst(flash_address() & ~32'hF, 4, cycles);
            if (cycles > 170) fail($sformatf("4 words took %0d cycles", cycles));
        end
        $display("   4 words: %0d cycles", cycles);
        commands_before = chip.commands;
        for (int i = 0; i < 300; i++) begin
            burst(flash_address() & ~32'h1F, 8, cycles);
            if (cycles > 300) fail($sformatf("8 words took %0d cycles", cycles));
        end
        $display("   8 words: %0d cycles", cycles);
        if (chip.commands != commands_before + 300) fail("a refill needs more than one command");

        $display("3. The address jumps while CYC stays 1");
        for (int i = 0; i < 300; i++) begin
            base = flash_address() & ~32'hF;
            for (int k = 0; k < 4; k++) request(base + 4 * k, 0);
            finish_requests();                      // as the caches: one is done before the other starts
            base = $urandom_range(1) ? flash_address() : base + 16;
            for (int k = 0; k < 4; k++) request(base + 4 * k, 0);
            finish_requests();
            if ($urandom_range(1)) idle(1);
        end
        for (int i = 0; i < 500; i++)               // the next request already waits, and it may jump
            request($urandom_range(1) ? flash_address() : ADR + 4, 0);
        finish_requests();
        idle(2);

        $display("4. Writes, 5. CYC without STB");
        commands_before = chip.commands;
        for (int i = 0; i < 300; i++) begin
            request(flash_address(), 1);
            finish_requests();
            if ($urandom_range(1)) idle(1);
            CYC = 1;
            repeat ($urandom_range(5)) @(posedge clk);
            #1;
        end
        idle(2);
        if (chip.commands != commands_before) fail("the chip got a command");
        for (int i = 0; i < 100; i++) begin         // and reads still work in between
            request(flash_address(), 1);
            request(flash_address(), 0);
            finish_requests();
            request(flash_address(), 1);
            finish_requests();
            idle(1);
        end
        if (chip.complaint != "") fail({"the chip complains: ", chip.complaint});

        $display("6. Reset during a read");
        for (int i = 0; i < 70; i++) begin
            request(flash_address(), 0);
            repeat (i) @(posedge clk);
            #1 rst = 1; CYC = 0;
            waiting_address.delete(); waiting_write.delete();
            repeat (2) @(posedge clk);
            #1 rst = 0;
            burst(flash_address(), 2, cycles);
        end
        // Stopping a command halfway is allowed here, so only the data counts
        if (chip.complaint != "" && chip.complaint != "cs_n rose in the middle of a command")
            fail({"the chip complains: ", chip.complaint});

        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
