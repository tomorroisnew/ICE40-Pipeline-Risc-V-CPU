// The one-width-prf back end: dispatch, issue, execute, write-back and commit.
// Only connections, and the choice of redirect_pc. The units so far: ALU, BRU, LSU and CSR.
module PrfBackEnd (
    input logic clk, rst,

    // From the front end: the oldest instruction, and how many are waiting
    input cpu_pkg::instruction_entry_t entry0,
    input logic [2:0] count,

    // To the front end
    output logic pop0,                // entry0 was taken this cycle
    output logic redirect_valid,      // restart fetch at redirect_pc
    output logic [31:0] redirect_pc,
    output logic fetch_blocked,       // the LSU uses the memory this cycle

    // Data memory. The request is valid while fetch_blocked = 1
    output logic [31:0] mem_address,
    output logic [31:0] data_write,
    output logic write_enable,        // 1: store, 0: load
    output logic [3:0] maskwren,      // bytes to write
    input logic [63:0] data_read,     // the 8-byte block, one cycle later
    input logic read_done, write_done,

    // From the devices: 1 as long as they want something
    input logic timer_interrupt, external_interrupt
);

    // entry0, or an interrupt in its place
    cpu_pkg::instruction_entry_t entry;
    logic interrupt;

    // Dispatcher to issue queue, ROB and payload RAM
    cpu_pkg::prf_issue_entry_t issue_entry;
    cpu_pkg::prf_rob_entry_t rob_entry;
    cpu_pkg::instruction_entry_t payload_wdata;
    logic issue_full, rob_push, payload_we;

    // ROB
    cpu_pkg::prf_rob_entry_t commit_entry;
    logic [cpu_pkg::ROB_BITS-1:0] rob_idx, rob_head;    // tail and head
    logic commit, flush, rob_full;

    // Issue queue to PRF, payload RAM and execute register
    cpu_pkg::prf_issue_entry_t execute_payload;
    logic execute_ready;

    // To the units
    cpu_pkg::instruction_entry_t payload;
    logic [31:0] rdata0, rdata1;
    logic [5:0] execute_pd;
    logic [cpu_pkg::ROB_BITS-1:0] execute_rob_idx;

    // One bit per unit, indexed by execution_units_e
    logic [7:0] unit_valid, unit_ready, taken;

    // Write-back
    logic [7:0][cpu_pkg::RESULT_BITS-1:0] results; // one prf_exec_result_t per unit
    logic wb_done, wb_flush;
    logic [cpu_pkg::ROB_BITS-1:0] wb_rob_idx;
    logic [5:0] wb_pd;
    logic [31:0] wb_value;

    // Units that don't exist yet: never ready, so their instructions wait, and
    // never a result. Remove a unit's two lines when it is added.
    assign unit_ready[cpu_pkg::NONE] = 1'b0;
    assign results[cpu_pkg::NONE] = '0;
    assign unit_ready[cpu_pkg::ALU2] = 1'b0;
    assign results[cpu_pkg::ALU2] = '0;
    assign unit_ready[cpu_pkg::MDU] = 1'b0;
    assign results[cpu_pkg::MDU] = '0;
    assign unit_ready[7] = 1'b0;
    assign results[7] = '0;

    assign redirect_valid = flush;

    // Multiplexer of jumps. Right now, priority is csr > bru.
    logic        csr_redirect_valid, bru_redirect_valid;
    logic [31:0] csr_redirect_pc, bru_redirect_pc;
    assign redirect_pc = csr_redirect_valid ? csr_redirect_pc : bru_redirect_pc;

    PrfInterrupt interrupts (
        .interrupt(interrupt),
        .entry0(entry0),
        .entry(entry)
    );

    PrfDispatcherV3 dispatcher (
        .clk(clk),
        .rst(rst),
        .entry0(entry),
        .count(count),
        .pop0(pop0),
        .issue_entry(issue_entry),
        .issue_full(issue_full),
        .wb_valid(wb_done),
        .wb_pd(wb_pd),
        .rob_entry(rob_entry),
        .rob_push(rob_push),
        .commit_entry(commit_entry),
        .commit(commit),
        .rob_idx(rob_idx),
        .flush(flush),
        .rob_full(rob_full),
        .wdata(payload_wdata),
        .we(payload_we)
    );

    PrfReorderBuffer rob (
        .clk(clk),
        .rst(rst),
        .wb_done(wb_done),
        .wb_rob_idx(wb_rob_idx),
        .wb_flush(wb_flush),
        .rob_entry(rob_entry),
        .rob_push(rob_push),
        .rob_idx(rob_idx),
        .flush(flush),
        .rob_full(rob_full),
        .commit_entry(commit_entry),
        .commit(commit),
        .rob_head(rob_head)
    );

    PrfIssueQueue issue_queue (
        .clk(clk),
        .rst(rst),
        .issue_entry(issue_entry),
        .issue_valid(rob_push),
        .issue_full(issue_full),
        .flush(flush),
        .rob_head(rob_head),
        .wb_valid(wb_done),
        .wb_pd(wb_pd),
        .unit_ready(unit_ready),
        .execute_payload(execute_payload),
        .execute_ready(execute_ready)
    );

    PrfPayloadRam payload_ram (
        .clk(clk),
        .rst(rst),
        .we(payload_we),
        .wdata(payload_wdata),
        .w_rob_idx(rob_idx),
        .r_rob_idx(execute_payload.rob_idx),
        .payload(payload)
    );

    PrfRegFile prf (
        .clk(clk),
        .rst(rst),
        .raddr0(execute_payload.ps1),
        .raddr1(execute_payload.ps2),
        .rdata0(rdata0),
        .rdata1(rdata1),
        .wrenable(wb_done),
        .waddr(wb_pd),
        .wdata(wb_value)
    );

    PrfExecuteRegister execute_register (
        .clk(clk),
        .rst(rst),
        .flush(flush),
        .execute_ready(execute_ready),
        .execute_payload(execute_payload),
        .unit_valid(unit_valid),
        .pd(execute_pd),
        .rob_idx(execute_rob_idx)
    );

    PrfALU_optimized alu (
        .clk(clk),
        .rst(rst),
        .flush(flush),
        .rdata0(rdata0),
        .rdata1(rdata1),
        .unit_valid(unit_valid),
        .pd(execute_pd),
        .rob_idx(execute_rob_idx),
        .payload(payload),
        .result(results[cpu_pkg::ALU1]),
        .taken(taken),
        .unit_ready(unit_ready[cpu_pkg::ALU1])
    );

    PrfBRU bru (
        .clk(clk),
        .rst(rst),
        .flush(flush),
        .rdata0(rdata0),
        .rdata1(rdata1),
        .unit_valid(unit_valid),
        .pd(execute_pd),
        .rob_idx(execute_rob_idx),
        .payload(payload),
        .result(results[cpu_pkg::BRU]),
        .taken(taken),
        .unit_ready(unit_ready[cpu_pkg::BRU]),
        .rob_head(rob_head),
        .redirect_valid(bru_redirect_valid),
        .redirect_pc(bru_redirect_pc)
    );

    PrfLSUV2 lsu (
        .clk(clk),
        .rst(rst),
        .flush(flush),
        .rdata0(rdata0),
        .rdata1(rdata1),
        .unit_valid(unit_valid),
        .pd(execute_pd),
        .rob_idx(execute_rob_idx),
        .payload(payload),
        .result(results[cpu_pkg::LSU]),
        .taken(taken),
        .unit_ready(unit_ready[cpu_pkg::LSU]),
        .rob_head(rob_head),
        .fetch_blocked(fetch_blocked),
        .data_read(data_read),
        .read_done(read_done),
        .write_done(write_done),
        .mem_address(mem_address),
        .data_write(data_write),
        .write_enable(write_enable),
        .maskwren(maskwren)
    );

    PrfCSRV3 csr (
        .clk(clk),
        .rst(rst),
        .flush(flush),
        .rdata0(rdata0),
        .rdata1(rdata1),
        .unit_valid(unit_valid),
        .pd(execute_pd),
        .rob_idx(execute_rob_idx),
        .payload(payload),
        .result(results[cpu_pkg::CSR]),
        .taken(taken),
        .unit_ready(unit_ready[cpu_pkg::CSR]),
        .timer_interrupt(timer_interrupt),
        .external_interrupt(external_interrupt),
        .interrupt(interrupt),
        .redirect_valid(csr_redirect_valid),
        .redirect_pc(csr_redirect_pc)
    );

    PrfWriteBack write_back (
        .clk(clk),
        .rst(rst),
        .flush(flush),
        .results(results),
        .taken(taken),
        .wb_done(wb_done),
        .wb_rob_idx(wb_rob_idx),
        .wb_flush(wb_flush),
        .wb_pd(wb_pd),
        .wb_value(wb_value)
    );

endmodule
