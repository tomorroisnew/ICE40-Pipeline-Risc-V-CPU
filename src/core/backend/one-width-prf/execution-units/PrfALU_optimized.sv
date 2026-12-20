// A smaller PrfALU with the same ports and the same results. Instructions share one
// adder (add, sub, compare) and one shifter (left, right, arithmetic), and choose
// what goes into it.
module PrfALU_optimized (
    input logic clk, rst,
    input logic flush, // From rob: drop the held result

    // From PrfRegFile
    input logic [31:0] rdata0, rdata1,

    // From execute register
    input logic [7:0] unit_valid,      // one bit per unit, like unit_ready and taken
    input logic [5:0] pd,
    input logic [cpu_pkg::ROB_BITS-1:0] rob_idx,

    // From payload ram
    input cpu_pkg::instruction_entry_t payload,

    // To write-back
    output cpu_pkg::prf_exec_result_t result,

    // From write-back
    input logic [7:0] taken,

    // To issue queue
    output logic unit_ready
);

    logic [31:0] instruction;
    logic [6:0]  opcode;
    logic [2:0]  funct3;
    logic [31:0] imm, imm_u;
    logic [31:0] a, b; // Operands
    logic is_r, is_i;

    assign instruction = payload.instruction;
    assign opcode = instruction[6:0];
    assign funct3 = instruction[14:12];
    assign imm    = {{20{instruction[31]}}, instruction[31:20]}; // Sign extend
    assign imm_u  = {instruction[31:12], 12'b0};
    assign is_r   = opcode == 7'b0110011;
    assign is_i   = opcode == 7'b0010011;

    always_comb begin
        a = rdata0;
        b = imm;
        case (opcode)
            7'b0110011: b = rdata1;
            7'b0010111: begin a = payload.address; b = imm_u; end // auipc: pc + imm_u
            7'b0110111: begin a = '0; b = imm_u; end              // lui: 0 + imm_u
            default: ;
        endcase
    end

    // The adder. a - b = a + ~b + 1, and a < b is the sign of a - b
    logic subtract, less, less_u;
    logic [32:0] wide; // Bit 32 is the carry
    logic [31:0] sum;

    assign subtract = (is_r && funct3 == 3'b000 && instruction[30])                    // sub
                   || ((is_r || is_i) && (funct3 == 3'b010 || funct3 == 3'b011));     // slt, sltu
    assign wide   = {1'b0, a} + {1'b0, b ^ {32{subtract}}} + 33'(subtract);
    assign sum    = wide[31:0];
    assign less_u = !wide[32];                          // No carry: a is smaller
    assign less   = (a[31] != b[31]) ? a[31] : sum[31]; // Different signs: the negative one is smaller

    // The shifter only shifts right. Left = reverse the bits, shift right, reverse again
    logic [31:0] to_shift, shifted;
    logic fill; // What comes in from the left: the sign for sra, else 0

    always_comb begin
        to_shift = a;
        if (funct3 == 3'b001) for (int i = 0; i < 32; i++) to_shift[i] = a[31 - i];
    end
    assign fill    = funct3 == 3'b101 && instruction[30] && a[31];
    assign shifted = 32'($signed({fill, to_shift}) >>> b[4:0]);

    logic [31:0] value;
    always_comb begin
        value = sum; // add, sub, lui, auipc
        if (is_r || is_i) begin
            case (funct3)
                3'b001: for (int i = 0; i < 32; i++) value[i] = shifted[31 - i];
                3'b010: value = 32'(less);
                3'b011: value = 32'(less_u);
                3'b100: value = a ^ b;
                3'b101: value = shifted;
                3'b110: value = a | b;
                3'b111: value = a & b;
                default: ;
            endcase
        end
    end

    // The rest is the same as in PrfALU
    cpu_pkg::prf_exec_result_t computed; // This cycle's result
    cpu_pkg::prf_exec_result_t held;     // A result that wasn't taken

    assign computed.done    = unit_valid[cpu_pkg::ALU1];
    assign computed.rob_idx = rob_idx;
    assign computed.flush   = 1'b0; // The ALU never mispredicts
    assign computed.pd      = pd;
    assign computed.value   = value;

    // The held result goes first
    assign result     = held.done ? held : computed;
    assign unit_ready = !(result.done && !taken[cpu_pkg::ALU1]);

    always_ff @(posedge clk) begin
        if (rst || flush)     held <= '0;
        else if (!unit_ready) held <= result; // Not taken: keep it
        else                  held <= '0;
    end
endmodule
