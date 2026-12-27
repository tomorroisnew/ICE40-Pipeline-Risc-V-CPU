// Self-checking testbench for the whole CPU (CorePrfV2: FrontEndV2 + ICache + DCache +
// PrfBackEnd).
// It tests PrfBackEnd too.
//
// Runs programs of ALU instructions, branches, jumps, loads and stores. Both caches
// share one memory with one port through the real Arbiter; the testbench is the memory.
// Every answer takes bus_latency cycles. At every commit it executes the
// same instruction in a simple reference model, one at a time and in program order,
// and compares the PC, the destination register and its value, or the stored word. It
// flushes exactly when the front end guessed wrong, and then restarts at the model's
// next PC. After each program it compares all 32 registers and the whole memory.
//
// 1. A small hand-written program, printed as a commit trace.
// 2. Independent instructions: one commits every cycle, once they are in the ICache.
// 3. A dependent chain: one commits every 3 cycles.
// 4. Random programs: all 21 ALU instructions, mostly x0-x7 so they depend on
//    each other often. Each starts with a reset in the middle of the last one.
// 5. A hand-written loop and function call, and the cost of a wrong guess.
// 6. Random programs with loops, nested skips and function calls.
// 7. A hand-written program with every load and store, and what each one costs.
// 8. Random programs as in 6, with loads and stores of all sizes to a few words, so
//    they often use the same address. Addresses come from registers too.
// 9. The same with a slow bus that also stalls at random.
// 10. A hand-written system call, and what one costs.
// 11. Random programs as in 8, with CSR instructions, ecall and mret, half of them with a
//    slow bus. A handler behind the functions answers every ecall.
// 12. A hand-written timer interrupt, and how long it takes to reach the handler.
// 13. Random programs as in 11, with interrupts from two devices at random times, that sometimes
//    stop by themselves. The program turns interrupts on and off all the time. An interrupt
//    must come between two instructions, save the address of the second one, and be there
//    within a few instructions when it is allowed.
//
// Add +profile for repeatable programs and per-program pipeline counters.
// For a longer run, after make test: vvp build/CorePrfV2_sim.out +programs=20
//
// The PC and prediction aren't kept in the ROB, so the testbench notes them at
// dispatch.
module tb_CorePrfV2;
    import cpu_pkg::*;

    localparam int MEM_WORDS = 4096;
    localparam int LENGTH    = 2000;       // instructions per random program
    localparam int DATA = 'h3800;          // Byte address of the data, behind the code
    localparam logic [31:0] NOP = 32'h0000_0013;

    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

    logic [31:0] mem [MEM_WORDS];

    // The two buses
    logic ibus_CYC_O, ibus_STB_O, ibus_WE_O, ibus_ACK_I, ibus_STALL_I;
    logic [31:0] ibus_ADR_O, ibus_DAT_I;
    logic [3:0] ibus_SEL_O;
    logic dbus_CYC_O, dbus_STB_O, dbus_WE_O, dbus_ACK_I, dbus_STALL_I;
    logic [31:0] dbus_ADR_O, dbus_DAT_O, dbus_DAT_I;
    logic [3:0] dbus_SEL_O;

    // The arbiter joins them into one
    logic CYC, STB, WE, ack = 0, extra_stall = 0;
    logic [31:0] ADR, DAT_W, ack_data;
    logic [3:0] SEL;
    Arbiter arbiter (
        .clk(clk), .rst(rst),
        .ibus_CYC_I(ibus_CYC_O), .ibus_STB_I(ibus_STB_O), .ibus_ADR_I(ibus_ADR_O),
        .ibus_DAT_O(ibus_DAT_I), .ibus_ACK_O(ibus_ACK_I), .ibus_STALL_O(ibus_STALL_I),
        .dbus_CYC_I(dbus_CYC_O), .dbus_STB_I(dbus_STB_O), .dbus_WE_I(dbus_WE_O),
        .dbus_ADR_I(dbus_ADR_O), .dbus_SEL_I(dbus_SEL_O), .dbus_DAT_I(dbus_DAT_O),
        .dbus_DAT_O(dbus_DAT_I), .dbus_ACK_O(dbus_ACK_I), .dbus_STALL_O(dbus_STALL_I),
        .DAT_I(ack ? ack_data : 32'hDEAD_BEEF),       // counts only with ACK
        .ACK_I(ack), .STALL_I(extra_stall),
        .DAT_O(DAT_W), .ADR_O(ADR), .CYC_O(CYC), .STB_O(STB), .SEL_O(SEL), .WE_O(WE)
    );

    // The memory behind it: a pipelined Wishbone slave with one port
    int writes;                            // since reset
    logic [11:0] last_written;             // word
    int bus_latency = 1;                   // cycles from a request to its ACK
    bit profile;
    int stall_seed = 1;
    int bus_stalls = 0;                    // extra stalls, in percent
    int now = 0, refills = 0;              // ICache refills since reset
    int data_refills = 0;                  // and the DCache's
    logic ibus_before = 0, dbus_before = 0;
    logic [31:0] bus_data [$];             // words on their way
    int          bus_due [$];              // and when each arrives

    always @(posedge clk) begin
        now <= now + 1;
        // Keep the stall pattern independent of stores in profiling runs.
        if (profile && rst) extra_stall <= 0;
        else if (profile) extra_stall <= ($unsigned($random(stall_seed)) % 100) < bus_stalls;
        else extra_stall <= $urandom_range(99) < bus_stalls;
        ack <= 0;
        ibus_before <= !rst && ibus_CYC_O;
        dbus_before <= !rst && dbus_CYC_O;
        if (rst) begin
            bus_data = {}; bus_due = {};
            refills <= 0; data_refills <= 0; writes <= 0;
        end else begin
            if (ibus_CYC_O && !ibus_before) refills <= refills + 1;
            if (dbus_CYC_O && !dbus_before && !dbus_WE_O) data_refills <= data_refills + 1;
            if (CYC && STB && !extra_stall) begin
                bus_data.push_back(WE ? $urandom : mem[ADR[13:2]]);
                bus_due.push_back(now + bus_latency - 1);
                if (WE) begin
                    for (int b = 0; b < 4; b++)
                        if (SEL[b]) mem[ADR[13:2]][8*b +: 8] <= DAT_W[8*b +: 8];
                    writes <= writes + 1;
                    last_written <= ADR[13:2];
                end
            end
            if (bus_due.size() > 0 && bus_due[0] <= now) begin
                ack <= 1;
                ack_data <= bus_data.pop_front();
                void'(bus_due.pop_front());
            end
        end
    end

    // Two devices with an interrupt. Each keeps its wire at 1 until the handler writes mcause to
    // CLEAR, or, sometimes, until it changes its mind
    localparam int CLEAR = DATA + 256;
    logic use_interrupts = 0;
    logic timer_interrupt = 0, external_interrupt = 0;
    int raise_timer_at = 0;                // for the hand-written test: cycles after the reset
    int cycles = 0, raised_at = 0;
    always @(posedge clk) begin
        cycles <= rst ? 0 : cycles + 1;
        if (rst) begin
            timer_interrupt <= 0; external_interrupt <= 0;
        end else begin
            if (use_interrupts) begin
                if ($urandom % 150 == 0) timer_interrupt <= 1;
                if ($urandom % 150 == 0) external_interrupt <= 1;
                if ($urandom % 100 == 0) timer_interrupt <= 0;
                if ($urandom % 100 == 0) external_interrupt <= 0;
            end
            if (raise_timer_at != 0 && cycles == raise_timer_at) begin
                timer_interrupt <= 1;
                raised_at <= cycles + 2;   // run() counts from 1, and this is the next cycle
            end
            if (CYC && STB && WE && !extra_stall && ADR[13:0] == CLEAR) begin
                if (DAT_W == 32'h8000_0007) timer_interrupt <= 0;
                if (DAT_W == 32'h8000_000B) external_interrupt <= 0;
            end
        end
    end

    CorePrfV2 dut (.*);

    int errors = 0, checks = 0, total = 0, length = 0;
    int programs = 5;                      // random programs of each kind

    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("FAIL t=%0t: %s", $time, msg);
    endtask

    // ---------------- Reference model ----------------
    logic [31:0] regs [32];
    logic [31:0] model_mem [MEM_WORDS];

    // The CSRs, and what an instruction with the opcode SYSTEM does to them
    localparam logic [31:0] ECALL = 32'h0000_0073, MRET = 32'h3020_0073;
    logic [31:0] m_scratch, m_tvec, m_epc, m_cause, m_status, m_ie;
    // mip two cycles ago, when the instruction that commits now was in the CSR unit: execute,
    // write-back, commit
    logic [31:0] pending = 0, pending_next = 0;

    function automatic logic [31:0] csr_read(input logic [11:0] number);
        case (number)
            12'h340: return m_scratch;
            12'h305: return m_tvec;
            12'h341: return m_epc;
            12'h342: return m_cause;
            12'h300: return m_status;
            12'h304: return m_ie;
            12'h344: return pending;
            default: return 0;
        endcase
    endfunction

    task automatic system(input logic [31:0] ins, pc);
        logic [31:0] src, value;
        src = ins[14] ? 32'(ins[19:15]) : regs[ins[19:15]];
        value = csr_read(ins[31:20]);
        case (ins[13:12])
            1: value = src;
            2: value = value | src;
            3: value = value & ~src;
            default: ;
        endcase
        if (ins == ECALL) begin
            m_epc = pc; m_cause = 11;
            m_status = 32'h1800 | (m_status[3] ? 32'h80 : 32'h0);
        end else if (ins == MRET)
            m_status = 32'h1880 | (m_status[7] ? 32'h08 : 32'h0);
        else if (ins[14:12] != 0) case (ins[31:20])
            12'h340: m_scratch = value;
            12'h305: m_tvec    = value & 32'hFFFF_FFFC;
            12'h341: m_epc     = value & 32'hFFFF_FFFC;
            12'h342: m_cause   = value & 32'h8000_000F;
            12'h300: m_status  = (value & 32'h0000_0088) | 32'h1800;
            12'h304: m_ie      = value & 32'h0000_0880;
            default: ;
        endcase
    endtask

    function automatic logic is_store(input logic [31:0] ins);
        return ins[6:0] == 7'h23;
    endfunction

    function automatic logic [31:0] data_address(input logic [31:0] ins);
        if (is_store(ins)) return regs[ins[19:15]] + {{20{ins[31]}}, ins[31:25], ins[11:7]};
        return regs[ins[19:15]] + {{20{ins[31]}}, ins[31:20]};
    endfunction

    function automatic logic [31:0] load(input logic [31:0] ins);
        logic [31:0] a, w;
        a = data_address(ins);
        w = model_mem[a[13:2]] >> (8 * a[1:0]);
        case (ins[14:12])
            0: return 32'(w[7:0]) - (w[7] ? 32'd256 : 32'd0);
            1: return 32'(w[15:0]) - (w[15] ? 32'd65536 : 32'd0);
            4: return 32'(w[7:0]);
            5: return 32'(w[15:0]);
            default: return w;
        endcase
    endfunction

    task automatic store(input logic [31:0] ins);
        logic [31:0] a;
        a = data_address(ins);
        for (int b = 0; b < (1 << ins[13:12]); b++)
            model_mem[a[13:2]][8*(a[1:0] + b) +: 8] = regs[ins[24:20]][8*b +: 8];
    endtask

    function automatic logic [31:0] execute(input logic [31:0] ins, pc);
        logic [31:0] a, b, flip;
        a = regs[ins[19:15]];
        b = ins[5] ? regs[ins[24:20]] : {{20{ins[31]}}, ins[31:20]};
        flip = 32'h8000_0000;              // turns a signed compare into an unsigned one
        if (ins[6:0] == 7'h37) return {ins[31:12], 12'b0};
        if (ins[6:0] == 7'h17) return pc + {ins[31:12], 12'b0};
        if (ins[6:0] == 7'h6F || ins[6:0] == 7'h67) return pc + 4;   // jal, jalr: the link
        if (ins[6:0] == 7'h03) return load(ins);
        if (ins[6:0] == 7'h73) return csr_read(ins[31:20]);
        case (ins[14:12])
            0: return (ins[5] && ins[30]) ? a - b : a + b;
            1: return a << b[4:0];
            2: return 32'((a ^ flip) < (b ^ flip));
            3: return 32'(a < b);
            4: return a ^ b;
            5: return (a >> b[4:0]) | ((ins[30] && a[31]) ? ~(32'hFFFF_FFFF >> b[4:0]) : 32'b0);
            6: return a | b;
            default: return a & b;
        endcase
    endfunction

    // Does it jump? And where is the next instruction?
    function automatic logic jumps(input logic [31:0] ins);
        logic [31:0] a, b, flip;
        a = regs[ins[19:15]];
        b = regs[ins[24:20]];
        flip = 32'h8000_0000;
        if (ins[6:0] == 7'h6F || ins[6:0] == 7'h67) return 1'b1;
        if (ins == ECALL || ins == MRET) return 1'b1;
        if (ins[6:0] != 7'h63) return 1'b0;
        case (ins[14:12])
            0: return a == b;
            1: return a != b;
            4: return (a ^ flip) < (b ^ flip);
            5: return (a ^ flip) >= (b ^ flip);
            6: return a < b;
            default: return a >= b;
        endcase
    endfunction

    function automatic logic [31:0] next_pc(input logic [31:0] ins, pc);
        logic [31:0] sum;
        if (!jumps(ins)) return pc + 4;
        if (ins == ECALL) return m_tvec;
        if (ins == MRET) return m_epc;
        if (ins[6:0] == 7'h6F)
            return pc + {{12{ins[31]}}, ins[19:12], ins[20], ins[30:21], 1'b0};
        if (ins[6:0] == 7'h67) begin
            sum = regs[ins[19:15]] + {{20{ins[31]}}, ins[31:20]};
            return {sum[31:1], 1'b0};
        end
        return pc + {{20{ins[31]}}, ins[7], ins[30:25], ins[11:8], 1'b0};
    endfunction

    // ---------------- Programs ----------------
    function automatic logic [4:0] pick_reg();
        if ($urandom % 4 != 0) return 5'($urandom % 8);
        return 5'($urandom);
    endfunction

    function automatic logic [31:0] random_instruction();
        logic [31:0] i;
        logic sub_sra;
        i = $urandom;
        i[11:7] = pick_reg(); i[19:15] = pick_reg();
        case ($urandom % 8)
            0: i[6:0] = 7'h37;                                    // lui
            1: i[6:0] = 7'h17;                                    // auipc
            2, 3, 4: begin                                        // register
                i[6:0] = 7'h33; i[24:20] = pick_reg();
                sub_sra = 1'($urandom) && (i[14:12] == 0 || i[14:12] == 5);
                i[31:25] = {1'b0, sub_sra, 5'b0};
            end
            default: begin                                        // immediate
                i[6:0] = 7'h13;
                if (i[14:12] == 1) i[31:25] = 7'b0;
                if (i[14:12] == 5) i[31:25] = {1'b0, 1'($urandom), 5'b0};
            end
        endcase
        return i;
    endfunction

    function automatic logic [31:0] addi(input int rd, rs1, imm);
        return {12'(imm), 5'(rs1), 3'b000, 5'(rd), 7'h13};
    endfunction

    // Offsets are in instructions
    function automatic logic [31:0] branch(input int funct3, rs1, rs2, offset);
        logic [12:0] o;
        o = 13'(offset * 4);
        return {o[12], o[10:5], 5'(rs2), 5'(rs1), 3'(funct3), o[4:1], o[11], 7'h63};
    endfunction

    function automatic logic [31:0] jal(input int rd, offset);
        logic [20:0] o;
        o = 21'(offset * 4);
        return {o[20], o[10:1], o[11], o[19:12], 5'(rd), 7'h6F};
    endfunction

    function automatic logic [31:0] jalr(input int rd, rs1, imm);
        return {12'(imm), 5'(rs1), 3'b000, 5'(rd), 7'h67};
    endfunction

    // Programs with jumps. Their random instructions never write x26 and x27 (a
    // data offset and address), x28 (address of a function), x29 (return address), x30 (loop counter)
    // and x31 (start of the data), so they always end and never overwrite their code.
    int at;                                // Next free word
    logic use_memory = 0;                  // also emit loads and stores
    logic use_system = 0;                  // also emit CSR instructions and mret
    logic use_ecall = 0;                   // and ecall: not in the handler, which would never end

    task automatic emit(input logic [31:0] ins);
        mem[at] = ins;
        at++;
    endtask

    function automatic logic [31:0] lx(input int funct3, rd, rs1, imm);
        return {12'(imm), 5'(rs1), 3'(funct3), 5'(rd), 7'h03};
    endfunction

    function automatic logic [31:0] sx(input int funct3, rs2, rs1, imm);
        logic [11:0] i;
        i = 12'(imm);
        return {i[11:5], 5'(rs2), 5'(rs1), 3'(funct3), i[4:0], 7'h23};
    endfunction

    // A random aligned load or store at base + (-32 to 31)
    function automatic logic [31:0] random_memory(input int base);
        int funct3, offset, rd;
        funct3 = $urandom % 3;
        offset = (int'($urandom % 64) - 32) & ~((1 << funct3) - 1);
        if ($urandom % 2) return sx(funct3, pick_reg(), base, offset);
        if (funct3 != 2 && $urandom % 2) funct3 += 4;      // lbu, lhu
        rd = pick_reg();
        if (rd >= 26) rd = 6;
        return lx(funct3, rd, base, offset);
    endfunction

    function automatic logic [31:0] csr(input int funct3, rd, number, rs1);
        return {12'(number), 5'(rs1), 3'(funct3), 5'(rd), 7'h73};
    endfunction

    // An ecall, or a CSR instruction. Not for mtvec and mepc, which hold addresses
    function automatic logic [31:0] random_system();
        int rd, number;
        if (use_ecall && $urandom % 3 == 0) return ECALL;
        case ($urandom % 4)
            0: number = 'h342;
            1: number = 'h300;
            default: number = 'h340;
        endcase
        if (use_interrupts) case ($urandom % 6)
            0: number = 'h304;
            1: number = 'h344;
            2: if (use_ecall) return csr(6, 0, 'h300, 8);  // csrsi mstatus, 8
            default: ;
        endcase
        // The handler doesn't allow another interrupt: it would lose mepc
        if (use_interrupts && !use_ecall && number == 'h300) number = 'h340;
        rd = pick_reg();
        if (rd >= 26) rd = 6;
        return csr(($urandom % 2) * 4 + 1 + $urandom % 3, rd, number, pick_reg());
    endfunction

    // x28 = the address of a word of the program: auipc x28, %hi; addi x28, x28, %lo
    task automatic emit_address(input int word);
        int offset;
        offset = (word - at) * 4;
        emit({20'((offset + 'h800) >>> 12), 5'd28, 7'h17});
        emit(addi(28, 28, offset));
    endtask

    // n random instructions. Branches and jumps only skip forward, at most to the
    // instruction after the last one
    task automatic emit_body(input int n);
        logic [31:0] ins;
        int last, offset, funct3;
        last = at + n;
        while (at < last) begin
            offset = 1 + $urandom % (last - at);
            if (offset > 6) offset = 6;
            funct3 = $urandom % 6;
            if (funct3 > 1) funct3 += 2;   // 2 and 3 aren't branches
            if (use_system && $urandom % 6 == 0) emit(random_system());
            else case ($urandom % 8)
                0, 1: emit(branch(funct3, pick_reg(), pick_reg(), offset));
                2:    emit(jal(($urandom % 2) * 5, offset));
                3, 4, 5: if (use_memory) begin
                    if (last - at >= 3 && $urandom % 3 == 0) begin
                        // andi x26, xN, 0x1C; add x27, x26, x31; a load or store.
                        // Still a good address if a branch skips one of them
                        emit({12'h01C, pick_reg(), 3'b111, 5'd26, 7'h13});
                        emit({7'h00, 5'd31, 5'd26, 3'b000, 5'd27, 7'h33});
                        emit(random_memory(27));
                    end else emit(random_memory(31));
                end else begin
                    ins = random_instruction();
                    if (ins[11:7] >= 26) ins[11:7] = 5'd7;
                    emit(ins);
                end
                default: begin
                    ins = random_instruction();
                    if (ins[11:7] >= 26) ins[11:7] = 5'd7;
                    emit(ins);
                end
            endcase
        end
    endtask

    task automatic random_jump_program();
        int start, offset, functions [8], f;
        clear_memory();

        // Functions, behind the program: so the calls go forward, the returns back
        at = 3000;
        for (int i = 0; i < 8; i++) begin
            functions[i] = at;
            emit_body($urandom % 12);
            emit(jalr(0, 29, $urandom % 2));   // bit 0 must be ignored
        end

        if (use_system) begin              // The handler, behind them
            at = 3300;
            use_ecall = 0;
            if (use_interrupts) begin
                emit(csr(2, 5, 'h342, 0));     // x5 = mcause
                offset = 2 + $urandom % 8;
                emit(branch(5, 5, 0, offset + 2)); // bge x5, x0: an ecall
                emit(sx(2, 5, 31, CLEAR - DATA));
                emit_body(offset - 1);
                emit(MRET);                    // Not mepc + 4: that instruction didn't run
            end
            emit_body($urandom % 8);
            emit(csr(2, 5, 'h341, 0));     // x5 = mepc + 4: behind the ecall
            emit(addi(5, 5, 4));
            emit(csr(1, 0, 'h341, 5));
            emit_body($urandom % 8);
            emit(MRET);
            use_ecall = 1;
        end

        at = 0;
        if (use_system) begin
            emit_address(3300);
            emit(csr(1, 0, 'h305, 28));    // mtvec
        end
        emit({20'h00004, 5'd31, 7'h37});                              // x31 = DATA
        emit(addi(31, 31, DATA - 'h4000));
        emit(addi(26, 0, 0));
        emit(addi(27, 31, 0));
        while (at < 1500) begin
            if (use_interrupts && $urandom % 3 == 0) begin            // allow both
                emit(addi(5, 0, -1));
                emit(csr(1, 0, 'h304, 5));
                emit(csr(6, 0, 'h300, 8));
            end
            if (use_system && $urandom % 8 == 0) begin                // mret as a jump
                // An interrupt between the next instructions would change mepc
                if (use_interrupts) emit(csr(7, 0, 'h300, 8));        // csrci mstatus, 8
                emit_address(at + 4 + $urandom % 3);
                emit(csr(1, 0, 'h341, 28));
                emit(MRET);
                emit_body(3);
            end else case ($urandom % 4)
                0: emit_body(1 + $urandom % 10);
                1, 2: begin                                           // a loop
                    emit(addi(30, 0, 1 + $urandom % 6));
                    start = at;
                    emit_body($urandom % 10);
                    emit(addi(30, 30, -1));
                    case ($urandom % 3)                               // while x30 > 0
                        0: emit(branch(1, 30, 0, start - at));
                        1: emit(branch(4, 0, 30, start - at));
                        default: emit(branch(6, 0, 30, start - at));
                    endcase
                end
                default: begin                                        // a call
                    f = functions[$urandom % 8];
                    if ($urandom % 2 == 0) emit(jal(29, f - at));
                    else begin
                        // auipc x28, %hi; jalr x29, %lo(x28)
                        start = (f - at) * 4;
                        emit({20'((start + 'h800) >>> 12), 5'd28, 7'h17});
                        emit(jalr(29, 28, start));
                    end
                end
            endcase
        end
        emit(jal(0, -at));                                            // start again
        for (int i = DATA / 4 - 8; i < DATA / 4 + 16; i++) mem[i] = $urandom;
    endtask

    // ---------------- Run ----------------
    logic [31:0] pcs [$];                  // PC of every instruction in the ROB
    logic        preds [$];                // and whether it was predicted taken
    logic        injected [$];             // and whether it is an interrupt in the place of this instruction
    int interrupts = 0, called_off = 0, waited = 0, longest_wait = 0;
    int in_a_row = 0;                      // interrupts without an instruction between them
    int handler_commit;                    // cycle of the last interrupt
    int wrong_guesses = 0, right_taken = 0, loads = 0, stores = 0, ecalls = 0, mrets = 0;
    int first_commit, last_commit;         // cycles, the first after reset is 1
    int skip = 0;                          // first_commit is the one after this many

    // Bus traffic also consumes random numbers. Re-seed each program for
    // comparisons so a change in cycle count cannot change the next program.
    task automatic start_program(input int number);
        int seed;
        seed = 12345 + number;
        if (profile) void'($urandom(seed));
    endtask

    task automatic run(input string name, input int n, input logic trace);
        logic [31:0] pc, ins, expected, got, model_pc, next;
        logic pred, wrong;
        prf_rob_entry_t e;
        logic [31:0] a;
        int done, idle, stored;
        int empty_cycles = 0, stall_cycles = 0, in_flight = 0;
        pcs = {}; preds = {}; injected = {}; waited = 0; pending = 0; pending_next = 0; in_a_row = 0; done = 0; idle = 0; stored = 0; model_pc = cpu_pkg::RESET_ADDRESS;

        rst = 1;
        repeat (2) @(posedge clk);
        #1;
        // A CPU reset preserves the physical RAMs. For comparable profiles,
        // start each program with the same power-on values in both copies.
        if (profile) begin
            stall_seed = 54321;
            for (int r = 0; r < 40; r++) begin
                dut.back_end.prf.bram0[r] = 0;
                dut.back_end.prf.bram1[r] = 0;
            end
        end
        // The model starts with the values in the register file. A reset keeps the mapping
        for (int r = 0; r < 32; r++) regs[r] = dut.back_end.prf.bram0[dut.back_end.dispatcher.commited_rat_rs1[r]];
        for (int i = 0; i < MEM_WORDS; i++) model_mem[i] = mem[i];
        m_scratch = 0; m_tvec = 0; m_epc = 0; m_cause = 0; m_status = 32'h1800; m_ie = 0;
        rst = 0;

        for (int cycle = 1; done < n; cycle++) begin
            @(negedge clk); #1;
            checks++;
            if (dut.back_end.commit !== 1'b1 && dut.back_end.flush !== 1'b0)
                fail($sformatf("%s: flush = %b without a commit", name, dut.back_end.flush));
            if ($isunknown({ibus_CYC_O, ibus_STB_O, dbus_CYC_O, dbus_STB_O, dbus_WE_O})) fail($sformatf("%s: a bus request is unknown", name));
            if (dut.pop0 === 1'bx) fail($sformatf("%s: pop0 is unknown", name));

            if (profile) begin
                if (dut.count == 0) empty_cycles++;
                if (dut.front_end.stall) stall_cycles++;
                in_flight += pcs.size();   // ROB occupancy before commit and dispatch
            end
            idle++;
            if (dut.back_end.commit) begin
                idle = 0;
                if (done == skip) first_commit = cycle;
                last_commit = cycle;
                checks++;
                if (pcs.size() == 0) fail($sformatf("%s: a commit with an empty ROB", name));
                else if (injected[0]) begin
                    // An interrupt. It comes before the instruction at its address, or, when it
                    // isn't allowed anymore, changes nothing
                    pc = pcs.pop_front(); void'(preds.pop_front()); void'(injected.pop_front());
                    checks += 4;
                    if (pc !== model_pc) begin
                        fail($sformatf("%s: interrupt at pc %h, expected %h", name, pc, model_pc));
                        return;
                    end
                    if (m_status[3] && (m_ie & pending) != 0) begin
                        m_epc = pc; m_status = 32'h1880;
                        m_cause = (m_ie[11] && pending[11]) ? 32'h8000_000B : 32'h8000_0007;
                        model_pc = m_tvec;
                        interrupts++;
                        handler_commit = cycle;
                    end else called_off++;
                    if (trace) $display("  cycle %2d  %h interrupt, to %h", cycle, pc, model_pc);
                    e = dut.back_end.commit_entry;
                    if (e.write !== 1'b0) fail($sformatf("%s: the interrupt at pc %h writes a register", name, pc));
                    if (dut.back_end.flush !== 1'b1 || dut.redirect_pc !== model_pc)
                        fail($sformatf("%s: interrupt at pc %h: flush = %b, redirect_pc = %h, expected %h", name, pc,
                                       dut.back_end.flush, dut.redirect_pc, model_pc));
                    if (writes !== stored) fail($sformatf("%s: a store ran before the interrupt at pc %h", name, pc));
                    waited = 0;
                    in_a_row++;
                    if (in_a_row == 100) begin
                        fail($sformatf("%s: pc %h: 100 interrupts without an instruction between them", name, pc));
                        return;
                    end
                end else begin
                    in_a_row = 0;
                    pc = pcs.pop_front();
                    pred = preds.pop_front();
                    void'(injected.pop_front());
                    ins = mem[pc[13:2]];
                    e = dut.back_end.commit_entry;
                    a = data_address(ins);
                    expected = execute(ins, pc);
                    next = next_pc(ins, pc);
                    wrong = jumps(ins) != pred;
                    checks += 4;
                    if (pc !== model_pc) begin
                        fail($sformatf("%s: pc %h committed, expected %h", name, pc, model_pc));
                        return;            // Everything after this would be wrong too
                    end
                    if (dut.back_end.flush !== wrong)
                        fail($sformatf("%s: pc %h (%h): flush = %b, expected %b", name, pc, ins,
                                       dut.back_end.flush, wrong));
                    if (wrong) begin
                        checks++;
                        wrong_guesses++;
                        if (dut.redirect_pc !== next)
                            fail($sformatf("%s: pc %h (%h): redirect_pc = %h, expected %h", name, pc,
                                           ins, dut.redirect_pc, next));
                    end else if (pred) right_taken++;
                    model_pc = next;
                    if (ins == ECALL) ecalls++;
                    if (ins == MRET) mrets++;
                    if (ins[6:0] == 7'h73) system(ins, pc);
                    if (ins[6:0] == 7'h03) loads++;
                    if (is_store(ins)) begin
                        stores++;
                        stored++;
                        if (use_memory && (a < DATA - 32 || a >= DATA + 64) && !(use_interrupts && a == CLEAR))
                            fail($sformatf("%s: pc %h (%h): store to %h, outside the data", name, pc, ins, a));
                        store(ins);
                        checks++;
                        if (mem[a[13:2]] !== model_mem[a[13:2]])
                            fail($sformatf("%s: pc %h (%h): memory at %h = %h, expected %h", name, pc,
                                           ins, {a[31:2], 2'b00}, mem[a[13:2]], model_mem[a[13:2]]));
                    end
                    // A store writes just before it commits, and only once
                    checks++;
                    if (writes !== stored)
                        fail($sformatf("%s: pc %h: %0d writes to memory for %0d stores", name, pc, writes, stored));
                    if (e.write !== (ins[11:7] != 0 && ins[6:0] != 7'h63 && !is_store(ins)) || e.rd !== ins[11:7])
                        fail($sformatf("%s: pc %h: write = %b, rd = x%0d", name, pc, e.write, e.rd));
                    if (e.write) begin
                        got = dut.back_end.prf.bram0[e.pd];
                        if (got !== expected || dut.back_end.prf.bram1[e.pd] !== expected)
                            fail($sformatf("%s: pc %h (%h): x%0d = %h, expected %h",
                                           name, pc, ins, e.rd, got, expected));
                        regs[e.rd] = expected;
                    end
                    if (trace) begin
                        if (e.write) $display("  cycle %2d  %h %h x%0d=%h%s", cycle, pc, ins, e.rd, got, wrong ? "  wrong guess" : "");
                        else if (is_store(ins)) $display("  cycle %2d  %h %h memory[%h]=%h", cycle, pc, ins, {a[31:2], 2'b00}, mem[a[13:2]]);
                        else         $display("  cycle %2d  %h %h%s", cycle, pc, ins, !wrong ? "" : ins[6:0] == 7'h73 ? "  jumps" : "  wrong guess");
                    end
                    done++;

                    // An allowed interrupt may let the instructions finish that are already in
                    // the CPU: 8 in the ROB, 1 in dispatch, and 1 while the wire gets there
                    waited = (m_status[3] && (m_ie & pending) != 0) ? waited + 1 : 0;
                    if (waited > longest_wait) longest_wait = waited;
                    if (waited == 12) fail($sformatf("%s: pc %h: an interrupt is waiting for 12 instructions", name, pc));
                end
            end
            pending = pending_next;
            pending_next = {20'b0, external_interrupt, 3'b0, timer_interrupt, 7'b0};
            if (dut.back_end.flush) begin  // Everything younger is thrown away
                pcs = {}; preds = {}; injected = {};
            end else if (dut.pop0) begin
                pcs.push_back(dut.entry0.address);
                preds.push_back(dut.entry0.pred_taken);
                injected.push_back(dut.back_end.interrupt);
            end
            @(posedge clk); #1;

            if (idle == 500) begin
                fail($sformatf("%s: nothing committed for 500 cycles", name));
                return;
            end
        end

        // All registers, through the committed mapping
        for (int r = 1; r < 32; r++) begin
            logic [5:0] p;
            p = dut.back_end.dispatcher.commited_rat_rs1[r];
            checks++;
            if (dut.back_end.prf.bram0[p] !== regs[r])
                fail($sformatf("%s: at the end x%0d = %h, expected %h", name, r,
                               dut.back_end.prf.bram0[p], regs[r]));
        end
        // The memory. The next store may have written already
        for (int i = 0; i < MEM_WORDS; i++) begin
            checks++;
            if (mem[i] !== model_mem[i] && !(writes == stored + 1 && i == last_written))
                fail($sformatf("%s: at the end memory at %h = %h, expected %h", name, i * 4, mem[i], model_mem[i]));
        end
        if (profile)
            $display("PROFILE %s: commits=%0d cycles=%0d empty=%0d stall=%0d avg_rob=%0.3f",
                     name, done, last_commit, empty_cycles, stall_cycles, real'(in_flight) / last_commit);
        total += done;
    endtask

    task automatic clear_memory();
        for (int i = 0; i < MEM_WORDS; i++) mem[i] = NOP;
    endtask

    initial begin
        profile = $test$plusargs("profile");
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_CorePrfV2);
        void'($value$plusargs("programs=%d", programs));

        // ------------------------------------------------------------
        $display("-- a small program");
        clear_memory();
        mem[0] = addi(1, 0, 5);                                   // addi x1, x0, 5
        mem[1] = addi(2, 0, 7);                                   // addi x2, x0, 7
        mem[2] = {7'h00, 5'd2, 5'd1, 3'b000, 5'd3, 7'h33};        // add  x3, x1, x2
        mem[3] = {7'h20, 5'd1, 5'd3, 3'b000, 5'd4, 7'h33};        // sub  x4, x3, x1
        mem[4] = addi(0, 4, 1);                                   // addi x0, x4, 1
        mem[5] = {20'h12345, 5'd5, 7'h37};                        // lui  x5, 0x12345
        mem[6] = addi(5, 5, 'h678);                               // addi x5, x5, 0x678
        mem[7] = {20'h00001, 5'd6, 7'h17};                        // auipc x6, 1
        run("small program", 8, 1);
        checks += 5;
        if (regs[3] != 12 || regs[4] != 7 || regs[5] != 32'h1234_5678 || regs[6] != cpu_pkg::RESET_ADDRESS + 32'h101C)
            fail("small program: wrong final values");
        // 8 when it hits; filling the first line costs 11 more
        if (first_commit != 19)
            fail($sformatf("the first instruction commits in cycle %0d, expected 19", first_commit));

        // ------------------------------------------------------------
        // Each of these programs runs twice: the first time fills the ICache, the second
        // time it hits and is measured. A jal at the end jumps back.
        skip = 201;
        clear_memory();
        // The immediate's low 5 bits are 0. They sit where rs2 would be, and the
        // dispatcher looks rs2 up for every instruction, so other values can make an
        // addi wait for a register it doesn't use.
        for (int i = 0; i < 200; i++) mem[i] = addi(1 + i % 31, 0, 32 * (i % 60));
        mem[200] = jal(0, -200);
        run("independent", 401, 0);
        $display("-- 200 independent instructions, in the ICache: %0d cycles from first to last commit", last_commit - first_commit);
        checks++;
        // An instruction is in the ROB for 5 cycles, so a smaller one can't keep up
        if (ROB_SIZE >= 8 && last_commit - first_commit != 199) fail("independent instructions: expected one per cycle (199)");

        clear_memory();
        for (int i = 0; i < 200; i++) mem[i] = addi(1, 1, 1);
        mem[200] = jal(0, -200);
        run("dependent chain", 401, 0);
        $display("-- 200 dependent instructions, in the ICache: %0d cycles from first to last commit", last_commit - first_commit);
        checks++;
        if (last_commit - first_commit != 3 * 199) fail("dependent chain: expected one per 3 cycles (597)");
        skip = 0;

        clear_memory();
        for (int i = 0; i < 200; i++) mem[i] = addi(1 + i % 31, 0, 32 * (i % 60));
        run("cold", 200, 0);
        $display("-- 200 independent instructions, not in the ICache: %0d cycles, %0d refills", last_commit - first_commit, refills);

        // ------------------------------------------------------------
        $dumpoff;                          // Random programs would make a huge file
        for (int p = 0; p < programs; p++) begin
            start_program(p);
            clear_memory();
            for (int i = 0; i < LENGTH + 100; i++) mem[i] = random_instruction();
            run($sformatf("random program %0d", p), LENGTH, 0);
            length += last_commit;
        end
        $display("-- %0d random programs: %0d instructions in %0d cycles", programs, programs * LENGTH, length);

        // ------------------------------------------------------------
        $dumpon;
        $display("-- a loop and a function call");
        clear_memory();
        mem[0]  = addi(1, 0, 3);                                  // addi x1, x0, 3
        mem[1]  = addi(2, 0, 0);                                  // addi x2, x0, 0
        mem[2]  = {7'h00, 5'd1, 5'd2, 3'b000, 5'd2, 7'h33};       // loop: add x2, x2, x1
        mem[3]  = addi(1, 1, -1);                                 // addi x1, x1, -1
        mem[4]  = branch(1, 1, 0, -2);                            // bne  x1, x0, loop
        mem[5]  = jal(29, 5);                                     // jal  x29, double
        mem[6]  = addi(3, 2, 1);                                  // addi x3, x2, 1
        mem[7]  = jal(0, 0);                                      // stop: jal x0, stop
        mem[10] = {7'h00, 5'd2, 5'd2, 3'b000, 5'd2, 7'h33};       // double: add x2, x2, x2
        mem[11] = jalr(0, 29, 0);                                 // jalr x0, x29, 0
        run("loop and call", 18, 1);
        checks++;
        if (regs[2] != 12 || regs[3] != 13 || regs[29] != cpu_pkg::RESET_ADDRESS + 24)
            fail("loop and call: wrong final values");

        // A wrong guess: jal isn't predicted. Each one waits for the last to commit
        clear_memory();
        for (int i = 0; i < 200; i += 2) mem[i] = jal(0, 2);
        mem[200] = jal(0, -200);
        skip = 101;
        run("jumps", 201, 0);
        skip = 0;
        $display("-- 100 jumps, in the ICache: %0d cycles from first to last commit", last_commit - first_commit);
        checks++;
        if (last_commit - first_commit != 8 * 99) fail("jumps: expected one per 8 cycles (792)");

        // ------------------------------------------------------------
        $dumpoff;
        length = 0; wrong_guesses = 0; right_taken = 0;
        for (int p = 0; p < programs; p++) begin
            start_program(programs + p);
            random_jump_program();
            run($sformatf("random jumps %0d", p), LENGTH, 0);
            length += last_commit;
        end
        $display("-- %0d random programs with jumps: %0d instructions in %0d cycles",
                 programs, programs * LENGTH, length);
        $display("   wrong guesses %0d, branches rightly predicted taken %0d", wrong_guesses, right_taken);
        checks++;
        if (errors == 0 && (wrong_guesses < 100 * programs || right_taken < 100 * programs))
            fail("random jumps: too few wrong guesses or loops");

        // ------------------------------------------------------------
        $dumpon;
        $display("-- every load and store");
        clear_memory();
        mem[0]  = {20'h00004, 5'd31, 7'h37};                      // lui  x31, 4
        mem[1]  = addi(31, 31, DATA - 'h4000);                    // addi x31, x31, -0x800
        mem[2]  = addi(1, 0, -2);                                 // addi x1, x0, -2
        mem[3]  = sx(2, 1, 31, 4);                                // sw   x1, 4(x31)
        mem[4]  = lx(2, 2, 31, 4);                                // lw   x2, 4(x31)
        mem[5]  = addi(3, 2, 130);                                // addi x3, x2, 130
        mem[6]  = sx(0, 3, 31, 6);                                // sb   x3, 6(x31)
        mem[7]  = lx(0, 4, 31, 6);                                // lb   x4, 6(x31)
        mem[8]  = lx(4, 5, 31, 6);                                // lbu  x5, 6(x31)
        mem[9]  = sx(1, 3, 31, 4);                                // sh   x3, 4(x31)
        mem[10] = lx(1, 6, 31, 6);                                // lh   x6, 6(x31)
        mem[11] = lx(5, 7, 31, 6);                                // lhu  x7, 6(x31)
        mem[12] = lx(2, 8, 31, 4);                                // lw   x8, 4(x31)
        run("loads and stores", 13, 1);
        checks++;
        if (regs[2] != 32'hFFFF_FFFE || regs[4] != 32'hFFFF_FF80 || regs[5] != 32'h80 ||
            regs[6] != 32'hFFFF_FF80 || regs[7] != 32'hFF80 || regs[8] != 32'hFF80_0080)
            fail("loads and stores: wrong final values");

        clear_memory();
        for (int i = 0; i < 100; i++) mem[i] = lx(2, 1 + i % 8, 0, 4 * 32 * (i % 8));
        run("loads", 100, 0);
        $display("-- 100 loads: %0d cycles from first to last commit", last_commit - first_commit);
        clear_memory();
        for (int i = 0; i < 100; i++) mem[i] = sx(2, 1, 0, 2016);
        run("stores", 100, 0);
        $display("-- 100 stores: %0d cycles from first to last commit", last_commit - first_commit);
        clear_memory();
        for (int i = 0; i < 400; i++) mem[i] = (i % 4 == 0) ? lx(2, 1 + i % 8, 0, 0) : addi(9 + i % 16, 0, 32 * (i % 60));
        run("one load in four", 400, 0);
        $display("-- 400 instructions, every fourth a load: %0d cycles from first to last commit", last_commit - first_commit);

        // ------------------------------------------------------------
        $dumpoff;
        use_memory = 1;
        length = 0; loads = 0; stores = 0; wrong_guesses = 0;
        for (int p = 0; p < programs; p++) begin
            start_program(2 * programs + p);
            random_jump_program();
            run($sformatf("random memory %0d", p), LENGTH, 0);
            length += last_commit;
        end
        $display("-- %0d random programs with loads and stores: %0d instructions in %0d cycles",
                 programs, programs * LENGTH, length);
        $display("   loads %0d, stores %0d, wrong guesses %0d", loads, stores, wrong_guesses);
        checks++;
        if (errors == 0 && (loads < 100 * programs || stores < 100 * programs)) fail("random memory: too few loads or stores");

        // ------------------------------------------------------------
        length = 0;
        for (int p = 0; p < programs; p++) begin
            start_program(3 * programs + p);
            bus_latency = 1 + 2 * p;
            bus_stalls = 30;
            random_jump_program();
            run($sformatf("slow bus %0d", p), LENGTH, 0);
            length += last_commit;
        end
        $display("-- %0d of them with a slow bus: %0d instructions in %0d cycles",
                 programs, programs * LENGTH, length);

        // ------------------------------------------------------------
        $dumpon;
        bus_latency = 1; bus_stalls = 0;
        $display("-- a system call");
        clear_memory();
        at = 0;
        emit_address(16);
        emit(csr(1, 0, 'h305, 28));                               // csrw  mtvec, x28
        emit(csr(6, 0, 'h300, 8));                                // csrsi mstatus, 8
        emit(addi(10, 0, 20));                                    // addi  x10, x0, 20
        emit(ECALL);
        emit(jal(0, 2));                                          // Never predicted: a younger wrong guess
        emit(NOP);
        emit(csr(2, 13, 'h300, 0));                               // csrr  x13, mstatus
        at = 16;                                                  // The handler
        emit(csr(2, 11, 'h342, 0));                               // csrr  x11, mcause
        emit(csr(2, 12, 'h300, 0));                               // csrr  x12, mstatus
        emit(csr(2, 5, 'h341, 0));                                // csrr  x5, mepc
        emit(addi(5, 5, 4));                                      // addi  x5, x5, 4
        emit(csr(1, 0, 'h341, 5));                                // csrw  mepc, x5
        emit(addi(10, 10, 1));                                    // addi  x10, x10, 1
        emit(MRET);
        run("system call", 15, 1);
        checks++;
        if (regs[10] != 21 || regs[11] != 11 || regs[12] != 32'h1880 || regs[13] != 32'h1888)
            fail("system call: wrong final values");

        // The same handler, without looking at mcause and mstatus: 5 instructions
        clear_memory();
        at = 0;
        emit_address(240);
        emit(csr(1, 0, 'h305, 28));
        for (int i = 0; i < 200; i++) emit(ECALL);
        at = 240;
        emit(csr(2, 5, 'h341, 0));
        emit(addi(5, 5, 4));
        emit(csr(1, 0, 'h341, 5));
        emit(addi(10, 10, 1));
        emit(MRET);
        skip = 3 + 6 * 100;
        run("system calls", 3 + 6 * 200, 0);
        skip = 0;
        // From the first commit after 100 calls to the last mret
        $display("-- 100 system calls with a handler of 5 instructions: %0d cycles", last_commit - first_commit);

        $dumpoff;
        use_system = 1;
        length = 0; loads = 0; stores = 0; wrong_guesses = 0; ecalls = 0; mrets = 0;
        for (int p = 0; p < 2 * programs; p++) begin
            start_program(4 * programs + p);
            bus_latency = p < programs ? 1 : 1 + 2 * (p - programs);
            bus_stalls  = p < programs ? 0 : 30;
            random_jump_program();
            run($sformatf("random system %0d", p), LENGTH, 0);
            length += last_commit;
        end
        $display("-- %0d random programs with CSR instructions, ecall and mret: %0d instructions in %0d cycles",
                 2 * programs, 2 * programs * LENGTH, length);
        $display("   ecalls %0d, mrets %0d, loads %0d, stores %0d, flushes %0d", ecalls, mrets, loads, stores, wrong_guesses);
        checks++;
        if (errors == 0 && (ecalls < 50 * programs || mrets < ecalls)) fail("random system: too few system calls");

        // ------------------------------------------------------------
        $dumpon;
        bus_latency = 1; bus_stalls = 0; use_system = 0; use_memory = 0;
        $display("-- a timer interrupt");
        clear_memory();
        at = 0;
        emit_address(24);
        emit(csr(1, 0, 'h305, 28));                               // csrw  mtvec, x28
        emit({20'h00004, 5'd31, 7'h37});                          // x31 = DATA
        emit(addi(31, 31, DATA - 'h4000));
        emit(addi(5, 0, 'h80));                                   // csrw  mie, 0x80: the timer
        emit(csr(1, 0, 'h304, 5));
        emit(csr(6, 0, 'h300, 8));                                // csrsi mstatus, 8
        emit(addi(10, 0, 0));
        emit(addi(10, 10, 1));                                    // loop: x10 = x10 + 1
        emit(addi(12, 10, 0));                                    //       x12 = x10
        emit(branch(0, 0, 0, -2));                                //       and again
        at = 24;                                                  // The handler
        emit(csr(2, 11, 'h342, 0));                               // csrr  x11, mcause
        emit(csr(2, 13, 'h341, 0));                               // csrr  x13, mepc
        emit(csr(2, 14, 'h300, 0));                               // csrr  x14, mstatus
        emit(sx(2, 11, 31, CLEAR - DATA));                        // The device is content
        emit(MRET);
        raise_timer_at = 90;
        interrupts = 0;
        run("timer interrupt", 60, 1);
        raise_timer_at = 0;
        $display("-- the timer's wire is 1 in cycle %0d, the interrupt commits in cycle %0d", raised_at, handler_commit);
        checks++;
        if (interrupts != 1 || regs[11] != 32'h8000_0007 || regs[14] != 32'h1880 || m_status != 32'h1888)
            fail("timer interrupt: wrong final values");

        $dumpoff;
        use_system = 1; use_memory = 1; use_interrupts = 1;
        length = 0; loads = 0; stores = 0; wrong_guesses = 0; ecalls = 0; mrets = 0; interrupts = 0; called_off = 0;
        longest_wait = 0;
        for (int p = 0; p < 4 * programs; p++) begin
            start_program(6 * programs + p);
            bus_latency = p < 2 * programs ? 1 : 1 + 2 * (p % 5);
            bus_stalls  = p < 2 * programs ? 0 : 30;
            random_jump_program();
            run($sformatf("random interrupts %0d", p), LENGTH, 0);
            length += last_commit;
        end
        use_interrupts = 0;
        $display("-- %0d random programs with interrupts: %0d instructions in %0d cycles",
                 4 * programs, 4 * programs * LENGTH, length);
        $display("   interrupts %0d, called off %0d, ecalls %0d, mrets %0d, loads %0d, stores %0d, at most %0d instructions before an interrupt",
                 interrupts, called_off, ecalls, mrets, loads, stores, longest_wait);
        checks++;
        if (errors == 0 && (interrupts < 50 * programs || called_off < programs)) fail("random interrupts: too few of them");

        $display("checks %0d, errors %0d, instructions committed %0d", checks, errors, total);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
