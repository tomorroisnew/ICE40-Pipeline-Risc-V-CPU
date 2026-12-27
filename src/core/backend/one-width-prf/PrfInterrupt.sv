// Puts an interrupt in the place of the next instruction: a SYSTEM instruction with
// pred_taken = 1. The front end sets that bit only for branches, so no program can contain it.
//
// It travels like an ecall: it waits until it is the oldest, and then PrfCSRV3 jumps to the
// handler. The replaced instruction runs after the mret, because mepc is its address.
module PrfInterrupt (
    // From the CSR unit
    input logic interrupt,

    // From the front end, to the dispatcher
    input cpu_pkg::instruction_entry_t entry0,
    output cpu_pkg::instruction_entry_t entry
);
    always_comb begin
        entry = entry0;
        if (interrupt) begin
            entry.pred_taken         = 1'b1;
            entry.instruction[6:0]   = 7'b1110011; // SYSTEM: goes to the CSR unit
            entry.instruction[14:12] = 3'b000;     // Writes no register. The other bits don't matter
        end
    end
endmodule
