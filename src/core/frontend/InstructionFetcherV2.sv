module InstructionFetcherV2(
    // Data from I-Cache
    input logic [63:0] fetchedInstruction,
    input logic read_done,              // fetchedInstruction is the answer to the request

    // Control
    input logic         clk,
    input logic         stall,
    input logic         rst,

    // From the back end: restart fetch at redirect_pc (mispredict, trap,
    // mret, fence.i). Wins over everything else, including stall.
    input logic [31:0]  redirect_pc,
    input logic         redirect_valid,

    // Data to I-Cache. The cache takes instructionAddress on a clock edge where
    // fetch_request is 1, and answers with read_done one or more cycles later.
    // Only one request waits at a time: a new one goes out when nothing is
    // waiting, or in the cycle the answer arrives.
    output logic [31:0] instructionAddress,
    output logic        fetch_request,

    // Data to Instruction Buffer. Each entry carries the instruction, its
    // address and the prediction made for it (pred_taken).
    output cpu_pkg::instruction_entry_t instructionA,
    output cpu_pkg::instruction_entry_t instructionB,
    output logic        instructionA_valid,
    output logic        instructionB_valid
);

    logic [31:0] pc;
    assign instructionAddress = {pc[31:3], 3'b000};

    // Delayed Control signals
    logic delayed_pc2;              // For the memory alignment part, check if the arrived data from last cycle is aligned by 4 or not
    logic fetch_buf_valid;          // The pair waited for is right-path: not before a redirect or after a predicted-taken branch
    logic [31:0] delayed_pc;        // Part of metadata
    logic [63:0] savedInstruction;  // For stalling
    logic saved_read_done;          // savedInstruction holds an answer not handed over yet
    logic waiting;                  // A request was taken and its answer hasn't arrived

    // An answer is here: just arrived, or saved during a stall
    logic answer_here;
    assign answer_here = read_done || saved_read_done;

    // Ask for the next block when the cache is free, the buffer has room and
    // no redirect is happening
    assign fetch_request = !stall && !redirect_valid && (!waiting || read_done);

    // Branch Predictor fields
    logic [31:0] instruction_low;
    logic [31:0] instruction_high;
    assign instruction_low = saved_read_done ? savedInstruction[31:0]  : fetchedInstruction[31:0];
    assign instruction_high = saved_read_done ? savedInstruction[63:32] : fetchedInstruction[63:32];

    logic take_branch;
    logic instrBSkipped;
    logic [31:0] target;

    BranchPredictor branchPredictor(
        .instruction_low(instruction_low),
        .instruction_high(instruction_high),
        .delayed_pc2(delayed_pc2),
        .delayed_pc(delayed_pc),
        .take_branch(take_branch),
        .target(target),
        .instrBSkipped(instrBSkipped)
    );

    // Only act on a prediction when the pair is real (not a bubble / wrong-path
    // data) and is actually being handed to the buffer this cycle. While stalled,
    // the pair is replayed later and the prediction is made then.
    logic predict_taken;
    assign predict_taken = take_branch && fetch_buf_valid && answer_here && !stall;

    // Update PC logic
    always_ff @( posedge clk ) begin
        if (rst) begin
            pc <= cpu_pkg::RESET_ADDRESS;
        end else if (redirect_valid) begin
            pc <= redirect_pc;
        end else if (fetch_request) begin
            if (predict_taken) begin
                pc <= target;
            end else begin
                pc <= (pc[2]) ? (pc + 32'd4) : (pc + 32'd8);
            end
        end
    end

    // Delay Control Signals Because the I-Cache answers one or more cycles later
    always_ff @( posedge clk ) begin
        if (rst) begin
            delayed_pc2      <= 0;
            fetch_buf_valid  <= 0;
            delayed_pc       <= 0;
            savedInstruction <= 0;
            saved_read_done  <= 0;
            waiting          <= 0;
        end else begin
            // An answer that arrives while the buffer is full is kept until it
            // is handed off. It is handed off (or dropped) in a cycle without stall.
            if (redirect_valid || !stall) begin
                saved_read_done <= 0;
            end else if (read_done) begin
                savedInstruction <= fetchedInstruction;
                saved_read_done  <= 1;
            end

            // One request waits at a time
            if (fetch_request) begin
                waiting <= 1;
            end else if (read_done) begin
                waiting <= 0;
            end

            // After a redirect, the answer to a request still waiting is wrong-path.
            // No new request goes out before it arrives, so fetch_buf_valid drops it.
            if (redirect_valid) begin
                fetch_buf_valid <= 0;
            end else if (fetch_request) begin
                // The pair at pc is requested: its data arrives one or more cycles later.
                // Until then, keep the metadata of the pair being waited for.
                delayed_pc      <= pc;
                delayed_pc2     <= pc[2];
                // A predicted-taken branch makes the next arriving pair wrong-path.
                fetch_buf_valid <= !predict_taken;
            end
        end
    end

    // Memory Alignment logic
    always_comb begin
        // Default values to prevent latches
        instructionA       = '0;
        instructionB       = '0;
        instructionA_valid = 1'b0;
        instructionB_valid = 1'b0;

        if (fetch_buf_valid && answer_here && !stall && !rst) begin
            // Check if its aligned by 4
            if (delayed_pc2) begin
                instructionA_valid = 1;
                instructionB_valid = 0;
                instructionA.instruction = instruction_high;
                instructionA.address     = delayed_pc;
                // Only the upper word is here, so any prediction is A's.
                instructionA.pred_taken  = take_branch;
            end else begin
                instructionA_valid = 1;
                instructionB_valid = 1 & !instrBSkipped;
                instructionA.instruction = instruction_low;
                instructionA.address     = delayed_pc;
                instructionB.instruction = instruction_high;
                instructionB.address     = delayed_pc + 32'd4;
                // A taken branch in A skips B (instrBSkipped); otherwise any
                // taken prediction belongs to B.
                instructionA.pred_taken  = take_branch &&  instrBSkipped;
                instructionB.pred_taken  = take_branch && !instrBSkipped;
            end
        end
    end

endmodule
