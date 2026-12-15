# Instruction Buffer

**Status:** 🟡 implemented, needs rework · **Source:** [`src/core/InstructionBuffer.sv`](../../src/core/InstructionBuffer.sv)
· **Test:** [`tb/core/tb_InstructionBuffer.sv`](../../tb/core/tb_InstructionBuffer.sv) (runs, doesn't check results yet)

A 4-entry queue of `{address, instruction}` pairs between the
[Instruction Fetcher](instruction-fetcher.md) and the
[back end](../backend/README.md). It lets fetch keep going while
the back end is blocked, and the other way round.

## Interface

| Signal | Dir | Meaning |
|---|---|---|
| `clk`, `rst` | in | Clock; synchronous active-high reset |
| `instructionA/B`, `addressA/B`, `instructionA/B_valid` | in | Pair from the fetcher |
| `pop0`, `pop1` | in | The back end took entry 0 / entry 1 **this** cycle |
| `flush` | in | Empty the queue (redirect). Wins over everything else. |
| `entry0_instruction/address`, `entry1_instruction/address` | out | The two oldest entries |
| `entry_count[3:0]` | out | How many entries are valid (entry 0 is valid if ≥ 1, entry 1 if ≥ 2) |
| `entry0/1_pred_taken`, `entry0/1_pred_next_pc` | out | *Planned:* the front end's prediction for each entry ([rework](#rework)) |
| `stall` | out | No room for a whole pair after this cycle's pops: `count + 2 > 4 + pop0 + pop1` |

## How it works

Entries are packed at index 0. Pops shift the remaining entries down, and new
instructions are written just above the last kept entry, all in the same
cycle.

## Pop contract

The back end raises `pop0`/`pop1` only for entries it actually took in this
cycle, and the entry is gone in the next cycle (the back end doesn't wait for
an acknowledgement). Rules for the back end:

- never pop more than `entry_count` entries;
- pops are in order: none, `pop0`, or `pop0 + pop1` (after the rework below).

## Rework

**Required before any back end is built** ([roadmap phase 1](../roadmap.md#phase-1-front-end)):

- **In-order pops only.** It currently accepts `pop1` without `pop0` (taking
  the younger instruction first). The back end must take instructions in
  program order (rename and ROB entries are handed out in that order). Allowed: none, `pop0`, `pop0 + pop1`. The
  simplest form is a 2-bit pop count instead of two separate pops.
- **Carry the prediction.** Store `pred_taken` and `pred_next_pc` with each
  entry, as the fetcher reports them, so the back end never repeats the
  prediction rule ([boundary rules](../conventions.md#boundary-rules)). Each
  entry grows from 64 to 97 bits. While every prediction's target can be
  computed from the instruction (`pc + imm`), `pred_taken` alone would do, but
  `pred_next_pc` is needed once `jalr` is predicted.

**Can wait until the FPGA phase.** Simulation doesn't need them, but they
shrink the front end and shorten its critical path, and one-width-prf needs
them to fit the UP5K:

- **Circular buffer.** Shifting 64-bit entries through every position, with
  writes at a variable index, costs 967 LUTs for 4 entries. Fixed slots plus
  head and tail pointers need one write and one read multiplexer per port:
  several times smaller, and it scales to 8+ entries.
- **Registered `stall`.** `stall` comes from `count` and the pops, and the pops
  come from the back end's decode logic. That makes one long path
  (back end → pop → stall → fetcher), which is already the critical path on the
  FPGA. Computing `stall` from registered state only (e.g. "fewer than 2 free
  entries after last cycle") cuts it, at the cost of sometimes stalling a
  cycle early.

## Tests to have

- Random push/pop/flush patterns compared against a simple queue model in the
  testbench: every instruction comes out once, in order, and nothing comes out
  after a flush that went in before it.
- `stall` is never high when the buffer has room for a pair, and never low
  when accepting a pair would overflow it.
