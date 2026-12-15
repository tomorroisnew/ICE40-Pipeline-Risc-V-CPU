// Temp Module for checking overall Device Utilisation when synthesizing
//
// Every input of the core is driven from a shift register fed by a pin and
// every output is XOR-reduced into the LED. This stops Yosys from
// constant-folding the inputs or deleting logic whose outputs are unused,
// so the reported utilisation is the real cost of the modules.

module top (
    input  wire clk,
    input  wire reset,
    input  wire din,   // serial stimulus
    input  wire pop0,
    input  wire pop1,
    output wire led
);

    // --- Stimulus: 64b fetch data + 32b branch target + taken + 32b RF write + 5b dest + we
    localparam STIM_W = 64 + 32 + 1 + 32 + 5 + 1;
    logic [STIM_W-1:0] stim;
    always_ff @(posedge clk) stim <= {stim[STIM_W-2:0], din};

    wire [63:0] fetchedInstruction = stim[63:0];
    wire [31:0] branchTarget       = stim[95:64];
    wire        branchTaken        = stim[96];
    wire [31:0] rfWriteData        = stim[128:97];
    wire [4:0]  rfDest             = stim[133:129];
    wire        rfWriteEnable      = stim[134];

    // --- Fetch -> Buffer
    wire [31:0] instructionAddress;
    wire [31:0] instructionA, instructionB, addressA, addressB;
    wire        instructionA_valid, instructionB_valid;
    wire        stall;

    InstructionFetcher u_fetch (
        .clk(clk),
        .reset(reset),
        .stall(stall),
        .fetchedInstruction(fetchedInstruction),
        .branchTarget(branchTarget),
        .branchTaken(branchTaken),
        .instructionAddress(instructionAddress),
        .instructionA(instructionA),
        .instructionB(instructionB),
        .addressA(addressA),
        .addressB(addressB),
        .instructionA_valid(instructionA_valid),
        .instructionB_valid(instructionB_valid)
    );

    wire [31:0] entry0_instruction, entry0_address;
    wire [31:0] entry1_instruction, entry1_address;
    wire [3:0]  entry_count;

    InstructionBuffer u_ibuf (
        .instructionA(instructionA),
        .instructionB(instructionB),
        .addressA(addressA),
        .addressB(addressB),
        .instructionA_valid(instructionA_valid),
        .instructionB_valid(instructionB_valid),
        .pop0(pop0),
        .pop1(pop1),
        .clk(clk),
        .rst(reset),
        .flush(branchTaken),
        .entry0_instruction(entry0_instruction),
        .entry0_address(entry0_address),
        .entry1_instruction(entry1_instruction),
        .entry1_address(entry1_address),
        .entry_count(entry_count),
        .stall(stall)
    );

    // --- Register file, read ports driven by the rs1/rs2 fields of the 2 buffer heads
    wire [31:0] outputA, outputB, outputC, outputD;

    RegisterFile u_rf (
        .clk(clk),
        .srcA(entry0_instruction[19:15]),
        .srcB(entry0_instruction[24:20]),
        .srcC(entry1_instruction[19:15]),
        .srcD(entry1_instruction[24:20]),
        .writeEnable(rfWriteEnable),
        .dest(rfDest),
        .writeData(rfWriteData),
        .outputA(outputA),
        .outputB(outputB),
        .outputC(outputC),
        .outputD(outputD)
    );

    // --- Keep every output alive
    assign led = ^{instructionAddress,
                   entry0_instruction, entry0_address,
                   entry1_instruction, entry1_address, entry_count,
                   outputA, outputB, outputC, outputD};

endmodule
