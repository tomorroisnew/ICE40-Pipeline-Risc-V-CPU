// Self-checking testbench for the D-cache: loads, refills and stores over a
// pipelined Wishbone bus. The passthrough (addresses from 64 KB up) isn't tested
// yet. It looks only at the ports, never inside the cache.
//
// The testbench plays both neighbours:
//   - The LSU: one load or store at a time; data_write and maskwren stay the
//     same until write_done. Right after the request edge it puts another
//     address on mem_address, so the cache must save the one it was asked for.
//   - The memory: answers each request `latency` cycles later, in order, and
//     raises STALL_I at random when `stall_percent` is not 0.
//
// What it expects: 1 KB, direct-mapped, 16-byte lines, tag = address [15:10].
//   - A hit answers in the cycle after the request and leaves the bus alone.
//   - A miss reads the 4 words of the line in order, in one bus cycle, and
//     then answers once.
//   - A store writes one word to memory, then write_done comes once. A line in
//     the cache is updated; a line that isn't in the cache stays out.
module tb_DCache;

    localparam int WORDS   = 4;     // words in a line
    localparam int TIMEOUT = 500;   // cycles to wait for one answer

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    logic [31:0] mem_address = 0;
    logic        mem_request = 0, write_enable = 0;
    logic [31:0] data_write = 0;
    logic [3:0]  maskwren = 0;
    logic        write_done;
    logic [31:0] fetched_data;
    logic        read_done;

    logic [31:0] DAT_I = 0;
    logic        ACK_I = 0, STALL_I = 0;
    logic [31:0] ADR_O;
    logic        CYC_O, STB_O, WE_O;
    logic [31:0] DAT_O;
    logic [3:0]  SEL_O;

    DCache dut (
        .clk(clk), .rst(rst),
        .mem_address(mem_address), .mem_request(mem_request),
        .write_enable(write_enable), .data_write(data_write), .maskwren(maskwren),
        .write_done(write_done), .DAT_O(DAT_O), .SEL_O(SEL_O), .WE_O(WE_O),
        .fetched_data(fetched_data), .read_done(read_done),
        .DAT_I(DAT_I), .ACK_I(ACK_I), .STALL_I(STALL_I),
        .ADR_O(ADR_O), .CYC_O(CYC_O), .STB_O(STB_O)
    );

    int errors = 0, test_errors = 0;

    task automatic fail(input string msg);
        test_errors++;
        errors++;
        $display("  FAIL t=%0t: %s", $time, msg);
        if (errors >= 10) begin
            $display("FAIL (stopped after %0d errors)", errors);
            $finish;
        end
    endtask

    // ---- Memory ------------------------------------------------------------

    // Every word starts different, so a wrong or swapped word shows
    logic [31:0] memory [16384];      // what the cache wrote over the bus
    logic [31:0] expected [16384];    // what the stores should have written
    initial for (int i = 0; i < 16384; i++) begin
        memory[i]   = {16'(4 * i) ^ 16'hA5C3, 16'(4 * i)};
        expected[i] = memory[i];
    end

    int latency = 1;         // cycles from a request to its ACK, at least 1
    int stall_percent = 0;   // how often STALL_I is 1

    int          now = 0;
    int          bus_cycles = 0;   // how many times CYC_O went up
    int          accepted = 0;     // requests taken in this bus cycle
    int          answered = 0;     // ACKs the cache has seen in this bus cycle
    logic [31:0] line_start;       // line the current refill has to read, or the store's address
    logic        storing = 0;      // the bus cycle belongs to a store
    logic        cyc_before = 0, held = 0;
    logic        was_store = 0;    // the bus cycle that is running or just ended
    logic [31:0] held_address;
    logic [13:0] wait_word [$];        // word number of each request not answered yet
    int          wait_until [$];

    always @(posedge clk) begin
        now <= now + 1;
        ACK_I   <= 0;
        DAT_I   <= 32'hDEAD_BEEF;   // only meaningful together with ACK_I
        STALL_I <= $urandom_range(99) < stall_percent;

        if (rst) begin
            wait_word.delete();
            wait_until.delete();
            accepted   = 0;
            answered   = 0;
            cyc_before <= 0;
            held       <= 0;
        end else if ($isunknown({CYC_O, STB_O})) begin
            fail($sformatf("CYC_O = %b, STB_O = %b: not driven?", CYC_O, STB_O));
            $display("FAIL (stopped: the bus outputs must be 0 or 1 after reset)");
            $finish;
        end else begin
            if (ACK_I) answered = answered + 1;

            if (STB_O && !CYC_O) fail("STB_O is 1 while CYC_O is 0");

            if (held && !(STB_O && ADR_O === held_address))
                fail("STALL_I was 1: STB_O and ADR_O must stay the same");
            held         <= STB_O && STALL_I;
            held_address <= ADR_O;

            if (CYC_O && !cyc_before) bus_cycles = bus_cycles + 1;

            if (CYC_O && STB_O && !STALL_I) begin
                if (WE_O !== storing) fail($sformatf("WE_O = %b, expected %b", WE_O, storing));
                if (storing) begin
                    if (accepted > 0) fail("a store must send only one request");
                    if (ADR_O !== line_start || DAT_O !== data_write || SEL_O !== maskwren)
                        fail($sformatf("store: ADR_O = %h, DAT_O = %h, SEL_O = %b, expected %h, %h, %b",
                                       ADR_O, DAT_O, SEL_O, line_start, data_write, maskwren));
                    for (int b = 0; b < 4; b++)
                        if (SEL_O[b]) memory[ADR_O[15:2]][8*b +: 8] = DAT_O[8*b +: 8];
                end else if (SEL_O !== 4'b1111)
                    fail($sformatf("SEL_O = %b during a refill, expected 1111", SEL_O));
                else if (accepted >= WORDS)
                    fail($sformatf("request %0d of a refill: a line has only 4 words", accepted + 1));
                else if (ADR_O !== line_start + 4 * accepted)
                    fail($sformatf("word %0d of the refill: ADR_O = %h, expected %h",
                                   accepted, ADR_O, line_start + 4 * accepted));
                accepted = accepted + 1;
                wait_word.push_back(ADR_O[15:2]);
                wait_until.push_back(now + latency - 1);
            end

            if (!CYC_O && cyc_before) begin
                if (answered != (was_store ? 1 : WORDS))
                    fail($sformatf("CYC_O went to 0 after %0d ACKs, expected %0d", answered, was_store ? 1 : WORDS));
                wait_word.delete();
                wait_until.delete();
                accepted = 0;
                answered = 0;
            end
            cyc_before <= CYC_O;
            if (CYC_O) was_store <= storing;

            if (wait_until.size() > 0 && wait_until[0] <= now) begin
                ACK_I <= 1;
                DAT_I <= memory[wait_word[0]];
                void'(wait_word.pop_front());
                void'(wait_until.pop_front());
            end
        end
    end

    // ---- LSU ---------------------------------------------------------------

    // What the cache must hold: the tag of each of the 64 lines
    logic [5:0] model_tag [64];
    logic       model_valid [64];

    task automatic reset_cache;
        rst = 1;
        mem_request = 0;
        repeat (2) @(posedge clk);
        #1 rst = 0;
        for (int i = 0; i < 64; i++) model_valid[i] = 0;
    endtask

    // One request and its answer. Returns in the cycle of the answer, so the
    // next load asks in that same cycle, the earliest it may.
    task automatic load(input logic [31:0] addr);
        automatic logic [5:0]  line = addr[9:4];
        automatic logic        hit  = model_valid[line] && model_tag[line] == addr[15:10];
        automatic int          bus_before = bus_cycles;
        automatic int          waited = 1;
        automatic logic [31:0] want = expected[addr[15:2]];

        line_start   = {addr[31:4], 4'b0};
        storing      = 0;
        mem_address  = addr;
        write_enable = 0;
        mem_request  = 1;
        @(posedge clk);
        #1;
        mem_request = 0;
        mem_address = {16'h0, 14'($urandom), 2'b00};
        #3;
        while (read_done !== 1'b1 && waited < TIMEOUT) begin
            @(posedge clk);
            #4;
            waited++;
        end

        if (read_done !== 1'b1)
            fail($sformatf("%h (%s): no answer after %0d cycles", addr, hit ? "hit" : "miss", waited));
        else if (fetched_data !== want)
            fail($sformatf("%h (%s): fetched_data = %h, expected %h",
                           addr, hit ? "hit" : "miss", fetched_data, want));
        else if (hit && waited != 1)
            fail($sformatf("%h is in the cache, but took %0d cycles instead of 1", addr, waited));

        if (bus_cycles - bus_before != (hit ? 0 : 1))
            fail($sformatf("%h (%s): %0d bus cycles, expected %0d",
                           addr, hit ? "hit" : "miss", bus_cycles - bus_before, hit ? 0 : 1));

        model_valid[line] = 1;
        model_tag[line]   = addr[15:10];
    endtask

    // One store and its write_done. Returns one cycle after it, when the LSU may
    // ask again
    task automatic store(input logic [31:0] addr, data, input logic [3:0] mask);
        automatic int bus_before = bus_cycles;
        automatic int waited = 1;

        for (int b = 0; b < 4; b++)
            if (mask[b]) expected[addr[15:2]][8*b +: 8] = data[8*b +: 8];

        line_start   = addr;
        storing      = 1;
        mem_address  = addr;
        data_write   = data;
        maskwren     = mask;
        write_enable = 1;
        mem_request  = 1;
        @(posedge clk);
        #1;
        mem_request  = 0;
        write_enable = 0;
        mem_address  = {16'h0, 14'($urandom), 2'b00};
        #3;
        while (write_done !== 1'b1 && waited < TIMEOUT) begin
            if (read_done !== 1'b0) fail("read_done during a store");
            @(posedge clk);
            #4;
            waited++;
        end

        if (write_done !== 1'b1)
            fail($sformatf("store to %h: no write_done after %0d cycles", addr, waited));
        if (memory[addr[15:2]] !== expected[addr[15:2]])
            fail($sformatf("store to %h: memory has %h, expected %h",
                           addr, memory[addr[15:2]], expected[addr[15:2]]));

        @(posedge clk);
        #4;
        if (write_done !== 1'b0 || read_done !== 1'b0) fail("a second answer after a store");
        if (bus_cycles - bus_before != 1)
            fail($sformatf("store to %h: %0d bus cycles, expected 1", addr, bus_cycles - bus_before));
    endtask

    // No request: no answer and no bus cycle
    task automatic idle(input int cycles);
        automatic int bus_before = bus_cycles;
        repeat (cycles) begin
            @(posedge clk);
            #4;
            if (write_done !== 1'b0) fail("write_done without a store waiting");
            if (read_done !== 1'b0)
                fail($sformatf("read_done = %b without a request waiting", read_done));
        end
        if (bus_cycles != bus_before) fail("bus cycle without a request");
    endtask

    task automatic start(input string name, input int lat, input int stalls);
        test_errors = 0;
        $display("%s", name);
        latency = lat;
        stall_percent = stalls;
        reset_cache();
    endtask

    task automatic finish_test;
        idle(3);
        if (test_errors == 0) $display("  ok");
    endtask

    // Addresses from 4 tags and all lines, often close to the previous one,
    // so hits, misses and replaced lines all happen
    task automatic random_loads(input int count, input int store_percent = 0);
        automatic logic [31:0] addr = 0;
        repeat (count) begin
            if ($urandom_range(3) == 0)
                addr = {16'h0, 4'b0, 2'($urandom), 8'($urandom), 2'b00};
            else
                addr = {16'h0, addr[15:2] + 14'd1, 2'b00};
            if ($urandom_range(99) < store_percent) begin
                store(addr, $urandom, 4'($urandom_range(15, 1)));
                if ($urandom_range(1)) load(addr);     // read it back at once
            end else load(addr);
            if ($urandom_range(3) == 0) idle($urandom_range(3, 1));
        end
    endtask

    initial begin
        start("1. First miss: 0x3A5C is filled from 0x3A50", 1, 0);
        load(32'h3A5C);
        finish_test();

        start("2. After one miss, the whole line hits", 1, 0);
        load(32'h3A5C);
        load(32'h3A50);
        load(32'h3A54);
        load(32'h3A58);
        load(32'h3A5C);
        finish_test();

        start("3. The neighbouring lines were not filled", 1, 0);
        load(32'h3A5C);
        load(32'h3A4C);
        load(32'h3A60);
        finish_test();

        start("4. Same line, another tag: replaced, and back again", 1, 0);
        load(32'h3A5C);
        for (int b = 10; b < 16; b++) begin      // tags that differ in one bit
            load(32'h3A5C ^ (32'h1 << b));
            load(32'h3A5C);
        end
        finish_test();

        start("5. Fill all 64 lines, then read all of them again", 1, 0);
        for (int pass = 0; pass < 2; pass++)
            for (int i = 0; i < 256; i++) load(32'h0800 + 4 * i);
        finish_test();

        start("6. Reset empties the cache", 1, 0);
        load(32'h3A5C);
        idle(1);
        reset_cache();
        load(32'h3A5C);
        finish_test();

        start("7. Slow memory: 5 cycles per answer", 5, 0);
        load(32'h3A5C);
        load(32'h3A54);
        load(32'h0254);
        finish_test();

        start("8. The bus stalls half of the time", 1, 50);
        for (int i = 0; i < 20; i++) load(32'h0400 + 16 * i);
        finish_test();

        start("9. 2000 random loads, fast memory", 1, 0);
        random_loads(2000);
        finish_test();

        start("10. 2000 random loads, slow memory that stalls", 3, 30);
        random_loads(2000);
        finish_test();

        start("11. Store to a line in the cache: the next load hits with the new value", 1, 0);
        load(32'h3A5C);
        store(32'h3A5C, 32'h1234_5678, 4'b1111);
        load(32'h3A5C);
        load(32'h3A58);
        finish_test();

        start("12. Byte and halfword stores change only their own bytes", 1, 0);
        load(32'h3A50);
        for (int b = 0; b < 4; b++) begin
            store(32'h3A50, {4{8'(8'hA0 + b)}}, 4'b0001 << b);
            load(32'h3A50);
        end
        store(32'h3A54, 32'hBEEF_BEEF, 4'b1100);
        load(32'h3A54);
        finish_test();

        start("13. Store to a line not in the cache: it stays out", 1, 0);
        store(32'h3A5C, 32'hCAFE_F00D, 4'b1111);
        load(32'h3A5C);
        store(32'h7A5C, 32'h0BAD_CAFE, 4'b1111);   // same place in the cache, another tag
        load(32'h3A5C);
        load(32'h7A5C);
        finish_test();

        start("14. 3000 random loads and stores, fast memory", 1, 0);
        random_loads(3000, 40);
        finish_test();

        start("15. 3000 random loads and stores, slow memory that stalls", 3, 30);
        random_loads(3000, 40);
        finish_test();

        if (errors == 0) $display("PASS");
        else             $display("FAIL (%0d errors)", errors);
        $finish;
    end

endmodule
