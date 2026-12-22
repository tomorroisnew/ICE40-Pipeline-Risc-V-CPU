// Self-checking testbench for the I-cache's lookup only: hits and misses.
// It needs no working refill: the testbench fills the cache itself after each
// reset, and the bus never answers. Every row holds a known tag and 64 bits of
// data, and every line is valid except the one holding row 200.
// tb_ICache tests the whole cache, refill included.
//
// The testbench plays the fetcher. It drives read_address and read_request
// just after a rising edge, as the fetcher's pc changes on that edge, and
// reads the outputs later in the same cycle. The protocol it checks:
//   - The cache takes read_address on a rising edge where read_request is 1.
//   - A hit answers in the next cycle: read_done = 1 with the 64 bits.
//   - Exactly one answer per request: read_done is 0 when nothing is asked.
//   - The address may change right after the request edge (the fetcher has
//     moved on to the next pc); the answer is still for the requested address.
//   - On a hit, the fetcher sends the next request in the same cycle, so hits
//     can follow each other every cycle.
//   - A miss gets no answer, because the bus never sends an ACK here.
module tb_ICacheHit;

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    logic [31:0] read_address = 0;
    logic        read_request = 0;
    logic [63:0] fetched_data;
    logic        read_done;

    ICache dut (
        .clk(clk), .rst(rst),
        .read_address(read_address), .read_request(read_request),
        .fetched_data(fetched_data), .read_done(read_done),
        .DAT_I(32'h0), .ACK_I(1'b0), .STALL_I(1'b0),
        .ADR_O(), .CYC_O(), .STB_O()
    );

    localparam logic [7:0] INVALID_ROW   = 8'd200;
    // 1 with a valid bit per row, 4 with one per 32-byte line
    localparam int         ROWS_PER_LINE = 256 / $bits(dut.valid_line);
    localparam int         MISS_WAIT    = 20;   // cycles a miss is watched

    int errors = 0, test_errors = 0;

    // Each line holds a different tag, so a wrong tag compare is caught
    function automatic logic [14:0] stored_tag(input logic [7:0] line);
        return {~line[4:0], 5'b01101, line[4:0] ^ 5'b10110};
    endfunction

    function automatic logic [31:0] addr_of(input logic [14:0] tag, input logic [7:0] line);
        return {6'h0, tag, line, 3'b000};
    endfunction

    // The address that hits in line `line`
    function automatic logic [31:0] hit_addr(input logic [7:0] line);
        return addr_of(stored_tag(line), line);
    endfunction

    function automatic logic [63:0] data_of(input logic [14:0] tag, input logic [7:0] line);
        return {1'b0, tag, line, 8'hA5, 1'b1, tag, line, 8'h5A};
    endfunction

    task automatic fail(input string msg);
        test_errors++;
        errors++;
        $display("  FAIL t=%0t: %s", $time, msg);
    endtask

    // Reset the cache, then fill it: every line valid except INVALID_ROW's
    task automatic reset_and_fill;
        rst = 1;
        read_request = 0;
        read_address = 0;
        repeat (2) @(posedge clk);
        #1 rst = 0;
        for (int i = 0; i < 256; i++)
            dut.cache_memory[i] = {stored_tag(8'(i)), data_of(stored_tag(8'(i)), 8'(i))};
        dut.valid_line = '1;
        dut.valid_line[INVALID_ROW / ROWS_PER_LINE] = 1'b0;
    endtask

    // One clock cycle: drive the inputs just after the rising edge, read the
    // outputs before the next one.
    task automatic cycle(input logic [31:0] addr, input logic req,
                         output logic done, output logic [63:0] data);
        @(posedge clk);
        #1;
        read_address = addr;
        read_request = req;
        #3;
        done = read_done;
        data = fetched_data;
    endtask

    task automatic expect_answer(input string what, input logic done,
                                 input logic [63:0] data, input logic [63:0] want);
        if (done !== 1'b1)
            fail($sformatf("%s: read_done = %b, expected 1", what, done));
        else if (data !== want)
            fail($sformatf("%s: fetched_data = %h, expected %h", what, data, want));
    endtask

    task automatic expect_none(input string what, input logic done);
        if (done !== 1'b0)
            fail($sformatf("%s: read_done = %b, expected 0 (no request waiting)", what, done));
    endtask

    task automatic start(input string name);
        test_errors = 0;
        $display("%s", name);
        reset_and_fill();
    endtask

    task automatic finish_test;
        if (test_errors == 0) $display("  ok");
    endtask

    logic        done;
    logic [63:0] data;
    logic [31:0] a;

    initial begin
        // 1. One hit, address held: one answer in the next cycle, then nothing
        start("1. Hit, address held after the request");
        a = hit_addr(8'd5);
        cycle(a, 1, done, data);
        cycle(a, 0, done, data);
        expect_answer("cycle after the request", done, data, data_of(stored_tag(8'd5), 8'd5));
        for (int i = 0; i < 3; i++) begin
            cycle(a, 0, done, data);
            expect_none($sformatf("%0d cycles after the answer", i + 1), done);
        end
        finish_test();

        // 2. One hit, then the address moves on (the fetcher's pc changes on
        //    the request edge): the answer is still for the requested address
        start("2. Hit, address moves on right after the request");
        a = hit_addr(8'd20);
        cycle(a, 1, done, data);
        cycle(addr_of(~stored_tag(8'd20), 8'd21), 0, done, data);   // next line, another tag
        expect_answer("cycle after the request", done, data, data_of(stored_tag(8'd20), 8'd20));
        cycle(32'h0000_0000, 0, done, data);
        expect_none("cycle after the answer", done);
        finish_test();

        // 3. Hits back to back: a new request in every cycle an answer arrives
        start("3. Four hits back to back");
        for (int i = 0; i < 5; i++) begin
            cycle(hit_addr(8'(40 + i)), i < 4, done, data);
            if (i > 0)
                expect_answer($sformatf("answer %0d", i - 1), done, data,
                              data_of(stored_tag(8'(40 + i - 1)), 8'(40 + i - 1)));
        end
        cycle(32'h0, 0, done, data);
        expect_none("cycle after the last answer", done);
        finish_test();

        // 4. Miss: the line is not valid
        start("4. Miss on a line that is not valid: no answer");
        a = addr_of(stored_tag(INVALID_ROW), INVALID_ROW);
        cycle(a, 1, done, data);
        for (int i = 0; i < MISS_WAIT; i++) begin
            cycle(a + 8, 0, done, data);
            if (done === 1'b1) begin
                fail($sformatf("read_done = 1 %0d cycles after a miss", i + 1));
                break;
            end
        end
        finish_test();

        // 5. Miss: the line is valid but holds another tag
        start("5. Miss on a valid line with another tag: no answer");
        a = addr_of(stored_tag(8'd9) ^ 15'b1, 8'd9);
        cycle(a, 1, done, data);
        for (int i = 0; i < MISS_WAIT; i++) begin
            cycle(a, 0, done, data);
            if (done === 1'b1) begin
                fail($sformatf("read_done = 1 %0d cycles after a miss", i + 1));
                break;
            end
        end
        finish_test();

        // 6. No request: an address that would hit must not be answered
        start("6. No request, hitting address on the inputs: no answer");
        a = hit_addr(8'd12);
        for (int i = 0; i < 5; i++) begin
            cycle(a, 0, done, data);
            expect_none($sformatf("cycle %0d", i), done);
        end
        finish_test();

        // 7. A hit must not change other lines: a later hit elsewhere still hits
        start("7. Hit on line 5, then a hit on line 9");
        cycle(hit_addr(8'd5), 1, done, data);
        cycle(hit_addr(8'd5), 0, done, data);
        expect_answer("first hit (line 5)", done, data, data_of(stored_tag(8'd5), 8'd5));
        cycle(hit_addr(8'd9), 1, done, data);
        cycle(hit_addr(8'd9), 0, done, data);
        expect_answer("second hit (line 9)", done, data, data_of(stored_tag(8'd9), 8'd9));
        if ($countones(dut.valid_line) != $bits(dut.valid_line) - 1)
            fail("valid bits changed after a hit");
        finish_test();

        if (errors == 0) $display("PASS");
        else             $display("FAIL (%0d errors)", errors);
        $finish;
    end

endmodule
