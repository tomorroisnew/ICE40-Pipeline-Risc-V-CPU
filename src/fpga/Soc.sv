// The board's top level: the CPU, its memory, the clock and the pins.
//
//   CorePrfV2 ── ibus ──┐
//    (caches)           ├── Arbiter ── bus ── MemorySystem
//             ── dbus ──┘                     (RAM, devices)
module Soc (
    input  logic clk,           // The board's 12 MHz
    input  logic reset,         // The button
    output logic led,

    // The flash chip
    output logic flash_cs_n,
    output wire  flash_sck,     // A wire, because SB_IO drives it
    output logic flash_mosi,
    input  logic flash_miso,

    // The USB chip, for text to and from a PC
    input  logic uart_rx,
    output logic uart_tx,

    // The VGA Pmod
    output logic vga_hs, vga_vs,
    output logic [3:0] vga_r, vga_g, vga_b
);
    // The PLL makes the CPU's clock, 18 MHz, from the board's 12 MHz:
    // 12 * (DIVF + 1) / 2^DIVQ = 36 MHz, and GENCLK_HALF halves it, so both halves of
    // the cycle are equally long. INITIAL_SETUP in MemorySystem and the
    // VGA's timing must match the clock
    logic cpu_clk, locked;
    SB_PLL40_PAD #(
        .FEEDBACK_PATH("SIMPLE"), .PLLOUT_SELECT("GENCLK_HALF"),
        .DIVR(4'd0), .DIVF(7'd47), .DIVQ(3'd4), .FILTER_RANGE(3'd1)
    ) pll (
        .PACKAGEPIN(clk), .PLLOUTGLOBAL(cpu_clk), .LOCK(locked),
        .RESETB(1'b1), .BYPASS(1'b0)
    );

    // Reset until the PLL's clock is stable and the button is released. Two flip-flops,
    // because neither signal follows cpu_clk. The FPGA starts them at 0
    logic [1:0] running = 0;
    logic rst;
    always_ff @(posedge cpu_clk) running <= {running[0], locked && !reset};
    assign rst = !running[1];

    // From the ICache to the arbiter, and the answer
    logic        ibus_CYC, ibus_STB, ibus_ACK, ibus_STALL;
    logic [31:0] ibus_ADR, ibus_DAT;

    // From the DCache to the arbiter, and the answer
    logic        dbus_CYC, dbus_STB, dbus_WE, dbus_ACK, dbus_STALL;
    logic [31:0] dbus_ADR, dbus_DAT_W, dbus_DAT_R;   // W: to memory, R: from memory
    logic [3:0]  dbus_SEL;

    // From the arbiter to the memory, and the answer
    logic        bus_CYC, bus_STB, bus_WE, bus_ACK, bus_STALL;
    logic [31:0] bus_ADR, bus_DAT_W, bus_DAT_R;
    logic [3:0]  bus_SEL;

    // From the timer and the UART to the CPU
    logic        timer_interrupt, external_interrupt;

    // From the flash controller to the clock pin
    logic        spi_sck_on;

    CorePrfV2 core (
        .clk(cpu_clk), .rst(rst),

        .ibus_CYC_O(ibus_CYC), .ibus_STB_O(ibus_STB), .ibus_ADR_O(ibus_ADR),
        .ibus_WE_O(), .ibus_SEL_O(),        // not needed: the ICache only reads whole words
        .ibus_DAT_I(ibus_DAT), .ibus_ACK_I(ibus_ACK), .ibus_STALL_I(ibus_STALL),

        .dbus_CYC_O(dbus_CYC), .dbus_STB_O(dbus_STB), .dbus_ADR_O(dbus_ADR),
        .dbus_WE_O(dbus_WE), .dbus_SEL_O(dbus_SEL), .dbus_DAT_O(dbus_DAT_W),
        .dbus_DAT_I(dbus_DAT_R), .dbus_ACK_I(dbus_ACK), .dbus_STALL_I(dbus_STALL),

        .timer_interrupt(timer_interrupt), .external_interrupt(external_interrupt)
    );

    Arbiter arbiter (
        .clk(cpu_clk), .rst(rst),

        .ibus_CYC_I(ibus_CYC), .ibus_STB_I(ibus_STB), .ibus_ADR_I(ibus_ADR),
        .ibus_DAT_O(ibus_DAT), .ibus_ACK_O(ibus_ACK), .ibus_STALL_O(ibus_STALL),

        .dbus_CYC_I(dbus_CYC), .dbus_STB_I(dbus_STB), .dbus_ADR_I(dbus_ADR),
        .dbus_WE_I(dbus_WE), .dbus_SEL_I(dbus_SEL), .dbus_DAT_I(dbus_DAT_W),
        .dbus_DAT_O(dbus_DAT_R), .dbus_ACK_O(dbus_ACK), .dbus_STALL_O(dbus_STALL),

        .CYC_O(bus_CYC), .STB_O(bus_STB), .ADR_O(bus_ADR),
        .WE_O(bus_WE), .SEL_O(bus_SEL), .DAT_O(bus_DAT_W),
        .DAT_I(bus_DAT_R), .ACK_I(bus_ACK), .STALL_I(bus_STALL)
    );

    MemorySystem memory (
        .clk(cpu_clk), .rst(rst),

        .CYC_I(bus_CYC), .STB_I(bus_STB), .ADR_I(bus_ADR),
        .WE_I(bus_WE), .SEL_I(bus_SEL), .DAT_I(bus_DAT_W),
        .DAT_O(bus_DAT_R), .ACK_O(bus_ACK), .STALL_O(bus_STALL),

        .spi_cs_n(flash_cs_n), .spi_sck_on(spi_sck_on), .spi_mosi(flash_mosi), .spi_miso(flash_miso),
        .uart_rx(uart_rx), .uart_tx(uart_tx),
        .vga_hs(vga_hs), .vga_vs(vga_vs), .vga_r(vga_r), .vga_g(vga_g), .vga_b(vga_b),
        .timer_interrupt(timer_interrupt), .external_interrupt(external_interrupt)
    );

    // The flash's clock runs as fast as cpu_clk, so its pin must change on both edges.
    // A pulse: low in the first half of the cycle, high in the second. No pulse: stays high
    SB_IO #(.PIN_TYPE(6'b0100_01)) sck_pin (
        .PACKAGE_PIN(flash_sck), .OUTPUT_CLK(cpu_clk),
        .CLOCK_ENABLE(1'b1), .OUTPUT_ENABLE(1'b1),
        .D_OUT_0(!spi_sck_on), .D_OUT_1(1'b1)
    );

    // Shows when the CPU uses the memory. A design without outputs does nothing,
    // so Yosys would remove all of it
    assign led = bus_CYC;

endmodule
