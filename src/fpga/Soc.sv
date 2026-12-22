// The SoC: the board's top level. Later it joins the core, the memory system
// (interconnect, RAM) and the peripherals.
//
// For now it only measures the core, CorePrfV2, and the Arbiter, with no memory
// behind them. The memory's answers come from a shift register fed by a pin and
// every output is XOR-reduced into the LED. This stops Yosys from
// constant-folding the inputs or deleting logic whose outputs are unused,
// so the reported utilisation is the real cost.

module Soc (
    input  wire clk,
    input  wire reset,
    input  wire din,   // serial stimulus
    output wire led
);

    // --- Stimulus: the memory's answers, 32b word + ACK + STALL
    localparam STIM_W = 32 + 1 + 1;
    logic [STIM_W-1:0] stim;
    always_ff @(posedge clk) stim <= {stim[STIM_W-2:0], din};

    wire [31:0] DAT_I   = stim[31:0];
    wire        ACK_I   = stim[32];
    wire        STALL_I = stim[33];

    // --- The memory bus
    wire        CYC_O, STB_O, WE_O;
    wire [31:0] ADR_O, DAT_O;
    wire [3:0]  SEL_O;

    // --- Between the core's two caches and the arbiter
    wire        ibus_CYC_O, ibus_STB_O;
    wire [31:0] ibus_ADR_O, ibus_DAT_I;
    wire        ibus_ACK_I, ibus_STALL_I;
    wire        dbus_CYC_O, dbus_STB_O, dbus_WE_O;
    wire [31:0] dbus_ADR_O, dbus_DAT_O, dbus_DAT_I;
    wire [3:0]  dbus_SEL_O;
    wire        dbus_ACK_I, dbus_STALL_I;

    CorePrfV2 core (
        .clk(clk),
        .rst(reset),
        .ibus_CYC_O(ibus_CYC_O),
        .ibus_STB_O(ibus_STB_O),
        .ibus_WE_O(),             // the ICache only reads
        .ibus_ADR_O(ibus_ADR_O),
        .ibus_SEL_O(),            // whole words
        .ibus_DAT_I(ibus_DAT_I),
        .ibus_ACK_I(ibus_ACK_I),
        .ibus_STALL_I(ibus_STALL_I),
        .dbus_CYC_O(dbus_CYC_O),
        .dbus_STB_O(dbus_STB_O),
        .dbus_WE_O(dbus_WE_O),
        .dbus_ADR_O(dbus_ADR_O),
        .dbus_SEL_O(dbus_SEL_O),
        .dbus_DAT_O(dbus_DAT_O),
        .dbus_DAT_I(dbus_DAT_I),
        .dbus_ACK_I(dbus_ACK_I),
        .dbus_STALL_I(dbus_STALL_I)
    );

    // --- Joins the two into one bus
    Arbiter arbiter (
        .clk(clk),
        .rst(reset),
        .ibus_CYC_I(ibus_CYC_O),
        .ibus_STB_I(ibus_STB_O),
        .ibus_ADR_I(ibus_ADR_O),
        .ibus_DAT_O(ibus_DAT_I),
        .ibus_ACK_O(ibus_ACK_I),
        .ibus_STALL_O(ibus_STALL_I),
        .dbus_CYC_I(dbus_CYC_O),
        .dbus_STB_I(dbus_STB_O),
        .dbus_WE_I(dbus_WE_O),
        .dbus_ADR_I(dbus_ADR_O),
        .dbus_SEL_I(dbus_SEL_O),
        .dbus_DAT_I(dbus_DAT_O),
        .dbus_DAT_O(dbus_DAT_I),
        .dbus_ACK_O(dbus_ACK_I),
        .dbus_STALL_O(dbus_STALL_I),
        .DAT_I(DAT_I),
        .ACK_I(ACK_I),
        .STALL_I(STALL_I),
        .DAT_O(DAT_O),
        .ADR_O(ADR_O),
        .CYC_O(CYC_O),
        .STB_O(STB_O),
        .SEL_O(SEL_O),
        .WE_O(WE_O)
    );

    // --- Keep every output alive
    assign led = ^{CYC_O, STB_O, WE_O, ADR_O, SEL_O, DAT_O};

endmodule
