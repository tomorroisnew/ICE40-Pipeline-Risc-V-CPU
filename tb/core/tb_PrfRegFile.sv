// Self-checking testbench for the one-width-prf physical register file.
//
// Timing, as the back end uses it: in cycle N the issue stage puts raddr0/raddr1
// on the ports, and in cycle N+1 the execute stage uses rdata0/rdata1. The
// checks sample rdata early in cycle N+1 and again after its falling edge,
// because execute needs it for the whole cycle.
module tb_PrfRegFile;

    localparam int NREGS  = 40;
    localparam int CYCLES = 3000;

    logic        clk = 0, rst = 0;
    logic [5:0]  raddr0 = 0, raddr1 = 0;
    logic [31:0] rdata0, rdata1;
    logic        wrenable = 0;
    logic [5:0]  waddr = 0;
    logic [31:0] wdata = 0;

    PrfRegFile dut (.*);

    always #5 clk = ~clk;

    // Model: the value each register should hold, and whether it was written
    logic [31:0] model [NREGS];
    bit          known [NREGS];

    int errors = 0, checks = 0, p0_errors = 0;
    int same_cycle_hits = 0;

    // One cycle: drive the read addresses and the write, then check the read
    // data in the next cycle against the model as it was before this write
    // (a read and a write of the same register in one cycle gets the old value).
    task automatic cycle(input logic [5:0] ra0, input logic [5:0] ra1,
                         input logic we, input logic [5:0] wa, input logic [31:0] wd);
        logic [31:0] exp0, exp1;
        bit          k0, k1;
        raddr0 = ra0; raddr1 = ra1;
        wrenable = we; waddr = wa; wdata = wd;
        exp0 = (ra0 == 0) ? 32'h0 : model[ra0];  k0 = (ra0 == 0) || known[ra0];
        exp1 = (ra1 == 0) ? 32'h0 : model[ra1];  k1 = (ra1 == 0) || known[ra1];
        if (we && (wa == ra0 || wa == ra1)) same_cycle_hits++;
        @(posedge clk);
        if (we && wa != 0) begin model[wa] = wd; known[wa] = 1; end
        #2;  // early in cycle N+1
        raddr0 = 'x; raddr1 = 'x; wrenable = 0;
        if (k0) check("rdata0", ra0, rdata0, exp0);
        if (k1) check("rdata1", ra1, rdata1, exp1);
        @(negedge clk); #2;
        if (k0) check("rdata0 late", ra0, rdata0, exp0);
        if (k1) check("rdata1 late", ra1, rdata1, exp1);
    endtask

    function automatic void check(input string port, input logic [5:0] ra,
                                  input logic [31:0] got, input logic [31:0] exp);
        checks++;
        if (got !== exp) begin
            if (ra == 0) p0_errors++;
            errors++;
            if (errors <= 10)
                $display("ERROR t=%0t %s: read p%0d got %h, expected %h", $time, port, ra, got, exp);
        end
    endfunction

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_PrfRegFile);
        repeat (2) @(posedge clk);
        #1;

        // 1. Write every register p1-p39, then read each back on both ports
        for (int i = 1; i < NREGS; i++) cycle(0, 0, 1, i, 32'hA000_0000 | i * 32'h0101_0101);
        for (int i = 1; i < NREGS; i++) cycle(i, NREGS - i, 0, 0, 0);

        // 2. Read and write the same register in one cycle: the read gets the
        //    old value, and a read in the next cycle gets the new one
        cycle(5, 5, 1, 5, 32'h1234_5678);
        cycle(5, 5, 0, 0, 0);

        // 3. p0 reads 0, before and after a write to it
        cycle(0, 0, 0, 0, 0);
        cycle(0, 0, 1, 0, 32'hFFFF_FFFF);
        cycle(0, 0, 0, 0, 0);

        // 4. Random reads and writes (writes never target p0, as rename never
        //    allocates it)
        for (int n = 0; n < CYCLES; n++)
            cycle($urandom_range(0, NREGS - 1), $urandom_range(0, NREGS - 1),
                  $urandom_range(0, 1), $urandom_range(1, NREGS - 1), $urandom);

        $display("checks %0d, same-cycle read/write %0d, errors %0d (of which reading p0: %0d)",
                 checks, same_cycle_hits, errors, p0_errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end

endmodule
