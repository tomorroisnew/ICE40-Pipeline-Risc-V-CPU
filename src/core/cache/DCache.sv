typedef struct packed {
//   logic valid,
  logic [15:0] tag;
  logic [31:0] cached_data;
  
} dcache_entry; 

// Mostly copy pasted from ICACHE. WRITTEN BY CLAUDE. Will try to reimplement by myself in the future
module DCache (
    input logic clk, rst,

    // From LSU
    input logic [31:0] mem_address,
    input logic        mem_request,
    // To Memory
    input logic [31:0] data_write,
    input logic write_enable,
    input logic [3:0] maskwren,

    // To LSU
    output logic [31:0] fetched_data,
    output logic read_done,             // fetchedInstruction is the answer to the request
    output logic write_done,            // the store is in memory

    // WISHBONE SSUTFFS
    //CLK_I and RST_I, same as clk, rst\
    input logic [31:0] DAT_I, // data input array
    input logic ACK_I,
    input logic STALL_I,
    output logic [31:0] ADR_O,
    output logic CYC_O,
    output logic STB_O,
    output logic [3:0] SEL_O,
    output logic WE_O,
    output logic [31:0] DAT_O // data to write
);

    // Brams arrive one cycle later, so use these flipflops to store, at least
    logic fetched_valid;
    dcache_entry fetched_entry;
    logic [15:0] fetched_tag;
    logic fetched_pending;


//      31            26 25        10 9           4 3      2 1      0
//      ┌────────────────┬────────────┬─────────────┬────────┬────────┐
//      │   not stored   │    TAG     │    LINE     │  WORD  │  BYTE  │
//      │  bit 26 = 1:   │  16 bits   │   6 bits    │ 2 bits │ 2 bits │
//      │  a device,     │            │  64 lines   │ 4 per  │ (mask) │
//      │  pass through  │            │             │  line  │        │
//      └────────────────┴────────────┴─────────────┴────────┴────────┘
//                                    └── ROW [9:2]: 256 rows ─┘
    logic [7:0] index;
    logic [15:0] tag;
    // cache_entry cache_memory [256];
    (* no_rw_check *) logic [$bits(fetched_entry)-1:0] cache_memory [256]; // Yosys hacks
    logic [63:0] valid_line; // 64 lines

    // Signals from if the cache refill is done
    logic cache_fill_done;
    logic lookup_request;
    logic [31:0] saved_address, lookup_address;

    assign lookup_request = mem_request || cache_fill_done; // Stores look up too, to know if they hit
    assign lookup_address = cache_fill_done ? saved_address : mem_address;

    assign index = lookup_address[9:2];
    assign tag   = lookup_address[25:10];

    // Bit 26 = 1: a device. Its value can change by itself, so go around the cache
    logic uncached;
    assign uncached = lookup_address[26];

    always_ff @( posedge clk ) begin
        if (rst) begin
            fetched_tag <= '0;
            fetched_valid <= '0;
            fetched_pending <= '0;
            saved_address <= '0;
        end else begin
            fetched_tag <= tag;
            fetched_valid <= 0;
            fetched_pending <= (mem_request && !write_enable) || cache_fill_done; // Only loads wait for an answer
            
            if (lookup_request && !uncached && valid_line[index[7:2]]) begin // hit!!!
                fetched_valid <= valid_line[index[7:2]];
                if (valid_line[index[7:2]]) begin
                    fetched_entry <= cache_memory[index];
                end
            end

            if (mem_request) begin // Unused anyways if its a miss, but saving so the miss logic have something to use already
                saved_address <= mem_address;
            end
        end 
    end

    typedef enum logic [2:0] {IDLE, REFILL, DONE, WRITE, READ} state_e; // READ: a load from a device
    state_e state, next_state;

    // The multiplexer. A device's answer goes straight to the LSU
    logic hit;
    assign hit = fetched_pending && fetched_valid && fetched_entry.tag == fetched_tag;
    assign read_done = hit || (state == READ && ACK_I);
    assign fetched_data = (state == READ) ? DAT_I : fetched_entry.cached_data;
    
    // Miss logic, check if last cycle is a read_request, but not passed
    logic miss;
    assign miss = fetched_pending && !hit;

    logic [1:0] received; // Fetche 8 words
    logic [2:0] sent;

    always_ff @(posedge clk) begin
        if (rst) state <= IDLE;
        else     state <= next_state;
    end

    always_comb begin
        next_state = state;                       // default: stay here
        case (state)
            IDLE:     if (mem_request && write_enable) next_state = WRITE;
                      else if (mem_request && uncached) next_state = READ;
                      else if (miss) next_state = REFILL;
            REFILL: if (ACK_I && received == 3)   next_state = DONE;
            DONE:                next_state = IDLE;
            WRITE:  if (ACK_I)   next_state = IDLE;   // memory has it
            READ:   if (ACK_I)   next_state = IDLE;   // the device answered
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
                sent <= 0;
            end

            REFILL: begin
                if (ACK_I) begin
                    received <= received + 1;
                end
                if (STB_O && !STALL_I) sent <= sent + 1;
            end 

            WRITE, READ: if (STB_O && !STALL_I) sent <= sent + 1;

            // DONE: begin
            //     cache_fill_done <= 1;
            // end
        endcase
    end

    // A refill reads 4 words. A store (WRITE) or a load from a device (READ) is 1 request
    assign ADR_O = (state == REFILL) ? {6'b0, saved_address[25:4], sent[1:0], 2'b00} : saved_address;
    assign CYC_O = (state == REFILL) || (state == WRITE) || (state == READ);
    assign STB_O = (state == REFILL) ? (sent != 4) : (CYC_O && sent == 0);
    assign SEL_O = (state == WRITE) ? maskwren : 4'b1111;
    assign WE_O  = (state == WRITE);

    // Write logic: straight to memory, the LSU keeps data_write and maskwren the same until write_done
    assign DAT_O = data_write;
    assign write_done = (state == WRITE) && ACK_I;

    // Is the stored address in the cache too? Only seen in the first cycle of WRITE
    logic write_hit;
    assign write_hit = (state == WRITE) && fetched_valid && fetched_entry.tag == fetched_tag;

    // Refilling logic
    logic [7:0] refill_row;
    assign refill_row = (state == WRITE) ? saved_address[9:2] : {saved_address[9:4], received};

    always_ff @( posedge clk ) begin
        if (state == REFILL && ACK_I) begin
            cache_memory[refill_row] <= {saved_address[25:10], DAT_I};
        end

        if (write_hit) begin // Update our copy too, only the bytes being stored
            if (maskwren[0]) cache_memory[refill_row][7:0]   <= data_write[7:0];
            if (maskwren[1]) cache_memory[refill_row][15:8]  <= data_write[15:8];
            if (maskwren[2]) cache_memory[refill_row][23:16] <= data_write[23:16];
            if (maskwren[3]) cache_memory[refill_row][31:24] <= data_write[31:24];
        end
    end

    // Valid bit bookkeeping
    always_ff @( posedge clk ) begin
        if (rst) begin
            valid_line <= '0;
        end else if (state == REFILL && ACK_I) begin
            valid_line[refill_row[7:2]] <= (received == 3);
        end
    end

endmodule