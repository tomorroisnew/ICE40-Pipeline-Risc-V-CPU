module Arbiter (
    input logic clk, rst,

    // From the ICache (it is the master here, so its outputs are our inputs). Only reads
    input logic ibus_CYC_I,
    input logic ibus_STB_I,
    input logic [31:0] ibus_ADR_I,

    // To the ICache
    output logic [31:0] ibus_DAT_O,
    output logic ibus_ACK_O,
    output logic ibus_STALL_O,

    // From the DCache
    input logic dbus_CYC_I,
    input logic dbus_STB_I,
    input logic dbus_WE_I,
    input logic [31:0] dbus_ADR_I,
    input logic [3:0] dbus_SEL_I,
    input logic [31:0] dbus_DAT_I,

    // To the DCache
    output logic [31:0] dbus_DAT_O,
    output logic dbus_ACK_O,
    output logic dbus_STALL_O,

    // From wishbone bus
    input logic [31:0] DAT_I,
    input logic ACK_I,
    input logic STALL_I,
    // input logic ERR_I,
    // input logic RTY_I,


    // To wishbone bus
    output logic [31:0] DAT_O,
    output logic [31:0] ADR_O,
    output logic CYC_O,
    output logic STB_O,
    output logic [3:0] SEL_O,
    output logic WE_O

);

    // Who has the bus? The DCache goes first, but it may not interrupt a refill of
    // the ICache: the words that are still on their way would go to the wrong cache
    logic icache_has_bus;
    logic icache_had_bus; // The same, one cycle ago
    assign icache_has_bus = ibus_CYC_I && (icache_had_bus || !dbus_CYC_I);

    always_ff @( posedge clk ) begin
        if (rst) icache_had_bus <= 0;
        else     icache_had_bus <= icache_has_bus;
    end

    // Cache to memory: pass on the requests of the one that has the bus
    always_comb begin
        if (icache_has_bus) begin
            CYC_O = ibus_CYC_I;
            STB_O = ibus_STB_I;
            ADR_O = ibus_ADR_I;
            WE_O  = 0;          // The ICache only reads
            SEL_O = 4'b1111;    // whole words
        end else begin          // If nobody wants the bus, CYC and STB are 0 here
            CYC_O = dbus_CYC_I;
            STB_O = dbus_STB_I;
            ADR_O = dbus_ADR_I;
            WE_O  = dbus_WE_I;
            SEL_O = dbus_SEL_I;
        end
    end
    assign DAT_O = dbus_DAT_I;  // Only the DCache writes

    // Memory to cache: both see the data, but only the one that has the bus gets the ACK.
    // The other one sees a stall, so it waits
    assign ibus_DAT_O   = DAT_I;
    assign ibus_ACK_O   = icache_has_bus && ACK_I;
    assign ibus_STALL_O = !icache_has_bus || STALL_I;

    assign dbus_DAT_O   = DAT_I;
    assign dbus_ACK_O   = !icache_has_bus && ACK_I;
    assign dbus_STALL_O = icache_has_bus || STALL_I;

endmodule
