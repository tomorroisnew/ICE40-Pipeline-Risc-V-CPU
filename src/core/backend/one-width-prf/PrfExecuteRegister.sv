module PrfExecuteRegister (
    input  logic clk, rst, flush,

    // From the issue queue
    input  logic execute_ready,
    input  cpu_pkg::prf_issue_entry_t execute_payload,

    // To the units, one cycle later
    output logic [7:0] unit_valid,      // one bit per unit, like unit_ready and taken
    output logic [5:0] pd,
    output logic [cpu_pkg::ROB_BITS-1:0] rob_idx
);

    always_ff @(posedge clk) begin
        unit_valid <= '0;
        
        if (execute_ready && !flush && !rst) begin
            unit_valid[execute_payload.unit] <= 1'b1;
        end

        pd      <= execute_payload.pd;
        rob_idx <= execute_payload.rob_idx;
    end
endmodule