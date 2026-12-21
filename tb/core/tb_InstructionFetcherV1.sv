// Self-checking testbench for InstructionFetcherV1 on its own. Version 1
// expects every block one cycle after its address, so the memory here always
// answers that way.
//
// Memory: 256 random words, about 1 in 8 a conditional branch, half of them
// backward (the predictor takes those, so the program has loops).
//
// The testbench plays the instruction buffer: it stalls at random (like a
// full buffer) and redirects at random to a random address. Whatever the
// fetcher hands over in a redirect cycle is dropped, as the buffer flushes.
//
// The reference is the fetch order the predictor implies, the same as in
// tb_FrontEndV1: after the instruction at address a comes a + imm if it is a
// backward branch, else a + 4; after a redirect, its target. Every
// instruction handed over must be the next one in that order, with the right
// word and prediction. The fetcher must also keep handing over instructions:
// 50 cycles without one, while not stalled, is a failure.
module tb_InstructionFetcherV1;
    import cpu_pkg::*;

    localparam int CYCLES = 20000;
    localparam int NWORDS = 256;            // memory size, in instructions
    localparam int MAX_IDLE = 50;

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    // ---------------- Memory ----------------
    logic [31:0] mem [NWORDS];
    logic [31:0] iaddr;
    logic [63:0] mem_data;

    function automatic logic [31:0] word_at(input logic [31:0] addr);
        return mem[addr[31:2] % NWORDS];
    endfunction

    function automatic logic [63:0] block_at(input logic [31:0] addr);
        return {mem[(addr[31:2] + 1) % NWORDS], mem[addr[31:2] % NWORDS]};
    endfunction

    always @(posedge clk) mem_data <= block_at(iaddr);

    // ---------------- Fetcher ----------------
    logic stall = 0;
    logic redirect_valid = 0;
    logic [31:0] redirect_pc = 0;
    instruction_entry_t instructionA, instructionB;
    logic instructionA_valid, instructionB_valid;

    InstructionFetcherV1 dut (
        .fetchedInstruction(mem_data),
        .clk(clk),
        .stall(stall),
        .rst(rst),
        .redirect_pc(redirect_pc),
        .redirect_valid(redirect_valid),
        .instructionAddress(iaddr),
        .instructionA(instructionA),
        .instructionB(instructionB),
        .instructionA_valid(instructionA_valid),
        .instructionB_valid(instructionB_valid)
    );

    // ---------------- Reference ----------------
    localparam logic [6:0] BRANCH = 7'b1100011;

    function automatic logic predicted_taken(input logic [31:0] ins);
        return ins[6:0] == BRANCH && ins[31];
    endfunction

    function automatic logic [31:0] branch_imm(input logic [31:0] ins);
        return {{19{ins[31]}}, ins[31], ins[7], ins[30:25], ins[11:8], 1'b0};
    endfunction

    function automatic logic [31:0] next_addr(input logic [31:0] addr);
        logic [31:0] ins = word_at(addr);
        return predicted_taken(ins) ? addr + branch_imm(ins) : addr + 4;
    endfunction

    function automatic logic [31:0] random_instruction();
        logic [31:0] ins;
        logic [12:0] off;
        int span;
        if ($urandom % 8 != 0) begin
            ins = $urandom;
            if (ins[6:0] == BRANCH) ins[6:0] = 7'b0010011;
            return ins;
        end
        span = 4 * (1 + $urandom % 16);
        off = ($urandom % 2) ? 13'(-span) : 13'(span);
        ins = $urandom;
        return {off[12], off[10:5], ins[24:12], off[4:1], off[11], BRANCH};
    endfunction

    // ---------------- Checks ----------------
    int errors = 0, phase_errors = 0, checks = 0;
    int handed = 0, redirects = 0, stalls = 0, idle = 0, max_idle = 0;
    logic [31:0] expect_addr;

    task automatic fail(input string msg);
        errors++;
        phase_errors++;
        if (phase_errors <= 10) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    task automatic check_entry(input string which, input instruction_entry_t e);
        logic [31:0] exp_ins;
        exp_ins = word_at(expect_addr);
        checks++;
        if (e.address !== expect_addr || e.instruction !== exp_ins ||
            e.pred_taken !== predicted_taken(exp_ins))
            fail($sformatf("%s = %h at 0x%h (pred %0d), expected %h at 0x%h (pred %0d)",
                           which, e.instruction, e.address, e.pred_taken,
                           exp_ins, expect_addr, predicted_taken(exp_ins)));
        expect_addr = next_addr(expect_addr);
        handed++;
    endtask

    task automatic run_phase();
        phase_errors = 0; handed = 0; redirects = 0; stalls = 0;
        idle = 0; max_idle = 0;

        rst = 1;
        stall = 0;
        redirect_valid = 0;
        repeat (3) @(posedge clk);
        #1 rst = 0;
        expect_addr = 0;

        for (int cyc = 0; cyc < CYCLES; cyc++) begin
            // The buffer's move for this cycle
            redirect_valid = 0;
            stall = ($urandom % 3 == 0);
            if ($urandom % 40 == 0) begin
                redirect_valid = 1;
                redirect_pc = 32'(4 * ($urandom % NWORDS));
            end
            #1;

            if (^{instructionA_valid, instructionB_valid} === 1'bx)
                fail("instructionA_valid or instructionB_valid is unknown");
            if (stall && (instructionA_valid || instructionB_valid))
                fail("hands over instructions while stalled");
            if (instructionB_valid && !instructionA_valid)
                fail("instructionB_valid without instructionA_valid");

            // In a redirect cycle the buffer flushes: nothing is taken
            if (!redirect_valid && !stall) begin
                if (instructionA_valid === 1'b1) check_entry("instructionA", instructionA);
                if (instructionB_valid === 1'b1) check_entry("instructionB", instructionB);
            end

            if (stall) stalls++;
            if (instructionA_valid === 1'b1 || redirect_valid) begin
                idle = 0;
            end else if (!stall) begin
                idle++;
                if (idle > max_idle) max_idle = idle;
                if (idle == MAX_IDLE)
                    fail($sformatf("nothing handed over for %0d cycles: fetch stopped", MAX_IDLE));
            end

            @(posedge clk);
            if (redirect_valid) begin
                expect_addr = redirect_pc;
                redirects++;
            end
            #1;
        end

        $display("-- %0d instructions handed over, %0d redirects, %0d stall cycles",
                 handed, redirects, stalls);
        $display("   longest run without an instruction while not stalled: %0d cycles, %0d errors",
                 max_idle, phase_errors);
    endtask

    initial begin
        int seed;
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_InstructionFetcherV1);

        seed = 11;
        void'($urandom(seed));
        for (int i = 0; i < NWORDS; i++) mem[i] = random_instruction();

        run_phase();

        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
