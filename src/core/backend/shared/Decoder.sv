module Decoder (
    input logic [31:0] instruction,
    output logic [4:0] rs1, rs2, rd,
    output cpu_pkg::execution_units_e unit,
    output logic write_register
);
endmodule