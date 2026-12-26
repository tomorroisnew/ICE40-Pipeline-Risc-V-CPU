module Decoder (
    // From instruction buffer
    input logic [31:0] instruction,

    // To Dispatcher
    output logic [4:0] rs1, rs2, rd,
    output cpu_pkg::execution_units_e unit,
    output logic write_register
);
    //https://notes.cs61c.org/content/misc/rv32i-green-card/
    logic [6:0] opcode;
    assign opcode = instruction[6:0];
    assign rd = instruction[11:7];
    assign rs1 = instruction[19:15];
    assign rs2 = instruction[24:20];

    always_comb begin
        case (opcode)
            7'b0110011 : begin unit = cpu_pkg::ALU1; write_register = 1'b1; end // Arithmetic
            7'b0010011 : begin unit = cpu_pkg::ALU1; write_register = 1'b1; end // Arithmetic
            7'b0000011 : begin unit = cpu_pkg::LSU; write_register = 1'b1; end // MEMORY reads
            7'b0100011 : begin unit = cpu_pkg::LSU; write_register = 1'b0; end // Memory stores
            7'b1100011 : begin unit = cpu_pkg::BRU; write_register = 1'b0; end // Brances
            7'b1101111 : begin unit = cpu_pkg::BRU; write_register = 1'b1; end // jal
            7'b1100111 : begin unit = cpu_pkg::BRU; write_register = 1'b1; end // jalr
            7'b0010111 : begin unit = cpu_pkg::ALU1; write_register = 1'b1; end // auipc
            7'b0110111 : begin unit = cpu_pkg::ALU1; write_register = 1'b1; end // lui
            7'b1110011 : begin unit = cpu_pkg::CSR; write_register = instruction[14:12] != 3'b000; end // csr
            default: begin unit = cpu_pkg::NONE; write_register = 1'b0; end
        endcase

        if (rd == 5'd0) write_register = 1'b0;
    end

endmodule