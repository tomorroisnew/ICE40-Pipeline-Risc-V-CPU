// Runs a compiled program on Soc and shows what it prints through the UART. Not a test:
//
//   make simulate PROGRAM=prog.bin CYCLES=100000
//
// The file goes 1 MB into the flash chip, as iceprog writes it. The CPU starts there.
`include "tb/core/flash_chip.svh"
`include "tb/core/uart_terminal.svh"

// The FPGA's clock pin, as Soc uses it: D_OUT_0 in the first half of the cycle, D_OUT_1 in the second
module SB_IO #(parameter logic [5:0] PIN_TYPE = 0) (
    inout  wire  PACKAGE_PIN,
    input  logic OUTPUT_CLK, CLOCK_ENABLE, OUTPUT_ENABLE, D_OUT_0, D_OUT_1
);
    logic first, second;
    always @(posedge OUTPUT_CLK) first  <= D_OUT_0;
    always @(negedge OUTPUT_CLK) second <= D_OUT_1;
    assign PACKAGE_PIN = OUTPUT_CLK ? first : second;
endmodule

// The PLL, as Soc uses it. Its clock is simply clk: only the number of cycles counts here
module SB_PLL40_PAD #(
    parameter FEEDBACK_PATH = "", PLLOUT_SELECT = "",
    parameter logic [6:0] DIVR = 0, DIVF = 0, DIVQ = 0, FILTER_RANGE = 0
) (
    input  logic PACKAGEPIN, RESETB, BYPASS,
    output logic PLLOUTGLOBAL, LOCK
);
    assign PLLOUTGLOBAL = PACKAGEPIN;
    initial begin
        LOCK = 0;
        repeat (20) @(posedge PACKAGEPIN);
        LOCK = 1;
    end
endmodule

module run_program;
    logic clk = 0, reset = 1;
    always #5 clk = ~clk;

    logic vga_hs, vga_vs;
    logic [3:0] vga_r, vga_g, vga_b;       // Not shown
    logic led, flash_cs_n, flash_mosi, flash_miso, to_pc, from_pc;
    wire  flash_sck;
    FlashChip chip (.cs_n(flash_cs_n), .sck(flash_sck), .mosi(flash_mosi), .miso(flash_miso));
    UartTerminal #(.BIT_TIME(180.0)) pc (.rx(to_pc), .tx(from_pc));     // 18 cycles per bit
    Soc soc (.uart_rx(from_pc), .uart_tx(to_pc), .*);

    string name;
    int file, cycles;
    initial begin
        if (!$value$plusargs("cycles=%d", cycles)) cycles = 100_000;
        if (!$value$plusargs("program=%s", name)) name = "";
        file = $fopen(name, "rb");
        if (file == 0) $fatal(1, "Can't open the program '%s'", name);

        for (int i = 0; i < 65536; i++) chip.program_bytes[i] = 8'hFF;      // An erased chip
        void'($fread(chip.program_bytes, file));
        if ($fgetc(file) != -1) $fatal(1, "The program is bigger than 64 KB");

        repeat (3) @(posedge clk);
        #1 reset = 0;

        repeat (cycles) begin
            @(posedge clk);
            while (pc.received.size() > 0) begin
                $write("%c", pc.received.pop_front());
                $fflush;
            end
        end
        $display("\n--- Stopped after %0d cycles ---", cycles);
        $finish(0);
    end
endmodule
