module PrfResultBus (
    input cpu_pkg::prf_exec_result_t ALU1,
    input cpu_pkg::prf_exec_result_t BRU,
    input cpu_pkg::prf_exec_result_t LSU,

    // 1 = this unit's result was written. Done but not taken: it has to stall.
    // One bit per unit, indexed by execution_units_e
    output logic [7:0] taken,

    // To rob
    output logic wb_done,
    output logic [2:0] wb_rob_idx,
    output logic wb_flush,

    // To prf for writebacks
    output logic [5:0]  wb_pd,
    output logic [31:0] wb_value
);

    always_comb begin
        taken      = '0;
        wb_done    = 1'b0;
        wb_rob_idx = '0;
        wb_flush   = 1'b0;
        wb_pd      = '0;
        wb_value   = '0;

        if (LSU.done) begin
            taken[cpu_pkg::LSU]  = 1'b1;
            wb_done     = LSU.done;
            wb_rob_idx  = LSU.rob_idx;
            wb_flush    = LSU.flush;
            wb_pd       = LSU.pd;
            wb_value    = LSU.value;
        end else if (BRU.done) begin
            taken[cpu_pkg::BRU]  = 1'b1;
            wb_done     = BRU.done;
            wb_rob_idx  = BRU.rob_idx;
            wb_flush    = BRU.flush;
            wb_pd       = BRU.pd;
            wb_value    = BRU.value;
        end else if (ALU1.done) begin
            taken[cpu_pkg::ALU1] = 1'b1;
            wb_done     = ALU1.done;
            wb_rob_idx  = ALU1.rob_idx;
            wb_flush    = ALU1.flush;
            wb_pd       = ALU1.pd;
            wb_value    = ALU1.value;
        end
    end
endmodule