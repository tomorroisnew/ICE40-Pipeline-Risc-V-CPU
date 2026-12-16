// Shared types

package cpu_pkg;
    typedef struct packed {
        logic [31:0] instruction;
        logic [31:0] address;
        logic        pred_taken;
        // logic [31:0] pred_next_pc;  // add when jalr is predicted
    } instruction_entry_t;
endpackage
