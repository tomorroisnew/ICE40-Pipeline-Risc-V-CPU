# one-width-prf: result bus (write-back)

**Status:** ⬜ planned · **Roadmap:** one unit, no sharing in
[phase 2](roadmap.md#phase-2-minimal-core); sharing in
[phase 4](roadmap.md#phase-4-loads-and-stores)

When a unit finishes, it announces the result to the whole back end over one
shared set of wires. That is write-back: the result bus is the wires, and its
signals start with `wb_`. It carries **one result per cycle**, because the PRF
has one write port.

## Signals

| Signal | Width | Meaning |
|---|---|---|
| `wb_valid` | 1 | An instruction finished this cycle |
| `wb_rob_idx` | 3 | Which instruction |
| `wb_pd` | 6 | Register it writes; p0 = none |
| `wb_value` | 32 | The value for `wb_pd` |
| `wb_flush`, `wb_code` | 1 + 4 | A fault (`wb_code` = its `mcause`) or a mispredict ([codes](reorder-buffer.md#flush-codes)) |

A mispredict's target is not on the bus: the BRU
[keeps it](execution-units/bru.md#redirect-register) and sends it straight to the front end.

An instruction without a destination needs no extra flag: the PRF ignores
writes to p0, p0 is never busy, and nothing waits on it.

## Who listens

All in the same cycle, stored at the rising edge that ends it:

| Listener | Uses | What it does |
|---|---|---|
| [PRF](physical-register-file.md) | `wb_pd`, `wb_value` | Stores the value |
| [Issue queue](issue-queue.md) | `wb_pd` | Wakes up entries waiting on that register |
| [Dispatcher](dispatcher.md) | `wb_pd` | Clears `busy[wb_pd]`, for instructions renamed later |
| [ROB](reorder-buffer.md) | `wb_valid` (its port is called `wb_done`), `wb_rob_idx`, `wb_flush`, later `wb_code` | Marks the instruction done, and whether it must flush at commit |

**Why not wait for commit?** Write-back says a value is ready to use, in any
order. Commit says an instruction is permanent, in program order. Waiting for
commit would leave a finished value unused behind a slow, unrelated
instruction.

## Rules

- **One result per issued instruction**, stores included (with p0: it only
  marks the store ready to commit). Instructions that need no unit never use
  the bus; they will be marked done at dispatch
  ([later](reorder-buffer.md#later)).
- **After a flush, nothing older reaches the bus:** each unit cancels what it
  was doing.

## Sharing the bus

In phase 2 the ALU is the only unit, so the bus is just its outputs. With more
units, two could finish in the same cycle:

- a **1-cycle unit** (ALU, BRU, CSR) uses the bus the cycle after issue;
- a **slower unit** (MDU, loads) knows one cycle ahead that it will finish, and
  raises `bus_reserved`. The issue queue then doesn't issue to a 1-cycle unit in
  that cycle.

| Finishing together | What happens |
|---|---|
| Two 1-cycle units | Can't happen: only one instruction issues per cycle |
| A 1-cycle and a slower unit | The slower one reserved the bus; the other waits in the issue queue |
| A load and the MDU | The load goes first. The MDU keeps its result in its own registers, stays busy, and reserves again for the next cycle |

So results never collide, and the bus is only a multiplexer.

## Tests to have

- A divide finishing while ALU instructions are waiting: no two results in one
  cycle, nothing lost.
- A divide and a load finishing in the same cycle: the load first, then the
  divide.
- A flush during a divide: no result appears afterwards.
