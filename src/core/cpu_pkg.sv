// Shared types

package cpu_pkg;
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
        logic [31:0] instruction;
    } prf_issue_entry_t;
endpackage

