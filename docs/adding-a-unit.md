# Adding an execution unit

You write the unit, tell the decoder about it, and connect it in `PrfBackEnd`. No other module
changes. First read the [interface and rules](execution-units.md#interface); this page uses the MDU as
the example.

## 1. Give it a number

In `execution_units_e` ([`cpu_pkg.sv`](../src/core/cpu_pkg.sv)). The planned units already have one, and 7
is still free. The number is also its priority: when two units finish together, the highest goes first.

## 2. Tell the decoder

In [`Decoder.sv`](../src/core/backend/shared/Decoder.sv), set `unit` and `write_register` for its
instructions ([table](execution-units.md#which-unit-runs-what)).

## 3. Write the unit

In `src/core/backend/one-width-prf/execution-units/`.

**If it takes one cycle,** copy
[`PrfALU.sv`](../src/core/backend/one-width-prf/execution-units/PrfALU.sv) and change how `computed` is
filled in.

**If it takes several,** start from this:

```systemverilog
module PrfMDU (
    input logic clk, rst, flush,
    input logic [31:0] rdata0, rdata1,
    input logic [7:0] unit_valid,
    input logic [5:0] pd,
    input logic [2:0] rob_idx,
    input cpu_pkg::instruction_entry_t payload,
    output cpu_pkg::prf_exec_result_t result,
    input logic [7:0] taken,
    output logic unit_ready
);

    logic start, busy;
    logic [5:0] steps;                // cycles left
    logic [5:0] saved_pd;
    logic [2:0] saved_rob_idx;
    logic [31:0] value, b;

    assign start = unit_valid[cpu_pkg::MDU];

    assign result.done    = busy && steps == 0;
    assign result.rob_idx = saved_rob_idx;
    assign result.flush   = 1'b0;
    assign result.pd      = saved_pd;
    assign result.value   = value;

    // Free, or its result leaves this cycle
    assign unit_ready = !start && (!busy || (result.done && taken[cpu_pkg::MDU]));

    always_ff @(posedge clk) begin
        if (rst || flush) begin
            busy <= 1'b0;
        end else if (start) begin
            busy          <= 1'b1;
            steps         <= 6'd32;
            saved_pd      <= pd;
            saved_rob_idx <= rob_idx;
            b             <= rdata1;  // needed later, so save it
            value         <= rdata0;  // start of the calculation
        end else if (result.done) begin
            if (taken[cpu_pkg::MDU]) busy <= 1'b0;
        end else if (busy) begin
            steps <= steps - 1;
            value <= value + b;       // one step of the calculation
        end
    end
endmodule
```

The calculation here (`rdata0 + 32 * rdata1`) only shows where yours goes. It keeps its own copy of
the result, so it needs no `held` register.

## 4. Connect it

In [`PrfBackEnd.sv`](../src/core/PrfBackEnd.sv), delete the unit's two placeholder lines (`unit_ready` and
`results`) and add it. The connections are the ALU's, except for:

```systemverilog
.result(results[cpu_pkg::MDU]),
.unit_ready(unit_ready[cpu_pkg::MDU])
```

Signals only this unit has, like a memory port, become ports of `PrfBackEnd`.

## 5. Test it

- **Alone** (`tb/core/tb_PrfMDU.sv`): every operation, `taken` = 0 for a few cycles, a `flush` while it is
  working and while it waits, and inputs that change after the first cycle.
- **In the CPU:** add its instructions to the random programs and the model in `tb_CorePrf`.

## 6. Update the docs

Its section in [execution units](execution-units.md), the checklist in the [README](../README.md#status),
its size in [development](development.md#sizes), and its box in `block-diagram.svg`: change the class from
`plan` to `done`.

## If it goes wrong

| What you see | Look for |
|---|---|
| Nothing commits anymore | An instruction without a result, a wrong `rob_idx`, or `unit_ready` stuck at 0 |
| A result disappears | It wasn't kept until `taken` |
| An instruction disappears | `unit_ready` was 1 without room for it |
| Wrong values only when instructions follow each other | An input used after its first cycle |
| Wrong values after a flush | Something that `flush` doesn't clear |
| The simulation hangs | `done` depends on `taken` |
