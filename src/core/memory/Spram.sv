module Spram (
    // To wishbone bus
    output logic ACK_O,
    output logic [31:0] DAT_O,
    output logic STALL_O,

    // From wishbone bus
    input logic CLK_I, // Just the clk
    input logic [31:0] DAT_I,
    input logic [15:0] ADR_I, // Only the first 16 bits, since it can only index 64kb.
    input logic CYC_I,
    input logic [3:0] SEL_I, // Mostly 1111 for reads, the lsu handle byte level stuff, writing tho, we use it
    input logic STB_I,
    input logic WE_I
);

    (* ram_style = "huge" *) logic [31:0] mem [16384];
    logic [31:0] saved_data;
    logic saved_ack;
    logic [13:0] row;
    // logic saved_stall; // Probably never needed

    assign row = ADR_I[15:2];

    always_ff @( posedge CLK_I ) begin
        saved_ack <= 0;

        if (CYC_I && STB_I) begin
            if (WE_I) begin
                if (SEL_I[0]) mem[row][7:0] <= DAT_I[7:0];
                if (SEL_I[1]) mem[row][15:8] <= DAT_I[15:8];
                if (SEL_I[2]) mem[row][23:16] <= DAT_I[23:16];
                if (SEL_I[3]) mem[row][31:24] <= DAT_I[31:24];
                saved_ack <= 1;
            end else begin
                saved_data <= mem[row];
                saved_ack <= 1;
            end
        end
    end

    assign ACK_O = saved_ack;
    assign DAT_O = saved_data;
    assign STALL_O = 0;

endmodule