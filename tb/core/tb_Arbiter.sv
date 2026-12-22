// Self-checking testbench for Arbiter, with the real ICache and DCache in front of it
// and a simple memory behind it.
//
// 1. Both caches miss in the same cycle: the DCache goes first.
// 2. The DCache asks during an ICache refill: it waits until the refill is over.
// 3. Random fetches, loads and stores at the same time, with fast and slow memory,
//    with and without stalls. Every answer is compared with a model of the memory.
//
// In every cycle: an ACK goes to the cache whose request it answers, and the bus stays
// with that cache until all its ACKs are back.
module tb_Arbiter;
    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    // Fetch and LSU side
    logic [31:0] read_address = 0, mem_address = 0, data_write = 0, load_data;
    logic read_request = 0, mem_request = 0, write_enable = 0;
    logic [3:0] maskwren = 0;
    logic [63:0] fetch_data;
    logic fetch_done, read_done, write_done;

    // Between the caches and the arbiter, named as the caches see them
    logic ibus_CYC, ibus_STB, ibus_WE, ibus_ACK, ibus_STALL;
    logic [31:0] ibus_ADR, ibus_DAT_I;
    logic [3:0] ibus_SEL;
    logic dbus_CYC, dbus_STB, dbus_WE, dbus_ACK, dbus_STALL;
    logic [31:0] dbus_ADR, dbus_DAT_O, dbus_DAT_I;
    logic [3:0] dbus_SEL;

    // Between the arbiter and the memory
    logic CYC, STB, WE, ACK = 0, STALL = 0;
    logic [31:0] ADR, DAT_W, DAT_R;
    logic [3:0] SEL;

    ICache icache (
        .clk(clk), .rst(rst),
        .read_address(read_address), .read_request(read_request),
        .fetched_data(fetch_data), .read_done(fetch_done),
        .CYC_O(ibus_CYC), .STB_O(ibus_STB), .WE_O(ibus_WE), .ADR_O(ibus_ADR), .SEL_O(ibus_SEL),
        .DAT_I(ibus_DAT_I), .ACK_I(ibus_ACK), .STALL_I(ibus_STALL)
    );

    DCache dcache (
        .clk(clk), .rst(rst),
        .mem_address(mem_address), .mem_request(mem_request),
        .data_write(data_write), .write_enable(write_enable), .maskwren(maskwren),
        .fetched_data(load_data), .read_done(read_done), .write_done(write_done),
        .CYC_O(dbus_CYC), .STB_O(dbus_STB), .WE_O(dbus_WE), .ADR_O(dbus_ADR), .SEL_O(dbus_SEL),
        .DAT_O(dbus_DAT_O), .DAT_I(dbus_DAT_I), .ACK_I(dbus_ACK), .STALL_I(dbus_STALL)
    );

    Arbiter dut (
        .clk(clk), .rst(rst),
        .ibus_CYC_I(ibus_CYC), .ibus_STB_I(ibus_STB), .ibus_ADR_I(ibus_ADR),
        .ibus_DAT_O(ibus_DAT_I), .ibus_ACK_O(ibus_ACK), .ibus_STALL_O(ibus_STALL),
        .dbus_CYC_I(dbus_CYC), .dbus_STB_I(dbus_STB), .dbus_WE_I(dbus_WE), .dbus_ADR_I(dbus_ADR),
        .dbus_SEL_I(dbus_SEL), .dbus_DAT_I(dbus_DAT_O),
        .dbus_DAT_O(dbus_DAT_I), .dbus_ACK_O(dbus_ACK), .dbus_STALL_O(dbus_STALL),
        .DAT_I(DAT_R), .ACK_I(ACK), .STALL_I(STALL),
        .DAT_O(DAT_W), .ADR_O(ADR), .CYC_O(CYC), .STB_O(STB), .SEL_O(SEL), .WE_O(WE)
    );

    int errors = 0;
    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    // ---------------- Memory: one port, ACKs in order after `latency` cycles ----------------
    localparam int WORDS = 4096;
    logic [31:0] mem [WORDS], model [WORDS];
    int latency = 1, stalls = 0, now = 0;
    logic [31:0] data_queue [$];
    int due_queue [$];

    always @(posedge clk) begin
        now <= now + 1;
        STALL <= $urandom_range(99) < stalls;
        ACK <= 0;
        DAT_R <= 32'hDEAD_BEEF;                       // counts only with ACK
        if (rst) begin
            data_queue = {}; due_queue = {};
        end else begin
            if (CYC && STB && !STALL) begin
                data_queue.push_back(WE ? 32'hDEAD_BEEF : mem[ADR[13:2]]);
                due_queue.push_back(now + latency - 1);
                if (WE) for (int b = 0; b < 4; b++)
                    if (SEL[b]) mem[ADR[13:2]][8*b +: 8] <= DAT_W[8*b +: 8];
            end
            if (due_queue.size() > 0 && due_queue[0] <= now) begin
                ACK <= 1;
                DAT_R <= data_queue.pop_front();
                void'(due_queue.pop_front());
            end
        end
    end

    // ---------------- Who asked, and who gets the answer ----------------
    int asked [$];                                    // 1: ICache, 0: DCache
    int ibus_acks = 0, dbus_acks = 0, waited = 0, held = 0;
    logic ibus_take, dbus_take;
    assign ibus_take = ibus_CYC && ibus_STB && !ibus_STALL;
    assign dbus_take = dbus_CYC && dbus_STB && !dbus_STALL;

    always @(negedge clk) if (rst) asked = {}; else begin
        if (ibus_ACK && dbus_ACK) fail("both caches got the ACK");
        if (ACK !== (ibus_ACK || dbus_ACK)) fail("an ACK got lost or came from nowhere");
        if (ACK) begin
            if (asked.size() == 0) fail("an ACK without a request");
            else if (asked.pop_front() != int'(ibus_ACK)) fail("the ACK went to the wrong cache");
        end
        if (ibus_take && dbus_take) fail("both caches think their request was taken");
        if ((CYC && STB && !STALL) !== (ibus_take || dbus_take))
            fail("the memory and the caches disagree about a request");
        if (asked.size() > 0 && !CYC) fail("CYC_O dropped before the last ACK");
        if (asked.size() > 0 && (asked[0] ? dbus_take : ibus_take)) fail("the bus changed owner too early");
        if (!ibus_CYC && !dbus_CYC && (CYC || STB)) fail("a request on the bus, but nobody asked");
        if (ibus_take && (WE !== 0 || SEL !== 4'b1111 || ADR !== ibus_ADR)) fail("wrong ICache request");
        if (dbus_take && (WE !== dbus_WE || SEL !== dbus_SEL || ADR !== dbus_ADR || DAT_W !== dbus_DAT_O))
            fail("wrong DCache request");
        if (ibus_take) asked.push_back(1);
        if (dbus_take) asked.push_back(0);
        if (ibus_ACK) ibus_acks++;
        if (dbus_ACK) dbus_acks++;
        if (ibus_CYC && dbus_CYC) begin
            if (ibus_take || ibus_ACK) held++;        // the DCache waits for a refill
            if (dbus_take || dbus_ACK) waited++;      // the ICache waits for the DCache
        end
    end

    // ---------------- Fetches, loads and stores ----------------
    // Inputs change just after the clock edge, and answers are looked at just before the next
    int fetches = 0, loads = 0, stores = 0;

    task automatic fetch(input logic [31:0] address);
        int n = 0;
        @(posedge clk); #1 read_address = address; read_request = 1;
        @(posedge clk); #1 read_request = 0;
        #8;
        while (!fetch_done && n < 2000) begin #10; n++; end
        if (!fetch_done) fail("a fetch got no answer");
        else if (fetch_data !== {model[address[13:2] + 1], model[address[13:2]]})
            fail($sformatf("fetch %h: got %h", address, fetch_data));
        fetches++;
    endtask

    task automatic access(input logic [31:0] address, input logic store, input logic [31:0] data,
                          input logic [3:0] mask);
        int n = 0;
        @(posedge clk); #1 mem_address = address; write_enable = store; data_write = data; maskwren = mask;
        mem_request = 1;
        @(posedge clk); #1 mem_request = 0;
        #8;
        while (!(store ? write_done : read_done) && n < 2000) begin #10; n++; end
        if (!(store ? write_done : read_done)) fail("a load or store got no answer");
        else if (store) begin
            for (int b = 0; b < 4; b++) if (mask[b]) model[address[13:2]][8*b +: 8] = data[8*b +: 8];
            stores++;
        end else begin
            if (load_data !== model[address[13:2]])
                fail($sformatf("load %h: got %h, expected %h", address, load_data, model[address[13:2]]));
            loads++;
        end
    endtask

    task automatic reset();
        @(posedge clk); #1 rst = 1;
        repeat (3) @(posedge clk);
        #1 rst = 0;
    endtask

    // Fetches read 0x0000-0x1FFF, loads and stores use 0x2000-0x3FFF: the ICache doesn't see stores.
    // Each range is larger than its cache, so both miss often
    task automatic random_run(input int count, input int bus_latency, input int bus_stalls);
        latency = bus_latency; stalls = bus_stalls;
        reset();
        fork
            repeat (count) begin
                fetch({19'b0, 13'($urandom) & 13'h1FF8});
                repeat ($urandom_range(3)) @(posedge clk);
            end
            repeat (count) begin
                access({18'b0, 1'b1, 13'($urandom) & 13'h1FFC}, 1'($urandom), $urandom, 4'($urandom));
                repeat ($urandom_range(3)) @(posedge clk);
            end
        join
        if (errors == 0) $display("ok: %0d fetches and %0d loads/stores, latency %0d, %0d%% stalls",
                                  count, count, bus_latency, bus_stalls);
    endtask

    int first;
    initial begin
        for (int i = 0; i < WORDS; i++) begin mem[i] = $urandom; model[i] = mem[i]; end

        // 1. Both miss in the same cycle
        reset();
        ibus_acks = 0; dbus_acks = 0; first = -1;
        fork
            fetch(32'h0000_0100);
            access(32'h0000_2100, 0, 0, 0);
            begin wait (ACK); #1 first = dbus_ACK; end
        join
        if (first != 1) fail("the DCache should go first");
        if (ibus_acks != 8 || dbus_acks != 4) fail("expected 8 words for the ICache and 4 for the DCache");

        // 2. A load that misses, and later a store, during an ICache refill
        for (int s = 0; s < 2; s++) begin
            reset();
            ibus_acks = 0; dbus_acks = 0; first = -1;
            fork
                fetch(32'h0000_0200);
                begin
                    repeat (4) @(posedge clk);
                    access(32'h0000_2200, 1'(s), 32'h1234_5678, 4'b1111);
                end
                begin wait (dbus_ACK); #1 first = ibus_acks; end
            join
            if (first != 8) fail($sformatf("the DCache got the bus after %0d of 8 words", first));
        end
        if (errors == 0) $display("ok: the DCache goes first, and a refill isn't interrupted");

        // 3. Random
        random_run(3000, 1, 0);
        random_run(3000, 1, 30);
        random_run(2000, 4, 0);
        random_run(2000, 10, 50);
        for (int i = 0; i < WORDS; i++) if (mem[i] !== model[i]) fail($sformatf("memory word %0d", i));
        if (held < 100 || waited < 100) fail("the caches hardly ever competed");

        if (errors == 0) $display("PASS: %0d fetches, %0d loads, %0d stores", fetches, loads, stores);
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end
endmodule
