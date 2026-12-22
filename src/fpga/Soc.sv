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

    // --- Stimulus: the memory's answers. Each bus: 32b word + ACK + STALL
    localparam STIM_W = 2 * (32 + 1 + 1);
    logic [STIM_W-1:0] stim;
    always_ff @(posedge clk) stim <= {stim[STIM_W-2:0], din};

    wire [31:0] ibus_DAT_I   = stim[31:0];
    wire        ibus_ACK_I   = stim[32];
    wire        ibus_STALL_I = stim[33];
    wire [31:0] dbus_DAT_I   = stim[65:34];
    wire        dbus_ACK_I   = stim[66];
    wire        dbus_STALL_I = stim[67];

    // --- The core's requests
    wire        ibus_CYC_O, ibus_STB_O, ibus_WE_O;
    wire [31:0] ibus_ADR_O;
    wire [3:0]  ibus_SEL_O;
    wire        dbus_CYC_O, dbus_STB_O, dbus_WE_O;
    wire [31:0] dbus_ADR_O, dbus_DAT_O;
    wire [3:0]  dbus_SEL_O;

    CorePrfV2 core (
        .clk(clk),
        .rst(reset),
        .ibus_CYC_O(ibus_CYC_O),
        .ibus_STB_O(ibus_STB_O),
        .ibus_WE_O(ibus_WE_O),
        .ibus_ADR_O(ibus_ADR_O),
        .ibus_SEL_O(ibus_SEL_O),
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

    // --- Keep every output alive
    assign led = ^{ibus_CYC_O, ibus_STB_O, ibus_WE_O, ibus_ADR_O, ibus_SEL_O,
                   dbus_CYC_O, dbus_STB_O, dbus_WE_O, dbus_ADR_O, dbus_SEL_O, dbus_DAT_O};

endmodule
