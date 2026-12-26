module PrfBRU (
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
    output logic unit_ready,

    // From rob
    input logic [cpu_pkg::ROB_BITS-1:0] rob_head,

    // Expose to instruction fetcher, 
    //or anything that needs to know the direction on a flush
    output logic redirect_valid, // redirect_pc holds the address of a wrong prediction
    output logic [31:0] redirect_pc
);
    logic [31:0] instruction, pc;
    logic [31:0] next_pc; // Where the program really goes next
    logic [31:0] imm_b, imm_i, imm_j;
    logic [31:0] bru_result;
    logic [6:0]  opcode;
    logic [2:0]  funct3;
    logic [31:0] base, operand; // next_pc = base + operand
    logic branch_taken;
    logic wrong_prediction;
 
    cpu_pkg::prf_exec_result_t computed; // This cycle's result
    cpu_pkg::prf_exec_result_t held;     // A result that wasn't taken

    assign instruction = payload.instruction;
    assign pc          = payload.address;

    //https://notes.cs61c.org/content/misc/rv32i-green-card/#:~:text=1.3-,Control,-%C2%B6
    assign imm_b = {{20{instruction[31]}}, instruction[7], instruction[30:25], instruction[11:8], 1'b0}; // Offset
    assign imm_i = {{20{instruction[31]}}, instruction[31:20]}; // Sign extend.
    assign imm_j = {{12{instruction[31]}}, instruction[19:12], instruction[20], instruction[30:21], 1'b0};
    assign opcode = instruction[6:0];
    assign funct3 = instruction[14:12];

    always_comb begin
        bru_result = 0;
        base = pc;
        operand = 4; // Unless overwriten
        branch_taken = 0;
        case (opcode)
            'b1101111: begin bru_result = pc + 4; operand = imm_j; branch_taken = 1; end
            'b1100111: begin bru_result = pc + 4; base = rdata0; operand = imm_i; branch_taken = 1; end
            'b1100011: case (funct3)
                'b000: if (rdata0 == rdata1) begin operand = imm_b; branch_taken = 1; end
                'b001: if (rdata0 != rdata1) begin operand = imm_b; branch_taken = 1; end
                'b100: if ($signed(rdata0) < $signed(rdata1)) begin operand = imm_b; branch_taken = 1; end
                'b110: if (rdata0 < rdata1) begin operand = imm_b; branch_taken = 1; end
                'b101: if ($signed(rdata0) >= $signed(rdata1)) begin operand = imm_b; branch_taken = 1; end
                'b111: if (rdata0 >= rdata1) begin operand = imm_b; branch_taken = 1; end
            endcase
        endcase

        next_pc = (base + operand) & ~32'd1; // jalr clears bit 0, the others already have it 0
    end

    assign wrong_prediction = branch_taken != payload.pred_taken;

    logic [cpu_pkg::ROB_BITS-1:0] oldest_mispredict;
    logic mispredict_valid;
    assign redirect_valid = mispredict_valid;
    // Store the redirect pc of a wrong prediction. 
    always_ff @( posedge clk ) begin
        if (rst || flush) begin
            redirect_pc <= 0 ;
            oldest_mispredict <= 0;
            mispredict_valid <= 0;
        end else begin
            if (unit_valid[cpu_pkg::BRU] && wrong_prediction && (!mispredict_valid || (rob_idx - rob_head) < (oldest_mispredict - rob_head))) begin
                redirect_pc <= next_pc;
                oldest_mispredict <= rob_idx;
                mispredict_valid <= 1;
            end
        end
    end

    assign computed.done    = unit_valid[cpu_pkg::BRU];
    assign computed.rob_idx = rob_idx;
    assign computed.flush   = wrong_prediction;
    assign computed.pd      = pd;
    assign computed.value   = bru_result;

    // The held result goes first
    assign result     = held.done ? held : computed;
    assign unit_ready = !(result.done && !taken[cpu_pkg::BRU]);

    always_ff @( posedge clk ) begin
        if (rst || flush)     held <= '0;
        else if (!unit_ready) held <= result; // Not taken: keep it
        else                  held <= '0;
    end
endmodule
