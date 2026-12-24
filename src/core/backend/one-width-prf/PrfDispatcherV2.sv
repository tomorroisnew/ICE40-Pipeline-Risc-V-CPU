// Dispatch in two stages, one instruction in each:
//
//   Rename:   decode entry0 and read the RAT          (pop0: entry0 moves on)
//   Dispatch: pick the mapping, take a free register,
//             send it to the issue queue, ROB and payload RAM   (rob_push: it leaves)
//
// PrfDispatcher does both in one cycle, so its RAT read only has half a cycle.
// The ports are the same, but pop0 and rob_push are no longer the same signal.
module PrfDispatcherV2 (
    input logic clk, rst,

    // From instruction buffer. Only using one
    input cpu_pkg::instruction_entry_t entry0,
    input logic [2:0] count,

    // To InstructionBuffer: entry0 moves into the dispatch stage
    output logic pop0,

    // To issue queue: valid when rob_push is 1
    output cpu_pkg::prf_issue_entry_t issue_entry,

    // From issue queue
    input logic issue_full,

    // From writeBack
    input logic wb_valid,
    input logic [5:0] wb_pd,

    // To the ROB. rob_push: the instruction in the dispatch stage leaves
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
    // ---------------- State ----------------

    // Register Alias Table, in block RAM.
    // A block RAM has one read port, so each table has 3 copies: one per
    // read (rs1, rs2, rd). Every write goes to all 3 copies.
    // no_rw_check: a row that is written while it is read may come out wrong.
    // For the speculative RAT, the bypass below replaces it. For the committed
    // RAT it is never used: that register was renamed since the last flush, or
    // this is the flush, which empties the dispatch stage.
    // Speculative RAT: the newest mapping, but only if spec_bit[r] is 1
    (* no_rw_check *) logic [5:0] rat_rs1 [32];
    (* no_rw_check *) logic [5:0] rat_rs2 [32];
    (* no_rw_check *) logic [5:0] rat_rd  [32];
    // Committed RAT: the mapping as of the last commit
    (* no_rw_check *) logic [5:0] commited_rat_rs1 [32];
    (* no_rw_check *) logic [5:0] commited_rat_rs2 [32];
    (* no_rw_check *) logic [5:0] commited_rat_rd  [32];

    // Which table holds each register's mapping:
    //   spec_bit[r] = 1:     renamed since the last flush, read the speculative RAT
    //   old_pd_valid[r] = 1: committed since reset, read the committed RAT
    //   neither:             never written since reset, the mapping is rN -> pN
    // A flush clears spec_bit, a reset clears both, each in one cycle.
    logic [31:0] spec_bit;
    logic [31:0] old_pd_valid;

    logic [39:0] free;
    logic [39:0] busy;
    logic [39:0] commited_free;

    // Fields of commit_entry, outside the always blocks because of iverilog
    logic [4:0] commit_rd;
    logic [5:0] commit_pd, commit_old_pd;
    logic commit_write;
    assign commit_rd     = commit_entry.rd;
    assign commit_pd     = commit_entry.pd;
    assign commit_old_pd = commit_entry.old_pd;
    assign commit_write  = commit_entry.write;

    // ---------------- Rename stage ----------------

    logic [4:0] rename_rs1, rename_rs2, rename_rd;
    logic rename_write;
    cpu_pkg::execution_units_e rename_unit;

    Decoder decoder(
        .instruction(entry0.instruction),
        .rs1(rename_rs1),
        .rs2(rename_rs2),
        .rd(rename_rd),
        .unit(rename_unit),
        .write_register(rename_write)
    );

    // The instruction in the dispatch stage
    logic valid;
    cpu_pkg::instruction_entry_t entry;
    logic [4:0] rs1, rs2, rd;
    logic write_register;
    cpu_pkg::execution_units_e unit;

    // Its rows of the RAT
    logic [5:0] spec_ps1, spec_ps2, spec_old_pd;
    logic [5:0] commit_ps1, commit_ps2, commit_old;

    // Move on when the dispatch stage is empty, or its instruction leaves now
    logic dispatch;
    assign pop0 = count >= 1 && !flush && (!valid || dispatch);

    // While the dispatch stage waits, all of this must stay the same
    always_ff @( posedge clk ) begin
        if (pop0) begin
            entry          <= entry0;
            rs1            <= rename_rs1;
            rs2            <= rename_rs2;
            rd             <= rename_rd;
            unit           <= rename_unit;
            write_register <= rename_write;

            spec_ps1    <= rat_rs1[rename_rs1];
            spec_ps2    <= rat_rs2[rename_rs2];
            spec_old_pd <= rat_rd[rename_rd];
            commit_ps1  <= commited_rat_rs1[rename_rs1];
            commit_ps2  <= commited_rat_rs2[rename_rs2];
            commit_old  <= commited_rat_rd[rename_rd];
        end
    end

    always_ff @( posedge clk ) begin
        if (rst || flush)  valid <= 1'b0;
        else if (pop0)     valid <= 1'b1;
        else if (dispatch) valid <= 1'b0;
    end

    // ---------------- Dispatch stage ----------------

    // Fields of issue_entry
    logic [5:0] ps1, ps2, pd, old_pd;
    logic ready1, ready2;

    // Leave when there is room everywhere, and a free register if it needs one
    assign dispatch = valid && (!write_register || free != 0) && !issue_full && !rob_full && !flush;

    // The bypass: the last instruction that got a register wrote the RAT on the
    // same clock edge that read it for this one, so this one has the old row
    logic last_valid;
    logic [4:0] last_rd;
    logic [5:0] last_pd;
    always_ff @( posedge clk ) begin
        if (rst || flush) begin
            last_valid <= 1'b0;
        end else if (dispatch && write_register) begin
            last_valid <= 1'b1;
            last_rd    <= rd;
            last_pd    <= pd;
        end
    end

    // Pick the bypass, the speculative, the committed or the reset mapping
    always_comb begin
        if (last_valid && last_rd == rs1) ps1 = last_pd;
        else if (spec_bit[rs1])           ps1 = spec_ps1;
        else if (old_pd_valid[rs1])       ps1 = commit_ps1;
        else                              ps1 = 6'(rs1);

        if (last_valid && last_rd == rs2) ps2 = last_pd;
        else if (spec_bit[rs2])           ps2 = spec_ps2;
        else if (old_pd_valid[rs2])       ps2 = commit_ps2;
        else                              ps2 = 6'(rs2);

        if (last_valid && last_rd == rd)  old_pd = last_pd;
        else if (spec_bit[rd])            old_pd = spec_old_pd;
        else if (old_pd_valid[rd])        old_pd = commit_old;
        else                              old_pd = 6'(rd);
    end

    always_comb begin
        // Ready if already written, or being written this cycle
        ready1 = !busy[ps1] || (wb_valid && wb_pd == ps1);
        ready2 = !busy[ps2] || (wb_valid && wb_pd == ps2);

        // Any free register, or p0 if it writes none
        pd = 0;
        if (valid && write_register) begin
            for (int i = 0; i < 40 ; i++) begin
                if (free[i] == 1) begin
                    pd = 6'(i);
                end
            end
        end
    end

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
        rob_entry.old_pd = old_pd;
        rob_entry.write  = write_register;
    end

    assign rob_push = dispatch;
    assign wdata    = entry;
    assign we       = dispatch;

    // The RAM writes: no reset, one write per array
    always_ff @( posedge clk ) begin
        if (dispatch && write_register) begin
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
            // Renaming
            if (dispatch && write_register) begin
                spec_bit[rd] <= 1'b1;
                free[pd] <= 1'b0;
                busy[pd] <= 1'b1;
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
                // Back to the committed mappings. A commit in this same cycle
                // is written to the committed RAT at this edge, so the next
                // read already sees it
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

endmodule
