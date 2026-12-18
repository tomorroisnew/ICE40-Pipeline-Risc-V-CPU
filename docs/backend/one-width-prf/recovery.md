# one-width-prf: recovery

**Status:** 🟡 the flush works in the dispatcher, issue queue and ROB; redirecting
fetch needs the BRU · **Roadmap:** [phase 3](roadmap.md#phase-3-branches),
traps in [phase 5](roadmap.md#phase-5-system-instructions-and-m-extension)

Everything that throws away instructions happens **at commit**
([why](#why-at-commit)): when the instruction at the ROB head
is a mispredicted branch, a fault, `mret` or `fence.i`. At that moment every
other instruction in flight is younger and wrong, so the back end throws all of
them away and restarts from the committed state.

## The flush

In the cycle the head acts, the ROB raises `flush`. It goes to the whole back end,
and to the front end as `redirect_valid`
([boundary](../../conventions.md#boundary-signals)). `redirect_pc` comes from the
[BRU](execution-units/bru.md#redirect-register); traps, `mret` and `fence.i` add a small
multiplexer in phase 5. On that clock edge:

| Structure | Becomes |
|---|---|
| RAT | The committed RAT (including this cycle's commit, if any): clearing every `spec_bit` makes lookups read it ([how](dispatcher.md#lookup)) |
| Free list | The committed free list (same) |
| Busy table | All clear: every register the committed RAT points to has been written |
| Issue queue, load/store queue, ROB | Empty |
| MDU, a load in progress | Cancelled |
| Redirect register (BRU) | Cleared |
| Payload RAM | Nothing to do: entries are only read for ROB indexes in use |
| Front end | Restarts at `redirect_pc`; buffer emptied |

Implemented and tested: the [dispatcher](dispatcher.md#on-a-flush) (RAT, free
list, busy table), the [issue queue](issue-queue.md#what-each-event-does) and the
[ROB](reorder-buffer.md#what-each-event-does). The units come with their phases.

Restoring the free list from the **committed free list** avoids recomputing
"every register the committed RAT doesn't use", which would need 40 × 31
comparators. The committed free list costs only 40 flip-flops.

No committed store is lost, because stores write memory at commit.

## Branch mispredict

1. The front end predicts and keeps fetching along the predicted path.
2. The BRU computes the real next PC. On a mispredict it raises `wb_flush`, which
   sets the branch's `flush_bit` in the ROB, and keeps the target in its
   [redirect register](execution-units/bru.md#redirect-register) (the oldest one wins).
3. Younger instructions may keep executing. They are on the wrong path, but
   they only write physical registers that will be freed.
4. When the branch reaches the head, it commits (its link register, for
   `jal`/`jalr`) and the ROB raises `flush`: fetch restarts at the saved target.

## Traps

When the head entry has `flush` set with an exception code:

1. It does **not** commit: the committed RAT keeps the old mapping, and its
   `pd` (if any) returns to the free list with the flush.
2. `pc` is read from the [payload RAM](payload-ram.md#ports), which takes one
   extra cycle. Then `mepc ← pc`, `mcause ← code` (through the ROB's trap port
   to the [CSR unit](execution-units/csr-unit.md)).
3. Flush, and redirect to `mtvec`.

`mret` redirects to `mepc`; `fence.i` to `pc + 4`, also read from the payload
RAM (so instructions fetched
before a store to code are fetched again). Exception codes are listed in
[control flow](../../control-flow.md#exception-codes).

## Why at commit

It is the simplest correct scheme: no per-branch RAT snapshots, and no
structure ever has to flush only part of its entries. The cost is the
penalty: a mispredict is paid only once the branch is the oldest
instruction. Recovering at execute, as soon as the BRU knows, is a good later
exercise once everything works.

## Tests to have

- A mispredict with the ROB full and the free list empty: after the flush,
  the RAT and free list match the committed copies and execution continues
  correctly.
- Two mispredicts in flight, the younger resolved first: fetch restarts at the
  older one's target.
- A trap: `rd` of the faulting instruction is unchanged, `mepc`/`mcause` are
  right, execution continues in the handler.
- `fence.i` after a store to code: the new instruction runs.
