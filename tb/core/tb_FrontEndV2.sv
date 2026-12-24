// Self-checking testbench for FrontEndV2: InstructionFetcher (with the
// BranchPredictor) and InstructionBufferV2 behind the boundary signals of
// docs/README.md.
//
// Memory: 256 random words with a one-cycle read latency. About 1 in 8 is a
// conditional branch, half of them backward (the static predictor takes those,
// so the program has loops). The testbench plays the back end:
//   - it pops 0, 1 or 2 entries at random (never pop1 without pop0, never more
//     than count, never in a redirect cycle);
//   - it redirects at random to a random address, sometimes while the buffer
//     is full and the fetcher is stalled.
// In the second half, the memory is also taken away from fetch at random
// (fetch_blocked). The next cycle it returns a backward branch that isn't in the
// program, like the data of a load.
//
// The reference is the fetch order the predictor implies: after an instruction
// at address a comes a + imm if it is a backward branch, else a + 4; after a
// redirect, the target. Every cycle it checks entry0 and entry1 (address,
// instruction, pred_taken) against that order, so an instruction lost,
// repeated, reordered or left over from before a redirect is caught. It also
// checks that the buffer never stays empty for long.
module tb_FrontEndV2;
    import cpu_pkg::*;

    localparam int CYCLES = 100000;
    localparam int NWORDS = 256;            // memory size, in instructions

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    // ---------------- Memory ----------------
    logic [31:0] mem [NWORDS];
    logic [63:0] mem_data;
    logic [31:0] iaddr;
    logic fetch_blocked = 0;
    logic fetch_request, fetch_done;
    always_ff @(posedge clk) begin
        fetch_done <= !rst && fetch_request;
        if (fetch_blocked) mem_data <= {2{32'hFE00_00E3}};
        else mem_data <= {mem[(iaddr[31:2] + 1) % NWORDS], mem[iaddr[31:2] % NWORDS]};
    end

    function automatic logic [31:0] word_at(input logic [31:0] addr);
        return mem[addr[31:2] % NWORDS];
    endfunction

    // ---------------- Front end ----------------
    logic redirect_valid = 0;
    logic [31:0] redirect_pc = 0;
    instruction_entry_t entry0, entry1;
    logic pop0 = 0, pop1 = 0;
    logic [2:0] count;

    FrontEndV2 dut (
        .clk(clk),
        .rst(rst),
        .instructionAddress(iaddr),
        .fetch_request(fetch_request),
        .fetchedInstruction(mem_data),
        .fetch_done(fetch_done),
        .fetch_blocked(fetch_blocked),
        .redirect_valid(redirect_valid),
        .redirect_pc(redirect_pc),
        .entry0(entry0),
        .entry1(entry1),
        .count(count),
        .pop0(pop0),
        .pop1(pop1)
    );

    // Inside the front end, only for counting the edge cases
    logic stall;
    assign stall = dut.stall;

    // ---------------- Reference ----------------
    localparam logic [6:0] BRANCH = 7'b1100011;

    function automatic logic predicted_taken(input logic [31:0] ins);
        return ins[6:0] == BRANCH && ins[31];
    endfunction

    function automatic logic [31:0] branch_imm(input logic [31:0] ins);
        return {{19{ins[31]}}, ins[31], ins[7], ins[30:25], ins[11:8], 1'b0};
    endfunction

    // The address fetched after the instruction at addr
    function automatic logic [31:0] next_addr(input logic [31:0] addr);
        logic [31:0] ins = word_at(addr);
        return predicted_taken(ins) ? addr + branch_imm(ins) : addr + 4;
    endfunction

    // A random instruction: mostly not a branch; branches forward or backward
    // by a multiple of 4, between 4 and 64 bytes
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

    // ---------------- Run ----------------
    int errors = 0, checks = 0, popped = 0, redirects = 0, redirects_stalled = 0;
    int empty_run = 0, max_empty_after_start = 0, taken_seen = 0, unaligned_starts = 0;
    int pop2 = 0, blocked = 0, blocked_stalled = 0, blocked_redirects = 0;

    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    task automatic check_entry(input string which, input instruction_entry_t e,
                               input logic [31:0] exp_addr);
        logic [31:0] exp_ins;
        exp_ins = word_at(exp_addr);
        checks++;
        if (e.address !== exp_addr || e.instruction !== exp_ins ||
            e.pred_taken !== predicted_taken(exp_ins))
            fail($sformatf("%s = %h at 0x%h (pred %0d), expected %h at 0x%h (pred %0d)",
                           which, e.instruction, e.address, e.pred_taken,
                           exp_ins, exp_addr, predicted_taken(exp_ins)));
    endtask

    initial begin
        logic [31:0] expect_addr;          // address of the next instruction to pop
        int npop;
        int seed;

        $dumpfile("dump.vcd");
        $dumpvars(0, tb_FrontEndV2);

        seed = 7;
        void'($urandom(seed));
        for (int i = 0; i < NWORDS; i++) mem[i] = random_instruction();

        repeat (3) @(posedge clk);
        #1 rst = 0;
        expect_addr = cpu_pkg::RESET_ADDRESS;

        for (int cyc = 0; cyc < CYCLES; cyc++) begin
            // Checks on what the buffer shows now
            if ($isunknown(count) || count > 2) fail($sformatf("count = %0d", count));
            // The front end must refill quickly, also after a redirect. Cycles
            // without the memory don't count
            if (count == 0) begin
                if (!fetch_blocked) empty_run++;
                if (empty_run > max_empty_after_start) max_empty_after_start = empty_run;
                if (empty_run == 10) fail("buffer empty for 10 cycles: fetch stopped");
            end else begin
                empty_run = 0;
            end
            if (count >= 1) check_entry("entry0", entry0, expect_addr);
            if (count >= 2) check_entry("entry1", entry1, next_addr(expect_addr));

            fetch_blocked = cyc >= CYCLES / 2 && $urandom % 2 == 0;

            // The back end's move for this cycle
            redirect_valid = 0;
            pop0 = 0; pop1 = 0;
            if ($urandom % 40 == 0) begin
                redirect_valid = 1;
                redirect_pc = 32'(4 * ($urandom % NWORDS));
                if (redirect_pc[2]) unaligned_starts++;
                if (stall) redirects_stalled++;
            end else begin
                npop = $urandom % 3;
                if (npop > count) npop = count;
                pop0 = (npop >= 1);
                pop1 = (npop == 2);
            end
            #1;
            if (fetch_blocked) begin
                blocked++;
                if (stall) blocked_stalled++;
                if (redirect_valid) blocked_redirects++;
            end

            @(posedge clk);
            if (redirect_valid) begin
                expect_addr = redirect_pc;
                redirects++;
            end else begin
                for (int k = 0; k < npop; k++) begin
                    if (predicted_taken(word_at(expect_addr))) taken_seen++;
                    expect_addr = next_addr(expect_addr);
                end
                popped += npop;
                if (npop == 2) pop2++;
            end
            #1;
        end

        $display("-- %0d cycles: %0d instructions popped (%0d double pops), %0d predicted-taken branches",
                 CYCLES, popped, pop2, taken_seen);
        $display("   %0d redirects (%0d to an address in the upper half of a block, %0d while fetch was stalled)",
                 redirects, unaligned_starts, redirects_stalled);
        $display("   %0d cycles without the memory (%0d while the buffer was full, %0d with a redirect)",
                 blocked, blocked_stalled, blocked_redirects);
        $display("   longest run with an empty buffer (including after redirects and at reset): %0d cycles", max_empty_after_start);
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
