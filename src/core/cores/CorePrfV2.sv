// The CPU, version 2: FrontEndV2 (fetch waits for each answer, one or more
// cycles) joined to the one-width-prf back end. Only connections.
module CorePrfV2 (
    input logic clk, rst,

    // Instruction memory: 64-bit blocks. It takes instructionAddress when
    // fetch_request is 1, and answers with fetch_done one or more cycles later
    output logic [31:0] instructionAddress,
    output logic fetch_request,
    input logic [63:0] fetchedInstruction,
    input logic fetch_done,

    // Data memory. While fetch_blocked = 1 the memory must serve this request
    // instead of instructionAddress
    output logic fetch_blocked,
    output logic [31:0] mem_address,
    output logic [31:0] data_write,
    output logic write_enable,        // 1: store, 0: load
    output logic [3:0] maskwren,      // bytes to write
    input logic [63:0] data_read,     // the 8-byte block, one cycle later
    input logic read_done,            // data_read is the load's data
    input logic write_done            // the store is being written
);

    cpu_pkg::instruction_entry_t entry0, entry1;
    logic [2:0] count;
    logic pop0;
    logic redirect_valid;
    logic [31:0] redirect_pc;

    FrontEndV2 front_end (
        .clk(clk),
        .rst(rst),
        .instructionAddress(instructionAddress),
        .fetch_request(fetch_request),
        .fetchedInstruction(fetchedInstruction),
        .fetch_done(fetch_done),
        .fetch_blocked(fetch_blocked),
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
        .redirect_pc(redirect_pc),
        .fetch_blocked(fetch_blocked),
        .mem_address(mem_address),
        .data_write(data_write),
        .write_enable(write_enable),
        .maskwren(maskwren),
        .data_read(data_read),
        .read_done(read_done),
        .write_done(write_done)
    );

endmodule
