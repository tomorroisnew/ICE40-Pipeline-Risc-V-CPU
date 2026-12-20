module PrfPayloadRam (
    input logic clk, rst,

    // From dispatcher. When it dispatch, thats when we add an entry here
    input logic we,
    input cpu_pkg::instruction_entry_t wdata,
    input logic [cpu_pkg::ROB_BITS-1:0] w_rob_idx,

    // From issue queue. When its about to send to execution unit, it will get the payload it need
    input logic [cpu_pkg::ROB_BITS-1:0] r_rob_idx,

    // To the execution units and any other that needs it
    output cpu_pkg::instruction_entry_t payload 
);

    // no_rw_check: a row is written at dispatch and read at issue, at least one
    // cycle later, never on the same edge, so Yosys can skip the bypass logic
    (* no_rw_check *) logic [$bits(wdata)-1:0] paylods [cpu_pkg::ROB_SIZE];

    always_ff @( posedge clk ) begin
        if (we) begin
            paylods[w_rob_idx] <= wdata;
        end
   
    end

    // Read at the end of the issue cycle; payload holds for the whole execute cycle
    always_ff @( posedge clk ) begin
        payload <= paylods[r_rob_idx];
    end
    
endmodule