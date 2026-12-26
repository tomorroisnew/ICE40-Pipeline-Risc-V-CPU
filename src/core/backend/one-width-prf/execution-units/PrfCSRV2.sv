// PrfCSR with ecall and mret: both change registers, flush, and jump
module PrfCSRV2 (
    input logic clk, rst,
    input logic flush, // From rob: drop the saved redirect_pc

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

    // Where an ecall or mret jumps to. Valid in the cycle of its flush
    output logic redirect_valid,
    output logic [31:0] redirect_pc
);

    cpu_pkg::prf_exec_result_t computed; // This cycle's result

    logic [2:0] funct3;
    logic [31:0] other_value;
    logic is_ecall, is_mret;

    // CSR REGS;
    logic [11:0] csr_reg;
    logic [31:0] csr_reg_val;
    logic [31:0] mscratch;
    logic [31:2] mtvec, mepc;     
    logic        cause_interrupt; 
    logic [3:0]  cause_code;      
    logic        mstatus_mie;     
    logic        mstatus_mpie;    

    assign funct3 = payload.instruction[14:12];
    assign other_value = funct3[2] ? {27'b0, payload.instruction[19:15]} : rdata0;
    assign csr_reg = payload.instruction[31:20];

    // funct3 = 0 isn't a CSR instruction. The field of the CSR's number says which one it is
    assign is_ecall = funct3 == 3'b000 && csr_reg == 12'h000;
    assign is_mret  = funct3 == 3'b000 && csr_reg == 12'h302;

    assign computed.done    = unit_valid[cpu_pkg::CSR];
    assign computed.rob_idx = rob_idx;
    assign computed.flush   = is_ecall || is_mret; // The instructions behind it are the wrong ones
    assign computed.pd      = pd;

    // CSR REGISTER READ
    always_comb begin
        csr_reg_val = 32'b0;
        case (csr_reg)
            12'h340: csr_reg_val = mscratch;
            12'h305: csr_reg_val = {mtvec, 2'b00};
            12'h341: csr_reg_val = {mepc, 2'b00};
            12'h342: csr_reg_val = {cause_interrupt, 27'b0, cause_code};
            12'h300: csr_reg_val = {19'b0, 2'b11, 3'b0, mstatus_mpie, 3'b0, mstatus_mie, 3'b0};
        endcase
    end

    assign computed.value = csr_reg_val;

    // Write logics
    always_ff @( posedge clk ) begin
        if (rst) begin
            mscratch <= '0;
            mtvec <= '0;
            mepc <= '0;
            cause_interrupt <= '0;
            cause_code <= '0;
            mstatus_mie <= '0;
            mstatus_mpie <= '0;
        end else if (unit_valid[cpu_pkg::CSR]) begin
            if (is_ecall) begin
                mepc <= payload.address[31:2]; // The ecall itself: the OS adds 4
                cause_interrupt <= 1'b0;
                cause_code <= 4'd11;           // ecall from machine mode
                mstatus_mpie <= mstatus_mie;
                mstatus_mie <= 1'b0;           // No interrupts in the handler
            end else if (is_mret) begin
                mstatus_mie <= mstatus_mpie;
                mstatus_mpie <= 1'b1;
            end else if (funct3[1:0] == 2'b01) begin
                case (csr_reg)
                    12'h340: mscratch <= other_value;
                    12'h305: mtvec <= other_value[31:2];
                    12'h341: mepc <= other_value[31:2];
                    12'h342: begin
                        cause_interrupt <= other_value[31];
                        cause_code <= other_value[3:0];
                    end
                    12'h300: begin
                        mstatus_mie <= other_value[3];
                        mstatus_mpie <= other_value[7];
                    end
                endcase
            end else if(funct3[1:0] == 2'b10) begin
                case (csr_reg)
                    12'h340: mscratch <= csr_reg_val | other_value;
                    12'h305: mtvec <= csr_reg_val[31:2] | other_value[31:2];
                    12'h341: mepc <= csr_reg_val[31:2] | other_value[31:2];
                    12'h342: begin
                        cause_interrupt <= csr_reg_val[31] | other_value[31];
                        cause_code <= csr_reg_val[3:0] | other_value[3:0];
                    end
                    12'h300: begin
                        mstatus_mie <= csr_reg_val[3] | other_value[3];
                        mstatus_mpie <= csr_reg_val[7] | other_value[7];
                    end
                endcase
            end else if(funct3[1:0] == 2'b11) begin
                case (csr_reg)
                    12'h340: mscratch <= csr_reg_val & ~other_value;
                    12'h305: mtvec <= csr_reg_val[31:2] & ~other_value[31:2];
                    12'h341: mepc <= csr_reg_val[31:2] & ~other_value[31:2];
                    12'h342: begin
                        cause_interrupt <= csr_reg_val[31] & ~other_value[31];
                        cause_code <= csr_reg_val[3:0] & ~other_value[3:0];
                    end
                    12'h300: begin
                        mstatus_mie <= csr_reg_val[3] & ~other_value[3];
                        mstatus_mpie <= csr_reg_val[7] & ~other_value[7];
                    end
                endcase
            end
        end
    end

    // The flush comes one cycle later, when the instruction commits. Keep the address until then
    always_ff @( posedge clk ) begin
        if (rst || flush) begin
            redirect_valid <= 1'b0;
            redirect_pc    <= '0;
        end else if (unit_valid[cpu_pkg::CSR] && (is_ecall || is_mret)) begin
            redirect_valid <= 1'b1;
            redirect_pc    <= is_ecall ? {mtvec, 2'b00} : {mepc, 2'b00};
        end
    end

    // No held register: a CSR instruction only runs when it is the oldest. The LSU is the
    // only unit that goes first in write-back, and it also runs only the oldest one, so
    // they never finish together and this result is always taken
    assign result     = computed;
    assign unit_ready = 1'b1;
endmodule
