// Self-checking testbench for the whole I-cache: lookup and refill over a
// pipelined Wishbone bus. It looks only at the ports, never inside the cache.
// tb_ICacheHit tests the lookup alone, without a working refill.
//
// The testbench plays both neighbours:
//   - The fetcher: one request at a time. Right after the request edge it puts
//     another address on read_address, as the real pc moves on.
//   - The memory: answers each request `latency` cycles later, in order, and
//     raises STALL_I at random when `stall_percent` is not 0.
//
// What it expects: 2 KB, direct-mapped, 32-byte lines, tag = address [25:11].
//   - Address bits 26 and up are ignored: fetch can never reach a device (bit 26).
//   - A hit answers in the cycle after the request and leaves the bus alone.
//   - A miss reads the 8 words of the line in order, in one bus cycle, and
//     then answers once.
module tb_ICache;

    localparam int WORDS   = 8;     // words in a line
    localparam int TIMEOUT = 500;   // cycles to wait for one answer

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    logic [31:0] read_address = 0;
    logic        read_request = 0;
    logic [63:0] fetched_data;
    logic        read_done;

    logic [31:0] DAT_I = 0;
    logic        ACK_I = 0, STALL_I = 0;
    logic [31:0] ADR_O;
    logic        CYC_O, STB_O;

    ICache dut (
        .clk(clk), .rst(rst),
        .read_address(read_address), .read_request(read_request),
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

    // Every word of the memory is different, so a wrong or swapped word shows
    function automatic logic [31:0] word_at(input logic [31:0] addr);
        return {addr[15:0] ^ addr[31:16] ^ 16'hA5C3, addr[15:0]};
    endfunction

    int latency = 1;         // cycles from a request to its ACK, at least 1
    int stall_percent = 0;   // how often STALL_I is 1

    int          now = 0;
    int          bus_cycles = 0;   // how many times CYC_O went up
    int          accepted = 0;     // requests taken in this bus cycle
    int          answered = 0;     // ACKs the cache has seen in this bus cycle
    logic [31:0] line_start;       // line the current refill has to read
    logic        cyc_before = 0, held = 0;
    logic [31:0] held_address;
    logic [31:0] wait_address [$];
    int          wait_until [$];

    always @(posedge clk) begin
        now <= now + 1;
        ACK_I   <= 0;
        DAT_I   <= 32'hDEAD_BEEF;   // only meaningful together with ACK_I
        STALL_I <= $urandom_range(99) < stall_percent;

        if (rst) begin
            wait_address.delete();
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
                if (accepted >= WORDS)
                    fail($sformatf("request %0d of a refill: a line has only 8 words", accepted + 1));
                else if (ADR_O !== line_start + 4 * accepted)
                    fail($sformatf("word %0d of the refill: ADR_O = %h, expected %h",
                                   accepted, ADR_O, line_start + 4 * accepted));
                accepted = accepted + 1;
                wait_address.push_back(ADR_O);
                wait_until.push_back(now + latency - 1);
            end

            if (!CYC_O && cyc_before) begin
                if (answered != WORDS)
                    fail($sformatf("CYC_O went to 0 after %0d ACKs, expected 8", answered));
                wait_address.delete();
                wait_until.delete();
                accepted = 0;
                answered = 0;
            end
            cyc_before <= CYC_O;

            if (wait_until.size() > 0 && wait_until[0] <= now) begin
                ACK_I <= 1;
                DAT_I <= word_at(wait_address[0]);
                void'(wait_address.pop_front());
                void'(wait_until.pop_front());
            end
        end
    end

    // ---- Fetcher -----------------------------------------------------------

    // What the cache must hold: the tag of each of the 64 lines
    logic [14:0] model_tag [64];
    logic       model_valid [64];

    task automatic reset_cache;
        rst = 1;
        read_request = 0;
        repeat (2) @(posedge clk);
        #1 rst = 0;
        for (int i = 0; i < 64; i++) model_valid[i] = 0;
    endtask

    // One request and its answer. Returns in the cycle of the answer, so the
    // next fetch asks in that same cycle, as the real fetcher does.
    task automatic fetch(input logic [31:0] addr);
        automatic logic [5:0]  line = addr[10:5];
        automatic logic        hit  = model_valid[line] && model_tag[line] == addr[25:11];
        automatic int          bus_before = bus_cycles;
        automatic int          waited = 1;
        automatic logic [63:0] want = {word_at({6'b0, addr[25:0]} + 4), word_at({6'b0, addr[25:0]})};

        line_start   = {6'b0, addr[25:5], 5'b0};
        read_address = addr;
        read_request = 1;
        @(posedge clk);
        #1;
        read_request = 0;
        read_address = {29'($urandom), 3'b000};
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
        model_tag[line]   = addr[25:11];
    endtask

    // No request: no answer and no bus cycle
    task automatic idle(input int cycles);
        automatic int bus_before = bus_cycles;
        repeat (cycles) begin
            @(posedge clk);
            #4;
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
    task automatic random_fetches(input int count);
        automatic logic [31:0] addr = 0;
        repeat (count) begin
            if ($urandom_range(3) == 0)
                // Half of the time also one of the upper address bits, cached or ignored
                addr = {16'($urandom_range(1)) << $urandom_range(15), 3'b0, 2'($urandom), 8'($urandom), 3'b000};
            else
                addr = {addr[31:16], addr[15:3] + 13'd1, 3'b000};
            fetch(addr);
            if ($urandom_range(3) == 0) idle($urandom_range(3, 1));
        end
    endtask

    initial begin
        start("1. First miss: 0x1828 is filled from 0x1820", 1, 0);
        fetch(32'h1828);
        finish_test();

        start("2. After one miss, the whole line hits", 1, 0);
        fetch(32'h1828);
        fetch(32'h1820);
        fetch(32'h1828);
        fetch(32'h1830);
        fetch(32'h1838);
        finish_test();

        start("3. The neighbouring lines were not filled", 1, 0);
        fetch(32'h1828);
        fetch(32'h1818);
        fetch(32'h1840);
        finish_test();

        start("4. Same line, another tag: replaced, and back again", 1, 0);
        fetch(32'h1828);
        fetch(32'h0828);
        fetch(32'h0838);
        fetch(32'h1828);
        finish_test();

        start("5. Fill all 64 lines, then read all of them again", 1, 0);
        for (int pass = 0; pass < 2; pass++)
            for (int i = 0; i < 256; i++) fetch(32'h0800 + 8 * i);
        finish_test();

        start("6. Reset empties the cache", 1, 0);
        fetch(32'h1828);
        idle(1);
        reset_cache();
        fetch(32'h1828);
        finish_test();

        start("7. Slow memory: 5 cycles per answer", 5, 0);
        fetch(32'h1828);
        fetch(32'h1830);
        fetch(32'h0028);
        finish_test();

        start("8. The bus stalls half of the time", 1, 50);
        for (int i = 0; i < 20; i++) fetch(32'h0400 + 32 * i);
        finish_test();

        start("9. 2000 random fetches, fast memory", 1, 0);
        random_fetches(2000);
        finish_test();

        start("10. 2000 random fetches, slow memory that stalls", 3, 30);
        random_fetches(2000);
        finish_test();

        if (errors == 0) $display("PASS");
        else             $display("FAIL (%0d errors)", errors);
        $finish;
    end

endmodule
