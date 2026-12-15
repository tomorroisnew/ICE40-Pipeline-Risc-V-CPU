# Control flow

What happens when the normal flow of instructions is interrupted: stalls,
predicted branches, mispredicts and traps. The signals are defined in
[conventions](conventions.md#redirect-and-flush).

## Summary

| Event | Detected by | Acted on | Action |
|---|---|---|---|
| Buffer full | [Buffer](modules/instruction-buffer.md) | right away | `stall` holds the fetcher; the pair is handed off again later |
| Predicted-taken backward branch | [Fetcher](modules/instruction-fetcher.md) | right away | `pc ← target`; the next block is dropped (1 bubble) |
| Resources full (ROB, station, LSU queue) | [Dispatcher](modules/decoder-dispatcher.md) | right away | Dispatch waits; nothing is popped |
| [Branch mispredict](#branch-mispredict) | [Branch Unit](modules/execution-units.md#branch-unit) | at commit | Flush, redirect to the correct PC |
| `jal`, `jalr` (until predicted at fetch) | Branch Unit | at commit | Same as a mispredict |
| [Exception](#exceptions-and-traps) (illegal instruction, misaligned or bad address, `ecall`, `ebreak`) | Dispatcher, Branch Unit, LSU, Control Unit | at commit | Flush, write `mepc`/`mcause`, redirect to `mtvec` |
| `mret` | Dispatcher | at commit | Flush, redirect to `mepc` |
| `fence.i` | Dispatcher | at commit | Flush, redirect to `pc + 4` (refetch any code the program just wrote) |

Only the ROB redirects the back end, and only at commit. This keeps recovery
simple: when the instruction at the head acts, everything else in flight is
younger, so "flush everything" is always right.

## Branch mispredict

1. Fetch predicts (backward taken, forward not taken) and keeps fetching
   along the predicted path.
2. The Branch Unit computes the real outcome, compares it with the prediction,
   and broadcasts `mispredict` and `redirect_pc` with the branch's tag.
3. Instructions younger than the branch may keep executing; they are wrong
   path, but they haven't changed anything permanent.
4. When the branch reaches the ROB head, it commits (writing the link register
   for `jal`/`jalr`), and the ROB pulses `redirect_valid` with `redirect_pc`.
5. In that cycle: the fetcher loads the new PC, and the buffer, reservation
   stations, Scoreboard, LSU queue and ROB are emptied.
6. Fetch restarts. The penalty is the time the branch spent waiting to reach
   the head, plus the refill of fetch and dispatch.

[D5](decisions.md#d5-where-to-recover-from-mispredicts) covers recovering
earlier (at execute) to shorten the penalty.

## Exceptions and traps

An instruction that faults is marked in its ROB entry; nothing happens until it
reaches the head. Then:

1. Its `rd` is **not** written.
2. `mepc ← pc` of the faulting instruction, `mcause ← cause`.
3. Flush, and redirect to `mtvec`.

The trap handler returns with `mret`, which redirects to `mepc`. For `ecall`
the handler must add 4 to `mepc` first, or the `ecall` runs again.

Because older instructions have all committed and younger ones are all
flushed, the handler sees the machine exactly as if instructions ran one at a
time: a *precise* exception.

### Exception codes

The codes used in this core (`mcause` values):

| Code | Exception | Raised by |
|---|---|---|
| 0 | Instruction address misaligned | Branch Unit (taken target not 4-byte aligned) |
| 2 | Illegal instruction | Dispatcher (unknown encoding), Control Unit (bad CSR access) |
| 3 | Breakpoint | Dispatcher (`ebreak`) |
| 4 | Load address misaligned | LSU |
| 5 | Load access fault | LSU (unmapped address) |
| 6 | Store address misaligned | LSU |
| 7 | Store access fault | LSU (unmapped address) |
| 11 | Environment call from M-mode | Dispatcher (`ecall`) |

## Not covered yet

**Interrupts** (timer, external). When added, the ROB takes them at commit:
pick a moment between two instructions, treat the next one to commit as
interrupted (`mepc` = its PC, `mcause` with the interrupt bit set), and flush.
