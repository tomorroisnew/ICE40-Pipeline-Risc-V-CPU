// Self-checking testbench for vid_top, the VGA. The testbench is the bus master and the monitor.
//
// 1. The bus, while the screen reads too: random reads and writes of whole words and single
//    bytes. Every accepted request gets one ACK, one cycle later, and the right data.
// 2. One whole picture: the length of both sync signals, and the colour in every cycle. The bus
//    stays busy meanwhile, with reads and with writes behind the picture.
// 3. The status: the picture counter, and the bit that is 1 between two pictures.
module tb_vid_top;
    localparam int LINE = 512, LINES = 625;             // 800x600 at 56 Hz, in 18 MHz cycles
    localparam int LEFT = 36 + 64 + 40, TOP = 2 + 22;   // Sync, back porch, and the black border

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    logic CYC = 0, STB = 0, WE = 0, ACK, STALL;
    logic [16:0] ADR = 0;
    logic [3:0]  SEL = 0;
    logic [31:0] DAT_W = 0, DAT_R;
    logic hs, vs;
    logic [3:0] r, g, b;

    vid_top dut (
        .clk(clk), .rst(rst),
        .ADR_I(ADR), .DAT_I(DAT_W), .SEL_I(SEL), .WE_I(WE), .CYC_I(CYC), .STB_I(STB),
        .DAT_O(DAT_R), .ACK_O(ACK), .STALL_O(STALL),
        .vga_r(r), .vga_g(g), .vga_b(b), .vga_hs(hs), .vga_vs(vs)
    );

    int checks = 0, errors = 0;
    task automatic fail(input string text);
        errors++;
        if (errors <= 10) $display("FAIL t=%0t: %s", $time, text);
    endtask

    // ---------------- The bus: checked in every cycle ----------------
    logic [31:0] model [16384];
    logic due = 0, due_read = 0;
    logic [31:0] due_data;
    int reads = 0, writes = 0, stalls = 0;
    always @(negedge clk) if (!rst) begin
        checks++;
        if (ACK !== due) fail($sformatf("ACK is %b, expected %b", ACK, due));
        if (due && due_read) begin
            checks++; reads++;
            if (DAT_R !== due_data) fail($sformatf("read %h, expected %h", DAT_R, due_data));
        end
        due = CYC && STB && !STALL && !ADR[16];         // The status has its own check
        due_read = !WE;
        due_data = model[ADR[15:2]];
        if (CYC && STB && STALL) stalls++;
        if (due && WE) begin
            writes++;
            for (int i = 0; i < 4; i++) if (SEL[i]) model[ADR[15:2]][8*i +: 8] = DAT_W[8*i +: 8];
        end
        if (CYC && STB && !STALL && ADR[16]) begin due = 1; due_read = 0; end
    end

    // Hold a request until it is taken. The next one can follow at once
    task automatic request(input logic [16:0] address, input logic write, input logic [3:0] sel, input logic [31:0] data);
        logic taken;
        CYC = 1; STB = 1; ADR = address; WE = write; SEL = sel; DAT_W = data;
        do begin @(negedge clk); taken = !STALL; @(posedge clk); #1; end while (!taken);
        STB = 0; WE = 0;
    endtask

    task automatic random_request(input int first_write);
        logic write;
        int row;
        write = $urandom % 2;
        row = write ? first_write + $urandom % (16384 - first_write) : $urandom % 16384;
        request({1'b0, 14'(row), 2'b00}, write, $urandom % 2 ? 4'hF : 4'(1 << $urandom % 4), $urandom);
        if ($urandom % 4 == 0) begin repeat ($urandom % 5) @(posedge clk); #1; end
    endtask

    task automatic status(output logic [31:0] value);
        request(17'h10000, 0, 4'hF, 0);
        @(negedge clk) value = DAT_R;
        @(posedge clk); #1;
    endtask

    // ---------------- The monitor ----------------
    logic done = 0, old_hs, old_vs;
    int pixels = 0;
    task automatic watch_picture();
        int hs_start, x, y, hs_count, row;
        logic [7:0] colour;
        logic [11:0] expected;
        hs_start = -1; hs_count = 0;
        @(negedge clk) while (vs) @(negedge clk);
        while (!vs) @(negedge clk);
        old_hs = hs;
        for (int t = 0; t < LINE * LINES; t++) begin    // vsync starts at t = 0
            checks++;
            if (vs !== (t < 2 * LINE)) fail($sformatf("vsync is %b in cycle %0d of the picture", vs, t));
            if (hs && !old_hs) begin
                if (hs_start >= 0 && t - hs_start != LINE) fail($sformatf("a line of %0d cycles", t - hs_start));
                hs_start = t; hs_count++;
            end
            if (!hs && old_hs && t - hs_start != 36) fail($sformatf("hsync of %0d cycles", t - hs_start));
            old_hs = hs;

            y = t / LINE - TOP;
            x = hs_start < 0 ? -1 : t - hs_start - LEFT;
            expected = 0;
            if (y >= 0 && y < 600 && x >= 0 && x < 320) begin
                row = (y / 3) * 320 + x;
                colour = model[row / 4][8 * (row % 4) +: 8];
                expected = {colour[7:5], colour[7], colour[4:2], colour[4], colour[1:0], colour[1:0]};
                pixels++;
            end
            if ({r, g, b} !== expected) fail($sformatf("x %0d y %0d: colour %h, expected %h", x, y, {r, g, b}, expected));
            @(negedge clk);
        end
        checks++;
        if (!vs) fail("the next picture doesn't start after 625 lines");
        if (hs_count != LINES) fail($sformatf("%0d lines", hs_count));
        done = 1;
    endtask

    logic [31:0] s1, s2;
    int blank, shown;

    initial begin
        repeat (5) @(posedge clk);
        #1 rst = 0;

        $display("-- fill the whole memory, then random requests");
        for (int i = 0; i < 16384; i++) request({1'b0, 14'(i), 2'b00}, 1, 4'hF, $urandom);
        repeat (40000) random_request(0);

        $display("-- one whole picture, with a busy bus");
        fork watch_picture(); join_none
        while (!done) random_request(16000);            // Only rows behind the picture change
        $display("   %0d reads, %0d writes, %0d cycles of waiting, %0d pixels", reads, writes, stalls, pixels);
        checks++;
        if (pixels != 320 * 600 || stalls < 1000) fail("too few pixels or stalls");

        $display("-- the status");
        while (vs) begin @(posedge clk); #1; end        // Just after vsync: between two pictures
        status(s1);
        checks++;
        if (!s1[16]) fail("bit 16 is 0 between two pictures");
        blank = 0; shown = 0;
        for (int t = 0; t < LINE * LINES / 2; t++) begin
            status(s2);
            if (s2[16]) blank++; else shown++;
        end
        // The status takes 2 cycles, so this was one picture. 25 of the 625 lines are blank
        $display("   counter %0d, then %0d. Blank in %0d of %0d reads", s1[15:0], s2[15:0], blank, blank + shown);
        checks += 2;
        if (s2[15:0] !== 16'(s1[15:0] + 1)) fail("the counter doesn't count one picture");
        if (blank < 6300 || blank > 6500) fail("the blank time is wrong");

        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
