// Self-checking testbench for MemorySystem: the RAM, the flash, the UART, the VGA and the timer
// behind the address decoder.
//
// The testbench is the bus master (tests 1 to 3), then the whole CPU is (test 4).
//
// 1. Random reads and writes to the RAM, up to one request per cycle, compared with a
//    model. The addresses also use the empty places and the bits the RAM doesn't look
//    at: all of them end up in the same 64 KB.
// 2. Nothing happens without CYC_I or without STB_I.
// 3. A request to another device doesn't change the RAM. The VGA keeps what is written to it,
//    also when the screen makes the bus wait (tb_vid_top checks the picture). The timer counts
//    every cycle and keeps mtimecmp (tb_Timer checks the rest). Both interrupts come and go.
// 4. CorePrfV2 and the Arbiter run a program from this RAM: a loop, a function call,
//    and loads and stores of all sizes.
// 5. It starts a boot loader in the flash, which copies a program to the RAM and jumps
//    to it. The program reads the flash too.
// 6. It prints a text through the UART and sends back what the PC types.
// 7. It counts in a loop. A letter from the PC and the timer interrupt it, and a handler answers.
//
// In every cycle of 1 and 2: ACK_O is 1 exactly one cycle after each request, and
// STALL_O is 0.
`include "tb/core/flash_chip.svh"
`include "tb/core/uart_terminal.svh"
module tb_MemorySystem;
    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    // The bus. The testbench drives it while cpu_on is 0, the arbiter while it is 1
    logic cpu_on = 0;
    logic [31:0] DAT_R;
    logic ACK, STALL;
    logic        CYC = 0, STB = 0, WE = 0, cpu_CYC, cpu_STB, cpu_WE;
    logic [31:0] ADR = 0, DAT_W = 0, cpu_ADR, cpu_DAT_W;
    logic [3:0]  SEL = 0, cpu_SEL;

    logic spi_cs_n, spi_sck_on, spi_sck, spi_mosi, spi_miso;
    SckPin sck_pin (.clk(clk), .on(spi_sck_on), .sck(spi_sck));
    FlashChip chip (.cs_n(spi_cs_n), .sck(spi_sck), .mosi(spi_mosi), .miso(spi_miso));

    // 156 clock cycles per bit, as in MemorySystem
    logic to_pc, from_pc;
    UartTerminal #(.BIT_TIME(180.0)) pc (.rx(to_pc), .tx(from_pc));

    logic timer_interrupt, external_interrupt;
    MemorySystem dut (
        .timer_interrupt(timer_interrupt), .external_interrupt(external_interrupt),
        .uart_rx(from_pc), .uart_tx(to_pc),
        .spi_cs_n(spi_cs_n), .spi_sck_on(spi_sck_on), .spi_mosi(spi_mosi), .spi_miso(spi_miso),
        .clk(clk), .rst(rst),
        .DAT_O(DAT_R), .ACK_O(ACK), .STALL_O(STALL),
        .CYC_I(cpu_on ? cpu_CYC : CYC),   .STB_I(cpu_on ? cpu_STB : STB),
        .WE_I (cpu_on ? cpu_WE  : WE),    .SEL_I(cpu_on ? cpu_SEL : SEL),
        .ADR_I(cpu_on ? cpu_ADR : ADR),   .DAT_I(cpu_on ? cpu_DAT_W : DAT_W)
    );

    int errors = 0, checks = 0;
    task automatic fail(input string msg);
        errors++;
        if (errors <= 10) $display("  FAIL t=%0t: %s", $time, msg);
    endtask

    // ---------------- The testbench as master ----------------
    logic [31:0] model [16384];
    logic        waiting = 0, waiting_read = 0;     // the request of the last cycle
    logic [31:0] waiting_data;

    // One cycle: the answer to the last request, and a new one
    task automatic cycle(input logic c, s, w, input logic [31:0] a, d, input logic [3:0] m);
        CYC = c; STB = s; WE = w; ADR = a; DAT_W = d; SEL = m;
        #2;
        checks++;
        if (ACK !== waiting) fail($sformatf("ACK_O = %b, expected %b", ACK, waiting));
        else if (waiting_read && DAT_R !== waiting_data)
            fail($sformatf("DAT_O = %h, expected %h", DAT_R, waiting_data));
        if (c && s && STALL !== 0) fail($sformatf("STALL_O = %b at address %h, expected 0", STALL, a));
        waiting      = c && s;
        waiting_read = c && s && !w;
        waiting_data = model[a[15:2]];
        if (c && s && w)
            for (int b = 0; b < 4; b++) if (m[b]) model[a[15:2]][8*b +: 8] = d[8*b +: 8];
        @(posedge clk);
        #1;
    endtask

    // An address that belongs to the RAM: its own place, or an empty one
    function automatic logic [31:0] ram_address();
        logic [31:0] a;
        do a = $urandom;
        while (a[26:23] == cpu_pkg::FLASH_BASE || a[26:23] == cpu_pkg::UART_BASE || a[26:23] == cpu_pkg::VGA_BASE
               || a[26:23] == cpu_pkg::TIMER_BASE);
        if ($urandom_range(1)) a[15:6] = 0;             // often the same few words
        return {a[31:2], 2'b00};
    endfunction

    // ---------------- The CPU as master ----------------
    logic ibus_CYC, ibus_STB, ibus_WE, ibus_ACK, ibus_STALL;
    logic dbus_CYC, dbus_STB, dbus_WE, dbus_ACK, dbus_STALL;
    logic [31:0] ibus_ADR, ibus_DAT, dbus_ADR, dbus_DAT_W, dbus_DAT_R;
    logic [3:0] ibus_SEL, dbus_SEL;

    CorePrfV2 core (
        .clk(clk), .rst(rst || !cpu_on),
        .ibus_CYC_O(ibus_CYC), .ibus_STB_O(ibus_STB), .ibus_WE_O(ibus_WE), .ibus_ADR_O(ibus_ADR), .ibus_SEL_O(ibus_SEL),
        .ibus_DAT_I(ibus_DAT), .ibus_ACK_I(ibus_ACK), .ibus_STALL_I(ibus_STALL),
        .dbus_CYC_O(dbus_CYC), .dbus_STB_O(dbus_STB), .dbus_WE_O(dbus_WE), .dbus_ADR_O(dbus_ADR), .dbus_SEL_O(dbus_SEL),
        .dbus_DAT_O(dbus_DAT_W), .dbus_DAT_I(dbus_DAT_R), .dbus_ACK_I(dbus_ACK), .dbus_STALL_I(dbus_STALL),
        .timer_interrupt(timer_interrupt), .external_interrupt(external_interrupt)
    );

    Arbiter arbiter (
        .clk(clk), .rst(rst || !cpu_on),
        .ibus_CYC_I(ibus_CYC), .ibus_STB_I(ibus_STB), .ibus_ADR_I(ibus_ADR),
        .ibus_DAT_O(ibus_DAT), .ibus_ACK_O(ibus_ACK), .ibus_STALL_O(ibus_STALL),
        .dbus_CYC_I(dbus_CYC), .dbus_STB_I(dbus_STB), .dbus_WE_I(dbus_WE), .dbus_ADR_I(dbus_ADR), .dbus_SEL_I(dbus_SEL),
        .dbus_DAT_I(dbus_DAT_W), .dbus_DAT_O(dbus_DAT_R), .dbus_ACK_O(dbus_ACK), .dbus_STALL_O(dbus_STALL),
        .DAT_I(DAT_R), .ACK_I(ACK), .STALL_I(STALL),
        .DAT_O(cpu_DAT_W), .ADR_O(cpu_ADR), .CYC_O(cpu_CYC), .STB_O(cpu_STB), .SEL_O(cpu_SEL), .WE_O(cpu_WE)
    );

    function automatic logic [31:0] op_imm(input int f3, rd, rs1, imm);
        return {12'(imm), 5'(rs1), 3'(f3), 5'(rd), 7'h13};
    endfunction
    function automatic logic [31:0] lx(input int f3, rd, rs1, imm);
        return {12'(imm), 5'(rs1), 3'(f3), 5'(rd), 7'h03};
    endfunction
    function automatic logic [31:0] sx(input int f3, rs2, rs1, imm);
        logic [11:0] i;
        i = 12'(imm);
        return {i[11:5], 5'(rs2), 5'(rs1), 3'(f3), i[4:0], 7'h23};
    endfunction
    function automatic logic [31:0] bne(input int rs1, rs2, offset);
        logic [12:0] o;
        o = 13'(offset * 4);
        return {o[12], o[10:5], 5'(rs2), 5'(rs1), 3'd1, o[4:1], o[11], 7'h63};
    endfunction
    function automatic logic [31:0] beq(input int rs1, rs2, offset);
        return bne(rs1, rs2, offset) & ~32'h0000_1000;
    endfunction
    function automatic logic [31:0] jal(input int rd, offset);
        logic [20:0] o;
        o = 21'(offset * 4);
        return {o[20], o[10:1], o[11], o[19:12], 5'(rd), 7'h6F};
    endfunction

    int at;
    task automatic emit(input logic [31:0] ins);
        dut.spram.mem[at] = ins;
        at++;
    endtask

    // The same for the flash, 1 MB into the chip
    task automatic emit_flash(input logic [31:0] ins);
        for (int b = 0; b < 4; b++) chip.program_bytes[4 * at + b] = ins[8*b +: 8];
        at++;
    endtask

    // The CPU starts in the flash. For a program in the RAM: only a jump to address 0 there
    task automatic start_in_ram();
        for (int i = 0; i < 65536; i++) chip.program_bytes[i] = 8'($urandom);
        at = 0;
        emit_flash({12'd0, 5'd0, 3'd0, 5'd0, 7'h67});
    endtask

    task automatic expect_word(input int addr, input logic [31:0] want, input string what);
        checks++;
        if (dut.spram.mem[addr / 4] !== want)
            fail($sformatf("%s: RAM[%h] = %h, expected %h", what, addr, dut.spram.mem[addr / 4], want));
    endtask

    // One word of the picture. The request stays until STALL is 0, the answer comes one cycle later
    int vga_waits = 0;
    task automatic vga_request(input logic write, input int word, input logic [31:0] data, output logic [31:0] got);
        logic taken;
        CYC = 1; STB = 1; WE = write; SEL = 4'b1111; DAT_W = data;
        ADR = {5'b0, cpu_pkg::VGA_BASE, 23'(4 * word)};
        do begin
            @(negedge clk) taken = !STALL;
            if (!taken) vga_waits++;
            @(posedge clk);
            #1;
        end while (!taken);
        STB = 0;
        @(negedge clk) got = DAT_R;
        checks++;
        if (ACK !== 1) fail("no ACK from the VGA");
        repeat (1 + $urandom_range(2)) @(posedge clk);  // Pauses, or it never meets the screen
        #1 CYC = 0;
    endtask

    // One word of the timer. It takes a request every cycle and answers in the next one
    task automatic timer_request(input logic write, input int word, input logic [31:0] data, output logic [31:0] got);
        CYC = 1; STB = 1; WE = write; SEL = 4'b1111; DAT_W = data;
        ADR = {5'b0, cpu_pkg::TIMER_BASE, 23'(4 * word)};
        @(posedge clk);
        #1 STB = 0;
        @(negedge clk) got = DAT_R;
        checks++;
        if (ACK !== 1) fail("no ACK from the timer");
        @(posedge clk);
        #1 CYC = 0;
    endtask

    int cycles;
    logic [31:0] answer, first;
    string text;
    initial begin
        for (int i = 0; i < 16384; i++) begin
            model[i] = $urandom;
            dut.spram.mem[i] = model[i];
        end
        repeat (3) @(posedge clk);
        #1 rst = 0;

        $display("1. Random reads and writes, 2. with and without CYC and STB");
        for (int i = 0; i < 40000; i++)
            cycle($urandom_range(9) != 0, $urandom_range(3) != 0, 1'($urandom), ram_address(), $urandom, 4'($urandom));
        cycle(0, 0, 0, 0, 0, 0);

        $display("3. A store to another device doesn't change the RAM");
        begin
            logic [3:0] others [4];
            others[0] = cpu_pkg::FLASH_BASE; others[1] = cpu_pkg::UART_BASE; others[2] = cpu_pkg::VGA_BASE;
            others[3] = cpu_pkg::TIMER_BASE;
            for (int d = 0; d < 4; d++) begin
                CYC = 1; STB = 1; WE = 1; SEL = 4'b1111;
                ADR = {5'b0, others[d], 23'h4};
                DAT_W = ~model[1];
                @(posedge clk);
                #1 CYC = 0; STB = 0;
                repeat (3) @(posedge clk);
                #1;
            end
        end
        while (!dut.vga.fb_v_re_0) @(posedge clk);      // The screen has started to read
        #1;
        for (int i = 0; i < 400; i++) vga_request(1, i, 32'(i) * 32'h0123_4567, answer);
        for (int i = 0; i < 400; i++) begin
            vga_request(0, i, 0, answer);
            checks++;
            if (answer !== 32'(i) * 32'h0123_4567) fail($sformatf("VGA word %0d = %h", i, answer));
        end
        checks++;
        if (vga_waits < 50) fail("the screen never made the bus wait");
        for (int i = 0; i < 20; i++) begin
            timer_request(0, 0, 0, first);
            repeat (10 * i) @(posedge clk);
            #1 timer_request(0, 0, 0, answer);
            checks++;
            if (answer - first !== 10 * i + 2) fail($sformatf("the timer counted %0d in %0d cycles", answer - first, 10 * i + 2));
            timer_request(1, 2 + i % 2, 32'(i) * 32'h0765_4321, answer);
            timer_request(0, 2 + i % 2, 0, answer);
            checks++;
            if (answer !== 32'(i) * 32'h0765_4321) fail($sformatf("mtimecmp = %h", answer));
        end
        // The interrupts: the time has come, and a letter has arrived
        timer_request(1, 3, 32'hFFFF_FFFF, answer);
        repeat (2) @(posedge clk);
        #1 checks++;
        if (timer_interrupt !== 0 || external_interrupt !== 0) fail("an interrupt without a reason");
        timer_request(1, 2, 0, answer);
        timer_request(1, 3, 0, answer);
        repeat (2) @(posedge clk);
        #1 checks++;
        if (timer_interrupt !== 1 || external_interrupt !== 0) fail("expected only the timer's interrupt");
        timer_request(1, 3, 32'hFFFF_FFFF, answer);
        pc.send("x");
        repeat (5) @(posedge clk);
        #1 checks++;
        if (timer_interrupt !== 0 || external_interrupt !== 1) fail("expected only the UART's interrupt");
        CYC = 1; STB = 1; WE = 0; ADR = 32'h0400_0008; SEL = 4'hF;   // read the letter
        @(posedge clk); #1 STB = 0;
        repeat (5) @(posedge clk);
        #1 CYC = 0;
        checks++;
        if (external_interrupt !== 0) fail("the UART's interrupt stays after the letter was read");

        for (int i = 0; i < 16384; i++) expect_word(4 * i, model[i], "after tests 1 to 3");

        $display("4. The CPU runs a program from this RAM");
        start_in_ram();
        at = 0;
        emit(op_imm(0, 1, 0, 10));          // 00  x1 = 10
        emit(op_imm(0, 2, 0, 0));           // 04  x2 = 0
        emit(op_imm(0, 3, 0, 'h400));       // 08  x3 = 0x400, the data
        emit({7'd0, 5'd1, 5'd2, 3'd0, 5'd2, 7'h33}); // 0C  loop: x2 += x1
        emit(sx(2, 2, 3, 0));               // 10  store the sum so far
        emit(op_imm(0, 3, 3, 4));           // 14  next word
        emit(op_imm(0, 1, 1, -1));          // 18  x1 -= 1
        emit(bne(1, 0, -4));                // 1C  until x1 = 0
        emit(lx(2, 4, 3, -4));              // 20  x4 = the last sum, 55
        emit(jal(5, 7));                    // 24  call the function at 40
        emit(sx(2, 4, 0, 'h440));           // 28  its result, 110
        emit(sx(0, 4, 0, 'h445));           // 2C  one byte
        emit(sx(1, 4, 0, 'h44A));           // 30  one halfword
        emit(lx(4, 6, 0, 'h445));           // 34  read the byte back
        emit(sx(2, 6, 0, 'h44C));           // 38
        emit(jal(0, 0));                    // 3C  stay here
        emit({7'd0, 5'd4, 5'd4, 3'd0, 5'd4, 7'h33}); // 40  function: x4 = 2 * x4
        emit({12'd0, 5'd5, 3'd0, 5'd0, 7'h67});      // 44  return
        dut.spram.mem['h444 / 4] = 32'h1111_1111;
        dut.spram.mem['h448 / 4] = 32'h2222_2222;
        dut.spram.mem['h44C / 4] = 0;
        cpu_on = 1;
        cycles = 0;
        while (dut.spram.mem['h44C / 4] !== 32'd110 && cycles < 2000) begin
            @(posedge clk);
            #1 cycles++;
        end
        if (cycles == 2000) fail("the program didn't finish in 2000 cycles");
        else $display("   finished after %0d cycles", cycles);
        for (int i = 0; i < 10; i++) expect_word('h400 + 4 * i, (i + 1) * (20 - i) / 2, "sum in the loop");
        expect_word('h440, 110, "function result");
        expect_word('h444, 32'h1111_6E11, "byte store");
        expect_word('h448, 32'h006E_2222, "halfword store");

        $display("5. A boot loader in the flash copies a program to the RAM");
        cpu_on = 0;
        repeat (3) @(posedge clk);
        #1;
        for (int i = 0; i < 65536; i++) chip.program_bytes[i] = 8'($urandom);
        for (int i = 0; i < 16384; i++) dut.spram.mem[i] = $urandom;
        at = 0;                             // The boot loader, at 0x0090_0000: the CPU starts here
        emit_flash({20'h00901, 5'd11, 7'h37});      // 00  x11 = 0x0090_1000, from here
        emit_flash({20'h00001, 5'd12, 7'h37});      // 04  x12 = 0x1000, to here
        emit_flash(op_imm(0, 13, 12, 256));         // 08  x13 = the end: 64 words
        emit_flash(lx(2, 14, 11, 0));               // 0C  loop: read a word
        emit_flash(sx(2, 14, 12, 0));               // 10  write it
        emit_flash(op_imm(0, 11, 11, 4));           // 14
        emit_flash(op_imm(0, 12, 12, 4));           // 18
        emit_flash(bne(12, 13, -4));                // 1C
        emit_flash({20'h00001, 5'd12, 7'h37});      // 20
        emit_flash({12'd0, 5'd12, 3'd0, 5'd0, 7'h67}); // 24  jump to 0x1000, in the RAM

        at = 1024;                          // The program, in the flash at 0x0090_1000
        emit_flash({20'h00880, 5'd15, 7'h37});      // 00  x15 = 0x0088_0000, some data
        emit_flash(lx(4, 16, 15, 'h123));           // 04  one byte
        emit_flash(lx(5, 17, 15, 'h7F2));           // 08  one halfword
        emit_flash(sx(2, 16, 0, 'h500));            // 0C
        emit_flash(sx(2, 17, 0, 'h504));            // 10
        emit_flash(sx(2, 17, 15, 'h7F0));           // 14  a store to the flash does nothing
        emit_flash(op_imm(0, 18, 0, 77));           // 18
        emit_flash(sx(2, 18, 0, 'h508));            // 1C  done
        emit_flash(jal(0, 0));                      // 20  stay here
        dut.spram.mem['h508 / 4] = 0;
        cpu_on = 1;
        cycles = 0;
        while (dut.spram.mem['h508 / 4] !== 32'd77 && cycles < 20000) begin
            @(posedge clk);
            #1 cycles++;
        end
        if (cycles == 20000) fail("the program didn't finish in 20000 cycles");
        else $display("   finished after %0d cycles", cycles);
        for (int i = 0; i < 64; i++) expect_word('h1000 + 4 * i, chip.read_word(24'h10_1000 + 4 * i), "copied");
        expect_word('h500, 32'(chip.read_byte(24'h08_0123)), "byte from the flash");
        expect_word('h504, chip.read_word(24'h08_07F0) >> 16, "halfword from the flash");
        if (chip.complaint != "") fail({"the flash chip complains: ", chip.complaint});

        $display("6. The CPU prints a text and sends back what the PC types");
        cpu_on = 0;
        repeat (3) @(posedge clk);
        #1;
        if (pc.received.size() != 0) fail("the PC got something before the program started");
        text = "Hello from the CPU!\n";
        for (int i = 0; i <= text.len(); i++)        // with a 0 at the end, as in C
            dut.spram.mem['h600 / 4 + i / 4][8 * (i % 4) +: 8] = (i == text.len()) ? 8'd0 : text[i];
        start_in_ram();
        at = 0;
        emit({20'h04000, 5'd1, 7'h37});     // 00  x1 = 0x0400_0000, the UART
        emit(op_imm(0, 2, 0, 'h600));       // 04  x2 = the text
        emit({20'h00010, 5'd5, 7'h37});     // 08  x5 = bit 16: there is room
        emit(lx(4, 3, 2, 0));               // 0C  next: x3 = a letter
        emit(beq(3, 0, 7));                 // 10  a 0: go to 2C
        emit(lx(2, 4, 1, 4));               // 14  wait: x4 = the UART's status
        emit({7'd0, 5'd5, 5'd4, 3'd7, 5'd4, 7'h33}); // 18  x4 &= x5
        emit(beq(4, 0, -2));                // 1C  no room: wait
        emit(sx(0, 3, 1, 12));              // 20  send it, with sb
        emit(op_imm(0, 2, 2, 1));           // 24
        emit(jal(0, -7));                   // 28  next letter
        emit(op_imm(0, 6, 0, 3));           // 2C  x6 = 3 letters from the PC
        emit(lx(2, 3, 1, 8));               // 30  echo: x3 = what arrived
        emit(op_imm(7, 4, 3, 'h100));       // 34  bit 8: nothing
        emit(bne(4, 0, -2));                // 38  try again
        emit(sx(2, 3, 1, 12));              // 3C  send it back, with sw
        emit(op_imm(0, 6, 6, -1));          // 40
        emit(bne(6, 0, -5));                // 44
        emit(op_imm(0, 7, 0, 77));          // 48
        emit(sx(2, 7, 0, 'h508));           // 4C  done
        emit(jal(0, 0));                    // 50  stay here
        dut.spram.mem['h508 / 4] = 0;
        cpu_on = 1;
        cycles = 0;
        while (pc.received.size() < text.len() && cycles < 60000) begin @(posedge clk); #1 cycles++; end
        $display("   printed after %0d cycles", cycles);
        pc.send("a"); pc.send("Z"); pc.send(8'hC3);
        while (pc.received.size() < text.len() + 3 && cycles < 80000) begin @(posedge clk); #1 cycles++; end
        expect_word('h508, 77, "the program finished");
        checks++;
        if (pc.received.size() != text.len() + 3) fail($sformatf("the PC got %0d bytes", pc.received.size()));
        else begin
            for (int i = 0; i < text.len(); i++)
                if (pc.received[i] !== text[i]) fail($sformatf("letter %0d is %h, expected %h", i, pc.received[i], text[i]));
            if (pc.received[text.len()] !== "a" || pc.received[text.len() + 1] !== "Z"
                || pc.received[text.len() + 2] !== 8'hC3) fail("wrong letters came back");
        end
        if (pc.complaint != "") fail({"the PC complains: ", pc.complaint});

        $display("7. The PC and the timer interrupt a loop");
        cpu_on = 0;
        repeat (3) @(posedge clk);
        #1;
        while (pc.received.size() > 0) void'(pc.received.pop_front());
        start_in_ram();
        at = 0;
        emit({20'h04000, 5'd1, 7'h37});     // 00  x1 = 0x0400_0000, the UART
        emit({20'h05800, 5'd8, 7'h37});     // 04  x8 = 0x0580_0000, the timer
        emit(op_imm(0, 9, 0, 0));           // 08  x9 = 0
        emit(op_imm(0, 10, 0, 0));          // 0C  x10 = 0, the letters
        emit(op_imm(0, 5, 0, 'h80));        // 10  csrw mtvec, 0x80
        emit({12'h305, 5'd5, 3'd1, 5'd0, 7'h73}); // 14
        emit(op_imm(0, 5, 0, -1));          // 18  csrw mie, -1
        emit({12'h304, 5'd5, 3'd1, 5'd0, 7'h73}); // 1C
        emit(lx(2, 6, 8, 0));               // 20  the alarm: 1000 cycles from now
        emit(op_imm(0, 6, 6, 1000));        // 24
        emit(sx(2, 6, 8, 8));               // 28
        emit(sx(2, 0, 8, 12));              // 2C
        emit({12'h300, 5'd8, 3'd6, 5'd0, 7'h73}); // 30  csrsi mstatus, 8
        emit(op_imm(0, 9, 9, 1));           // 34  the loop: count in x9 and x11
        emit(op_imm(0, 11, 9, 0));          // 38
        emit(jal(0, -2));                   // 3C
        at = 'h80 / 4;                      // The handler
        emit({12'h342, 5'd0, 3'd2, 5'd3, 7'h73}); // 80  x3 = mcause
        emit(op_imm(7, 3, 3, 8));           // 84  bit 3: 11, the UART. The timer is 7
        emit(beq(3, 0, 6));                 // 88  the timer: go to A0
        emit(lx(2, 3, 1, 8));               // 8C  read the letter
        emit(sx(2, 3, 1, 12));              // 90  send it back
        emit(op_imm(0, 10, 10, 1));         // 94
        emit(sx(2, 10, 0, 'h508));          // 98  how many letters
        emit(32'h3020_0073);                // 9C  mret
        emit(op_imm(0, 3, 0, -1));          // A0  no other alarm
        emit(sx(2, 3, 8, 12));              // A4
        emit(sx(2, 9, 0, 'h50C));           // A8  where the loop was
        emit(32'h3020_0073);                // AC  mret
        dut.spram.mem['h508 / 4] = 0;
        dut.spram.mem['h50C / 4] = 0;
        cpu_on = 1;
        cycles = 0;
        while (dut.spram.mem['h50C / 4] === 0 && cycles < 3000) begin @(posedge clk); #1 cycles++; end
        checks++;
        if (cycles < 1000 || cycles >= 3000) fail($sformatf("the timer's interrupt came after %0d cycles", cycles));
        else $display("   the timer after %0d cycles, the loop was at %0d", cycles, dut.spram.mem['h50C / 4]);
        pc.send("G"); pc.send("o"); pc.send("!");
        while (pc.received.size() < 3 && cycles < 6000) begin @(posedge clk); #1 cycles++; end
        expect_word('h508, 3, "letters in the handler");
        checks++;
        if (pc.received.size() != 3 || pc.received[0] !== "G" || pc.received[1] !== "o" || pc.received[2] !== "!")
            fail("wrong letters came back from the handler");

        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
