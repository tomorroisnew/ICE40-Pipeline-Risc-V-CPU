// The front end, version 2 (fetch waits for each answer, one or more cycles): fetcher (with the branch predictor) and instruction buffer.
// Only connections, and one OR for the fetcher's stall. Its ports are the
// boundary between the front end and any back end (docs/README.md, top level
// interfaces).
module FrontEndV2 (
    input logic clk, rst,

    // Instruction memory: 64-bit blocks. It takes instructionAddress when
    // fetch_request is 1, and answers with fetch_done one or more cycles later
    output logic [31:0] instructionAddress,
    output logic fetch_request,
    input logic [63:0] fetchedInstruction,
    input logic fetch_done,

    // From the back end: it uses the memory this cycle, so fetch waits
    input logic fetch_blocked,

    // From the back end: restart fetch at redirect_pc and empty the buffer
    input logic redirect_valid,
    input logic [31:0] redirect_pc,

    // To the back end: the two oldest instructions, and how many are waiting
    output cpu_pkg::instruction_entry_t entry0, entry1,
    output logic [2:0] count,

    // From the back end: it took entry0 / entry1 this cycle
    input logic pop0, pop1
);

    // Fetcher to buffer
    cpu_pkg::instruction_entry_t instructionA, instructionB;
    logic instructionA_valid, instructionB_valid;
    logic stall;

    InstructionFetcherV2 fetcher (
        .clk(clk),
        .rst(rst),
        .stall(stall || fetch_blocked),
        .fetchedInstruction(fetchedInstruction),
        .read_done(fetch_done),
        .instructionAddress(instructionAddress),
        .fetch_request(fetch_request),
        .redirect_valid(redirect_valid),
        .redirect_pc(redirect_pc),
        .instructionA(instructionA),
        .instructionB(instructionB),
        .instructionA_valid(instructionA_valid),
        .instructionB_valid(instructionB_valid)
    );

    InstructionBufferV2 buffer (
        .clk(clk),
        .rst(rst),
        .flush(redirect_valid),
        .instructionA(instructionA),
        .instructionB(instructionB),
        .instructionA_valid(instructionA_valid),
        .instructionB_valid(instructionB_valid),
        .stall(stall),
        .pop0(pop0),
        .pop1(pop1),
        .entry0(entry0),
        .entry1(entry1),
        .count(count)
    );

endmodule
