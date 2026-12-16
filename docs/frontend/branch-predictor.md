# Static Branch Predictor

**Status:** ✅ implemented and tested · **Source:** [`src/core/BranchPredictor.sv`](../../src/core/BranchPredictor.sv)
· **Test:** [`tb/core/tb_BranchPredictor.sv`](../../tb/core/tb_BranchPredictor.sv) (6 self-checking cases)

"Backward taken, forward not taken" (BTFN) for conditional branches (opcode
`1100011`). Purely combinational; it sits inside the
[Instruction Fetcher](instruction-fetcher.md).

## Interface

| Signal | Dir | Meaning |
|---|---|---|
| `instruction_low[31:0]`, `instruction_high[31:0]` | in | The two words of the arriving block |
| `delayed_pc[31:0]`, `delayed_pc2` | in | The block's PC, and whether only the upper word is valid |
| `take_branch` | out | A branch in the block is predicted taken |
| `target[31:0]` | out | Its target |
| `instrBSkipped` | out | Slot 1 is dropped because slot 0 is a predicted-taken branch |

## How it works

- A branch whose immediate is negative (`instr[31] = 1`) jumps backward,
  usually to the top of a loop, so it is predicted **taken**. Forward branches
  are predicted not taken.
- Slot addresses come from the block base: slot 0 = `{pc[31:3], 000}`, slot 1
  = `{pc[31:3], 100}`. Target = slot address + B-type immediate.
- If slot 0 is a predicted-taken branch, slot 1 is skipped (it's on the wrong
  path). If only slot 1 is valid (`delayed_pc2 = 1`), slot 0 is ignored.

## Checking predictions later

The fetcher passes each instruction's prediction (`pred_taken`, and later
`pred_next_pc`) to the buffer, and from there to the back end
([boundary rules](../conventions.md#boundary-rules)). The
[BRU](../shared/functional-units.md#bru-branches-and-jumps) compares it with the real
outcome; it never recomputes "backward = taken". So this predictor can be
replaced (for example with a dynamic one, whose prediction can't be recomputed
from the instruction) without changing any back end.

## Later

- **Predict `jal` here too**, once branches work end to end. Its target is
  `pc + imm`, known at fetch, and the predictor already decodes branches, so
  it is cheap. It removes a full redirect from every call and unconditional
  jump. `jalr` (returns) would need a return-address stack.
- A dynamic predictor, e.g. a table of 2-bit counters indexed by PC bits.
