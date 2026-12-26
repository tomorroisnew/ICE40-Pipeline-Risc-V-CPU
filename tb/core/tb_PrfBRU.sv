// Self-checking testbench for the branch unit of the one-width-prf back end.
//
// 1. Each instruction alone: value, flush and redirect_pc, with edge values and
//    random ones. Prints one line per instruction.
// 2. Named situations: which address is kept when several guesses are wrong, and
//    keeping a result until it is taken.
// 3. Random: a small model of the ROB and write-back sends instructions out of
//    order, delays `taken`, commits in order and flushes.
//
// redirect_pc is only checked in the cycle of a flush: that is when fetch uses it.
// redirect_valid must be 1 from the cycle after a wrong guess until the flush.
// Signed compares are worked out without $signed, so the same mistake can't hide
// in both the unit and the test.
module tb_PrfBRU;
    import cpu_pkg::*;

    localparam int RANDOM = 1000;
    localparam int CYCLES = 100000;

    logic clk = 0, rst = 1, flush = 0;
    always #5 clk = ~clk;

    logic [31:0] rdata0 = '0, rdata1 = '0;
    logic [7:0]  unit_valid = '0, taken = '0;
    logic [5:0]  pd = '0;
    logic [ROB_BITS-1:0]  rob_idx = '0, rob_head = '0;
    instruction_entry_t payload = '0;
    prf_exec_result_t   result;
    logic        unit_ready, redirect_valid;
    logic [31:0] redirect_pc;

    PrfBRU dut (.*);

    typedef enum int { BEQ, BNE, BLT, BGE, BLTU, BGEU, JAL, JALR } op_e;
    localparam int OPS = 8;

    int errors = 0, checks = 0, group_errors = 0;

    // Compares, counts, and prints the first few failures of a group
    task automatic check(input string what, input logic [31:0] got, exp);
        checks++;
        if (got !== exp) begin
            errors++;
            group_errors++;
            if (group_errors <= 4)
                $display("  FAIL t=%0t %s = %h, expected %h", $time, what, got, exp);
        end
    endtask

    task automatic report(input string name);
        if (group_errors == 0) $display("ok   %s", name);
        else $display("FAIL %s: %0d wrong checks", name, group_errors);
        group_errors = 0;
    endtask

    // --- Instructions and what they should do ----------------------------------
    function automatic logic [31:0] encode(input op_e op, input logic [31:0] off);
        logic [4:0] rs1, rs2, rd;
        logic [2:0] f3;
        rs1 = 5'($urandom); rs2 = 5'($urandom); rd = 5'($urandom);
        case (op)
            BEQ:  f3 = 3'b000;
            BNE:  f3 = 3'b001;
            BLT:  f3 = 3'b100;
            BGE:  f3 = 3'b101;
            BLTU: f3 = 3'b110;
            default: f3 = 3'b111;
        endcase
        if (op == JAL)
            return {off[20], off[10:1], off[11], off[19:12], rd, 7'b1101111};
        if (op == JALR)
            return {off[11:0], rs1, 3'b000, rd, 7'b1100111};
        return {off[12], off[10:5], rs2, rs1, f3, off[4:1], off[11], 7'b1100011};
    endfunction

    function automatic logic is_taken(input op_e op, input logic [31:0] a, b);
        logic less_signed;
        // Flipping the sign bits turns a signed compare into an unsigned one
        less_signed = (a ^ 32'h8000_0000) < (b ^ 32'h8000_0000);
        case (op)
            BEQ:  return a == b;
            BNE:  return a != b;
            BLT:  return less_signed;
            BGE:  return !less_signed;
            BLTU: return a < b;
            BGEU: return !(a < b);
            default: return 1'b1;
        endcase
    endfunction

    function automatic logic [31:0] real_next(input op_e op, input logic [31:0] a, b, off, pc);
        if (op == JALR) return (a + off) & 32'hFFFF_FFFE;
        return is_taken(op, a, b) ? pc + off : pc + 4;
    endfunction

    // A random offset that fits the format. Never 4: "taken" and "not taken"
    // would be the same address.
    function automatic logic [31:0] random_offset(input op_e op);
        logic [31:0] r;
        r = $urandom;
        case (op)
            JAL:     r = {{12{r[20]}}, r[19:1], 1'b0};
            JALR:    r = {{21{r[11]}}, r[10:0]};
            default: r = {{20{r[12]}}, r[11:1], 1'b0};
        endcase
        return (r == 4) ? 32'd8 : r;
    endfunction

    function automatic logic [31:0] edge_value(input int i);
        case (i)
            0: return 32'h0000_0000;
            1: return 32'h0000_0001;
            2: return 32'hFFFF_FFFF;
            3: return 32'h8000_0000;
            4: return 32'h7FFF_FFFF;
            default: return 32'h0000_1235; // odd: jalr must clear bit 0
        endcase
    endfunction

    // --- Driving: inputs change 1 after a rising edge -----------------------------
    task automatic tick;
        @(posedge clk); #1;
    endtask

    // No instruction for this unit. The other inputs look like a wrong guess, as
    // when another unit's instruction passes by.
    task automatic idle_inputs;
        unit_valid = 8'b1 << ALU1;
        payload.instruction = encode(BEQ, 32'h0000_0100);
        payload.address = 32'hDEAD_0000;
        payload.pred_taken = 1'b0;
        rdata0 = '0; rdata1 = '0;
        pd = 6'($urandom);
        rob_idx = rob_head; // The oldest, so it would win every age check
    endtask

    task automatic send(input op_e op, input logic [31:0] a, b, off, pc,
                        input logic pred, input logic [ROB_BITS-1:0] idx, input logic [5:0] dest);
        unit_valid = 8'b1 << BRU;
        payload.instruction = encode(op, off);
        payload.address = pc;
        payload.pred_taken = pred;
        rdata0 = a; rdata1 = b;
        rob_idx = idx; pd = dest;
    endtask

    task automatic do_flush;
        flush = 1; tick; flush = 0;
    endtask

    task automatic do_reset;
        rst = 1; flush = 0; taken = '0; rob_head = '0; idle_inputs;
        tick; tick; rst = 0;
    endtask

    // --- 1. One instruction ---------------------------------------------------------
    task automatic run_one(input op_e op, input logic [31:0] a, b, off, pc, input logic pred);
        logic [31:0] next;
        logic [5:0]  dest;
        logic        wrong;
        next  = real_next(op, a, b, off, pc);
        wrong = next != (pred ? pc + off : pc + 4);
        dest  = (op >= JAL) ? 6'($urandom) : 6'd0;

        rob_head = ROB_BITS'($urandom);
        send(op, a, b, off, pc, pred, rob_head, dest);
        taken = 8'b1 << BRU;
        #2;
        check("result.done", 32'(result.done), 1);
        check("result.pd", 32'(result.pd), 32'(dest));
        check("result.rob_idx", 32'(result.rob_idx), 32'(rob_head));
        check(pred ? "result.flush (pred_taken=1)" : "result.flush (pred_taken=0)",
              32'(result.flush), 32'(wrong));
        if (op >= JAL) check("result.value", result.value, pc + 4);
        tick;
        idle_inputs; taken = '0;
        tick;                              // Write-back
        #2 check("redirect_valid", 32'(redirect_valid), 32'(wrong));
        if (wrong) check("redirect_pc", redirect_pc, next);
        do_flush;                          // Commit
        check("redirect_valid after the flush", 32'(redirect_valid), 0);
    endtask

    task automatic test_instructions;
        op_e op;
        logic [31:0] a, off, pc;
        for (int o = 0; o < OPS; o++) begin
            op = op_e'(o);
            for (int i = 0; i < 6; i++)
                for (int j = 0; j < 6; j++)
                    for (int p = 0; p < ((op >= JAL) ? 1 : 2); p++)
                        run_one(op, edge_value(i), edge_value(j), random_offset(op),
                                32'h0000_4000, p[0]);
            for (int i = 0; i < RANDOM; i++) begin
                a   = $urandom;
                off = random_offset(op);
                pc  = {$urandom} & ~32'd3;
                run_one(op, a, (i % 4 == 0) ? a : $urandom, off, pc,
                        (op >= JAL) ? 1'b0 : 1'($urandom));
            end
            report(op.name());
        end
    endtask

    // --- 2. Named situations ----------------------------------------------------------
    // A wrongly guessed branch at address pc, going to pc + 0x100
    task automatic wrong_branch(input logic [ROB_BITS-1:0] idx, input logic [31:0] pc);
        send(BEQ, 32'd7, 32'd7, 32'h100, pc, 1'b0, idx, 6'd0);
        taken = 8'b1 << BRU;
        tick;
        idle_inputs; taken = '0;
    endtask

    task automatic test_situations;
        for (int h = 0; h < ROB_SIZE; h++) begin
            do_reset; rob_head = ROB_BITS'(h);
            wrong_branch(ROB_BITS'(h + 3), 32'h3000);
            wrong_branch(ROB_BITS'(h + 1), 32'h1000);
            rob_head = ROB_BITS'(h + 1); tick;
            #2 check("redirect_pc", redirect_pc, 32'h1100);
            do_flush;
        end
        report("older wrong branch replaces a younger one");

        for (int h = 0; h < ROB_SIZE; h++) begin
            do_reset; rob_head = ROB_BITS'(h);
            wrong_branch(ROB_BITS'(h + 1), 32'h1000);
            wrong_branch(ROB_BITS'(h + 3), 32'h3000);
            rob_head = ROB_BITS'(h + 1); tick;
            #2 check("redirect_pc", redirect_pc, 32'h1100);
            do_flush;
        end
        report("younger wrong branch doesn't replace an older one");

        // Saved 3 places from the head. Two commit, so now it is 1 place away, and
        // a younger one arrives 2 places away
        for (int h = 0; h < ROB_SIZE; h++) begin
            do_reset; rob_head = ROB_BITS'(h);
            wrong_branch(ROB_BITS'(h + 3), 32'h3000);
            rob_head = ROB_BITS'(h + 1); tick;
            rob_head = ROB_BITS'(h + 2); tick;
            wrong_branch(ROB_BITS'(h + 4), 32'h4000);
            rob_head = ROB_BITS'(h + 3); tick;
            #2 check("redirect_pc", redirect_pc, 32'h3100);
            do_flush;
        end
        report("same, after rob_head has moved");

        // The younger one executes in the flush cycle: it is thrown away too, so
        // it must not stay saved
        do_reset;
        wrong_branch(ROB_BITS'(0), 32'h1000);
        tick;
        send(BEQ, 32'd7, 32'd7, 32'h100, 32'h2000, 1'b0, ROB_BITS'(1), 6'd0);
        #2 check("redirect_pc", redirect_pc, 32'h1100);
        do_flush;
        rob_head = ROB_BITS'(1); idle_inputs; tick;
        wrong_branch(ROB_BITS'(2), 32'h5000);
        rob_head = ROB_BITS'(2); tick;
        #2 check("redirect_pc", redirect_pc, 32'h5100);
        do_flush;
        report("a flush clears the saved address");

        // Not taken for 3 cycles, while the inputs change
        do_reset;
        send(JAL, 0, 0, 32'h40, 32'h2000, 1'b0, ROB_BITS'(5), 6'd33);
        for (int i = 0; i < 4; i++) begin
            taken = (i == 3) ? 8'b1 << BRU : '0;
            #2;
            check("result.done", 32'(result.done), 1);
            check("result.rob_idx", 32'(result.rob_idx), 5 % ROB_SIZE);
            check("result.pd", 32'(result.pd), 33);
            check("result.flush", 32'(result.flush), 1);
            check("result.value", result.value, 32'h2004);
            check("unit_ready", 32'(unit_ready), 32'(i == 3));
            tick;
            idle_inputs;
        end
        taken = '0;
        #2 check("result.done after taken", 32'(result.done), 0);
        check("unit_ready after taken", 32'(unit_ready), 1);
        report("keeps its result until it is taken");

        // A flush drops a waiting result
        do_reset;
        send(JAL, 0, 0, 32'h40, 32'h2000, 1'b0, ROB_BITS'(5), 6'd33);
        tick; idle_inputs; tick;
        do_flush;
        #2 check("result.done after flush", 32'(result.done), 0);
        check("unit_ready after flush", 32'(unit_ready), 1);
        report("a flush drops a waiting result");
    endtask

    // --- 3. Random --------------------------------------------------------------------
    // The model's ROB: one row per place
    localparam logic [1:0] WAITING = 0, SENT = 1, DONE = 2;
    logic        m_bru [ROB_SIZE];               // For this unit, or for another one
    logic [1:0]  m_state [ROB_SIZE];
    int          m_commit_at [ROB_SIZE];         // First cycle it can commit in
    op_e         m_op [ROB_SIZE];
    logic [31:0] m_a [ROB_SIZE], m_b [ROB_SIZE], m_off [ROB_SIZE], m_pc [ROB_SIZE], m_next [ROB_SIZE];
    logic        m_pred [ROB_SIZE], m_wrong [ROB_SIZE];
    logic [5:0]  m_pd [ROB_SIZE];

    logic [ROB_BITS-1:0] head;
    int   count;
    logic arriving, pending;              // Enters the unit now; is in the unit
    logic [ROB_BITS-1:0] arriving_idx, pending_idx;
    int   n_flush = 0, n_held = 0, n_two_wrong = 0, n_in_flush = 0, n_reset = 0;

    task automatic push(input int now);
        logic [ROB_BITS-1:0] i;
        i = head + ROB_BITS'(count);
        m_bru[i]   = ($urandom % 4) != 0;
        m_state[i] = WAITING;
        m_op[i]    = op_e'($urandom % OPS);
        m_a[i]     = $urandom;
        m_b[i]     = ($urandom % 3 == 0) ? m_a[i] : $urandom;
        m_off[i]   = random_offset(m_op[i]);
        m_pc[i]    = {$urandom} & ~32'd3;
        m_pd[i]    = (m_op[i] >= JAL) ? 6'($urandom) : 6'd0;
        // Mostly right guesses, so that the ROB fills up
        m_pred[i]  = (m_op[i] < JAL) && (is_taken(m_op[i], m_a[i], m_b[i]) ^ ($urandom % 4 == 0));
        m_next[i]  = real_next(m_op[i], m_a[i], m_b[i], m_off[i], m_pc[i]);
        m_wrong[i] = m_bru[i] && m_next[i] != (m_pred[i] ? m_pc[i] + m_off[i] : m_pc[i] + 4);
        count++;
    endtask

    task automatic test_random;
        logic commit, send_next;
        logic [ROB_BITS-1:0] i, next_idx;
        int wrong_seen;
        logic saved;
        do_reset;
        head = '0; count = 0; arriving = 0; pending = 0; wrong_seen = 0;

        for (int now = 0; now < CYCLES; now++) begin
            rst      = ($urandom % 2000) == 0;
            rob_head = head;
            commit   = !rst && count > 0 && m_state[head] == DONE && now >= m_commit_at[head];
            flush    = commit && m_wrong[head];
            saved    = wrong_seen > 0;     // Before the one that arrives now

            if (arriving) begin
                i = arriving_idx;
                send(m_op[i], m_a[i], m_b[i], m_off[i], m_pc[i], m_pred[i], i, m_pd[i]);
                pending = 1; pending_idx = i;
                if (flush) n_in_flush++;
                if (m_wrong[i]) begin
                    wrong_seen++;
                    if (wrong_seen == 2) n_two_wrong++;
                end
            end else idle_inputs;

            taken = '0;
            taken[BRU] = pending && ($urandom % 3 != 0);

            @(negedge clk); #2;
            check("random: redirect_valid", 32'(redirect_valid), 32'(saved));
            if (flush) check("random: redirect_pc", redirect_pc, m_next[head]);
            else if (!rst) begin
                check("random: result.done", 32'(result.done), 32'(pending));
                check("random: unit_ready", 32'(unit_ready), 32'(!pending || taken[BRU]));
                if (pending) begin
                    i = pending_idx;
                    check("random: result.rob_idx", 32'(result.rob_idx), 32'(i));
                    check("random: result.pd", 32'(result.pd), 32'(m_pd[i]));
                    check("random: result.flush", 32'(result.flush), 32'(m_wrong[i]));
                    if (m_op[i] >= JAL) check("random: result.value", result.value, m_pc[i] + 4);
                end
            end

            // Issue: any waiting instruction, if the unit has room
            send_next = 0;
            if (!pending || taken[BRU])
                for (int k = 0; k < count; k++) begin
                    i = head + ROB_BITS'(k);
                    if (m_bru[i] && m_state[i] == WAITING && ($urandom % 2 == 0)) begin
                        send_next = 1; next_idx = i;
                    end
                end
            // The other units
            for (int k = 0; k < count; k++) begin
                i = head + ROB_BITS'(k);
                if (!m_bru[i] && m_state[i] == WAITING && ($urandom % 4 == 0)) begin
                    m_state[i] = DONE; m_commit_at[i] = now + 2;
                end
            end

            tick;

            if (pending && !taken[BRU]) n_held++;
            if (rst || flush) begin
                if (flush) n_flush++; else n_reset++;
                head = ROB_BITS'($urandom); count = 0;
                arriving = 0; pending = 0; wrong_seen = 0;
            end else begin
                if (taken[BRU]) begin
                    m_state[pending_idx] = DONE;
                    m_commit_at[pending_idx] = now + 2; // Write-back in between
                    pending = 0;
                end
                if (commit) begin head++; count--; end
                arriving = send_next; arriving_idx = next_idx;
                if (send_next) m_state[next_idx] = SENT;
                if (count < ROB_SIZE && ($urandom % 4 != 0)) push(now);
            end
        end
        rst = 0; flush = 0;
        report("random programs");
        $display("     flushes %0d, two wrong at once %0d, arriving in a flush %0d, held %0d, resets %0d",
                 n_flush, n_two_wrong, n_in_flush, n_held, n_reset);
        if (n_flush < 100 || n_two_wrong < 100 || n_in_flush < 100 || n_held < 100) begin
            errors++;
            $display("FAIL the random test didn't reach every situation often enough");
        end
    endtask

    initial begin
        do_reset;
        test_instructions;
        test_situations;
        test_random;
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
