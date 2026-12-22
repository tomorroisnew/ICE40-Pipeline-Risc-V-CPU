module MemorySystem(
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
    input logic WE_I
);
    logic ram_STB, flash_STB, uart_STB, vga_STB;

    logic [31:0] ram_DAT_I, flash_DAT_I, uart_DAT_I, vga_DAT_I;
    logic ram_ACK_I, flash_ACK_I, uart_ACK_I, vga_ACK_I;
    logic ram_STALL_I, flash_STALL_I, uart_STALL_I, vga_STALL_I;

    MemoryDecoder memory_decoder(
        .ADR_I, .STB_I,
        .DAT_O, .ACK_O, .STALL_O,
        .ram_STB, .flash_STB, .uart_STB, .vga_STB,
        .ram_DAT_I, .flash_DAT_I, .uart_DAT_I, .vga_DAT_I,
        .ram_ACK_I, .flash_ACK_I, .uart_ACK_I, .vga_ACK_I,
        .ram_STALL_I, .flash_STALL_I, .uart_STALL_I, .vga_STALL_I
    );

    Spram spram(
        .CLK_I(clk),
        .DAT_I, .ADR_I, .CYC_I, .SEL_I, .WE_I,
        .STB_I(ram_STB),
        .ACK_O(ram_ACK_I),
        .DAT_O(ram_DAT_I),
        .STALL_O(ram_STALL_I)
    );

    // Not built yet: answer 0 at once
    assign uart_ACK_I   = uart_STB;
    assign uart_DAT_I   = 0;
    assign uart_STALL_I = 0;

    assign vga_ACK_I   = vga_STB;
    assign vga_DAT_I   = 0;
    assign vga_STALL_I = 0;

endmodule