// Self-checking testbench for PrfALU_optimized: it must behave exactly like PrfALU.
//
// Both get the same random inputs, and all their outputs are compared in every
// cycle. tb_ALU already checks PrfALU's results against its own expected values.
//   - every ALU instruction, with random and edge values;
//   - results that aren't taken for a while, so they have to be held;
//   - flushes, resets and cycles without an instruction.
module tb_PrfALU_optimized;
    import cpu_pkg::*;

    localparam int CYCLES = 200000;

    logic clk = 0, rst = 1, flush = 0;
    always #5 clk = ~clk;

    logic [31:0] rdata0 = 0, rdata1 = 0;
    logic [7:0] unit_valid = 0, taken = 0;
    logic [5:0] pd = 0;
    logic [ROB_BITS-1:0] rob_idx = 0;
    instruction_entry_t payload = '0;
    prf_exec_result_t result, expected;
    logic unit_ready, expected_ready;

    PrfALU_optimized dut (.*);
    PrfALU reference (.result(expected), .unit_ready(expected_ready), .*);

    int errors = 0, checks = 0, held = 0, flushes = 0;
    int results [21];                      // per instruction

    function automatic string name_of(input int n);
        case (n)
            0: return "add";   1: return "sub";   2: return "sll";   3: return "slt";
            4: return "sltu";  5: return "xor";   6: return "srl";   7: return "sra";
            8: return "or";    9: return "and";   10: return "addi"; 11: return "slli";
            12: return "slti"; 13: return "sltiu"; 14: return "xori"; 15: return "srli";
            16: return "srai"; 17: return "ori";  18: return "andi"; 19: return "lui";
            default: return "auipc";
        endcase
    endfunction

    function automatic logic [31:0] encode(input int n);
        logic [31:0] i;
        i = $urandom;
        if (n == 19) i[6:0] = 7'h37;
        else if (n == 20) i[6:0] = 7'h17;
        else if (n < 10) begin
            i[6:0] = 7'h33;
            i[31:25] = (n == 1 || n == 7) ? 7'h20 : 7'h00;
            case (n)
                0, 1: i[14:12] = 0;  2: i[14:12] = 1;  3: i[14:12] = 2;  4: i[14:12] = 3;
                5: i[14:12] = 4;  6, 7: i[14:12] = 5;  8: i[14:12] = 6;  default: i[14:12] = 7;
            endcase
        end else begin
            i[6:0] = 7'h13;
            case (n)
                10: i[14:12] = 0;  11: i[14:12] = 1;  12: i[14:12] = 2;  13: i[14:12] = 3;
                14: i[14:12] = 4;  15, 16: i[14:12] = 5;  17: i[14:12] = 6;  default: i[14:12] = 7;
            endcase
            if (n == 11 || n == 15) i[31:25] = 7'h00;
            if (n == 16)            i[31:25] = 7'h20;
        end
        return i;
    endfunction

    function automatic logic [31:0] operand();
        case ($urandom % 8)
            0: return 32'h0000_0000;
            1: return 32'hFFFF_FFFF;
            2: return 32'h8000_0000;
            3: return 32'h7FFF_FFFF;
            4: return 32'($urandom % 4);
            default: return $urandom;
        endcase
    endfunction

    initial begin
        int n;
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfALU_optimized);
        for (int i = 0; i < 21; i++) results[i] = 0;
        repeat (2) @(posedge clk);
        #1 rst = 0;

        for (int cycle = 0; cycle < CYCLES; cycle++) begin
            n = $urandom % 21;
            payload.instruction = encode(n);
            payload.address     = {$urandom} & ~32'd3;
            payload.pred_taken  = 1'($urandom);
            rdata0 = operand();
            rdata1 = ($urandom % 8 == 0) ? rdata0 : operand();
            pd = 6'($urandom); rob_idx = ROB_BITS'($urandom);
            // While it holds a result nothing new arrives, as in the CPU
            unit_valid = 8'($urandom) & ~(8'b1 << ALU1);
            if (!dut.held.done && $urandom % 4 != 0) unit_valid[ALU1] = 1;
            taken = 8'($urandom);
            flush = $urandom % 50 == 0;
            rst   = $urandom % 500 == 0;
            #1;
            checks += 2;
            if (result.done !== expected.done || (expected.done && result !== expected)) begin
                errors++;
                if (errors <= 20)
                    $display("FAIL t=%0t %s a=%h b=%h instruction=%h: %h, expected %h", $time, name_of(n),
                             rdata0, rdata1, payload.instruction, result.value, expected.value);
            end
            if (unit_ready !== expected_ready) begin
                errors++;
                if (errors <= 20) $display("FAIL t=%0t unit_ready = %b, expected %b", $time, unit_ready, expected_ready);
            end
            if (unit_valid[ALU1]) results[n]++;
            if (dut.held.done) held++;
            if (flush) flushes++;
            @(posedge clk); #1;
        end

        for (int i = 0; i < 21; i++) begin
            checks++;
            if (results[i] < 1000) begin errors++; $display("FAIL only %0d times %s", results[i], name_of(i)); end
        end
        $display("all 21 instructions at least 1000 times; held %0d cycles, flushes %0d", held, flushes);
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
