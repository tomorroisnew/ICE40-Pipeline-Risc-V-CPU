module MemoryDecoder (
    // To slaves
    // input logic [31:0] DAT_O,
    // input logic ACK_O,
    // input logic STALL_O,

    // From masters, probably just the Arbitetr
    input logic [26:0] ADR_I, // Only the first 16 bits, since it can only index 64kb.
    input logic STB_I,
    
    // To masters
    output logic [31:0] DAT_O,
    output logic ACK_O,
    output logic STALL_O,

    // To Slaves
    output logic ram_STB, flash_STB, uart_STB, vga_STB, timer_STB,

    // From slaves
    input logic [31:0] ram_DAT_I, flash_DAT_I, uart_DAT_I, vga_DAT_I, timer_DAT_I,
    input logic ram_ACK_I, flash_ACK_I, uart_ACK_I, vga_ACK_I, timer_ACK_I,
    input logic ram_STALL_I, flash_STALL_I, uart_STALL_I, vga_STALL_I, timer_STALL_I
);
    
    logic [3:0] base; 
    assign base = ADR_I[26:23];

    always_comb begin
        ram_STB = 0; flash_STB = 0; uart_STB = 0; vga_STB = 0; timer_STB = 0;
        DAT_O = '0;
        ACK_O = 0;
        STALL_O = 0;

        // if (STB_I) begin
        case (base)
            cpu_pkg::RAM_BASE: begin
                ram_STB = STB_I;
                DAT_O = ram_DAT_I;
                ACK_O = ram_ACK_I;
                STALL_O = ram_STALL_I;
            end
            cpu_pkg::FLASH_BASE: begin
                flash_STB = STB_I;
                DAT_O = flash_DAT_I;
                ACK_O = flash_ACK_I;
                STALL_O = flash_STALL_I;
            end 
            cpu_pkg::UART_BASE: begin
                uart_STB = STB_I;
                DAT_O = uart_DAT_I;
                ACK_O = uart_ACK_I;
                STALL_O = uart_STALL_I;
            end 
            cpu_pkg::VGA_BASE: begin
                vga_STB = STB_I;
                DAT_O = vga_DAT_I;
                ACK_O = vga_ACK_I;
                STALL_O = vga_STALL_I;
            end 
            cpu_pkg::TIMER_BASE: begin
                timer_STB = STB_I;
                DAT_O = timer_DAT_I;
                ACK_O = timer_ACK_I;
                STALL_O = timer_STALL_I;
            end 
            default: begin
                ram_STB = STB_I;
                DAT_O = ram_DAT_I;
                ACK_O = ram_ACK_I;
                STALL_O = ram_STALL_I;
            end
        endcase
        // end
    end

endmodule