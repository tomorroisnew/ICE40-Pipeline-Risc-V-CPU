module Alu (
    input logic [31:0] instruction, pc, rs1_value, rs2_value,

    output logic [31:0] result
);
    // Reference: https://notes.cs61c.org/content/misc/rv32i-green-card/

    logic [6:0]  opcode;
    logic [2:0]  funct3;
    logic [6:0]  funct7;
    logic [31:0] imm;
    logic [31:0] imm_u;

    assign opcode = instruction[6:0];
    assign funct3 = instruction[14:12];
    assign funct7 = instruction[31:25];
    assign imm = {{20{instruction[31]}}, instruction[31:20]}; // Sign extend.
    // assign imm_i = {{20{instruction[24]}}, instruction[24:20]}; // Sign extend
    assign imm_u = {instruction[31:12], 12'b0}; // Sign extend

    always_comb begin
        result = '0;
        
        case (opcode)
            'b0110011: case (funct7) 
                'b0100000: case (funct3)
                    'b000: result = rs1_value - rs2_value;
                    'b101: result = $signed(rs1_value) >>> rs2_value[4:0];
                    endcase
                
                'b0000000: case (funct3)
                    'b000: result = rs1_value + rs2_value;
                    'b111: result = rs1_value & rs2_value;
                    'b110: result = rs1_value | rs2_value;
                    'b100: result = rs1_value ^ rs2_value;
                    'b001: result = rs1_value << rs2_value[4:0];
                    'b101: result = rs1_value >> rs2_value[4:0];
                    'b010: result = $signed(rs1_value) < $signed(rs2_value);
                    'b011: result = rs1_value < rs2_value;
                    endcase
                endcase

            'b0010011: case (funct3)
                'b000: result = rs1_value + imm;
                'b111: result = rs1_value & imm;
                'b110: result = rs1_value | imm;
                'b100: result = rs1_value ^ imm;
                'b001: result = rs1_value << imm[4:0];
                'b101: case (funct7)
                    'b0000000: result = rs1_value >> imm[4:0];
                    'b0100000: result = $signed(rs1_value) >>> imm[4:0];
                    endcase
                'b010: result = $signed(rs1_value) < $signed (imm);
                'b011: result = rs1_value < imm;
                endcase

            'b0010111: result = pc + imm_u; // Add Upper Imm to PC
            'b0110111: result = imm_u;
            endcase
    end
endmodule
