typedef struct packed {
//   logic valid,
  logic [14:0] tag;
  logic [63:0] cached_data;
  
} icache_entry; 

module ICache (
    input logic clk, rst,

    // From instruction Fetcher
    input logic [31:0] read_address,
    input logic        read_request,

    // To Instruction Fetcher
    output logic [63:0] fetched_data,
    output logic read_done,             // fetchedInstruction is the answer to the request

    // WISHBONE SSUTFFS
    //CLK_I and RST_I, same as clk, rst\
    input logic [31:0] DAT_I, // data input array
    input logic ACK_I,
    input logic STALL_I,
    output logic [31:0] ADR_O,
    output logic CYC_O,
    output logic STB_O,
    output logic [3:0] SEL_O,
    output logic WE_O
);

    // Brams arrive one cycle later, so use these flipflops to store, at least
    logic fetched_valid;
    icache_entry fetched_entry;
    logic [14:0] fetched_tag;
    logic fetched_pending;


//      31            26 25        11 10                  3   2    1  0
//      ┌────────────────┬────────────┬─────────────────────┬────┬──────┐
//      │   not stored   │    TAG     │        INDEX        │ HI │  00  │
//      │                │  15 bits   │       8 bits        │ LO │      │
//      │                │            │     256 lines       │    │      │
//      └────────────────┴────────────┴─────────────────────┴────┴──────┘
    logic [7:0] index;
    logic [14:0] tag;
    // cache_entry cache_memory [256];
    (* no_rw_check *) logic [$bits(fetched_entry)-1:0] cache_memory [256]; // Yosys hacks
    logic [63:0] valid_line; // 64 lines

    // Signals from if the cache refill is done
    logic cache_fill_done;
    logic lookup_request;
    logic [31:0] saved_address, lookup_address;

    assign lookup_request = read_request || cache_fill_done;
    assign lookup_address = cache_fill_done ? saved_address : read_address;

    assign index = lookup_address[10:3];
    assign tag   = lookup_address[25:11];

    always_ff @( posedge clk ) begin
        if (rst) begin
            fetched_tag <= '0;
            fetched_valid <= '0;
            fetched_pending <= '0;
            saved_address <= '0;
        end else begin
            fetched_tag <= tag;
            fetched_valid <= 0;
            fetched_pending <= lookup_request;
            
            if (lookup_request && valid_line[index[7:2]]) begin // hit!!!
                fetched_valid <= valid_line[index[7:2]];
                if (valid_line[index[7:2]]) begin
                    fetched_entry <= cache_memory[index];
                end
            end

            if (read_request) begin // Unused anyways if its a miss, but saving so the miss logic have something to use already
                saved_address <= read_address;
            end
        end 
    end

    // The multiplexer
    assign read_done = fetched_valid && fetched_entry.tag == fetched_tag;
    assign fetched_data = fetched_entry.cached_data;
    
    // Miss logic, check if last cycle is a read_request, but not passed
    logic miss;
    assign miss = fetched_pending && !read_done;

    typedef enum logic [1:0] {IDLE, REFILL, DONE} state_e;
    state_e state, next_state;
    logic [2:0] received; // Fetche 8 words
    logic [3:0] sent;

    always_ff @(posedge clk) begin
        if (rst) state <= IDLE;
        else     state <= next_state;
    end

    always_comb begin
        next_state = state;                       // default: stay here
        case (state)
            IDLE:     if (miss) next_state = REFILL;
            REFILL: if (ACK_I && received == 7)   next_state = DONE;
            DONE:                next_state = IDLE;
            default:             next_state = IDLE;
        endcase

        cache_fill_done = (state == DONE);
    end

    always_ff @( posedge clk ) begin
        // Handle current states logic
        case (state)
            IDLE: begin
                // reset the counter
                if (next_state == REFILL) received <= 0;
                if (miss) sent <= 0;
            end

            REFILL: begin
                if (ACK_I) begin
                    received <= received + 1;
                end
                if (STB_O && !STALL_I) sent <= sent + 1;
            end 

            // DONE: begin
            //     cache_fill_done <= 1;
            // end
        endcase
    end

    assign ADR_O = {6'b0, saved_address[25:5], sent[2:0], 2'b00};
    assign CYC_O = (state == REFILL);
    assign SEL_O = 4'b1111;
    assign STB_O = (state == REFILL) && (sent != 8);
    assign WE_O = 0;

    // Refilling logic
    logic [7:0] refill_row;
    assign refill_row = {saved_address[10:5], received[2:1]};

    always_ff @( posedge clk ) begin
        if (state == REFILL && ACK_I) begin
            cache_memory[refill_row][78:64] <= saved_address[25:11];
            if (received[0]) cache_memory[refill_row][63:32] <= DAT_I;
            else             cache_memory[refill_row][31:0]  <= DAT_I;
        end
    end

    // Valid bit bookkeeping
    always_ff @( posedge clk ) begin
        if (rst) begin
            valid_line <= '0;
        end else if (state == REFILL && ACK_I) begin
            valid_line[refill_row[7:2]] <= (received == 7);
        end
    end

endmodule