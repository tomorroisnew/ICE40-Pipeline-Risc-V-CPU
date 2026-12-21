// The SoC: the board's top level. Later it joins the core, the memory system
// (interconnect, RAM) and the peripherals.
//
// For now it only measures the core, CorePrfV2, with no memory behind it.
// Every input of the core is driven from a shift register fed by a pin and
// every output is XOR-reduced into the LED. This stops Yosys from
// constant-folding the inputs or deleting logic whose outputs are unused,
// so the reported utilisation is the real cost of the core.

module Soc (
    input  wire clk,
    input  wire reset,
    input  wire din,   // serial stimulus
    output wire led
);

    // --- Stimulus: the memory's answers. Fetch: 64b block + fetch_done.
    // Data: 64b block + read_done + write_done
    localparam STIM_W = 64 + 1 + 64 + 1 + 1;
    logic [STIM_W-1:0] stim;
    always_ff @(posedge clk) stim <= {stim[STIM_W-2:0], din};

    wire [63:0] fetchedInstruction = stim[63:0];
    wire        fetch_done         = stim[64];
    wire [63:0] data_read          = stim[128:65];
    wire        read_done          = stim[129];
    wire        write_done         = stim[130];

    // --- The core's requests
    wire [31:0] instructionAddress;
    wire        fetch_request;
    wire        fetch_blocked;
    wire [31:0] mem_address;
    wire [31:0] data_write;
    wire        write_enable;
    wire [3:0]  maskwren;

    CorePrfV2 core (
        .clk(clk),
        .rst(reset),
        .instructionAddress(instructionAddress),
        .fetch_request(fetch_request),
        .fetchedInstruction(fetchedInstruction),
        .fetch_done(fetch_done),
        .fetch_blocked(fetch_blocked),
        .mem_address(mem_address),
        .data_write(data_write),
        .write_enable(write_enable),
        .maskwren(maskwren),
        .data_read(data_read),
        .read_done(read_done),
        .write_done(write_done)
    );

    // --- Keep every output alive
    assign led = ^{instructionAddress, fetch_request, fetch_blocked,
                   mem_address, data_write, write_enable, maskwren};

endmodule
