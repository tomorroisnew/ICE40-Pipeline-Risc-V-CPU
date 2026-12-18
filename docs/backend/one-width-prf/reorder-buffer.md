# one-width-prf: reorder buffer

**Status:** ⬜ planned · **Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core),
mispredicts in [phase 3](roadmap.md#phase-3-branches), stores in
[phase 4](roadmap.md#phase-4-loads-and-stores), traps in
[phase 5](roadmap.md#phase-5-system-instructions-and-m-extension)
· **Module:** `PrfReorderBuffer`

A circular buffer of the instructions in flight, in program order
(`ROB_SIZE = 8`). Every instruction gets an entry at rename and leaves it at
commit, one per cycle. It holds **only metadata**: results go straight to the
[PRF](physical-register-file.md), and the `pc` and instruction bits live in
the [payload RAM](payload-ram.md) at the same index.

## Entry

| Field | Width | Set at | Meaning |
|---|---|---|---|
| `done` | 1 | result bus, or rename for no-unit instructions | Finished |
| `rd` | 5 | rename | Architectural destination; 0 = none (`x0` is never renamed) |
| `pd`, `old_pd` | 6 + 6 | rename | New physical register, and the one `rd` pointed to before |
| `flush`, `code` | 1 + 4 | rename or result bus | Commit must flush; `code` says why ([below](#flush-codes)) |
| `is_store` | 1 | rename | Commit tells the LSU to write memory |

24 bits per entry, 192 flip-flops for 8 entries, plus the
[redirect register](#redirect-register).

### Flush codes

One flush bit plus a 4-bit code covers everything commit must stop for:

| `code` | Meaning | Set by |
|---|---|---|
| 0–11 | An exception; `code` is its `mcause` ([codes](../../control-flow.md#exception-codes)) | Decoder (illegal, `ecall`, `ebreak`), BRU, LSU, CSR unit |
| 13 | `fence.i` | Decoder |
| 14 | `mret` | Decoder |
| 15 | Branch mispredict | BRU |

In the spec, codes 12–15 are page faults. This core has no virtual memory and
never raises them, so they are free here; they never reach `mcause`.

## Indexes and age

- An instruction's **ROB index** is its position: `rob_idx`, `ROB_W` bits.
  Every result-bus packet carries it, so the ROB knows which entry finished.
  The payload RAM uses the same index.
- Pointers: `head` (oldest) and `tail` (next free); track fullness with a count
  or an extra wrap bit on each pointer.
- Indexes wrap, so a smaller index isn't always older. Compare ages by
  distance from the head: `age = rob_idx - head` in `ROB_W` bits (it wraps by
  itself because `ROB_SIZE` is a power of 2). Smaller age = older.

## Commit

One instruction per cycle, when the head entry is valid and `done`:

| Head entry | Action |
|---|---|
| `flush`, code 15 (mispredict) | Commit it (its `rd`, for `jal`/`jalr`), then flush and redirect to the [redirect register's](#redirect-register) target |
| `flush`, code 14 (`mret`) | Commit, flush, redirect to `mepc` |
| `flush`, code 13 (`fence.i`) | Read `pc` from the payload RAM (one cycle), commit, flush, redirect to `pc + 4` |
| `flush`, code 0–11 (exception) | Read `pc` from the payload RAM (one cycle), then trap: don't commit it, flush ([traps](recovery.md#traps)) |
| `is_store` | Commit, and tell the LSU to write it (`store_commit`) |
| otherwise | Commit |

"Commit" for an instruction with `rd ≠ 0` means updating the committed RAT
and freeing `old_pd` ([dispatcher, at commit](dispatcher.md#at-commit)). Every commit
also counts toward `minstret`.

Reading `pc` takes the payload RAM's only read port, so the issue queue holds
issue for that cycle (`hold_issue`, [ports](payload-ram.md#ports)). Exceptions
and `fence.i` are rare, so the extra cycle costs nothing measurable.

## Redirect register

Rather than a 32-bit target in every entry, the ROB keeps one register:
`{valid, rob_idx, target}` for the **oldest** mispredicted branch seen so far.

- A BRU packet with a mispredict sets the entry's flush code to 15, and
  replaces the register if it is empty or the new branch is **older**.
- When the head entry is a mispredict, it must be the oldest mispredicted
  branch, so the register holds its target.
- Cleared on every flush.

It saves 7 × 32 flip-flops, and loses nothing: only the oldest mispredict can
ever be acted on, because acting on it flushes all the others.

## Interface (proposed)

| Group | Signals | Dir |
|---|---|---|
| Dispatcher | allocate: `rob_entry` (`rd`, `pd`, `old_pd`, `write`) when `pop0`; later `is_store`; out: `rob_idx` (the tail), `rob_full` | in / out |
| [Result bus](result-bus.md) | `wb_valid`, `wb_rob_idx`, `wb_flush`, `wb_code`, `wb_redirect_pc` | in |
| Payload RAM | `pc_read` (use the read port for the head), `pc` | out / in |
| Issue queue | `hold_issue` | out |
| Dispatcher | commit: `commit`, `commit_entry` (the head's `rob_entry`) | out |
| LSU | `store_commit` | out |
| CSR unit | `trap_valid`, `trap_pc`, `trap_cause`; reads `mtvec`, `mepc` | out / in |
| Everyone | `rob_head`; `flush`, `redirect_valid`, `redirect_pc` | out |

## Tests to have

- Allocate until full, commit until empty, pointers wrap.
- Results arriving out of order still commit in order.
- Two mispredicted branches finishing youngest first: the redirect register
  ends up holding the older one's target.
- Each row of the commit table, including the extra cycle for the `pc` read.
