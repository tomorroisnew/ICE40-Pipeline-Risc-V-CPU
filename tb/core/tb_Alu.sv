// Self-checking testbench for the shared ALU: combinational, instruction in,
// result out. Covers the 21 instructions the ALU runs.
//
// 1. Every pair of edge values (0, 1, -1, most negative, ...) as operands.
// 2. Random operands and immediates.
//
// Each instruction gets its own PASS/FAIL line, with its first wrong result.
// The expected values are worked out without >>> or $signed, so the same
// mistake can't hide in both the ALU and the test.
module tb_Alu;

    localparam int RANDOM = 2000;
    localparam int EDGES  = 10;
    localparam int OPS    = 21;

    logic [31:0] instruction = '0, pc = '0, rs1_value = '0, rs2_value = '0;
    logic [31:0] result;

    Alu dut (.*);

    typedef enum int {
        ADD, SUB, SLL, SLT, SLTU, XOR, SRL, SRA, OR, AND,
        ADDI, SLTI, SLTIU, XORI, ORI, ANDI, SLLI, SRLI, SRAI,
        LUI, AUIPC
    } op_e;

    int errors = 0, checks = 0, op_errors;

    function automatic logic [31:0] edge_value(input int i);
        case (i)
            0: return 32'h0000_0000;
            1: return 32'h0000_0001;
            2: return 32'hFFFF_FFFF; // -1
            3: return 32'h8000_0000; // most negative
            4: return 32'h7FFF_FFFF; // most positive
            5: return 32'h0000_001F; // shift by 31
            6: return 32'h0000_0020; // 32: shifts must use 5 bits only
            7: return 32'hFFFF_F800; // -2048, smallest immediate
            8: return 32'h0000_07FF; // 2047, largest immediate
            default: return 32'hA5A5_5A5A;
        endcase
    endfunction

    // Builds the instruction. imm: the 12-bit immediate (shifts use the low
    // 5 bits), or the upper 20 bits for lui and auipc. Register numbers don't
    // matter to the ALU, so they are random.
    function automatic logic [31:0] encode(input op_e op, input logic [19:0] imm);
        logic [4:0] rs1, rs2, rd;
        rs1 = 5'($urandom); rs2 = 5'($urandom); rd = 5'($urandom);
        case (op)
            ADD:   return {7'b0000000, rs2, rs1, 3'b000, rd, 7'b0110011};
            SUB:   return {7'b0100000, rs2, rs1, 3'b000, rd, 7'b0110011};
            SLL:   return {7'b0000000, rs2, rs1, 3'b001, rd, 7'b0110011};
            SLT:   return {7'b0000000, rs2, rs1, 3'b010, rd, 7'b0110011};
            SLTU:  return {7'b0000000, rs2, rs1, 3'b011, rd, 7'b0110011};
            XOR:   return {7'b0000000, rs2, rs1, 3'b100, rd, 7'b0110011};
            SRL:   return {7'b0000000, rs2, rs1, 3'b101, rd, 7'b0110011};
            SRA:   return {7'b0100000, rs2, rs1, 3'b101, rd, 7'b0110011};
            OR:    return {7'b0000000, rs2, rs1, 3'b110, rd, 7'b0110011};
            AND:   return {7'b0000000, rs2, rs1, 3'b111, rd, 7'b0110011};
            ADDI:  return {imm[11:0], rs1, 3'b000, rd, 7'b0010011};
            SLTI:  return {imm[11:0], rs1, 3'b010, rd, 7'b0010011};
            SLTIU: return {imm[11:0], rs1, 3'b011, rd, 7'b0010011};
            XORI:  return {imm[11:0], rs1, 3'b100, rd, 7'b0010011};
            ORI:   return {imm[11:0], rs1, 3'b110, rd, 7'b0010011};
            ANDI:  return {imm[11:0], rs1, 3'b111, rd, 7'b0010011};
            SLLI:  return {7'b0000000, imm[4:0], rs1, 3'b001, rd, 7'b0010011};
            SRLI:  return {7'b0000000, imm[4:0], rs1, 3'b101, rd, 7'b0010011};
            SRAI:  return {7'b0100000, imm[4:0], rs1, 3'b101, rd, 7'b0010011};
            LUI:   return {imm, rd, 7'b0110111};
            default: return {imm, rd, 7'b0010111}; // AUIPC
        endcase
    endfunction

    function automatic logic [31:0] expected(input op_e op, input logic [19:0] imm);
        logic [31:0] a, b, mask;
        a = rs1_value;
        b = (op >= ADDI) ? {{20{imm[11]}}, imm[11:0]} : rs2_value;
        mask = ~(32'hFFFF_FFFF >> b[4:0]); // The bits a right shift empties
        case (op)
            ADD, ADDI:   return a + b;
            SUB:         return a - b;
            SLL, SLLI:   return a << b[4:0];
            // Flipping the sign bits turns a signed compare into an unsigned one
            SLT, SLTI:   return 32'((a ^ 32'h8000_0000) < (b ^ 32'h8000_0000));
            SLTU, SLTIU: return 32'(a < b);
            XOR, XORI:   return a ^ b;
            SRL, SRLI:   return a >> b[4:0];
            SRA, SRAI:   return (a >> b[4:0]) | (a[31] ? mask : 32'b0);
            OR, ORI:     return a | b;
            AND, ANDI:   return a & b;
            LUI:         return {imm, 12'b0};
            default:     return pc + {imm, 12'b0}; // AUIPC
        endcase
    endfunction

    task automatic check(input op_e op, input logic [31:0] a, b, input logic [19:0] imm);
        logic [31:0] exp;
        rs1_value   = a;
        rs2_value   = b;
        pc          = {$urandom} & ~32'd3;
        instruction = encode(op, imm);
        #1;
        exp = expected(op, imm);
        checks++;
        if (result !== exp) begin
            if (op_errors == 0)
                $display("FAIL %-5s instruction=%h pc=%h rs1=%h rs2=%h: result=%h, expected %h",
                         op.name(), instruction, pc, a, b, result, exp);
            op_errors++;
            errors++;
        end
    endtask

    initial begin
        op_e op;
        logic [31:0] e;

        for (int o = 0; o < OPS; o++) begin
            op = op_e'(o);
            op_errors = 0;

            for (int i = 0; i < EDGES; i++)
                for (int j = 0; j < EDGES; j++) begin
                    e = edge_value(j);
                    check(op, edge_value(i), e, (op >= LUI) ? e[31:12] : e[19:0]);
                end

            for (int i = 0; i < RANDOM; i++)
                check(op, $urandom, $urandom, 20'($urandom));

            // Equal operands: random values almost never are
            for (int i = 0; i < 50; i++) begin
                e = $urandom;
                check(op, e, e, e[19:0]);
                check(op, {{20{e[11]}}, e[11:0]}, e, e[19:0]);
            end

            if (op_errors == 0) $display("  ok %s", op.name());
            else $display("     %s: %0d wrong", op.name(), op_errors);
        end

        if (errors == 0) $display("PASS: %0d checks", checks);
        else $display("FAIL: %0d of %0d checks wrong", errors, checks);
        $finish;
    end
endmodule
