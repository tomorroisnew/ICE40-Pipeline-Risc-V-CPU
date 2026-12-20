// The CPU: the front end joined to the one-width-prf back end. Only connections.
module CorePrf (
    input logic clk, rst,

    // Instruction memory: 64-bit blocks, the data comes one cycle later
    output logic [31:0] instructionAddress,
    input logic [63:0] fetchedInstruction
);

    cpu_pkg::instruction_entry_t entry0, entry1;
    logic [2:0] count;
    logic pop0;
    logic redirect_valid;
    logic [31:0] redirect_pc;

    FrontEnd front_end (
        .clk(clk),
        .rst(rst),
        .instructionAddress(instructionAddress),
        .fetchedInstruction(fetchedInstruction),
        .fetch_blocked(1'b0),         // Until the LSU shares the memory
        .redirect_valid(redirect_valid),
        .redirect_pc(redirect_pc),
        .entry0(entry0),
        .entry1(entry1),              // Not used: this back end takes one per cycle
        .count(count),
        .pop0(pop0),
        .pop1(1'b0)
    );

    PrfBackEnd back_end (
        .clk(clk),
        .rst(rst),
        .entry0(entry0),
        .count(count),
        .pop0(pop0),
        .redirect_valid(redirect_valid),
        .redirect_pc(redirect_pc)
    );

endmodule
