// 2 buffer size version
module InstructionBufferV2 (
    input logic clk, rst,

    input cpu_pkg::instruction_entry_t instructionA, instructionB,
    input logic instructionA_valid, instructionB_valid,
    output logic stall,

    input logic pop0, pop1,
    input logic flush,
    output cpu_pkg::instruction_entry_t entry0, entry1,
    output logic [2:0] count
);
    // With one entry we need one pop, with two we need both. The fetcher
    // gates its valids with !stall, so stall must be independent of them.
    assign stall = (count == 2 && !pop1) || (count == 1 && !pop0);

    always_ff @(posedge clk) begin
        if (rst || flush) begin
            count <= 0;
        end else if (!stall) begin
            // Empty after pops. Replace both slots together, even when the
            // previous last entry is being consumed on this very edge.
            entry0 <= instructionA;
            entry1 <= instructionB;
            count <= instructionB_valid ? 2 : instructionA_valid ? 1 : 0;
        end else if (pop0) begin
            // One of two was taken. The fetcher holds the next pair.
            entry0 <= entry1;
            count <= 1;
        end
    end
endmodule
