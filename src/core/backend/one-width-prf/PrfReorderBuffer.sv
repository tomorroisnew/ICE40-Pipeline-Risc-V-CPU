module PrfReorderBuffer (
    input logic clk, rst,

    // From write-back
    input logic wb_done,
    input logic [cpu_pkg::ROB_BITS-1:0] wb_rob_idx,
    input logic wb_flush,

    // From Dispatcher
    input cpu_pkg::prf_rob_entry_t rob_entry,
    input logic rob_push,

    // To Dispatcher
    output logic [cpu_pkg::ROB_BITS-1:0] rob_idx,
    output logic flush, rob_full,
    output cpu_pkg::prf_rob_entry_t commit_entry,
    output logic commit,

    // To isssue queue
    // it uses the flush too
    output logic [cpu_pkg::ROB_BITS-1:0] rob_head
);

    // cpu_pkg::prf_rob_entry_t rob [8];
    logic [$bits(rob_entry)-1:0] rob [cpu_pkg::ROB_SIZE];
    logic [cpu_pkg::ROB_SIZE-1:0] ready;
    logic [cpu_pkg::ROB_SIZE-1:0] flush_bit;
    logic [cpu_pkg::ROB_BITS-1:0] head, tail;
    logic [cpu_pkg::ROB_BITS:0] count; // One more bit: it can be ROB_SIZE

    // Push at the tail, pop at the head
    assign rob_idx      = tail;
    assign rob_full     = count == cpu_pkg::ROB_SIZE;
    assign commit       = (count != 0) && ready[head];
    assign commit_entry = rob[head];
    assign flush        = commit && flush_bit[head];
    assign rob_head     = head;

    always_ff @( posedge clk ) begin
        if (rst || flush) begin
            head      <= '0;
            tail      <= '0;
            count     <= '0;
            ready     <= '0;
            flush_bit <= '0;
        end else begin
            
            // Dispatcher add to the rob
            if (rob_push) begin
                rob[rob_idx] <= rob_entry;
                ready[rob_idx] <= 1'b0;
                tail <= tail + 1;
                flush_bit[rob_idx] <= 0; // Clear the flush bit
            end

            // Writebacks, marks a rob done/need flushing
            if (wb_done) begin
                ready[wb_rob_idx] <= 1'b1;
                if (wb_flush) begin
                    flush_bit[wb_rob_idx] <= 1'b1;
                end
            end

            // Always trying to commit the next instruction
            if (commit) begin
                head <= head + 1;
            end

            count <= count + rob_push - commit;
        end
    end
    
endmodule