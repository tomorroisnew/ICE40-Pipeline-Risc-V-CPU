// Dispatch in two stages, one instruction in each:
//
//   Rename:   decode entry0 and read the RAT          (pop0: entry0 moves on)
//   Dispatch: pick the mapping, take a free register,
//             send it to the issue queue, ROB and payload RAM   (rob_push: it leaves)
//
// PrfDispatcherV2 with a smaller free list: a ring with the numbers of the free
// registers, instead of one bit for each of the 40. The ports are the same.
//
// A reset is like a flush: it keeps the committed RAT and the ring. So x1 may be in any
// register after it, which no program can see.
module PrfDispatcherV3 (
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
    //   spec_bit[r] = 1: renamed since the last flush, read the speculative RAT
    //   spec_bit[r] = 0: read the committed RAT
    // A flush and a reset clear it in one cycle.
    logic [31:0] spec_bit;

    // The free list. 32 of the 40 registers always hold the committed x0 to x31, so
    // the ring needs only 8 places:
    //   from take up to give: free
    //   from give up to take: taken by instructions that haven't committed yet
    // Rename takes at take, commit gives the old register back at give. Instructions
    // commit in the order they were renamed, so give is always the place that the
    // committing instruction took from.
    localparam int SPARE = 8; // 40 - 32. A power of two, because take and give wrap around
    logic [5:0] free_ring [SPARE];
    logic [$clog2(SPARE):0] take, give; // One more bit: all 8 taken is not the same as none

    logic [39:0] busy;

    // Power-on: rN is in pN, and p32 to p39 are free. Part of the bitstream
    initial begin
        for (int i = 0; i < 32; i++) begin
            commited_rat_rs1[i] = 6'(i);
            commited_rat_rs2[i] = 6'(i);
            commited_rat_rd[i]  = 6'(i);
        end
        for (int i = 0; i < SPARE; i++) free_ring[i] = 6'(32 + i);
        take = '0;
        give = '0;
    end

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

    // Can only happen with a ROB bigger than the ring: each instruction takes at most one
    logic none_free;
    assign none_free = cpu_pkg::ROB_SIZE > SPARE && ($clog2(SPARE)+1)'(take - give) == SPARE;

    // Leave when there is room everywhere, and a free register if it needs one
    assign dispatch = valid && !(write_register && none_free) && !issue_full && !rob_full && !flush;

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

    // Pick the bypass, the speculative or the committed mapping
    always_comb begin
        if (last_valid && last_rd == rs1) ps1 = last_pd;
        else if (spec_bit[rs1])           ps1 = spec_ps1;
        else                              ps1 = commit_ps1;

        if (last_valid && last_rd == rs2) ps2 = last_pd;
        else if (spec_bit[rs2])           ps2 = spec_ps2;
        else                              ps2 = commit_ps2;

        if (last_valid && last_rd == rd)  old_pd = last_pd;
        else if (spec_bit[rd])            old_pd = spec_old_pd;
        else                              old_pd = commit_old;
    end

    always_comb begin
        // Ready if already written, or being written this cycle
        ready1 = !busy[ps1] || (wb_valid && wb_pd == ps1);
        ready2 = !busy[ps2] || (wb_valid && wb_pd == ps2);

        // The next free register, or p0 if it writes none
        pd = 0;
        if (valid && write_register) pd = free_ring[take[$clog2(SPARE)-1:0]];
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
        // Not during a reset: the ring doesn't move then, and the two must always match
        if (commit && commit_write && !rst) begin
            commited_rat_rs1[commit_rd] <= commit_pd;
            commited_rat_rs2[commit_rd] <= commit_pd;
            commited_rat_rd[commit_rd]  <= commit_pd;
        end
    end

    // Everything else: flip-flops, with a reset
    always_ff @( posedge clk) begin
        if (rst) begin
            spec_bit <= 32'b0;
            take <= give; // Nothing is taken
            busy <= 40'h00_0000_0000;
        end else begin
            // Renaming
            if (dispatch && write_register) begin
                spec_bit[rd] <= 1'b1;
                take <= take + 1;
                busy[pd] <= 1'b1;
            end
            // Commiting
            // Only instructions that wrote a register have an old_pd to give back
            if (commit && commit_write) begin
                free_ring[give[$clog2(SPARE)-1:0]] <= commit_old_pd;
                give <= give + 1;
            end
            if (wb_valid) begin
                busy[wb_pd] <= 1'b0;
            end

            if (flush) begin
                // Back to the committed mappings. A commit in this same cycle
                // is written to the committed RAT at this edge, so the next
                // read already sees it
                spec_bit <= 32'b0;
                busy <= 40'b0;
                // Nothing is taken anymore. The registers are still in their places.
                // The instruction committing this cycle still counts, so give moves on too
                take <= (commit && commit_write) ? give + 1 : give;
            end
        end
    end

endmodule
