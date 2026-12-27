// Self-checking testbench for PrfInterrupt.
//
// Random instructions: without an interrupt nothing changes. With one, the decoder must send it
// to the CSR unit without a register to write, whatever the instruction was, at the same address
// and with pred_taken = 1.
module tb_PrfInterrupt;
    logic interrupt;
    cpu_pkg::instruction_entry_t entry0, entry;
    PrfInterrupt dut (.*);

    logic [4:0] rs1, rs2, rd;
    logic write_register;
    cpu_pkg::execution_units_e unit;
    Decoder decoder (.instruction(entry.instruction), .rs1(rs1), .rs2(rs2), .rd(rd), .unit(unit),
                     .write_register(write_register));

    int errors = 0, checks = 0;

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfInterrupt);
        for (int i = 0; i < 20000; i++) begin
            interrupt = 1'($urandom);
            entry0 = {$urandom, $urandom, $urandom};
            #1;
            checks++;
            if (!interrupt ? entry !== entry0
                           : entry.address !== entry0.address || entry.pred_taken !== 1'b1 ||
                             entry.instruction[14:12] !== 3'b000 || unit !== cpu_pkg::CSR || write_register !== 1'b0) begin
                errors++;
                if (errors <= 10) $display("FAIL interrupt = %b: %h became %h", interrupt, entry0, entry);
            end
        end
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
