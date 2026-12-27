// PrfCSRV2 with interrupts from the timer and the UART, and smaller: every register is written
// with the same new_value.
//
// interrupt tells PrfInterrupt to put an interrupt in the place of the next instruction: a SYSTEM
// instruction with pred_taken = 1. It arrives here when it is the oldest. An older instruction may
// have turned the interrupts off in the meantime, so this unit looks again: then nothing changes,
// and the CPU only restarts at the same address, where the replaced instruction is.
module PrfCSRV3 (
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

    // From the devices: 1 as long as they want something
    input logic timer_interrupt, external_interrupt,

    // To PrfInterrupt: an interrupt is waiting, and the program allows it
    output logic interrupt,

    // Where an ecall, an mret or an interrupt jumps to. Valid in the cycle of its flush
    output logic redirect_valid,
    output logic [31:0] redirect_pc
);

    cpu_pkg::prf_exec_result_t computed; // This cycle's result

    logic [2:0] funct3;
    logic is_ecall, is_mret, is_interrupt;
    logic allowed; // An interrupt may happen now

    // CSR REGS;
    logic [11:0] csr_reg;
    logic [31:0] csr_reg_val; // The old value
    logic [31:0] other_value; // rs1, or the 5-bit number
    logic [31:0] new_value;
    logic [31:0] mscratch;
    logic [31:2] mtvec, mepc;
    logic        cause_interrupt;
    logic [3:0]  cause_code;
    logic        mstatus_mie;
    logic        mstatus_mpie;
    logic        mie_mtie, mie_meie; // Which interrupts the program allows: timer, external

    assign funct3 = payload.instruction[14:12];
    assign other_value = funct3[2] ? {27'b0, payload.instruction[19:15]} : rdata0;
    assign csr_reg = payload.instruction[31:20];

    // funct3 = 0 isn't a CSR instruction. The field of the CSR's number says which one it is
    assign is_interrupt = payload.pred_taken; // The rest of its bits mean nothing
    assign is_ecall = !is_interrupt && funct3 == 3'b000 && csr_reg == 12'h000;
    assign is_mret  = !is_interrupt && funct3 == 3'b000 && csr_reg == 12'h302;

    assign computed.done    = unit_valid[cpu_pkg::CSR];
    assign computed.rob_idx = rob_idx;
    assign computed.flush   = is_ecall || is_mret || is_interrupt; // The instructions behind it are the wrong ones
    assign computed.pd      = pd;

    // One cycle later, to cut a long path. After a jump to the handler it is 0 before the
    // next instruction arrives
    assign allowed = mstatus_mie && ((mie_mtie && timer_interrupt) || (mie_meie && external_interrupt));
    always_ff @( posedge clk ) begin
        if (rst) interrupt <= 1'b0;
        else     interrupt <= allowed;
    end

    // CSR REGISTER READ
    always_comb begin
        csr_reg_val = 32'b0;
        case (csr_reg)
            12'h340: csr_reg_val = mscratch;
            12'h305: csr_reg_val = {mtvec, 2'b00};
            12'h341: csr_reg_val = {mepc, 2'b00};
            12'h342: csr_reg_val = {cause_interrupt, 27'b0, cause_code};
            12'h300: csr_reg_val = {19'b0, 2'b11, 3'b0, mstatus_mpie, 3'b0, mstatus_mie, 3'b0};
            12'h304: csr_reg_val = {20'b0, mie_meie, 3'b0, mie_mtie, 7'b0};
            12'h344: csr_reg_val = {20'b0, external_interrupt, 3'b0, timer_interrupt, 7'b0}; // mip, read only
        endcase
    end

    assign computed.value = csr_reg_val;

    // What a CSR instruction writes
    always_comb begin
        case (funct3[1:0])
            2'b10:   new_value = csr_reg_val | other_value;  // Set bits
            2'b11:   new_value = csr_reg_val & ~other_value; // Clear bits
            default: new_value = other_value;
        endcase
    end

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
            mie_mtie <= '0;
            mie_meie <= '0;
        end else if (unit_valid[cpu_pkg::CSR]) begin
            if (is_ecall || (is_interrupt && allowed)) begin
                // ecall: its own address, so the OS adds 4. Interrupt: the instruction that
                // didn't run, so it doesn't
                mepc <= payload.address[31:2];
                cause_interrupt <= is_interrupt;
                if (is_interrupt && !(mie_meie && external_interrupt)) cause_code <= 4'd7; // Timer
                else cause_code <= 4'd11;  // External goes first. Also the number of ecall
                mstatus_mpie <= mstatus_mie;
                mstatus_mie <= 1'b0;       // No interrupts in the handler
            end else if (is_mret) begin
                mstatus_mie <= mstatus_mpie;
                mstatus_mpie <= 1'b1;
            end else if (!is_interrupt && funct3[1:0] != 2'b00) begin
                case (csr_reg)
                    12'h340: mscratch <= new_value;
                    12'h305: mtvec <= new_value[31:2];
                    12'h341: mepc <= new_value[31:2];
                    12'h342: begin
                        cause_interrupt <= new_value[31];
                        cause_code <= new_value[3:0];
                    end
                    12'h300: begin
                        mstatus_mie <= new_value[3];
                        mstatus_mpie <= new_value[7];
                    end
                    12'h304: begin
                        mie_mtie <= new_value[7];
                        mie_meie <= new_value[11];
                    end
                endcase
            end
        end
    end

    // The flush comes when the instruction commits. Keep the address until then
    always_ff @( posedge clk ) begin
        if (rst || flush) begin
            redirect_valid <= 1'b0;
            redirect_pc    <= '0;
        end else if (unit_valid[cpu_pkg::CSR] && computed.flush) begin
            redirect_valid <= 1'b1;
            if (is_interrupt && !allowed) redirect_pc <= payload.address; // Not anymore: run the real one
            else if (is_mret)             redirect_pc <= {mepc, 2'b00};
            else                          redirect_pc <= {mtvec, 2'b00};
        end
    end

    // No held register: a CSR instruction only runs when it is the oldest. The LSU is the
    // only unit that goes first in write-back, and it also runs only the oldest one, so
    // they never finish together and this result is always taken
    assign result     = computed;
    assign unit_ready = 1'b1;
endmodule
