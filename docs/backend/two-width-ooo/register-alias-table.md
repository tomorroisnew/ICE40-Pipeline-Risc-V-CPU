# Register alias table (RAT)

**Status:** future · **Roadmap:** [phase 1](roadmap.md#phase-1-minimal-core)

For each of the 32 registers: is it waiting for an in-flight result, and if
so, which tag will produce it? The [Dispatcher](dispatcher.md) uses it to
decide whether an operand comes from the Register File or from a tag.

This was called the *Scoreboard* in earlier versions of these docs. The
classic *CDC 6600 scoreboard* is a different, older scheme (in-order issue, no
ROB); combined with a ROB, this table is the register alias table of
Tomasulo's algorithm. In this back end it maps registers to **ROB tags**; in
[one-width-prf](../one-width-prf/dispatcher.md) the RAT maps them to physical
registers instead.

## Interface (proposed)

| Signal | Dir | Meaning |
|---|---|---|
| `clk`, `rst`, `flush` | in | |
| `read_reg[i]` → `busy[i]`, `tag[i]` | in → out | Combinational read, 2 ports per dispatched instruction |
| `set_valid`, `set_rd`, `set_tag` | in | Dispatch: `rd` now waits for `set_tag` (one set per dispatch slot) |
| `clear_valid`, `clear_rd`, `clear_tag` | in | Commit: the instruction with `clear_tag` wrote `clear_rd` (one per commit slot) |

## Storage

Per register: `busy` (1 bit) and `tag` (`TAG_W` bits). 32 × (1 + 3) bits for
an 8-entry ROB: small enough for plain registers.

## Rules

- **Dispatch:** `busy[rd] ← 1`, `tag[rd] ← set_tag`, unless `rd = x0`.
- **Commit:** clear `busy[rd]` **only if** `tag[rd]` still equals the
  committing tag. If a younger instruction has since claimed `rd`, the
  register is still waiting for that one.
- **Dispatch and commit on the same `rd` in the same cycle:** dispatch wins (it
  is the younger instruction).
- **2-wide dispatch, both writing the same `rd`:** entry 1 (the younger) wins.
- **Flush:** clear every `busy`. After a flush, every value is in the Register
  File, because only committed results were written there.
- **`x0`** is never busy.

A register whose producer commits in the same cycle it is read still shows
`busy`. That's fine: the ROB entry is still there and done, so the dispatcher
takes the value from the ROB.

## Later

Recovering from mispredicts at execute instead of commit
([recovery](reorder-buffer.md#why-recover-at-commit)) needs a snapshot of
this table for every branch in flight, restored on a mispredict.

## Tests to have

- Set, then clear with the matching tag → not busy.
- Set, set again (younger), clear with the older tag → still busy with the
  younger tag.
- Same-cycle set and clear on one register; flush; `x0` never busy.
