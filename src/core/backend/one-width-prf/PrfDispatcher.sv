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

    // From commit: the ROB entry of the instruction retiring this cycle
    input cpu_pkg::prf_rob_entry_t commit_entry,
    input logic commit,

    // From rob, the tail of the rob buffer
    input logic [2:0] rob_idx,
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
    logic [5:0] ps1, ps2, pd;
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


    // Register Alias Table
    // Map of register to physical register file
    // ps = rat[rs]
    logic [5:0] rat [32];
    logic [39:0] free;
    logic [39:0] busy;

    // Commited copies for rollback on wrong predictions. Only updated on a sequential commit
    logic [5:0] commited_rat [32];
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
        // issue_entry.instruction = instruction;

        rob_entry.rd     = rd;
        rob_entry.pd     = pd;
        rob_entry.old_pd = rat[rd];     // read before this edge's write
        rob_entry.write  = write_register;
    end

    always_comb begin
        ps1 = rat[rs1];
        ps2 = rat[rs2];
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

    always_ff @( posedge clk) begin
        if (rst) begin
            for (int i = 0; i < 32; i++) begin
                rat[i] <= 6'(i);
                commited_rat[i] <= 6'(i);
            end
            free <= 40'hFF_0000_0000;
            commited_free <= 40'hFF_0000_0000;
            busy <= 40'h00_0000_0000;
        end else begin
            // Consuming a valid instruction
            if (pop0) begin
                // Renaming
                if (write_register) begin
                    rat[rd] <= pd;
                    free[pd] <= 1'b0;
                    busy[pd] <= 1'b1;
                end
            end
            // Commiting
            // Only instructions that wrote a register have an old_pd to free
            if (commit && commit_write) begin
                free[commit_old_pd] <= 1'b1;
                commited_free[commit_old_pd] <= 1'b1;
                commited_free[commit_pd] <= 1'b0;
                commited_rat[commit_rd] <= commit_pd;
            end
            if (wb_valid) begin
                busy[wb_pd] <= 1'b0;
            end

            if (flush) begin
                rat <= commited_rat;
                free <= commited_free;
                busy <= 40'b0;
                // The instruction committing this cycle is part of the committed state
                if (commit && commit_write) begin
                    rat[commit_rd]      <= commit_pd;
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