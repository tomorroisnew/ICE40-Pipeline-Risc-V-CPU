# Reorder Buffer (ROB)

**Status:** future · **Roadmap:** [phase 1](roadmap.md#phase-1-minimal-core),
branches in [phase 2](roadmap.md#phase-2-branches), stores in
[phase 3](roadmap.md#phase-3-loads-and-stores), traps in
[phase 5](roadmap.md#phase-5-system-instructions-and-m-extension)

A circular buffer of in-flight instructions in program order. An instruction's
index in it is its **tag**. Results wait here until the instruction is the
oldest; then it **commits**: its result becomes permanent, or, for a fault or
mispredict, everything younger is thrown away. Start with 8 entries
(`ROB_SIZE`, a power of 2: see [tags](conventions.md#tags-and-age)).

## Entry

| Field | Width | Set at | Meaning |
|---|---|---|---|
| `valid` | 1 | dispatch | Entry in use |
| `done` | 1 | CDB (or dispatch, for no-unit instructions) | Result is in |
| `pc` | 32 | dispatch | Needed for `mepc` on a trap |
| `rd` | 5 | dispatch | Destination; 0 = none |
| `kind` | few bits | dispatch | normal / branch / store / mret / fence_i |
| `value` | 32 | CDB | Result for `rd` |
| `exception`, `cause` | 1 + 4 | CDB or dispatch | Fault, and its code |
| `mispredict`, `redirect_pc` | 1 + 32 | CDB (Branch Unit) | Fetch went the wrong way, and the correct next PC |

## Interface (proposed)

| Group | Signals | Dir | Notes |
|---|---|---|---|
| Allocate | `alloc_valid`, fields above | in | One per dispatch slot |
| | `alloc_tag`, `rob_free` | out | Tag given; free entries |
| Lookup | `lookup_tag[i]` → `lookup_done[i]`, `lookup_value[i]` | in → out | Operands computed but not committed |
| CDB | packets | in | Sets `done`, `value`, `exception`, `mispredict` |
| Register File | `writeEnable`, `dest`, `writeData` | out | Commit |
| RAT | `clear_valid`, `clear_rd`, `clear_tag` | out | Commit |
| LSU | `store_commit` | out | The store at the head may write memory now |
| Control Unit | `trap_valid`, `trap_pc`, `trap_cause` | out | Write `mepc`, `mcause` |
| | `mtvec`, `mepc` | in | Where traps and `mret` go |
| Head | `rob_head` | out | For age comparisons, and "is this the oldest?" |
| Redirect | `redirect_valid`, `redirect_pc` | out | [Conventions](conventions.md#redirect-and-flush) |

## How it works

- **Pointers:** `head` (oldest) and `tail` (next free). Track fullness with a
  count, or with one extra wrap bit on each pointer (full when the indexes
  match and the wrap bits differ).
- **Dispatch:** write the entry at `tail`, return `tail` as the tag, advance
  `tail`.
- **Write-back:** a CDB packet with tag *t* fills entry *t* and sets `done`.
- **Flush:** every entry freed, `head = tail`.

**Commit:** when the head entry is `valid` and `done`, the first matching row
decides what happens:

| Head entry | Action at commit |
|---|---|
| `exception` | Don't write `rd`. Trap: `mepc ← pc`, `mcause ← cause`, redirect to `mtvec`, flush. |
| `mispredict` | Write `rd` (the link value for `jal`/`jalr`), redirect to `redirect_pc`, flush. |
| kind `mret` | Redirect to `mepc`, flush. |
| kind `fence_i` | Redirect to `pc + 4`, flush. |
| kind `store` | Pulse `store_commit`, so the LSU writes memory. |
| otherwise | Write `value` to `rd` (if `rd ≠ x0`). |

Every committed instruction also clears its RAT entry
([rules](register-alias-table.md#rules)). Then `head` advances.

## Why recover at commit

Recovering **at commit** is the simplest correct scheme: when the branch is
the oldest instruction, everything in flight is younger and wrong, so
"flush everything" is exactly right. The cost is a longer penalty than
recovering at execute, which needs a snapshot of the RAT for every branch in
flight, and every structure must flush only the entries younger than the
branch.

## Tests to have

- Allocate until full; commit until empty; pointers wrap correctly.
- Results arriving out of order commit in order.
- Each row of the commit table, including a flush while the ROB is full.
