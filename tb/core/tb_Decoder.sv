// Self-checking testbench for the shared Decoder.
//
// It checks the decoder against the RISC-V encodings, not against its own
// code: a reference function below says what every instruction should give.
//
//   1. Named instructions, one of each kind, printed one per line.
//   2. Every one of the 128 opcodes, with random other bits.
//   3. Random 32-bit instructions.
//
// Two rules belong to phase 5 and are reported as TODO without failing the
// test: M-extension instructions (OP with funct7 = 0000001) go to the MDU, and
// CSR instructions (SYSTEM with funct3 != 0) write rd.
module tb_Decoder;
    import cpu_pkg::*;

    localparam int RANDOM = 100000;

    logic [31:0]      instruction;
    logic [4:0]       rs1, rs2, rd;
    execution_units_e unit;
    logic             write_register;

    Decoder dut (.*);

    // ---------------- Encoders ----------------
    localparam logic [6:0] OP = 7'b0110011, OP_IMM = 7'b0010011, LOAD = 7'b0000011,
                           STORE = 7'b0100011, BRANCH = 7'b1100011, JAL = 7'b1101111,
                           JALR = 7'b1100111, AUIPC = 7'b0010111, LUI = 7'b0110111,
                           SYSTEM = 7'b1110011, MISC_MEM = 7'b0001111;

    function automatic logic [31:0] r_type(input logic [6:0] f7, input logic [4:0] rs2_, rs1_,
                                           input logic [2:0] f3, input logic [4:0] rd_);
        return {f7, rs2_, rs1_, f3, rd_, OP};
    endfunction
    function automatic logic [31:0] i_type(input logic [6:0] opc, input logic [11:0] imm,
                                           input logic [4:0] rs1_, input logic [2:0] f3,
                                           input logic [4:0] rd_);
        return {imm, rs1_, f3, rd_, opc};
    endfunction
    function automatic logic [31:0] s_type(input logic [11:0] imm, input logic [4:0] rs2_, rs1_,
                                           input logic [2:0] f3);
        return {imm[11:5], rs2_, rs1_, f3, imm[4:0], STORE};
    endfunction
    function automatic logic [31:0] b_type(input logic [12:0] imm, input logic [4:0] rs2_, rs1_,
                                           input logic [2:0] f3);
        return {imm[12], imm[10:5], rs2_, rs1_, f3, imm[4:1], imm[11], BRANCH};
    endfunction
    function automatic logic [31:0] u_type(input logic [6:0] opc, input logic [19:0] imm,
                                           input logic [4:0] rd_);
        return {imm, rd_, opc};
    endfunction
    function automatic logic [31:0] j_type(input logic [20:0] imm, input logic [4:0] rd_);
        return {imm[20], imm[10:1], imm[11], imm[19:12], rd_, JAL};
    endfunction

    // ---------------- Reference ----------------
    // What the decoder should output for an instruction
    function automatic void reference(input logic [31:0] ins,
                                      output execution_units_e exp_unit,
                                      output logic exp_wr,
                                      output bit unit_is_phase5,
                                      output bit wr_is_phase5);
        logic [6:0] opc;
        logic [2:0] f3;
        logic [6:0] f7;
        opc = ins[6:0];
        f3  = ins[14:12];
        f7  = ins[31:25];
        unit_is_phase5 = 0;
        wr_is_phase5   = 0;
        case (opc)
            OP: begin
                exp_wr = 1;
                if (f7 == 7'b0000001) begin    // mul, div, rem...
                    exp_unit = MDU;
                    unit_is_phase5 = 1;
                end else begin
                    exp_unit = ALU1;
                end
            end
            OP_IMM, AUIPC, LUI: begin exp_unit = ALU1; exp_wr = 1; end
            LOAD:               begin exp_unit = LSU;  exp_wr = 1; end
            STORE:              begin exp_unit = LSU;  exp_wr = 0; end
            BRANCH:             begin exp_unit = BRU;  exp_wr = 0; end
            JAL, JALR:          begin exp_unit = BRU;  exp_wr = 1; end
            SYSTEM: begin
                exp_unit = CSR;
                exp_wr = (f3 != 3'b000);       // csrrw/csrrs/...; not ecall/ebreak/mret
                wr_is_phase5 = 1;
            end
            default:            begin exp_unit = NONE; exp_wr = 0; end   // fence, unknown
        endcase
        if (ins[11:7] == 5'd0) exp_wr = 0;     // x0 is never written
    endfunction

    // ---------------- Checking ----------------
    int checks = 0, errors = 0, todo = 0;
    int todo_mdu = 0, todo_csr = 0;

    task automatic check_one(input logic [31:0] ins, input string name, input bit print);
        execution_units_e exp_unit, got_unit;
        logic exp_wr;
        bit unit_p5, wr_p5;
        bit unit_ok, wr_ok, fields_ok;
        string mark;

        instruction = ins;
        #1;
        got_unit = unit;     // a variable copy: Icarus can't call .name() on a port
        reference(ins, exp_unit, exp_wr, unit_p5, wr_p5);

        fields_ok = (rd === ins[11:7]) && (rs1 === ins[19:15]) && (rs2 === ins[24:20]);
        unit_ok   = (unit === exp_unit);
        wr_ok     = (write_register === exp_wr);

        checks += 3;
        mark = "ok";
        if (!fields_ok) begin
            errors++; mark = "FAIL";
            if (errors <= 20)
                $display("FAIL %-22s %h: rd/rs1/rs2 = %0d/%0d/%0d, expected %0d/%0d/%0d",
                         name, ins, rd, rs1, rs2, ins[11:7], ins[19:15], ins[24:20]);
        end
        if (!unit_ok) begin
            if (unit_p5) begin todo_mdu++; if (mark == "ok") mark = "TODO"; end
            else begin
                errors++; mark = "FAIL";
                if (errors <= 20)
                    $display("FAIL %-22s %h: unit = %s, expected %s",
                             name, ins, got_unit.name(), exp_unit.name());
            end
        end
        if (!wr_ok) begin
            if (wr_p5) begin todo_csr++; if (mark == "ok") mark = "TODO"; end
            else begin
                errors++; mark = "FAIL";
                if (errors <= 20)
                    $display("FAIL %-22s %h: write_register = %0d, expected %0d",
                             name, ins, write_register, exp_wr);
            end
        end

        if (print)
            $display("  %-4s %-22s unit %-4s write_register %0d  rd x%0d rs1 x%0d rs2 x%0d",
                     mark, name, got_unit.name(), write_register, rd, rs1, rs2);
    endtask

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_Decoder);

        $display("-- one of each kind");
        check_one(r_type(7'b0000000, 3, 2, 3'b000, 1),        "add x1, x2, x3",     1);
        check_one(r_type(7'b0100000, 3, 2, 3'b000, 1),        "sub x1, x2, x3",     1);
        check_one(r_type(7'b0100000, 7, 6, 3'b101, 5),        "sra x5, x6, x7",     1);
        check_one(i_type(OP_IMM, 12'd5, 2, 3'b000, 1),        "addi x1, x2, 5",     1);
        check_one(i_type(OP_IMM, 12'hFFF, 2, 3'b000, 1),      "addi x1, x2, -1",    1);
        check_one(i_type(OP_IMM, 12'd0, 0, 3'b000, 0),        "nop (addi x0,x0,0)", 1);
        check_one(i_type(OP_IMM, {7'b0100000, 5'd3}, 2, 3'b101, 1), "srai x1, x2, 3", 1);
        check_one(i_type(LOAD, 12'd8, 2, 3'b010, 5),          "lw x5, 8(x2)",       1);
        check_one(i_type(LOAD, 12'd8, 2, 3'b100, 0),          "lbu x0, 8(x2)",      1);
        check_one(s_type(12'd4, 5, 2, 3'b010),                "sw x5, 4(x2)",       1);
        check_one(s_type(12'd0, 5, 2, 3'b000),                "sb x5, 0(x2)",       1);
        check_one(b_type(13'd16, 2, 1, 3'b000),               "beq x1, x2, +16",    1);
        check_one(b_type(13'h1FF0, 2, 1, 3'b101),             "bge x1, x2, -16",    1);
        check_one(j_type(21'd2048, 1),                        "jal x1, +2048",      1);
        check_one(j_type(21'd8, 0),                           "j +8 (jal x0)",      1);
        check_one(i_type(JALR, 12'd0, 1, 3'b000, 0),          "ret (jalr x0,0(x1))", 1);
        check_one(i_type(JALR, 12'd4, 5, 3'b000, 1),          "jalr x1, 4(x5)",     1);
        check_one(u_type(LUI, 20'h12345, 1),                  "lui x1, 0x12345",    1);
        check_one(u_type(AUIPC, 20'h00001, 3),                "auipc x3, 0x1",      1);
        check_one(u_type(LUI, 20'h12345, 0),                  "lui x0, 0x12345",    1);
        check_one(32'h0000_0073,                              "ecall",              1);
        check_one(32'h0010_0073,                              "ebreak",             1);
        check_one(32'h3020_0073,                              "mret",               1);
        check_one(i_type(SYSTEM, 12'hB00, 0, 3'b010, 5),      "csrr x5, mcycle",    1);
        check_one(i_type(SYSTEM, 12'h305, 6, 3'b001, 0),      "csrw mtvec, x6",     1);
        check_one(32'h0FF0_000F,                              "fence",              1);
        check_one(r_type(7'b0000001, 3, 2, 3'b000, 1),        "mul x1, x2, x3",     1);
        check_one(r_type(7'b0000001, 3, 2, 3'b100, 1),        "div x1, x2, x3",     1);
        check_one(32'h0000_0000,                              "all zeros (illegal)", 1);
        check_one(32'hFFFF_FFFF,                              "all ones (illegal)",  1);

        $display("-- every opcode, 64 random instructions each");
        for (int opc = 0; opc < 128; opc++)
            for (int k = 0; k < 64; k++)
                check_one({$urandom} & 32'hFFFF_FF80 | 32'(opc), "opcode sweep", 0);

        $display("-- every opcode with rd = x0");
        for (int opc = 0; opc < 128; opc++)
            check_one({$urandom} & 32'hFFFF_F000 | 32'(opc), "rd = x0", 0);

        $display("-- %0d random instructions", RANDOM);
        for (int n = 0; n < RANDOM; n++)
            check_one($urandom, "random", 0);

        if (todo_mdu > 0)
            $display("TODO (phase 5): %0d M-extension instructions not sent to the MDU", todo_mdu);
        if (todo_csr > 0)
            $display("TODO (phase 5): %0d SYSTEM instructions with the wrong write_register (CSR instructions write rd)", todo_csr);
        $display("checks %0d, errors %0d", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end
endmodule
