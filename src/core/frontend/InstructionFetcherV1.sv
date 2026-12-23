module InstructionFetcherV1(
    // Data from I-Cache
    input logic [63:0] fetchedInstruction,

    // Control
    input logic         clk,
    input logic         stall,
    input logic         rst,

    // From the back end: restart fetch at redirect_pc (mispredict, trap,
    // mret, fence.i). Wins over everything else, including stall.
    input logic [31:0]  redirect_pc,
    input logic         redirect_valid,
    
    // Data to I-Cache
    output logic [31:0] instructionAddress,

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
    logic delayed_stall;
    logic fetch_buf_valid;          // Handle special case when stall and branch is at the same time.
    logic [31:0] delayed_pc;        // Part of metadata
    logic [63:0] savedInstruction;  // For stalling

    // Branch Predictor fields
    logic [31:0] instruction_low;
    logic [31:0] instruction_high;
    assign instruction_low = delayed_stall ? savedInstruction[31:0]  : fetchedInstruction[31:0];
    assign instruction_high = delayed_stall ? savedInstruction[63:32] : fetchedInstruction[63:32];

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
    assign predict_taken = take_branch && fetch_buf_valid && !stall;

    // Update PC logic
    always_ff @( posedge clk ) begin
        if (rst) begin
            pc <= cpu_pkg::RESET_ADDRESS;;
        end else if (redirect_valid) begin
            pc <= redirect_pc;
        end else if (!stall) begin
            if (predict_taken) begin
                pc <= target;
            end else begin
                pc <= (pc[2]) ? (pc + 32'd4) : (pc + 32'd8);
            end
        end
    end

    // Delay Control Signals Because I-Cache have one cycle latency
    always_ff @( posedge clk ) begin
        if (rst) begin
            delayed_pc2      <= 0;
            fetch_buf_valid  <= 0;
            delayed_stall    <= 0;
            delayed_pc       <= 0;
            savedInstruction <= 0;
        end else begin
            delayed_stall <= stall;

            // Capture the pair being presented on the FIRST stall cycle only, and
            // keep it until it is handed off. Re-capturing on later stall cycles
            // would overwrite it with the next pair (lost + duplicated pair).
            if (!delayed_stall) begin
                savedInstruction <= fetchedInstruction;
            end

            if (redirect_valid) begin
                fetch_buf_valid <= 0;
            end else if (!stall) begin
                // The pair at pc is consumed: its data arrives next cycle.
                // While stalled, keep the metadata of the pair being held.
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

        if (fetch_buf_valid && !stall && !rst) begin
            // Check if its aligned by 4
            if (delayed_pc2) begin
                instructionA_valid = 1;
                instructionB_valid = 0;
                instructionA.instruction = delayed_stall ? savedInstruction[63:32] : fetchedInstruction[63:32];
                instructionA.address     = delayed_pc;
                // Only the upper word is here, so any prediction is A's.
                instructionA.pred_taken  = take_branch;
            end else begin
                instructionA_valid = 1;
                instructionB_valid = 1 & !instrBSkipped;
                instructionA.instruction = delayed_stall ? savedInstruction[31:0]  : fetchedInstruction[31:0];
                instructionA.address     = delayed_pc;
                instructionB.instruction = delayed_stall ? savedInstruction[63:32] : fetchedInstruction[63:32];
                instructionB.address     = delayed_pc + 32'd4;
                // A taken branch in A skips B (instrBSkipped); otherwise any
                // taken prediction belongs to B.
                instructionA.pred_taken  = take_branch &&  instrBSkipped;
                instructionB.pred_taken  = take_branch && !instrBSkipped;
            end
        end
    end

endmodule
