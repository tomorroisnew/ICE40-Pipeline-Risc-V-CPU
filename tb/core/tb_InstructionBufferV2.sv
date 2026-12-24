// Exercise every legal occupancy, pop count and fetch width, with and without a flush.
`timescale 1ns/1ps
module tb_InstructionBufferV2;
    import cpu_pkg::*;
    logic clk = 0, rst = 1, flush = 0;
    logic pop0 = 0, pop1 = 0, stall;
    logic instructionA_valid = 0, instructionB_valid = 0;
    instruction_entry_t instructionA, instructionB, entry0, entry1;
    logic [2:0] count;

    InstructionBufferV2 dut (.*);
    always #5 clk = ~clk;

    logic [$bits(instruction_entry_t)-1:0] expected [$];
    int checks = 0;

    task automatic step(input int pops, input int offered, input bit redirect);
        bit blocked;
        pop0 = pops >= 1;
        pop1 = pops == 2;
        flush = redirect;
        instructionA_valid = 0;
        instructionB_valid = 0;
        instructionA = {$urandom, $urandom, 1'($urandom)};
        instructionB = {$urandom, $urandom, 1'($urandom)};
        blocked = (2 - expected.size() + pops < 2);
        #1;
        if (stall !== blocked) $fatal(1, "FAIL stall before fetch at step %0d", checks);
        // The real fetcher only offers data when stall is low.
        instructionA_valid = !stall && offered >= 1;
        instructionB_valid = !stall && offered == 2;
        #1;
        if (stall !== blocked) $fatal(1, "FAIL stall changed with valids at step %0d", checks);

        if (rst || flush) expected.delete();
        else begin
            repeat (pops) void'(expected.pop_front());
            if (instructionA_valid) expected.push_back(instructionA);
            if (instructionB_valid) expected.push_back(instructionB);
        end

        @(negedge clk);
        if (count !== expected.size()) $fatal(1, "FAIL count at step %0d", checks);
        if (count >= 1 && entry0 !== expected[0]) $fatal(1, "FAIL oldest at step %0d", checks);
        if (count == 2 && entry1 !== expected[1]) $fatal(1, "FAIL youngest at step %0d", checks);
        checks++;
    endtask

    initial begin
        repeat (2) @(negedge clk);
        if (count !== 0) $fatal(1, "FAIL reset");
        rst = 0;
        for (int n = 0; n <= 2; n++)
            for (int pops = 0; pops <= n; pops++)
                for (int width = 0; width <= 2; width++)
                    for (int redirect = 0; redirect <= 1; redirect++) begin
                        step(0, 0, 1);
                        step(0, n, 0);
                        step(pops, width, redirect);
                    end
        step(0, 2, 0);
        rst = 1;
        step(1, 2, 0);
        rst = 0;
        repeat (2000) step($urandom_range(expected.size()), $urandom_range(2), $urandom_range(19) == 0);
        $display("PASS (%0d cycles)", checks);
        $finish;
    end
endmodule
