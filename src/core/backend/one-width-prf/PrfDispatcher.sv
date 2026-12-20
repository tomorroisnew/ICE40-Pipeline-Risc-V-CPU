module PrfDispatcher (
    input logic clk, rst,

    // From instruction buffer. Only using one
    input cpu_pkg::instruction_entry_t entry0,
    input logic [2:0] count,

    // To InstructionBuffer
    output logic pop0,

    // To issue queue
    output cpu_pkg::prf_issue_entry_t issue_entry,

    // From issue queue
    input logic issue_full,

    // From writeBack
    input logic wb_valid,
    input logic [5:0] wb_pd,

    // To the ROB: pushed when pop0 is 1
    output cpu_pkg::prf_rob_entry_t rob_entry,
    output logic rob_push,

    // From commit: the ROB entry of the instruction retiring this cycle
    input cpu_pkg::prf_rob_entry_t commit_entry,
    input logic commit,

    // From rob, the tail of the rob buffer
    input logic [cpu_pkg::ROB_BITS-1:0] rob_idx,
    input logic flush, rob_full,

    // To Payload Ram. All big data that the execution units will need
    output cpu_pkg::instruction_entry_t wdata,
    output logic we
);
    // Fetch instructions from the buffer in order
    // Assign a rd its own physical destination in prf
    // Translate rs1 and rs2 to the rat value
    // Also do the issuing to the issue table

    // Outputs of the decoder
    logic [4:0] rs1, rs2, rd;
    logic write_register;
    cpu_pkg::execution_units_e unit;

    // Fields of issue_entry
    logic [5:0] ps1, ps2, pd, old_pd;
    logic ready1, ready2;
    logic [31:0] instruction;

    // Decoder not done yet
    // Combinational logic that extracts important info from the instruction
    Decoder decoder(
        .instruction(entry0.instruction),
        .rs1(rs1),
        .rs2(rs2),
        .rd(rd),
        .unit(unit),
        .write_register(write_register)
    );


    // Register Alias Table, in block RAM.
    // A block RAM has one read port, so each table has 3 copies: one per
    // read (rs1, rs2, rd). Every write goes to all 3 copies.
    // Speculative RAT: the newest mapping, but only if spec_bit[r] is 1
    logic [5:0] rat_rs1 [32];
    logic [5:0] rat_rs2 [32];
    logic [5:0] rat_rd  [32];
    // Committed RAT: the mapping as of the last commit
    logic [5:0] commited_rat_rs1 [32];
    logic [5:0] commited_rat_rs2 [32];
    logic [5:0] commited_rat_rd  [32];

    // Which table holds each register's mapping:
    //   spec_bit[r] = 1:   renamed since the last flush, read the speculative RAT
    //   old_pd_valid[r] = 1: committed since reset, read the committed RAT.
    //     Its main job: the first write to rN after reset gets old_pd = pN,
    //     not a leftover row, so its commit never frees a register in use.
    //     It guards the source reads (ps1, ps2) the same way.
    //   neither:           never written since reset, the mapping is rN -> pN
    // A flush clears spec_bit, a reset clears both, each in one cycle.
    logic [31:0] spec_bit;
    logic [31:0] old_pd_valid;

    logic [39:0] free;
    logic [39:0] busy;
    logic [39:0] commited_free;

    // outside the always_comb because iverilog error on it
    assign instruction = entry0.instruction;

    // Fields of commit_entry, same reason
    logic [4:0] commit_rd;
    logic [5:0] commit_pd, commit_old_pd;
    logic commit_write;
    assign commit_rd     = commit_entry.rd;
    assign commit_pd     = commit_entry.pd;
    assign commit_old_pd = commit_entry.old_pd;
    assign commit_write  = commit_entry.write;

    // RAT reads: on the falling edge, so they are block RAM reads.
    // rs1, rs2 and rd come from entry0 in the first half of the cycle.
    logic [5:0] spec_ps1, spec_ps2, spec_old_pd;
    logic [5:0] commit_ps1, commit_ps2, commit_old;
    always_ff @( negedge clk ) begin
        spec_ps1    <= rat_rs1[rs1];
        spec_ps2    <= rat_rs2[rs2];
        spec_old_pd <= rat_rd[rd];
        commit_ps1  <= commited_rat_rs1[rs1];
        commit_ps2  <= commited_rat_rs2[rs2];
        commit_old  <= commited_rat_rd[rd];
    end

    // Second half of the cycle: pick the speculative, committed or reset mapping
    //   spec_bit:     renamed since the last flush -> speculative RAT
    //   old_pd_valid: committed since reset        -> committed RAT
    //   neither:      untouched since reset        -> rN -> pN (rN = architectural register N)
    always_comb begin
        if (spec_bit[rs1])          ps1 = spec_ps1;
        else if (old_pd_valid[rs1]) ps1 = commit_ps1;
        else                        ps1 = 6'(rs1);

        if (spec_bit[rs2])          ps2 = spec_ps2;
        else if (old_pd_valid[rs2]) ps2 = commit_ps2;
        else                        ps2 = 6'(rs2);

        if (spec_bit[rd])           old_pd = spec_old_pd;
        else if (old_pd_valid[rd])  old_pd = commit_old;
        else                        old_pd = 6'(rd);
    end

    // Pack the fields for the issue queue
    // (field by field: Yosys doesn't support '{name: value} patterns)
    always_comb begin
        issue_entry.unit        = unit;
        issue_entry.ps1         = ps1;
        issue_entry.ready1      = ready1;
        issue_entry.ps2         = ps2;
        issue_entry.ready2      = ready2;
        issue_entry.pd          = pd;
        issue_entry.rob_idx     = rob_idx;

        rob_entry.rd     = rd;
        rob_entry.pd     = pd;
        rob_entry.old_pd = old_pd;     // read before this edge's write
        rob_entry.write  = write_register;

        rob_push = pop0;
    end

    always_comb begin
        pd = 0;

        // Ready if already written, or being written this cycle
        ready1 = !busy[ps1] || (wb_valid && wb_pd == ps1);
        ready2 = !busy[ps2] || (wb_valid && wb_pd == ps2);

        if (write_register && (count >= 1)) begin

            for (int i = 0; i < 40 ; i++) begin
                if (free[i] == 1) begin
                    pd = 6'(i);
                end
            end
        end
    end

    // Pop when there is an instruction, and a free register if it needs one
    assign pop0 = count >= 1 && (!write_register || free != 0) && !issue_full && !rob_full && !flush;

    // The RAM writes: no reset, one write per array
    always_ff @( posedge clk ) begin
        if (pop0 && write_register) begin
            rat_rs1[rd] <= pd;
            rat_rs2[rd] <= pd;
            rat_rd[rd]  <= pd;
        end
        if (commit && commit_write) begin
            commited_rat_rs1[commit_rd] <= commit_pd;
            commited_rat_rs2[commit_rd] <= commit_pd;
            commited_rat_rd[commit_rd]  <= commit_pd;
        end
    end

    // Everything else: flip-flops, with a reset
    always_ff @( posedge clk) begin
        if (rst) begin
            spec_bit <= 32'b0;
            old_pd_valid <= 32'b0;
            free <= 40'hFF_0000_0000;
            commited_free <= 40'hFF_0000_0000;
            busy <= 40'h00_0000_0000;
        end else begin
            // Consuming a valid instruction
            if (pop0) begin
                // Renaming
                if (write_register) begin
                    spec_bit[rd] <= 1'b1;
                    free[pd] <= 1'b0;
                    busy[pd] <= 1'b1;
                end
            end
            // Commiting
            // Only instructions that wrote a register have an old_pd to free
            if (commit && commit_write) begin
                old_pd_valid[commit_rd] <= 1'b1;
                free[commit_old_pd] <= 1'b1;
                commited_free[commit_old_pd] <= 1'b1;
                commited_free[commit_pd] <= 1'b0;
            end
            if (wb_valid) begin
                busy[wb_pd] <= 1'b0;
            end

            if (flush) begin
                // Every read falls back to the committed RAT (or rN -> pN for
                // a register never committed; old_pd_valid is kept). A commit in
                // this same cycle writes the committed RAT at this edge, so
                // the next read already sees it.
                spec_bit <= 32'b0;
                free <= commited_free;
                busy <= 40'b0;
                // The instruction committing this cycle is part of the committed state
                if (commit && commit_write) begin
                    free[commit_old_pd] <= 1'b1;
                    free[commit_pd]     <= 1'b0;
                end
            end
        end
    end

    // To payload ram bullshits
    assign wdata = entry0;
    assign we    = pop0;

endmodule
