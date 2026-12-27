// The CPU, version 2: FrontEndV2 (fetch waits for each answer, one or more
// cycles), the instruction and data caches, and the one-width-prf back end. Only
// connections.
module CorePrfV2 (
    input logic clk, rst,

    // Instruction bus: the ICache reads its lines here. Wishbone B4, pipelined, 32-bit
    output logic ibus_CYC_O,
    output logic ibus_STB_O,
    output logic ibus_WE_O,
    output logic [31:0] ibus_ADR_O,
    output logic [3:0] ibus_SEL_O,
    input logic [31:0] ibus_DAT_I,
    input logic ibus_ACK_I,
    input logic ibus_STALL_I,

    // Data bus: the DCache reads its lines and writes every store here. Wishbone too
    output logic dbus_CYC_O,
    output logic dbus_STB_O,
    output logic dbus_WE_O,
    output logic [31:0] dbus_ADR_O,
    output logic [3:0] dbus_SEL_O,
    output logic [31:0] dbus_DAT_O,
    input logic [31:0] dbus_DAT_I,
    input logic dbus_ACK_I,
    input logic dbus_STALL_I,

    // From the devices: 1 as long as they want something
    input logic timer_interrupt, external_interrupt
);

    cpu_pkg::instruction_entry_t entry0, entry1;
    logic [2:0] count;
    logic pop0;
    logic redirect_valid;
    logic [31:0] redirect_pc;

    // Between the front end and the ICache
    logic [31:0] instructionAddress;
    logic fetch_request;
    logic [63:0] fetchedInstruction;
    logic fetch_done;

    // Between the LSU and the DCache. A request lasts one cycle
    logic mem_request;
    logic [31:0] mem_address;
    logic [31:0] data_write;
    logic write_enable;               // 1: store, 0: load
    logic [3:0] maskwren;             // bytes to write
    logic [31:0] data_read;
    logic read_done, write_done;

    FrontEndV2 front_end (
        .clk(clk),
        .rst(rst),
        .instructionAddress(instructionAddress),
        .fetch_request(fetch_request),
        .fetchedInstruction(fetchedInstruction),
        .fetch_done(fetch_done),
        .fetch_blocked(1'b0),         // Fetch has its own port: the ICache
        .redirect_valid(redirect_valid),
        .redirect_pc(redirect_pc),
        .entry0(entry0),
        .entry1(entry1),              // Not used: this back end takes one per cycle
        .count(count),
        .pop0(pop0),
        .pop1(1'b0)
    );

    ICache icache (
        .clk(clk),
        .rst(rst),
        .read_address(instructionAddress),
        .read_request(fetch_request),
        .fetched_data(fetchedInstruction),
        .read_done(fetch_done),
        .CYC_O(ibus_CYC_O),
        .STB_O(ibus_STB_O),
        .WE_O(ibus_WE_O),
        .ADR_O(ibus_ADR_O),
        .SEL_O(ibus_SEL_O),
        .DAT_I(ibus_DAT_I),
        .ACK_I(ibus_ACK_I),
        .STALL_I(ibus_STALL_I)
    );

    DCache dcache (
        .clk(clk),
        .rst(rst),
        .mem_address(mem_address),
        .mem_request(mem_request),
        .data_write(data_write),
        .write_enable(write_enable),
        .maskwren(maskwren),
        .fetched_data(data_read),
        .read_done(read_done),
        .write_done(write_done),
        .CYC_O(dbus_CYC_O),
        .STB_O(dbus_STB_O),
        .WE_O(dbus_WE_O),
        .ADR_O(dbus_ADR_O),
        .SEL_O(dbus_SEL_O),
        .DAT_O(dbus_DAT_O),
        .DAT_I(dbus_DAT_I),
        .ACK_I(dbus_ACK_I),
        .STALL_I(dbus_STALL_I)
    );

    PrfBackEnd back_end (
        .clk(clk),
        .rst(rst),
        .entry0(entry0),
        .count(count),
        .pop0(pop0),
        .redirect_valid(redirect_valid),
        .redirect_pc(redirect_pc),
        .fetch_blocked(mem_request),
        .mem_address(mem_address),
        .data_write(data_write),
        .write_enable(write_enable),
        .maskwren(maskwren),
        .data_read({data_read, data_read}),   // the LSU picks a half of 64 bits: both are the word
        .read_done(read_done),
        .write_done(write_done),
        .timer_interrupt(timer_interrupt),
        .external_interrupt(external_interrupt)
    );

endmodule
