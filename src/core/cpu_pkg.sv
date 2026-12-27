// Shared types

package cpu_pkg;
    // Sizes of the one-width-prf back end. Change only these two
    localparam int ROB_SIZE         = 8; // A power of two, because rob_idx wraps around
    localparam int ISSUE_QUEUE_SIZE = 3; // Any number from 2

    localparam int ROB_BITS         = $clog2(ROB_SIZE);         // bits of a rob_idx
    localparam int ISSUE_QUEUE_BITS = $clog2(ISSUE_QUEUE_SIZE); // bits of a slot number

    typedef struct packed {
        logic [31:0] instruction;
        logic [31:0] address;
        logic        pred_taken;
        // logic [31:0] pred_next_pc;  // add when jalr is predicted
    } instruction_entry_t;

    typedef enum logic [2:0] {
        NONE = 3'b000,
        ALU1 = 3'b001,
        ALU2 = 3'b010,
        MDU = 3'b011,
        BRU = 3'b100,
        CSR = 3'b101,
        LSU = 3'b110
    } execution_units_e;

    // one-width-prf: what the dispatcher sends to the issue queue for one
    // instruction. The issue queue stores it as a plain vector
    // (logic [$bits(cpu_pkg::prf_issue_entry_t)-1:0]), not as an array of structs.
    typedef struct packed {
        execution_units_e unit;
        logic [5:0]  ps1;
        logic        ready1;
        logic [5:0]  ps2;
        logic        ready2;
        logic [5:0]  pd;           // p0 when it writes no register
        logic [ROB_BITS-1:0] rob_idx;
    } prf_issue_entry_t;

    // one-width-prf: what the dispatcher sends to the ROB for one instruction,
    // and what the ROB hands back when that instruction commits. Like the issue
    // queue, the ROB stores it as a plain vector, not as an array of structs.
    typedef struct packed {
        logic [4:0] rd;           // architectural destination
        logic [5:0] pd;           // physical register it now lives in
        logic [5:0] old_pd;       // physical register rd pointed to before: freed at commit
        logic       write;        // writes a register (write_register); 0: nothing to free
    } prf_rob_entry_t;

    typedef struct packed {
        logic done;
        logic [ROB_BITS-1:0] rob_idx;
        logic flush;
        logic [5:0]  pd;
        logic [31:0] value;
    } prf_exec_result_t;

    // Bits of a prf_exec_result_t, because Yosys has no $bits of a type
    localparam int RESULT_BITS = 1 + ROB_BITS + 1 + 6 + 32;

    // Memory map: address bits [26:23] pick the device, written as uncached_number.
    // Each device gets 8 MB
    localparam logic [3:0] RAM_BASE   = 4'b0_000; // starts at 0x0000_0000
    localparam logic [3:0] FLASH_BASE = 4'b0_001; // starts at 0x0080_0000
    localparam logic [3:0] UART_BASE  = 4'b1_000; // starts at 0x0400_0000
    localparam logic [3:0] VGA_BASE   = 4'b1_001; // starts at 0x0480_0000
    localparam logic [3:0] TIMER_BASE = 4'b1_011; // starts at 0x0580_0000

    localparam logic [31:0] RESET_ADDRESS = 32'h0090_0000;
endpackage

