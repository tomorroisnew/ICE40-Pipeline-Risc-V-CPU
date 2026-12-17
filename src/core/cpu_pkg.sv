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
endpackage

