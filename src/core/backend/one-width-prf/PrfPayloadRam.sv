module PrfPayloadRam (
    input logic clk, rst,

    // From dispatcher. When it dispatch, thats when we add an entry here
    input logic we,
    input cpu_pkg::instruction_entry_t wdata,
    input logic [2:0] w_rob_idx,

    // From issue queue. When its about to send to execution unit, it will get the payload it need
    input logic [2:0] r_rob_idx,

    // To the execution units and any other that needs it
    output cpu_pkg::instruction_entry_t payload 
);

    logic [$bits(wdata)-1:0] paylods [8];

    always_ff @( posedge clk ) begin
        if (we) begin
            paylods[w_rob_idx] <= wdata;
        end
   
    end

    always_ff @( negedge clk ) begin
        payload <= paylods[r_rob_idx];
    end
    
endmodule