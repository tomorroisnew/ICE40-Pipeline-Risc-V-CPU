module PrfLSUV2 (
    input logic clk, rst,
    input logic flush, // From rob: drop the held result

    // From PrfRegFile
    input logic [31:0] rdata0, rdata1,

    // From execute register
    input logic [7:0] unit_valid,      // one bit per unit, like unit_ready and taken
    input logic [5:0] pd,
    input logic [cpu_pkg::ROB_BITS-1:0] rob_idx,

    // From payload ram
    input cpu_pkg::instruction_entry_t payload,

    // To write-back
    output cpu_pkg::prf_exec_result_t result,

    // From write-back
    input logic [7:0] taken,

    // To issue queue
    output logic unit_ready,

    // From rob
    input logic [cpu_pkg::ROB_BITS-1:0] rob_head,

    // Expose to instruction fetcher to take control of the memory
    // Can also be used as signal to the arbiter that lsu want control
    output logic fetch_blocked,

    //From the memory
    input logic [63:0] data_read,
    input logic read_done, write_done,

    // To Memory
    output logic [31:0] mem_address,
    output logic [31:0] data_write,
    output logic write_enable,
    output logic [3:0] maskwren
);
    // Inside the module, because PrfLSU.sv has a type with the same name
    typedef struct packed {
        logic [31:0] address;
        // logic [2:0] rob_idx,

        // For read
        logic [5:0] pd;
        logic [2:0] funct3;

        // For write
        logic [31:0] data;
        logic is_write;
        logic [3:0] maskwren; // which byte of the word to write to or read to.
    } memory_entry_t;

    logic [31:0] instruction, pc;
    logic [31:0] next_pc; // Where the program really goes next
    logic [31:0] imm_s, imm_i;
    logic [31:0] bru_result;
    logic [6:0]  opcode;
    logic [2:0]  funct3;
    logic [31:0] base, operand; // next_pc = base + operand
    logic branch_taken;
    logic wrong_prediction;
 
    cpu_pkg::prf_exec_result_t computed; // This cycle's result
    cpu_pkg::prf_exec_result_t held;     // A result that wasn't taken

    assign instruction = payload.instruction;
    assign pc          = payload.address;

    //https://notes.cs61c.org/content/misc/rv32i-green-card/#:~:text=1.3-,Control,-%C2%B6
    assign imm_i = {{20{instruction[31]}}, instruction[31:20]}; // Sign extend.
    assign imm_s = {{20{instruction[31]}}, instruction[31:25], instruction[11:7]};
    assign opcode = instruction[6:0];
    assign funct3 = instruction[14:12];


    // Were gonna match the rob queue to run memory instructions in program order
    // Loads do their shit, stores have to wait till commit
    // memory_entry_t memory_entries [8];
    memory_entry_t instace;
    (* no_rw_check *) logic [$bits(instace)-1:0] memory_entries [cpu_pkg::ROB_SIZE]; // Yosys hacky shit
    logic [cpu_pkg::ROB_SIZE-1:0] entry_free;

    logic [31:0] address;
    // assign address = rdata0 + imm_i;

    // Combinational shit just to construct the memory entry instance were making
    always_comb begin
        // instace.address = {address[31:2], 2'b00};
        instace.pd = pd;
        instace.data = '0;
        instace.is_write = 0;
        instace.maskwren = '0;
        instace.funct3 = funct3;
        
        address = '0;
        case (opcode)
            'b0000011: begin // Loads
                address = rdata0 + imm_i;
                case (funct3)
                    'b000, 'b100: instace.maskwren = 4'b0001 << address[1:0];
                    'b001, 'b101: begin
                        if (address[1:0] == 'b00) begin
                            instace.maskwren = 'b0011;
                        end else if (address[1:0] == 'b10) begin
                            instace.maskwren = 'b1100;
                        end
                    end
                    'b010: instace.maskwren = 4'b1111;
                endcase
            end

            'b0100011: begin // Stores
                address = rdata0 + imm_s;
                instace.is_write = 1;
                case (funct3)
                    'b000: begin instace.maskwren = 4'b0001 << address[1:0]; instace.data = {4{rdata1[7:0]}}; end
                    'b001: begin instace.maskwren = address[1] ? 'b1100 : 'b0011; instace.data = {2{rdata1[15:0]}}; end
                    'b010: begin instace.maskwren = 4'b1111; instace.data = rdata1; end
                endcase
            end
        endcase
        instace.address = {address[31:2], 2'b00};
    end

    // Store to the instance to the memory_entries
    // And execute the memory_entries[rob_head]
    memory_entry_t head_entry;
    always_ff @( posedge clk ) begin
        if (unit_valid[cpu_pkg::LSU]) memory_entries[rob_idx] <= instace;
        head_entry <= memory_entries[rob_head]; 
    end

    // delay the entry_free too
    logic head_valid;
    logic go;
    always_ff @( posedge clk ) begin
        if (rst || flush) begin
            head_valid <= '0;
        end else begin
            head_valid <= !entry_free[rob_head] && !go;
        end
    end
    assign go = head_valid;


    // Byte masking
    logic [31:0] word;
    logic [7:0] byt;
    logic [15:0] half;

    assign word   = head_entry.address[2] ? data_read[63:32] : data_read[31:0];
    always_comb begin
        byt  = word[7:0];
        half = word[15:0];
        case (head_entry.maskwren)
            4'b0010: byt = word[15:8];
            4'b0100: byt = word[23:16];
            4'b1000: byt = word[31:24];
            4'b1100: half = word[31:16];
        endcase
    end

    logic [31:0] value;
    always_comb begin
        value = 'b0;
        case (head_entry.funct3)
            3'b000: value = {{24{byt[7]}}, byt};    // sign extend (lb): 24 copies of the top bit
            3'b100: value = {24'b0,byt};    // zero extend (lbu): 24 zeros
            3'b001: value = {{16{half[15]}}, half};
            3'b101: value = {16'b0,half};
            3'b010: value = word;
        endcase
    end

    assign computed.done = read_done || write_done;
    assign computed.rob_idx = rob_head;
    assign computed.flush   = 1'b0;
    assign computed.pd      = head_entry.pd;
    assign computed.value   = value;
    // assign computed.value   = head_entry.address[2] ? data_read[63:32] : data_read[31:0];

    // The held result goes first
    // assign result     = held.done ? held : computed;
    assign result     = held;
    assign unit_ready = !(result.done && !taken[cpu_pkg::LSU]);

    // To memory stuff
    assign fetch_blocked = go;
    assign mem_address = head_entry.address;
    assign data_write = head_entry.data;
    assign maskwren = head_entry.maskwren;
    assign write_enable = go && head_entry.is_write;

    always_ff @( posedge clk ) begin
        if (rst || flush) begin
            entry_free <= '1;
            // memory_entries <= 'b0;
            held       <= '0;
        end else begin
            if (unit_valid[cpu_pkg::LSU]) entry_free[rob_idx]  <= 0;  // a new one arrived
            if (go)                       entry_free[rob_head] <= 1;  // it was sent, its free again

            if (!unit_ready) held <= held; // Not taken: keep it
            else if(computed.done) held <= computed; // 2. a new answer: save it
            else             held <= '0;
        end
    end

endmodule
