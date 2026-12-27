// The RISC-V machine timer: mtime counts clock cycles, and interrupt is 1 once it reaches mtimecmp
module Timer (
    input logic clk, rst,

    // From wishbone bus
    input logic [3:2] ADR_I,    // Which of the four words
    input logic [31:0] DAT_I,
    input logic CYC_I,
    input logic STB_I,
    input logic WE_I,

    // To wishbone bus
    output logic [31:0] DAT_O,
    output logic ACK_O,
    output logic STALL_O,

    // To the CPU
    output logic interrupt
);
    logic [63:0] mtime;
    logic [63:0] mtimecmp;

    always_ff @( posedge clk ) begin
        if (rst) begin
            mtime     <= '0;
            mtimecmp  <= '1;            // As late as possible: no interrupt until a program wants one
            interrupt <= 1'b0;
            ACK_O     <= 1'b0;
        end else begin
            mtime     <= mtime + 1;
            interrupt <= mtime >= mtimecmp;
            ACK_O     <= CYC_I && STB_I;

            if (CYC_I && STB_I && WE_I) begin
                if (ADR_I == 2'd2) mtimecmp[31:0]  <= DAT_I;
                if (ADR_I == 2'd3) mtimecmp[63:32] <= DAT_I;
            end
        end

        case (ADR_I)
            2'd0: DAT_O <= mtime[31:0];
            2'd1: DAT_O <= mtime[63:32];
            2'd2: DAT_O <= mtimecmp[31:0];
            2'd3: DAT_O <= mtimecmp[63:32];
        endcase
    end

    assign STALL_O = 1'b0;
endmodule
