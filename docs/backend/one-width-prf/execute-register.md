# one-width-prf: execute register

**Status:** ✅ implemented and tested · **Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core)
· **Module:** `PrfExecuteRegister` ([source](../../../src/core/backend/one-width-prf/PrfExecuteRegister.sv),
[test](../../../tb/core/tb_PrfExecuteRegister.sv))

Holds the issued instruction's unit, `pd` and `rob_idx` for one cycle, so they
reach the [unit](execution-units/README.md) together with the operands. It is the
border between the issue and execute stages.

## Interface

| Group | Signal | Dir | Meaning |
|---|---|---|---|
| [Issue queue](issue-queue.md) | `execute_ready` | in | An instruction issues this cycle |
| | `execute_payload` | in | That instruction. Only `unit`, `pd` and `rob_idx` are used |
| [ROB](reorder-buffer.md) | `flush` | in | Drop the instruction issuing this cycle |
| Units | `unit_valid` [7:0] | out | One bit per unit (`execution_units_e`): this instruction is for you |
| | `pd`, `rob_idx` | out | Shared by all units, for the one whose bit is 1 |

## What each event does

| Event | Effect at the rising edge |
|---|---|
| **Issue** (`execute_ready`) | `unit_valid[unit] ← 1`, the other bits 0; `pd` and `rob_idx` stored |
| **No issue, flush, reset** | `unit_valid ← 0` |

## Why it exists

The [PRF](physical-register-file.md#read-edge) and [payload RAM](payload-ram.md) take
one edge to answer: the address goes in during the issue cycle, and the data comes
out in the next one. The issue queue's outputs have no such delay, and by then
they already show the next instruction. With an `add` (`pd` = p39) issuing in
cycle 4 and a `sub` (`pd` = p38) in cycle 5:

| In cycle 5, the ALU gets | Without the register | With it |
|---|---|---|
| Operands and `instr`, from the RAMs | the `add`'s | the `add`'s |
| `pd`, `rob_idx` | the `sub`'s: the result goes to p38 | the `add`'s |

- **The RAMs don't need one:** a block RAM has a register built into its output.
- **One for all units,** because only one instruction issues per cycle.
- **`pd` and `rob_idx` are never cleared.** They mean nothing while `unit_valid`
  is 0.
- **It never has to pause.** A unit that can't take an instruction says so with
  `unit_ready`, and the issue queue doesn't send one.

## Cost

14 LUTs and 17 flip-flops.

## Tests

`make test MODULE=PrfExecuteRegister WAVES=0`: every unit number, back-to-back
issues, flush and reset, then 20,000 random cycles. The inputs change right after
each edge, and the outputs must hold for the whole cycle. The synthesized gates
pass the same test.
