// Self-checking testbench for the CSR unit of the one-width-prf back end.
//
// 1. Named situations: values after reset, one system call from ecall to mret, a timer and a
//    UART interrupt, both at once, one that is called off, and what must change nothing:
//    ebreak, wfi, another unit's instruction, a flush.
// 2. Random: every CSR instruction, ecall, mret and interrupts, compared with a simple model.
//
// Like the ROB, it flushes in the cycle after an ecall, mret or interrupt. redirect_valid must
// be 1 in that cycle and in no other. The output interrupt is checked in every cycle.
module tb_PrfCSRV3;
    import cpu_pkg::*;

    localparam int RANDOM = 50000;
    localparam logic [31:0] ECALL = 32'h0000_0073, EBREAK = 32'h0010_0073;
    localparam logic [31:0] MRET  = 32'h3020_0073, WFI    = 32'h1050_0073;

    logic clk = 0, rst = 1, flush = 0;
    always #5 clk = ~clk;

    logic [31:0] rdata0 = '0, rdata1 = '0;
    logic [7:0]  unit_valid = '0, taken = '0;
    logic [5:0]  pd = '0;
    logic [ROB_BITS-1:0] rob_idx = '0;
    instruction_entry_t payload = '0;
    prf_exec_result_t   result;
    logic        unit_ready, redirect_valid, interrupt;
    logic        timer_interrupt = 0, external_interrupt = 0;
    logic [31:0] redirect_pc;

    PrfCSRV3 dut (.*);

    int errors = 0, checks = 0, group_errors = 0;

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

    // ---------------- Model ----------------
    logic [31:0] m_scratch, m_tvec, m_epc, m_cause, m_status, m_ie;

    task automatic model_reset;
        m_scratch = 0; m_tvec = 0; m_epc = 0; m_cause = 0; m_status = 32'h1800; m_ie = 0;
    endtask

    function automatic logic [31:0] model_read(input logic [11:0] number);
        case (number)
            12'h340: return m_scratch;
            12'h305: return m_tvec;
            12'h341: return m_epc;
            12'h342: return m_cause;
            12'h300: return m_status;
            12'h304: return m_ie;
            12'h344: return {20'b0, external_interrupt, 3'b0, timer_interrupt, 7'b0};
            default: return 0;
        endcase
    endfunction

    task automatic model_write(input logic [11:0] number, input logic [31:0] value);
        case (number)
            12'h340: m_scratch = value;
            12'h305: m_tvec    = value & 32'hFFFF_FFFC;
            12'h341: m_epc     = value & 32'hFFFF_FFFC;
            12'h342: m_cause   = value & 32'h8000_000F;
            12'h300: m_status  = (value & 32'h0000_0088) | 32'h1800;
            12'h304: m_ie      = value & 32'h0000_0880;
            default: ;
        endcase
    endtask

    // An interrupt that is allowed is waiting
    function automatic logic model_allowed();
        return m_status[3] && (m_ie & model_read(12'h344)) != 0;
    endfunction

    // The next cycle. interrupt shows what was allowed in this one
    task automatic tick(input logic allowed);
        @(posedge clk); #1;
        check("interrupt", 32'(interrupt), 32'(allowed));
    endtask

    // ---------------- One instruction ----------------
    function automatic logic [31:0] csr(input int funct3, number, rs1);
        return {12'(number), 5'(rs1), 3'(funct3), 5'($urandom), 7'h73};
    endfunction

    // Runs it, checks its result, and follows it through the flush
    logic [31:0] value;                    // what rd got
    task automatic execute(input logic [31:0] ins, pc, rs1, input logic is_interrupt = 0);
        logic [31:0] old, src, target;
        logic jump, allowed;
        payload.instruction = ins; payload.address = pc; payload.pred_taken = is_interrupt;
        rdata0 = rs1; rdata1 = $urandom;
        pd = 6'($urandom); rob_idx = ROB_BITS'($urandom);
        unit_valid = 8'b1 << CSR; taken = 8'b1 << CSR;
        #1;
        allowed = model_allowed();
        jump   = ins == ECALL || ins == MRET || is_interrupt;
        target = ins == ECALL ? m_tvec : m_epc;
        if (is_interrupt) target = allowed ? m_tvec : pc;   // Called off: run the real instruction
        old    = model_read(ins[31:20]);
        value  = result.value;
        check("done", 32'(result.done), 1);
        check("unit_ready", 32'(unit_ready), 1);
        check("pd", 32'(result.pd), 32'(pd));
        check("rob_idx", 32'(result.rob_idx), 32'(rob_idx));
        check("result.flush", 32'(result.flush), 32'(jump));
        check("redirect_valid before the flush", 32'(redirect_valid), 0);
        if (ins[14:12] != 0) check("rd", result.value, old);

        src = ins[14] ? 32'(ins[19:15]) : rs1;
        if (is_interrupt) begin
            if (allowed) begin
                m_epc = pc; m_status = 32'h1880;
                m_cause = (external_interrupt && m_ie[11]) ? 32'h8000_000B : 32'h8000_0007;
            end
        end else if (ins == ECALL) begin
            m_epc = pc; m_cause = 11;
            m_status = 32'h1800 | (m_status[3] ? 32'h80 : 32'h0);
        end else if (ins == MRET)
            m_status = 32'h1880 | (m_status[7] ? 32'h08 : 32'h0);
        else case (ins[13:12])
            1: model_write(ins[31:20], src);
            2: model_write(ins[31:20], old | src);
            3: model_write(ins[31:20], old & ~src);
            default: ;
        endcase

        tick(allowed);
        unit_valid = '0; taken = '0;
        flush = jump;                      // The ROB commits it
        #1;
        check("redirect_valid", 32'(redirect_valid), 32'(jump));
        if (jump) begin
            check("redirect_pc", redirect_pc, target);
            tick(model_allowed());
            flush = 0;
            #1;
            check("redirect_valid after the flush", 32'(redirect_valid), 0);
        end
    endtask

    // What PrfInterrupt makes. The bits that don't matter may look like an ecall or mret
    task automatic execute_interrupt(input logic [31:0] pc);
        logic [31:0] ins;
        case ($urandom % 3)
            0: ins = ECALL;
            1: ins = MRET;
            default: ins = $urandom;
        endcase
        ins[6:0] = 7'h73; ins[14:12] = 0;
        execute(ins, pc, $urandom, 1);
    endtask

    // Reads every register, which changes nothing: csrrs with x0
    task automatic check_all;
        execute(csr(2, 'h340, 0), 0, 0); check("mscratch", value, m_scratch);
        execute(csr(2, 'h305, 0), 0, 0); check("mtvec", value, m_tvec);
        execute(csr(2, 'h341, 0), 0, 0); check("mepc", value, m_epc);
        execute(csr(2, 'h342, 0), 0, 0); check("mcause", value, m_cause);
        execute(csr(2, 'h300, 0), 0, 0); check("mstatus", value, m_status);
        execute(csr(2, 'h304, 0), 0, 0); check("mie", value, m_ie);
    endtask

    function automatic int random_number();
        case ($urandom % 8)
            0: return 'h340;
            1: return 'h305;
            2: return 'h341;
            3: return 'h342;
            4: return 'h300;
            5: return 'h304;
            6: return 'h344;
            default: return $urandom % 4096;
        endcase
    endfunction

    int ecalls = 0, mrets = 0, interrupts = 0, called_off = 0;

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfCSRV3);
        repeat (2) @(posedge clk);
        #1 rst = 0;
        model_reset();

        check_all();
        report("after reset");

        // A system call: interrupts are on, off in the handler, and on again
        execute(csr(1, 'h305, 5), 'h100, 32'h0090_0400);     // csrw mtvec, x5
        execute(csr(6, 'h300, 8), 'h104, 0);                 // csrsi mstatus, 8
        execute(ECALL, 32'h0090_0108, 0);
        execute(csr(2, 'h341, 0), 0, 0); check("mepc in the handler", value, 32'h0090_0108);
        execute(csr(2, 'h342, 0), 0, 0); check("mcause in the handler", value, 11);
        execute(csr(2, 'h300, 0), 0, 0); check("mstatus in the handler", value, 32'h1880);
        execute(csr(1, 'h341, 5), 0, 32'h0090_010C);         // csrw mepc, x5
        execute(MRET, 32'h0090_0410, 0);
        execute(csr(2, 'h300, 0), 0, 0); check("mstatus after mret", value, 32'h1888);
        report("a system call");

        // With interrupts off before it, they stay off after it
        execute(csr(7, 'h300, 8), 0, 0);                     // csrci mstatus, 8
        execute(ECALL, 'h200, 0);
        execute(csr(2, 'h300, 0), 0, 0); check("mstatus in the handler", value, 32'h1800);
        execute(MRET, 'h404, 0);
        execute(csr(2, 'h300, 0), 0, 0); check("mstatus after mret", value, 32'h1880);
        report("a system call with interrupts off");

        // An ecall replaces the cause of an interrupt
        execute(csr(1, 'h342, 5), 0, 32'h8000_0007);
        execute(ECALL, 'h300, 0);
        execute(csr(2, 'h342, 0), 0, 0); check("mcause", value, 11);
        report("ecall after an interrupt's mcause");

        // Interrupts. The program allows both kinds, first with MIE = 0
        execute(csr(1, 'h304, 5), 0, 32'hFFFF_FFFF);         // csrw mie, x5
        execute(csr(2, 'h304, 0), 0, 0); check("only bits 7 and 11 of mie exist", value, 32'h880);
        execute(csr(7, 'h300, 8), 0, 0);                     // csrci mstatus, 8
        timer_interrupt = 1;
        repeat (3) tick(0);
        execute(csr(2, 'h344, 0), 0, 0); check("mip", value, 32'h080);
        execute(csr(6, 'h300, 8), 0, 0);                     // csrsi mstatus, 8
        tick(1);
        execute_interrupt(32'h0090_0500);
        check("interrupt in the handler", 32'(interrupt), 0);
        execute(csr(2, 'h341, 0), 0, 0); check("mepc in the handler", value, 32'h0090_0500);
        execute(csr(2, 'h342, 0), 0, 0); check("mcause in the handler", value, 32'h8000_0007);
        execute(csr(2, 'h300, 0), 0, 0); check("mstatus in the handler", value, 32'h1880);
        timer_interrupt = 0;
        execute(MRET, 'h404, 0);
        repeat (3) tick(0);
        report("a timer interrupt");

        external_interrupt = 1; tick(1);
        execute_interrupt(32'h0090_0600);
        execute(csr(2, 'h342, 0), 0, 0); check("mcause in the handler", value, 32'h8000_000B);
        external_interrupt = 0;
        execute(MRET, 'h404, 0);
        report("a UART interrupt");

        external_interrupt = 1; timer_interrupt = 1; tick(1);
        execute_interrupt(32'h0090_0700);
        execute(csr(2, 'h342, 0), 0, 0); check("the UART goes first", value, 32'h8000_000B);
        external_interrupt = 0;
        execute(MRET, 'h404, 0); tick(1);
        execute_interrupt(32'h0090_0700);
        execute(csr(2, 'h342, 0), 0, 0); check("then the timer", value, 32'h8000_0007);
        execute(MRET, 'h404, 0);
        report("both at once");

        // An older instruction turned them off while the interrupt was on its way
        execute(csr(1, 'h342, 0), 0, 5);                     // csrw mcause, 5
        execute(csr(7, 'h300, 8), 0, 0);                     // csrci mstatus, 8
        execute_interrupt(32'h0090_0800);                    // checks that it restarts at 0x0090_0800
        check_all();
        execute(csr(2, 'h342, 0), 0, 0); check("mcause stays", value, 5);
        timer_interrupt = 0;
        report("an interrupt that is called off");

        execute(EBREAK, 'h500, 32'hFFFF_FFFF);
        execute(WFI, 'h504, 32'hFFFF_FFFF);
        check_all();
        report("ebreak and wfi do nothing");

        // An ecall for another unit can't happen, but its number may pass by
        payload.instruction = ECALL; payload.address = 'h600;
        unit_valid = 8'b1 << BRU; #1;
        check("done", 32'(result.done), 0);
        tick(model_allowed());
        check("redirect_valid", 32'(redirect_valid), 0);
        unit_valid = '0;
        check_all();
        report("another unit's instruction does nothing");

        flush = 1; tick(model_allowed()); flush = 0;            // a wrong branch's flush
        check_all();
        report("a flush keeps the registers");

        // ------------------------------------------------------------
        for (int i = 0; i < RANDOM; i++) begin
            logic [31:0] pc;
            pc = $urandom & 32'hFFFF_FFFC;
            if ($urandom % 6 == 0) timer_interrupt = 1'($urandom);
            if ($urandom % 6 == 0) external_interrupt = 1'($urandom);
            if (interrupt && $urandom % 2) begin
                if ($urandom % 4 == 0) begin timer_interrupt = 0; external_interrupt = 0; end
                #1;
                if (model_allowed()) interrupts++; else called_off++;
                execute_interrupt(pc);
            end else case ($urandom % 8)
                0: begin execute(ECALL, pc, $urandom); ecalls++; end
                1: begin execute(MRET, pc, $urandom); mrets++; end
                default: execute(csr(($urandom % 2) * 4 + 1 + $urandom % 3, random_number(), $urandom), pc,
                                 ($urandom % 4 == 0) ? 32'b0 : $urandom);
            endcase
            if ($urandom % 8 == 0) tick(model_allowed());   // a cycle without an instruction
        end
        check_all();
        checks++;
        if (interrupts < 500 || called_off < 100) begin errors++; $display("  FAIL too few interrupts"); end
        report($sformatf("random: %0d instructions, %0d ecall, %0d mret, %0d interrupts, %0d called off",
                         RANDOM, ecalls, mrets, interrupts, called_off));

        rst = 1; @(posedge clk); #1; rst = 0;
        model_reset();
        check_all();
        report("a second reset");

        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
