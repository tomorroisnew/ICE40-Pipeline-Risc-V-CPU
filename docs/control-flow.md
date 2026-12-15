# Control flow

What happens when the normal flow of instructions is interrupted: stalls,
predicted branches, mispredicts and traps. The front end's side is the same for
every back end; the back end's side is described here as the
[one-width-prf](backend/one-width-prf/README.md) back end does it. Its details
are in [its recovery page](backend/one-width-prf/recovery.md).

## Summary

| Event | Detected by | Acted on | Action |
|---|---|---|---|
| Buffer full | [Buffer](frontend/instruction-buffer.md) | right away | `stall` holds the fetcher; the pair is handed off again later |
| Predicted-taken backward branch | [Fetcher](frontend/instruction-fetcher.md) | right away | `pc ← target`; the next block is dropped (1 bubble) |
| Back end full (ROB, issue queue, free registers, ...) | Back end's rename/dispatch | right away | Nothing is popped; the buffer holds the instruction |
| [Branch mispredict](#branch-mispredict) | BRU | at commit | Flush, redirect to the correct PC |
| `jal`, `jalr` (until predicted at fetch) | BRU | at commit | Same as a mispredict |
| [Exception](#exceptions-and-traps) (illegal instruction, misaligned or bad address, `ecall`, `ebreak`) | Decoder, BRU, LSU, CSR unit | at commit | Flush, write `mepc`/`mcause`, redirect to `mtvec` |
| `mret` | Decoder | at commit | Flush, redirect to `mepc` |
| `fence.i` | Decoder | at commit | Flush, redirect to `pc + 4` (refetch any code the program just wrote) |

The out-of-order back ends redirect only at commit. This keeps recovery
simple: when the instruction at the head acts, everything else in flight is
younger, so "flush everything" is always right. An
[in-order](backend/in-order/README.md) back end would redirect from execute.

The redirect reaches the front end as `redirect_valid` and `redirect_pc`
([boundary](conventions.md#boundary-signals)).

## Branch mispredict

1. Fetch predicts (backward taken, forward not taken) and keeps fetching
   along the predicted path. The prediction travels with the instruction.
2. The BRU computes the real next PC and compares it with the prediction.
3. Instructions younger than the branch may keep executing; they are wrong
   path, but they haven't changed anything permanent.
4. When the branch reaches the ROB head, it commits (writing the link register
   for `jal`/`jalr`), and the back end flushes and redirects.
5. Fetch restarts. The penalty is the time the branch spent waiting to reach
   the head, plus the refill of fetch and the back end.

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
| 0 | Instruction address misaligned | BRU (taken target not 4-byte aligned) |
| 2 | Illegal instruction | Decoder (unknown encoding), CSR unit (bad CSR access) |
| 3 | Breakpoint | Decoder (`ebreak`) |
| 4 | Load address misaligned | LSU |
| 5 | Load access fault | LSU (unmapped address) |
| 6 | Store address misaligned | LSU |
| 7 | Store access fault | LSU (unmapped address) |
| 11 | Environment call from M-mode | Decoder (`ecall`) |

## Not covered yet

**Interrupts** (timer, external). When added, the ROB takes them at commit:
pick a moment between two instructions, treat the next one to commit as
interrupted (`mepc` = its PC, `mcause` with the interrupt bit set), and flush.
