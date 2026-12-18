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
    logic [31:0] a, b; // Operands
    logic [31:0] sum;

    assign opcode = instruction[6:0];
    assign funct3 = instruction[14:12];
    assign funct7 = instruction[31:25];
    assign imm = {{20{instruction[31]}}, instruction[31:20]}; // Sign extend.
    // assign imm_i = {{20{instruction[24]}}, instruction[24:20]}; // Sign extend
    assign imm_u = {instruction[31:12], 12'b0}; // Sign extend

    // Choose the operands first, so every instruction shares the same hardware
    always_comb begin
        a = rs1_value;
        b = imm;

        case (opcode)
            'b0110011: b = rs2_value;
            'b0010111: begin a = pc; b = imm_u; end // Add Upper Imm to PC
            'b0110111: begin a = '0; b = imm_u; end // Load Upper Imm: 0 + imm_u
            endcase
    end

    assign sum = a + b;

    always_comb begin
        result = '0;
        
        case (opcode)
            'b0110011, 'b0010011: case (funct3)
                'b000: if (opcode == 'b0110011 && funct7 == 'b0100000) result = a - b; // only R type have sub
                       else result = sum;
                'b111: result = a & b;
                'b110: result = a | b;
                'b100: result = a ^ b;
                'b001: result = a << b[4:0];
                'b101: case (funct7)
                    'b0000000: result = a >> b[4:0];
                    'b0100000: result = $signed(a) >>> b[4:0];
                    endcase
                'b010: result = $signed(a) < $signed(b);
                'b011: result = a < b;
                endcase

            'b0010111, 'b0110111: result = sum;
            endcase
    end
endmodule
