// Self-checking unit test for the Instruction Buffer.
//
// The testbench plays both neighbours:
//   - a fetcher model that holds a pair (one or two instructions) until the
//     buffer accepts it, and offers it only while stall is low, like the real
//     InstructionFetcher (its valids are gated by !stall);
//   - a back-end model that pops 0, 1 or 2 entries (never more than count,
//     pop1 only together with pop0).
// A queue (`model`) holds what the buffer should contain. Every cycle the
// buffer's count, entry0 and entry1 are compared against it.
//
// Contract checked:
//   stall = (count - pops this cycle) > 2, and it must not depend on the
//   fetcher's valids (they depend on stall: that would be a combinational loop).
//   flush empties the buffer; the pair offered in the flush cycle is dropped
//   (it is wrong-path) and pops in that cycle are ignored.

`timescale 1ns/1ps

module tb_InstructionBuffer;

    import cpu_pkg::*;

    logic clk = 0;
    logic rst;

    instruction_entry_t instructionA, instructionB;
    logic               instructionA_valid, instructionB_valid;
    logic               stall;
    logic               pop0, pop1;
    logic               flush;
    instruction_entry_t entry0, entry1;
    logic [2:0]         count;

    InstructionBuffer dut (
        .clk(clk), .rst(rst),
        .instructionA(instructionA), .instructionB(instructionB),
        .instructionA_valid(instructionA_valid), .instructionB_valid(instructionB_valid),
        .stall(stall),
        .pop0(pop0), .pop1(pop1),
        .flush(flush),
        .entry0(entry0), .entry1(entry1),
        .count(count)
    );

    always #5 clk = ~clk;

    // ---------------------------------------------------------------
    // Reference model and fetcher state
    // ---------------------------------------------------------------
    // Expected buffer contents, oldest first. Icarus has no queues of structs,
    // so the entries are stored as plain vectors of the same width.
    localparam int W = $bits(instruction_entry_t);
    logic [W-1:0] model[$];
    int seq     = 0;                // number of the next instruction to create
    int errors  = 0;
    int pushed  = 0;
    int popped  = 0;
    int stalls  = 0;
    int max_cnt = 0;
    // Coverage: how many cycles pushed / popped 0, 1 or 2 entries.
    int push_n[3] = '{0, 0, 0};
    int pop_n[3]  = '{0, 0, 0};
    int push_and_pop = 0;
    int flushes      = 0;   // flush cycles
    int flush_drops  = 0;   // flush cycles where a pair was being offered
    int flush_pct    = 0;   // chance of a flush in each cycle, in percent
    bit force_flush  = 0;   // flush in the next cycle, for directed tests

    instruction_entry_t pendA, pendB;   // the pair the fetcher is holding
    bit                 pend_has_b;

    function automatic instruction_entry_t make_entry();
        instruction_entry_t e;
        e.instruction = 32'hC0DE_0000 + seq;   // unique, easy to spot in waves
        e.address     = seq * 4;
        e.pred_taken  = $urandom_range(0, 1);
        seq++;
        return e;
    endfunction

    task automatic new_pair();
        pendA      = make_entry();
        pend_has_b = ($urandom_range(0, 2) != 0);   // two thirds are full pairs
        pendB      = pend_has_b ? make_entry() : '0;
    endtask

    task automatic fail(input string msg);
        errors++;
        if (errors <= 10) $display("[%0t] ERROR: %s", $time, msg);
        if (errors == 10) $display("  (further errors not shown)");
    endtask

    // ---------------------------------------------------------------
    // One clock cycle. Called right after a falling edge.
    //   offer : the fetcher has a pair it wants to hand over
    //   npop  : how many entries the back end takes (0..2, <= model size)
    // ---------------------------------------------------------------
    task automatic cycle(input bit offer, input int npop);
        int cnt_after;
        bit expect_stall, accepted;

        // 1. Outputs must match the model (state after the last edge).
        if (count !== model.size())
            fail($sformatf("count = %0d, expected %0d", count, model.size()));
        if (model.size() >= 1 && entry0 !== model[0])
            fail($sformatf("entry0 = %h, expected %h", entry0, model[0]));
        if (model.size() >= 2 && entry1 !== model[1])
            fail($sformatf("entry1 = %h, expected %h", entry1, model[1]));

        // 2. Back end pops, fetcher not offering yet: stall must already be right.
        pop0               = (npop >= 1);
        pop1               = (npop == 2);
        instructionA_valid = 0;
        instructionB_valid = 0;
        instructionA       = '0;
        instructionB       = '0;
        #1;
        cnt_after    = model.size() - npop;
        expect_stall = (cnt_after > 2);
        if (stall !== expect_stall)
            fail($sformatf("stall = %b with no pair offered, expected %b (count %0d, %0d popped)",
                           stall, expect_stall, model.size(), npop));

        // 3. Fetcher offers its pair only while stall is low (like the real one).
        if (offer && !stall) begin
            instructionA       = pendA;
            instructionA_valid = 1;
            instructionB       = pendB;
            instructionB_valid = pend_has_b;
            #1;
            if (stall)
                fail("stall rose because the fetcher offered a pair: stall depends on the valids (combinational loop with the fetcher)");
        end

        // 4. Maybe flush this cycle (a mispredict found by the back end).
        flush       = force_flush || ($urandom_range(0, 99) < flush_pct);
        force_flush = 0;
        #1;

        // 5. Clock edge. Decide acceptance from the values just before it.
        accepted = instructionA_valid && !stall;
        if (stall) stalls++;
        @(posedge clk);
        if (flush) begin
            // Everything buffered and the pair on the wires is wrong-path.
            // The fetcher is redirected, so its held pair is dropped too.
            flushes++;
            if (instructionA_valid) flush_drops++;
            model.delete();
            new_pair();
            flush = 0;
            @(negedge clk);
            return;
        end
        repeat (npop) void'(model.pop_front());
        popped += npop;
        pop_n[npop]++;
        push_n[accepted ? (pend_has_b ? 2 : 1) : 0]++;
        if (accepted && npop > 0) push_and_pop++;
        if (accepted) begin
            model.push_back(pendA);
            pushed++;
            if (pend_has_b) begin
                model.push_back(pendB);
                pushed++;
            end
            new_pair();
        end
        if (model.size() > max_cnt) max_cnt = model.size();
        if (model.size() > 4)
            fail($sformatf("model holds %0d entries: the buffer accepted more than 4", model.size()));
        @(negedge clk);
    endtask

    // Random pop count the back end is allowed to make.
    function automatic int rand_pop(input int max_rate);
        int n = $urandom_range(0, max_rate);
        if (n > model.size()) n = model.size();
        return n;
    endfunction

    // ---------------------------------------------------------------
    // Test sequence
    // ---------------------------------------------------------------
    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_InstructionBuffer);

        rst = 1;
        flush = 0;
        pop0 = 0; pop1 = 0;
        instructionA_valid = 0; instructionB_valid = 0;
        instructionA = '0; instructionB = '0;
        new_pair();
        repeat (2) @(negedge clk);
        rst = 0;

        // Directed: after reset the buffer is empty and not stalling.
        if (count !== 0) fail($sformatf("count = %0d after reset, expected 0", count));
        if (stall !== 0) fail("stall high after reset");

        // Directed: fill it completely with no pops (reaches 4, then stalls).
        repeat (6) cycle(1, 0);
        if (model.size() < 3) fail($sformatf("only %0d entries after filling", model.size()));

        // Directed: drain it completely, one per cycle.
        while (model.size() > 0) cycle(0, 1);

        // Directed: flush a full buffer while the fetcher offers a pair.
        repeat (2) cycle(1, 0);
        force_flush = 1;
        cycle(1, 0);
        if (count !== 0) fail($sformatf("count = %0d after a flush, expected 0", count));
        // Directed: flush while the back end pops and the fetcher offers.
        repeat (2) cycle(1, 0);
        force_flush = 1;
        cycle(1, 1);
        if (count !== 0) fail($sformatf("count = %0d after a flush with a pop, expected 0", count));

        // Random: back end slower than fetch (buffer mostly full, lots of stalls).
        repeat (300) cycle($urandom_range(0, 3) != 0, rand_pop(1));

        // Random: back end takes up to two per cycle (buffer often near empty).
        repeat (300) cycle($urandom_range(0, 1), rand_pop(2));

        // Random: everything mixed.
        repeat (400) cycle($urandom_range(0, 1), rand_pop(2));

        // Random: as above, with flushes (about one cycle in ten).
        flush_pct = 10;
        repeat (500) cycle($urandom_range(0, 3) != 0, rand_pop(2));
        flush_pct = 0;

        $display("");
        $display("pushed %0d, popped %0d, stalled %0d cycles, max count %0d",
                 pushed, popped, stalls, max_cnt);
        $display("cycles pushing 0/1/2: %0d/%0d/%0d   popping 0/1/2: %0d/%0d/%0d   push+pop same cycle: %0d",
                 push_n[0], push_n[1], push_n[2], pop_n[0], pop_n[1], pop_n[2], push_and_pop);
        $display("flushes %0d (%0d of them dropping an offered pair)", flushes, flush_drops);
        if (errors == 0) $display("PASS");
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end

    // Safety net in case something hangs.
    initial begin
        #200000;
        $display("TIMEOUT");
        $finish;
    end

endmodule
