module PrfRegFile (
    input logic clk, rst,

    // To execution units
    input logic [5:0] raddr0, raddr1,
    output logic [31:0] rdata0, rdata1,

    input logic wrenable,
    input logic [5:0] waddr,
    input logic [31:0] wdata
);
    
    // 2 copy since brams can only take one read address
    // no_rw_check: a register is never read on the edge it is written (a woken
    // instruction issues the cycle after), so Yosys can skip the bypass logic
    (* no_rw_check *) logic [31:0] bram0 [40];
    (* no_rw_check *) logic [31:0] bram1 [40];

    // Start every entry at 0. On the FPGA this is baked into the bitstream, so
    // it costs no logic; it is how p0 reads 0.
    initial begin
        for (int i = 0; i < 40; i++) begin
            bram0[i] = 32'b0;
            bram1[i] = 32'b0;
        end
    end

    // p0 is never written, so it keeps its 0
    always_ff @( posedge clk ) begin
        if (wrenable && waddr != 0) begin
            bram0[waddr] <= wdata;
            bram1[waddr] <= wdata;
        end
    end

    // Read at the end of the issue cycle; rdata holds for the whole execute cycle
    always_ff @( posedge clk ) begin
        rdata0 <= bram0[raddr0];
        rdata1 <= bram1[raddr1];
    end

endmodule