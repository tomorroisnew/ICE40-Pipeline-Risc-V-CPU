module PrfIssueQueue (
    input logic clk, rst, 

    // From dispatcher
    input cpu_pkg::prf_issue_entry_t issue_entry,
    input logic issue_valid, // Same wire as pop. When we pop from the instruction buffer, we also add an entry here

    // To dispatcher 
    output logic issue_full,

    // From rob. 
    input logic flush,
    input logic [cpu_pkg::ROB_BITS-1:0] rob_head,

    // From write-back
    input logic wb_valid,
    input logic [5:0] wb_pd,

    // From the units: 1 = it can take an instruction this cycle.
    // One bit per unit, indexed by execution_units_e
    input logic [7:0] unit_ready,

    // Ready to be Sent to the units
    // rob_idx goes to the payload ram, ps1 and ps2 to the PRF
    output cpu_pkg::prf_issue_entry_t execute_payload,
    output logic execute_ready
);
    
    // One array per field: Yosys silently breaks an array of structs
    logic [cpu_pkg::ISSUE_QUEUE_SIZE-1:0] kwewe_ready1, kwewe_ready2;
    logic [2:0] kwewe_unit [cpu_pkg::ISSUE_QUEUE_SIZE];
    logic [cpu_pkg::ROB_BITS-1:0] kwewe_rob [cpu_pkg::ISSUE_QUEUE_SIZE];
    logic [5:0] kwewe_ps1  [cpu_pkg::ISSUE_QUEUE_SIZE];
    logic [5:0] kwewe_ps2  [cpu_pkg::ISSUE_QUEUE_SIZE];
    logic [5:0] kwewe_pd   [cpu_pkg::ISSUE_QUEUE_SIZE];
    logic [cpu_pkg::ISSUE_QUEUE_SIZE-1:0] free; // check if a kwewe slot is free
    logic [cpu_pkg::ISSUE_QUEUE_BITS-1:0] slot;

    logic [cpu_pkg::ROB_BITS-1:0] oldest_age; // distance from the rob head, 0 = oldest
    logic [cpu_pkg::ISSUE_QUEUE_BITS-1:0] to_execute;
    logic ready;

    assign issue_full = (free == '0);

    always_comb begin 
        // For issuing to execution units
        ready = 0;
        to_execute = 0;
        oldest_age = 0;
        for (int i = 0; i < cpu_pkg::ISSUE_QUEUE_SIZE; i++) begin
            if (!free[i] && kwewe_ready1[i] == 1'b1 && kwewe_ready2[i] == 1'b1
                    && unit_ready[kwewe_unit[i]] == 1'b1
                    && (kwewe_unit[i] != cpu_pkg::CSR || kwewe_rob[i] == rob_head)) // Only when it can commit instantly
                    begin 
                if (!ready || cpu_pkg::ROB_BITS'(kwewe_rob[i] - rob_head) < oldest_age) begin
                    oldest_age = kwewe_rob[i] - rob_head;
                    to_execute = cpu_pkg::ISSUE_QUEUE_BITS'(i);
                    ready = 1'b1;
                end
            end
        end

        // For adding to the kwewe
        slot = 0;
        if (issue_valid) begin
            for (int i = 0; i < cpu_pkg::ISSUE_QUEUE_SIZE; i++) begin
                if (free[i] == 1'b1) begin
                    slot = cpu_pkg::ISSUE_QUEUE_BITS'(i);
                end
            end
        end
    end

    always_ff @( posedge clk ) begin
        if (rst || flush) begin
            free <= '1;
        end else begin

            // Accepting a dispatched issue
            if (issue_valid && !issue_full) begin
                kwewe_unit[slot]   <= issue_entry.unit;
                kwewe_rob[slot]    <= issue_entry.rob_idx;
                kwewe_ps1[slot]    <= issue_entry.ps1;
                kwewe_ready1[slot] <= issue_entry.ready1;
                kwewe_ps2[slot]    <= issue_entry.ps2;
                kwewe_ready2[slot] <= issue_entry.ready2;
                kwewe_pd[slot]     <= issue_entry.pd;
                free[slot] <= 1'b0;
            end

            // Wait for a signal that a recent writeback calculated a register
            for (int i = 0; i < cpu_pkg::ISSUE_QUEUE_SIZE; i++) begin
                if (wb_valid && !free[i]) begin
                    if (!kwewe_ready1[i] && kwewe_ps1[i] == wb_pd) begin
                        kwewe_ready1[i] <= 1'b1;
                    end
                    if (!kwewe_ready2[i] && kwewe_ps2[i] == wb_pd) begin
                        kwewe_ready2[i] <= 1'b1;
                    end
                end
                
            end

            // Issuing to the units
            if (ready) begin
                free[to_execute] <= 1'b1;
            end
        end
    end

    // Combinational: the PRF and payload ram read at the end of this cycle
    assign execute_ready = ready;
    always_comb begin
        execute_payload.unit    = cpu_pkg::execution_units_e'(kwewe_unit[to_execute]);
        execute_payload.rob_idx = kwewe_rob[to_execute];
        execute_payload.ps1     = kwewe_ps1[to_execute];
        execute_payload.ready1  = 1'b1; // always ready when it issues
        execute_payload.ps2     = kwewe_ps2[to_execute];
        execute_payload.ready2  = 1'b1;
        execute_payload.pd      = kwewe_pd[to_execute];
    end

endmodule