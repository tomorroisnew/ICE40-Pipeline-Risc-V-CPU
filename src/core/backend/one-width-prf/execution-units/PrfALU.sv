module PrfALU (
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

    cpu_pkg::prf_exec_result_t computed; // This cycle's result
    cpu_pkg::prf_exec_result_t held;     // A result that wasn't taken
    logic [31:0] alu_result;

    ALU alu(
        .instruction(payload.instruction),
        .pc(payload.address),
        .rs1_value(rdata0),
        .rs2_value(rdata1),
        .result(alu_result)
    );

    assign computed.done    = unit_valid[cpu_pkg::ALU1];
    assign computed.rob_idx = rob_idx;
    assign computed.flush   = 1'b0; // The ALU never mispredicts
    assign computed.pd      = pd;
    assign computed.value   = alu_result;

    // The held result goes first
    assign result     = held.done ? held : computed;
    assign unit_ready = !(result.done && !taken[cpu_pkg::ALU1]);

    always_ff @(posedge clk) begin
        if (rst || flush)     held <= '0;
        else if (!unit_ready) held <= result; // Not taken: keep it
        else                  held <= '0;
    end
endmodule
