module MemorySystem (
    input logic clk, rst,

    // To the arbiter of the cpu core,
    output logic [31:0] DAT_O,
    output logic ACK_O,
    output logic STALL_O,

    // From arbiter
    input logic [31:0] DAT_I,
    input logic [31:0] ADR_I,
    input logic CYC_I,
    input logic STB_I,
    input logic [3:0] SEL_I,
    input logic WE_I,

    // To the flash chip
    output logic spi_cs_n,
    output logic spi_sck_on,    // Not the clock: 1 asks for one clock pulse. The pin in Soc makes it
    output logic spi_mosi,
    input logic spi_miso,

    // To the PC, through the board's USB chip
    input logic uart_rx,        // From the PC
    output logic uart_tx,       // To the PC

    // To the monitor, through the VGA Pmod
    output logic vga_hs, vga_vs,
    output logic [3:0] vga_r, vga_g, vga_b,

    // To the CPU: the time has come, and the UART has a letter from the PC
    output logic timer_interrupt, external_interrupt
);
    logic ram_STB, flash_STB, uart_STB, vga_STB, timer_STB;

    logic [31:0] ram_DAT_I, flash_DAT_I, uart_DAT_I, vga_DAT_I, timer_DAT_I;
    logic ram_ACK_I, flash_ACK_I, uart_ACK_I, vga_ACK_I, timer_ACK_I;
    logic ram_STALL_I, flash_STALL_I, uart_STALL_I, vga_STALL_I, timer_STALL_I;

    MemoryDecoder memory_decoder(
        .ADR_I, .STB_I,
        .DAT_O, .ACK_O, .STALL_O,
        .ram_STB, .flash_STB, .uart_STB, .vga_STB, .timer_STB,
        .ram_DAT_I, .flash_DAT_I, .uart_DAT_I, .vga_DAT_I, .timer_DAT_I,
        .ram_ACK_I, .flash_ACK_I, .uart_ACK_I, .vga_ACK_I, .timer_ACK_I,
        .ram_STALL_I, .flash_STALL_I, .uart_STALL_I, .vga_STALL_I, .timer_STALL_I
    );

    Spram spram(
        .CLK_I(clk),
        .DAT_I, .ADR_I, .CYC_I, .SEL_I, .WE_I,
        .STB_I(ram_STB),
        .ACK_O(ram_ACK_I),
        .DAT_O(ram_DAT_I),
        .STALL_O(ram_STALL_I)
    );

    // Reads the flash chip. Written by Dan Gisselquist: github.com/ZipCPU/qspiflash (LGPL v3)
    logic [31:0] flash_raw;
    spixpress #(.OPT_PIPE(1'b1), .OPT_CFG(1'b0)) flash(
        .i_clk(clk), .i_reset(rst),
        .i_wb_cyc(CYC_I), .i_wb_stb(flash_STB), .i_cfg_stb(1'b0), .i_wb_we(WE_I),
        .i_wb_addr({1'b0, ADR_I[22:2]}),    // Counts words. The top bit is 0: the first 8 MB
        .i_wb_data(DAT_I),
        .o_wb_ack(flash_ACK_I),
        .o_wb_data(flash_raw),
        .o_wb_stall(flash_STALL_I),
        .o_spi_cs_n(spi_cs_n), .o_spi_sck(spi_sck_on), .o_spi_mosi(spi_mosi), .i_spi_miso(spi_miso)
    );

    // The first byte arrives on top, but RISC-V wants it at the bottom
    assign flash_DAT_I = {flash_raw[7:0], flash_raw[15:8], flash_raw[23:16], flash_raw[31:24]};

    // Text to and from a PC. Written by Dan Gisselquist: github.com/ZipCPU/wbuart32 (GPL v3).
    // INITIAL_SETUP: clock cycles per bit, 18 MHz / 1 Mbit per second. At most 1023,
    // because the receiver counts with 10 bits.
    // LGFLEN = 2: buffers of 4 bytes. From 16 bytes on they become block RAM, and none is left
    wbuart #(
        .INITIAL_SETUP(31'd18), .LGFLEN(4'd2), .HARDWARE_FLOW_CONTROL_PRESENT(1'b0)
    ) uart(
        .i_clk(clk), .i_reset(rst),
        .i_wb_cyc(CYC_I), .i_wb_stb(uart_STB), .i_wb_we(WE_I),
        .i_wb_addr(ADR_I[3:2]),             // Four registers
        .i_wb_data(DAT_I), .i_wb_sel(SEL_I),
        .o_wb_ack(uart_ACK_I),
        .o_wb_data(uart_DAT_I),
        .o_wb_stall(uart_STALL_I),
        .i_uart_rx(uart_rx), .o_uart_tx(uart_tx),
        .i_cts_n(1'b0), .o_rts_n(),         // No flow control
        .o_uart_rx_int(external_interrupt), // 1 until the buffer is empty
        .o_uart_tx_int(), .o_uart_rxfifo_int(), .o_uart_txfifo_int()
    );

    // The picture on the monitor, with its own 64 KB of memory. Written by Sylvain Munaut:
    // github.com/smunaut/ice40-playground (CERN-OHL-P v2). Its timing needs an 18 MHz clock
    vid_top vga(
        .clk, .rst,
        .ADR_I(ADR_I[16:0]),                // Bit 16: the picture or the status
        .DAT_I, .SEL_I, .WE_I, .CYC_I,
        .STB_I(vga_STB),
        .ACK_O(vga_ACK_I),
        .DAT_O(vga_DAT_I),
        .STALL_O(vga_STALL_I),              // 1 while the screen reads the memory
        .vga_hs, .vga_vs, .vga_r, .vga_g, .vga_b
    );

    // Counts clock cycles
    Timer timer(
        .clk, .rst,
        .ADR_I(ADR_I[3:2]),                 // Four registers
        .DAT_I, .WE_I, .CYC_I,
        .STB_I(timer_STB),
        .ACK_O(timer_ACK_I),
        .DAT_O(timer_DAT_I),
        .STALL_O(timer_STALL_I),
        .interrupt(timer_interrupt)
    );

endmodule