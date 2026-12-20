module PrfWriteBack (
    input logic clk, rst,
    input logic flush, // From rob: drop the result waiting to be written

    // One result per unit, indexed by execution_units_e. Each is a
    // cpu_pkg::prf_exec_result_t (43 bits), as plain bits because Yosys
    // doesn't support arrays of structs
    input logic [7:0][cpu_pkg::RESULT_BITS-1:0] results,

    // 1 = this unit's result was accepted. Done but not taken: it has to stall.
    // One bit per unit, indexed by execution_units_e
    output logic [7:0] taken,

    // To rob
    output logic wb_done,
    output logic [cpu_pkg::ROB_BITS-1:0] wb_rob_idx,
    output logic wb_flush,

    // To prf for writebacks
    output logic [5:0]  wb_pd,
    output logic [31:0] wb_value
);

    cpu_pkg::prf_exec_result_t candidate, winner, current_result;

    // Execute: pick a winner and tell its unit in the same cycle.
    // A later unit replaces an earlier one, so the highest number wins.
    always_comb begin
        candidate = '0;
        winner    = '0;
        taken     = '0;

        for (int i = 0; i < 8; i++) begin
            candidate = results[i];
            if (candidate.done) begin
                winner   = candidate;
                taken    = '0;
                taken[i] = 1'b1;
            end
        end
    end

    // Save it for the write-back cycle. No winner saves done = 0.
    always_ff @(posedge clk) begin
        if (rst || flush) current_result <= '0;
        else              current_result <= winner;
    end

    // Write-back
    assign wb_done    = current_result.done;
    assign wb_rob_idx = current_result.rob_idx;
    assign wb_flush   = current_result.flush;
    assign wb_pd      = current_result.pd;
    assign wb_value   = current_result.value;
endmodule
