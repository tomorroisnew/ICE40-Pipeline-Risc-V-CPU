// Self-checking testbench for PrfLSU.
//
// The testbench plays the ROB, the issue queue, write-back and the memory:
//   - instructions get their rob_idx in program order and execute in a random
//     order. Some aren't loads or stores: the LSU must ignore their rows;
//   - the oldest one commits after its result was written back. An instruction
//     that isn't a load or store sometimes flushes, as a wrong branch does;
//   - write-back sometimes doesn't take the result (the LSU must hold it);
//   - the memory answers one cycle after the address. In all other cycles its
//     output is random, like the instructions that fetch reads.
//
// Checks: only the oldest instruction uses the memory, once, with the right
// address, data and mask; its result comes once, with the right value and pd;
// nothing gets stuck. Errors are counted per kind of instruction.
module tb_PrfLSU;
    import cpu_pkg::*;

    localparam int CYCLES = 20000;         // per part

    logic clk = 0, rst = 1, flush = 0;
    always #5 clk = ~clk;

    logic [31:0] rdata0 = 0, rdata1 = 0;
    logic [7:0] unit_valid = 0, taken = 0;
    logic [5:0] pd = 0;
    logic [ROB_BITS-1:0] rob_idx = 0, rob_head = 0;
    instruction_entry_t payload = '0;
    prf_exec_result_t result;
    logic unit_ready, fetch_blocked;

    logic [63:0] data_read = 0;
    logic read_done = 0, write_done;
    logic [31:0] mem_address, data_write;
    logic write_enable;
    logic [3:0] maskwren;

    PrfLSU dut (.*);

    assign write_done = (fetch_blocked === 1'b1) && (write_enable === 1'b1);

    // The outputs just before the clock edge
    logic fetch_blocked_q, unit_ready_q;
    always_ff @(posedge clk) begin
        fetch_blocked_q <= fetch_blocked;
        unit_ready_q    <= unit_ready;
    end

    // ---------------- Instructions ----------------
    localparam int KINDS = 8;
    localparam int LW = 0, LB = 1, LBU = 2, LH = 3, LHU = 4, SW = 5, SH = 6, SB = 7;
    localparam int OTHER = 8;              // not a load or store

    function automatic string name_of(input int kind);
        case (kind)
            LW: return "lw ";  LB: return "lb ";  LBU: return "lbu"; LH: return "lh ";
            LHU: return "lhu"; SW: return "sw ";  SH: return "sh ";  SB: return "sb ";
            default: return "other";
        endcase
    endfunction

    function automatic logic is_store(input int kind);
        return kind >= SW && kind <= SB;
    endfunction

    function automatic int size_of(input int kind);
        case (kind)
            LW, SW:      return 4;
            LH, LHU, SH: return 2;
            default:     return 1;
        endcase
    endfunction

    function automatic logic [31:0] encode(input int kind, input logic [11:0] imm);
        logic [31:0] i;
        i = $urandom;                      // the registers don't matter here
        case (kind)
            LW: i[14:12] = 2;  LB: i[14:12] = 0;  LBU: i[14:12] = 4; LH: i[14:12] = 1;
            LHU: i[14:12] = 5; SW: i[14:12] = 2;  SH: i[14:12] = 1;  SB: i[14:12] = 0;
            default: ;
        endcase
        if (kind == OTHER) i[6:0] = 7'h33;
        else if (is_store(kind)) begin
            i[6:0] = 7'h23; i[31:25] = imm[11:5]; i[11:7] = imm[4:0];
        end else begin
            i[6:0] = 7'h03; i[31:20] = imm;
        end
        return i;
    endfunction

    // ---------------- The ROB and the memory ----------------
    int          kind     [ROB_SIZE];
    logic [31:0] address  [ROB_SIZE];
    logic [31:0] value    [ROB_SIZE];             // what a store writes
    logic [5:0]  dest     [ROB_SIZE];
    logic        executed [ROB_SIZE], sent [ROB_SIZE], finished [ROB_SIZE], ready [ROB_SIZE];
    logic [ROB_BITS-1:0] head, tail;
    int          count;
    logic [7:0]  mem [128];                // one byte each; only address[6:0] counts

    int errors = 0, checks = 0, part_errors, flushes = 0, held = 0, waited = 0;
    int bad [KINDS + 1], good [KINDS + 1];

    task automatic fail(input int k, input string msg);
        errors++; part_errors++;
        bad[k]++;
        if (bad[k] <= 2) $display("  FAIL t=%0t %s: %s", $time, name_of(k), msg);
    endtask

    function automatic logic [31:0] load_value(input int k, input logic [31:0] a);
        logic [6:0] b;
        b = a[6:0];
        case (k)
            LB:  return {{24{mem[b][7]}}, mem[b]};
            LBU: return {24'b0, mem[b]};
            LH:  return {{16{mem[b + 7'd1][7]}}, mem[b + 7'd1], mem[b]};
            LHU: return {16'b0, mem[b + 7'd1], mem[b]};
            default: return {mem[b + 7'd3], mem[b + 7'd2], mem[b + 7'd1], mem[b]};
        endcase
    endfunction

    task automatic restart();
        rst = 1; flush = 0; unit_valid = 0; taken = 0; read_done = 0;
        head = 0; tail = 0; count = 0; rob_head = 0;
        repeat (2) @(posedge clk);
        #1 rst = 0;
    endtask

    // allowed: which kinds may appear, one bit each
    task automatic run(input string title, input logic [KINDS-1:0] allowed);
        logic can_execute, wb_valid, accept, do_commit;
        logic [ROB_BITS-1:0] wb_idx, e;
        int idle, k;
        logic [11:0] imm;
        logic [3:0] mask;
        logic [31:0] expected;

        $display("-- %s", title);
        part_errors = 0;
        restart();
        can_execute = 1; wb_valid = 0; wb_idx = 0; idle = 0;
        for (int i = 0; i < 128; i++) mem[i] = $urandom;

        for (int cycle = 0; cycle < CYCLES; cycle++) begin
            // ---- Inputs of this cycle ----
            rob_head = head;
            do_commit = count != 0 && ready[head];
            flush = do_commit && kind[head] == OTHER && $urandom % 6 == 0;

            // Execute a random instruction that hasn't yet
            unit_valid = 0;
            rdata0 = $urandom; rdata1 = $urandom; pd = $urandom; rob_idx = $urandom;
            payload = {$urandom, $urandom, $urandom};
            if (can_execute && count != 0 && $urandom % 4 != 0) begin
                e = head + ROB_BITS'($urandom % count);
                if ($urandom % 8 == 0) e = head;       // so a big ROB doesn't wait too long
                if (!executed[e]) begin
                    imm = $urandom;
                    rob_idx = e;
                    pd = dest[e];
                    rdata0 = address[e] - {{20{imm[11]}}, imm};
                    rdata1 = value[e];
                    payload.instruction = encode(kind[e], imm);
                    unit_valid[(kind[e] == OTHER) ? ALU1 : LSU] = 1;
                end
            end
            #1;

            // ---- The memory ----
            checks++;
            k = (count != 0) ? kind[head] : OTHER;
            if (fetch_blocked !== 1'b0 && fetch_blocked !== 1'b1) fail(k, "fetch_blocked is unknown");
            if (fetch_blocked !== 1'b1 && write_enable !== 1'b0)
                fail(k, $sformatf("write_enable = %b without fetch_blocked", write_enable));
            if (fetch_blocked === 1'b1) begin
                if (count == 0 || k == OTHER || !executed[head]) fail(k, "uses the memory, but the oldest instruction doesn't need it");
                else if (sent[head]) fail(k, "uses the memory a second time");
                else begin
                    if (mem_address[31:2] !== address[head][31:2])
                        fail(k, $sformatf("mem_address = %h, expected %h", mem_address, {address[head][31:2], 2'b00}));
                    if (write_enable !== is_store(k))
                        fail(k, $sformatf("write_enable = %b", write_enable));
                    if (is_store(k)) begin
                        mask = 4'((size_of(k) == 4 ? 15 : size_of(k) == 2 ? 3 : 1) << address[head][1:0]);
                        expected = value[head] << (8 * address[head][1:0]);
                        if (maskwren !== mask) fail(k, $sformatf("address %h: maskwren = %b, expected %b", address[head], maskwren, mask));
                        for (int b = 0; b < 4; b++)
                            if (mask[b] && data_write[8*b +: 8] !== expected[8*b +: 8])
                                fail(k, $sformatf("address %h: data_write = %h, byte %0d should be %h", address[head], data_write, b, expected[8*b +: 8]));
                    end
                end
            end

            // ---- The result ----
            if (result.done !== 1'b0 && result.done !== 1'b1) fail(k, "result.done is unknown");
            accept = result.done === 1'b1 && $urandom % 5 != 0;
            taken = 0;
            if (accept) taken[LSU] = 1;
            else if ($urandom % 2) taken[($urandom % 2) ? ALU1 : BRU] = 1;
            #1;
            checks++;
            if (unit_ready !== !(result.done && !accept))
                fail(k, $sformatf("unit_ready = %b, done = %b, taken = %b", unit_ready, result.done, accept));
            if (result.done === 1'b1) begin
                if (!accept) held++;
                if (count == 0 || k == OTHER || result.rob_idx !== head) fail(k, $sformatf("a result for rob_idx %0d, but the oldest is %0d", result.rob_idx, head));
                else if (finished[head]) fail(k, "a second result");
                else begin
                    if (!sent[head] && !(fetch_blocked && is_store(k))) fail(k, "a result before it used the memory");
                    if (result.flush !== 1'b0) fail(k, "result.flush is set");
                    if (result.pd !== dest[head]) fail(k, $sformatf("pd = %0d, expected %0d", result.pd, dest[head]));
                    expected = load_value(k, address[head]);
                    if (!is_store(k) && result.value !== expected)
                        fail(k, $sformatf("address %h: value = %h, expected %h", address[head], result.value, expected));
                    else good[k]++;
                end
            end

            // ---- The clock edge ----
            @(posedge clk);
            #1;
            idle++;
            read_done = 0;
            data_read = {$urandom, $urandom};
            if (wb_valid) ready[wb_idx] = 1;
            wb_valid = 0;
            if (fetch_blocked_q && count != 0 && k != OTHER) begin
                sent[head] = 1;
                if (is_store(k)) begin
                    for (int b = 0; b < size_of(k); b++) mem[7'(address[head][6:0] + b)] = value[head][8*b +: 8];
                end else begin
                    read_done = 1;
                    for (int b = 0; b < 8; b++) data_read[8*b +: 8] = mem[{address[head][6:3], 3'(b)}];
                end
            end
            if (accept) begin
                finished[head] = 1;
                wb_valid = 1; wb_idx = head;
            end
            if (unit_valid != 0) begin
                executed[rob_idx] = 1;
                if (kind[rob_idx] == OTHER) ready[rob_idx] = 1;
                else if (rob_idx != head) waited++;
            end
            can_execute = unit_ready_q;

            // Commit the oldest, then take in a new instruction
            if (do_commit) begin head = head + 1'b1; count--; idle = 0; end
            if (flush) begin
                head = 0; tail = 0; count = 0; wb_valid = 0; read_done = 0;
                flushes++;
                can_execute = 1;
            end else if (count < ROB_SIZE && $urandom % 4 != 0) begin
                kind[tail] = OTHER;
                if ($urandom % 3 != 0) do kind[tail] = $urandom % KINDS; while (!allowed[kind[tail]]);
                address[tail] = $urandom;
                if ($urandom % 2) address[tail][6:3] = 0;      // often the same words
                address[tail] = address[tail] & ~(size_of(kind[tail]) - 1);
                value[tail] = $urandom;
                dest[tail] = is_store(kind[tail]) ? 6'd0 : 6'($urandom % 40);
                executed[tail] = 0; sent[tail] = 0; finished[tail] = 0; ready[tail] = 0;
                tail = tail + 1'b1; count++;
            end

            if (idle == 100) begin
                fail(k, "stuck: nothing committed for 100 cycles");
                restart();
                can_execute = 1; wb_valid = 0; idle = 0;
            end
        end
        $display("   %s", part_errors == 0 ? "ok" : $sformatf("%0d errors", part_errors));
    endtask

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfLSU);
        for (int i = 0; i <= KINDS; i++) begin bad[i] = 0; good[i] = 0; end

        run("1. lw",                8'b0000_0001);
        run("2. lw and sw",         8'b0010_0001);
        run("3. lw, sw, sh and sb", 8'b1110_0001);
        run("4. lb and lbu",        8'b0000_0110);
        run("5. lh and lhu",        8'b0001_1000);
        run("6. everything",        8'b1111_1111);

        $display("-- results per instruction");
        for (int i = 0; i < KINDS; i++)
            $display("   %s  %0d right, %0d errors", name_of(i), good[i], bad[i]);
        $display("   %0d flushes, %0d executed before they were the oldest, %0d cycles a result had to wait",
                 flushes, waited, held);
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
