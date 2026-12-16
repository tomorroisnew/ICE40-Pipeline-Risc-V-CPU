// Types from cpu_pkg are written in full (cpu_pkg::instruction_entry_t):
// Yosys cannot import a type from a package, by name or with ::*.
module InstructionBuffer(
    // Global signals
    input logic clk, rst,

    // From InstructionFetcher
    // input logic [31:0] instructionA,
    // input logic [31:0] instructionB,
    // input logic [31:0] addressA,
    // input logic [31:0] addressB,
    // input logic        instructionA_valid,
    // input logic        instructionB_valid,
    input cpu_pkg::instruction_entry_t instructionA, instructionB,
    input logic               instructionA_valid, instructionB_valid,

    // To InstructionFetcher
    output logic        stall,


    // From backend (fetching an entry)
    input logic         pop0, pop1,
    input logic         flush,

    // To Backend
    output cpu_pkg::instruction_entry_t entry0, entry1,
    output logic [2:0] count
);

    // Plain vectors, sized from the struct: Yosys shrinks every element of an
    // unpacked array of a struct type to 1 bit (simulation is unaffected).
    logic [$bits(instructionA)-1:0] kwewe [4];
    
    logic [1:0] head, tail;
    // For wrapping bullshits
    wire [1:0] head1 = head + 2'd1;
    wire [1:0] tail1 = tail + 2'd1;
    // logic       count;

    always_comb begin
        stall = (count - pop0 - pop1) > 2;
    end

    // Add/pop data to the queue
    always_ff @( posedge clk ) begin 
        if (rst || flush) begin
            head <= '0;
            tail <= '0;
            count <= '0;
        end else begin

            // Popping logic
            if (pop1) begin
                // Popping 2 of the oldest entry
                head <= head + 2;
            end else if (pop0) begin
                // Only one popped, the oldest in the queue
                head <= head + 1;
            end

            count <= count - pop0 - pop1; // Will be overriden by the count assign inside the push logic
                                          // If theres any

            // Pushing logic
            // Push 2
            if (instructionA_valid && instructionB_valid) begin
                if ((count - pop0 - pop1) <= 2) begin
                    kwewe[tail] <= instructionA;
                    kwewe[tail1] <= instructionB;
                    tail <= tail + 2;
                    count <= count - pop0 - pop1 + 2;
                end
            end else if (instructionA_valid && !instructionB_valid) begin
                if ((count - pop0 - pop1) <= 3) begin
                    kwewe[tail] <= instructionA;
                    tail <= tail + 1;
                    count <= count - pop0 - pop1 + 1;
                end
            end
        end
    end

    // Always just expose the oldest two instructions in the queue
    always_comb begin
        entry0 = kwewe[head];
        entry1 = kwewe[head1];
    end

endmodule
