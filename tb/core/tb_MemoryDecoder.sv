// Self-checking testbench for MemoryDecoder: it gives STB to one device, picked by
// address bits [26:23], and brings the answers back. The numbers come from cpu_pkg, so a device can move without
// changing this testbench.
//
// 1. ADR_I is wide enough to contain bit 26.
// 2. The map in cpu_pkg: RAM is at 0, no two devices share a place, and the UART,
//    the VGA and the timer are uncached.
// 3. All 16 places, at the first, the last and some random addresses: the right device
//    gets STB and nobody else. An empty place goes to the RAM, so it gets an answer.
// 4. Without STB_I nobody gets STB.
// 5. Random requests.
// 6. The answer comes from the addressed device, also when STB_I is 0 again: an ACK
//    arrives in a later cycle than its request. The caches keep the address on the same
//    device until their last ACK.
// 7. STALL_O comes from the addressed device.
module tb_MemoryDecoder;
    logic [31:0] ADR = 0;
    logic STB = 0;
    logic ram_STB, flash_STB, uart_STB, vga_STB, timer_STB;
    logic [31:0] DAT_O;
    logic ACK_O, STALL_O;

    // What the devices send. 4: RAM, 3: flash, 2: UART, 1: VGA, 0: timer
    logic [31:0] DAT [5];
    logic [4:0]  ACK = 0, STALL = 0;
    initial for (int i = 0; i < 5; i++) DAT[i] = 0;

    MemoryDecoder dut (
        .ADR_I(ADR[26:0]), .STB_I(STB),
        .ram_STB(ram_STB), .flash_STB(flash_STB), .uart_STB(uart_STB), .vga_STB(vga_STB), .timer_STB(timer_STB),
        .DAT_O(DAT_O), .ACK_O(ACK_O), .STALL_O(STALL_O),
        .ram_DAT_I(DAT[4]), .flash_DAT_I(DAT[3]), .uart_DAT_I(DAT[2]), .vga_DAT_I(DAT[1]), .timer_DAT_I(DAT[0]),
        .ram_ACK_I(ACK[4]), .flash_ACK_I(ACK[3]), .uart_ACK_I(ACK[2]), .vga_ACK_I(ACK[1]), .timer_ACK_I(ACK[0]),
        .ram_STALL_I(STALL[4]), .flash_STALL_I(STALL[3]), .uart_STALL_I(STALL[2]), .vga_STALL_I(STALL[1]), .timer_STALL_I(STALL[0])
    );

    int errors = 0, checks = 0;
    task automatic fail(input string msg);
        errors++;
        if (errors <= 10) $display("  FAIL: %s", msg);
    endtask

    // Who should get STB: {ram, flash, uart, vga, timer}
    function automatic logic [4:0] expected(input logic [31:0] addr, input logic stb);
        if (!stb)                                        return 5'b00000;
        else if (addr[26:23] == cpu_pkg::FLASH_BASE)     return 5'b01000;
        else if (addr[26:23] == cpu_pkg::UART_BASE)      return 5'b00100;
        else if (addr[26:23] == cpu_pkg::VGA_BASE)       return 5'b00010;
        else if (addr[26:23] == cpu_pkg::TIMER_BASE)     return 5'b00001;
        else                                             return 5'b10000;
    endfunction

    task automatic check(input logic [31:0] addr, input logic stb);
        ADR = addr;
        STB = stb;
        #1;
        checks++;
        if ({ram_STB, flash_STB, uart_STB, vga_STB, timer_STB} !== expected(addr, stb))
            fail($sformatf("address %h, STB_I = %b: {ram, flash, uart, vga, timer} = %b, expected %b",
                           addr, stb, {ram_STB, flash_STB, uart_STB, vga_STB, timer_STB}, expected(addr, stb)));
    endtask

    // The addressed device sends an ACK, or nobody does
    task automatic answer(input logic [31:0] addr, input logic stb, input logic ack);
        automatic logic [4:0] who = expected(addr, 1);
        automatic logic [31:0] want;
        ADR = addr;
        STB = stb;
        ACK = ack ? who : 5'b0;
        for (int i = 0; i < 5; i++) begin
            DAT[i] = $urandom;
            if (who[i]) want = DAT[i];
        end
        #1;
        checks++;
        if (ACK_O !== ack)
            fail($sformatf("address %h, STB_I = %b, ACK of {ram, flash, uart, vga, timer} = %b: ACK_O = %b, expected %b",
                           addr, stb, ACK, ACK_O, ack));
        else if (ack && DAT_O !== want)
            fail($sformatf("address %h, STB_I = %b: DAT_O isn't from the addressed device", addr, stb));
        ACK = 0;
    endtask

    task automatic stall(input logic [31:0] addr, input logic [4:0] stalls);
        ADR   = addr;
        STB   = 1;
        STALL = stalls;
        #1;
        checks++;
        if (STALL_O !== |(stalls & expected(addr, 1)))
            fail($sformatf("address %h, STALL of {ram, flash, uart, vga, timer} = %b: STALL_O = %b, expected %b",
                           addr, stalls, STALL_O, |(stalls & expected(addr, 1))));
        STALL = 0;
    endtask

    logic [3:0] places [5];
    initial begin
        // 1.
        if ($bits(dut.ADR_I) < 27)
            fail($sformatf("ADR_I has %0d bits, so bit 26 is missing: it must be [26:0]", $bits(dut.ADR_I)));

        // 2.
        places[0] = cpu_pkg::RAM_BASE;
        places[1] = cpu_pkg::FLASH_BASE;
        places[2] = cpu_pkg::UART_BASE;
        places[3] = cpu_pkg::VGA_BASE;
        places[4] = cpu_pkg::TIMER_BASE;
        if (places[0] != 0) fail("RAM_BASE must be 0: the CPU starts at address 0");
        for (int i = 0; i < 5; i++)
            for (int j = i + 1; j < 5; j++)
                if (places[i] == places[j]) fail($sformatf("two devices in cpu_pkg have the same place, %b", places[i]));
        if (!places[2][3]) fail("UART_BASE is on the cached side");
        if (!places[3][3]) fail("VGA_BASE is on the cached side");
        if (!places[4][3]) fail("TIMER_BASE is on the cached side");

        // 3. and 4.
        for (int place = 0; place < 16; place++) begin
            check({5'b0, 4'(place), 23'h0}, 1);
            check({5'b0, 4'(place), 23'h7F_FFFF}, 1);
            for (int i = 0; i < 100; i++) check({5'($urandom), 4'(place), 23'($urandom)}, 1);
            for (int i = 0; i < 100; i++) check({5'($urandom), 4'(place), 23'($urandom)}, 0);
        end

        // 5.
        for (int i = 0; i < 20000; i++) check($urandom, 1'($urandom));

        // 6. First the usual case: the request is over when its answer arrives
        for (int place = 0; place < 16; place++) answer({5'b0, 4'(place), 23'h4}, 0, 1);
        for (int i = 0; i < 10000; i++) answer($urandom, 1'($urandom), 1'($urandom));

        // 7.
        for (int place = 0; place < 16; place++)
            for (int s = 0; s < 32; s++) stall({5'($urandom), 4'(place), 23'($urandom)}, 5'(s));

        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
