// For testbenches: a simulated flash chip and the pin that makes its clock.
// Use it with `include "tb/core/flash_chip.svh"

// A W25Q128JV that knows one command: 03h, read. It is stricter than the real chip:
// anything else on its pins sets `complaint`.
module FlashChip #(
    parameter real OUTPUT_DELAY = 1.0       // From the falling edge of sck to the next bit on miso
) (
    input  logic cs_n, sck, mosi,
    output logic miso
);
    // 64 KB for a program, 1 MB into the chip. All other bytes are made from their address
    logic [7:0] program_bytes [65536];

    function automatic logic [7:0] read_byte(input logic [23:0] address);
        if (address[23:16] == 8'h10) return program_bytes[address[15:0]];
        return address[7:0] ^ {address[12:8], address[15:13]} ^ (address[23:16] * 8'd29) ^ 8'h5A;
    endfunction

    function automatic logic [31:0] read_word(input logic [23:0] address);
        return {read_byte(address + 24'd3), read_byte(address + 24'd2),
                read_byte(address + 24'd1), read_byte(address)};
    endfunction

    string complaint = "";
    int commands = 0;                       // How many commands it got

    int bits;                               // Received since cs_n went low
    logic [31:0] command;
    logic [23:0] address;
    logic [2:0] out_bit;                    // The next bit to send
    initial miso = 1'bz;

    always @(negedge cs_n) begin
        bits = 0;
        commands++;
        if (sck !== 1) complaint = "sck must be 1 when cs_n falls";
    end

    // Take a bit
    always @(posedge sck) if (cs_n === 0) begin
        if (mosi === 1'bx || mosi === 1'bz) complaint = "mosi is unknown";
        if (bits < 32) command = {command[30:0], mosi};
        bits++;
        if (bits == 8 && command[7:0] !== 8'h03)
            complaint = $sformatf("command %h instead of 03", command[7:0]);
        if (bits == 32) begin
            address = command[23:0];
            out_bit = 7;
        end
    end

    // Send a bit, highest first. After 8 bits comes the next byte
    logic [7:0] sending;
    always @(negedge sck) if (cs_n === 0 && bits >= 32) begin
        sending = read_byte(address);
        miso <= #(OUTPUT_DELAY) sending[out_bit];
        if (out_bit == 0) address++;
        out_bit--;
    end

    always @(posedge cs_n) begin
        miso <= #(OUTPUT_DELAY) 1'bz;
        if (commands > 0 && bits < 32) complaint = "cs_n rose in the middle of a command";
    end
endmodule

// Soc's clock pin, an SB_IO: if `on` is 1 at a clock edge, one pulse in the next cycle.
// Low in the first half, high in the second
module SckPin (input logic clk, on, output logic sck);
    initial sck = 1;
    always @(posedge clk) sck <= !on;
    always @(negedge clk) sck <= 1;
endmodule
