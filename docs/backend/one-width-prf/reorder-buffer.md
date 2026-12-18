# one-width-prf: reorder buffer

**Status:** ✅ implemented and tested for phase 2, flush included; stores and
traps come in phases 4–5 ([later](#later)) ·
**Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core) ·
**Module:** `PrfReorderBuffer` ([source](../../../src/core/backend/one-width-prf/PrfReorderBuffer.sv),
[test](../../../tb/core/tb_PrfReorderBuffer.sv))

Keeps the instructions in flight in program order, 8 at most. They finish in
any order, but leave (commit) from the oldest, one per cycle. It holds **no
values and no addresses**: results are in the [PRF](physical-register-file.md),
the `pc` is in the [payload RAM](payload-ram.md), and a mispredict's target is in
the [BRU](execution-units/bru.md#redirect-register).

## Interface

| Group | Signal | Dir | Meaning |
|---|---|---|---|
| Dispatcher | `rob_push`, `rob_entry` | in | Store this instruction: `rd`, `pd`, `old_pd`, `write`. `rob_push` is the dispatcher's `pop0` |
| | `rob_idx` | out | The tail: the entry a new instruction gets |
| | `rob_full` | out | All 8 entries used, don't push |
| [Result bus](result-bus.md) | `wb_done`, `wb_rob_idx` | in | This instruction finished. `wb_done` is the bus's `wb_valid` |
| | `wb_flush` | in | It must flush when it commits. Any unit can raise it; tied to 0 until the BRU exists |
| Commit | `commit`, `commit_entry` | out | The head retires this cycle, and its `rob_entry` |
| | `flush` | out | The head retires and flushes: drop everything in flight, restart fetch |
| Issue queue | `rob_head` | out | Oldest instruction in flight, to work out ages |

## Arrays

<a id="entry"></a>

| Array | Size | Stored in | Meaning |
|---|---|---|---|
| `rob` | 8 × 18 | block RAM | Each instruction's `rob_entry` |
| `ready` | 8 | flip-flops | It finished |
| `flush_bit` | 8 | flip-flops | It must flush when it commits |
| `head`, `tail` | 3 each | flip-flops | Oldest entry, and next free one |
| `count` | 4 | flip-flops | Entries in use. `head == tail` alone could mean empty or full |

`rob` is a plain vector, not an array of structs: the struct version passes
simulation, but Yosys builds a broken circuit from it.

## What each event does

| Event | Effect at the rising edge |
|---|---|
| **Push** (`rob_push`) | `rob[tail] ← rob_entry`, `ready[tail] ← 0`, `tail + 1` |
| **Write-back** (`wb_done`) | `ready[wb_rob_idx] ← 1`; with `wb_flush`, its `flush_bit ← 1` too |
| **Commit** (head is `ready`) | `head + 1` |
| **Flush, reset** | Empty: pointers, `count`, `ready` and `flush_bit` all 0 |

### How it works

- **`commit`, `commit_entry` and `flush` are combinational.** They describe the
  head during the cycle it retires, so the dispatcher updates its committed
  copies on the same edge that moves the head.
- **The flush waits for commit.** A mispredict only sets `flush_bit`. When that
  instruction is the head, everything else in the ROB is younger, so emptying
  all of it is right ([recovery](recovery.md)). The instruction itself commits
  normally.
- **The ROB says when, the BRU says where.** On `flush`, fetch restarts at the
  address the BRU [saved](execution-units/bru.md#redirect-register). This keeps anything
  specific to one unit out of the ROB.

### Indexes and age

`rob_idx` names an instruction everywhere in the back end, and is its payload
RAM row. Indexes wrap, so a smaller one isn't always older. Compare distances
from the head instead: `age = rob_idx - rob_head` in 3 bits, smaller = older.

## Cost

117 LUTs, 45 flip-flops and 2 block RAMs.

## Tests

`make test MODULE=PrfReorderBuffer WAVES=0`: directed cases for every event
above, then 50,000 random cycles against a model. The synthesized gates pass
the same test.

## Later

- **Instructions with no unit** (`unit = NONE`): nothing reports them finished,
  so they would block the head forever. They need an "already done" bit in
  `rob_entry` that sets `ready` at push.
- **Stores (phase 4):** an `is_store` bit in `rob_entry`; committing one raises
  `store_commit`, and the LSU writes memory.
- **Traps and system instructions (phase 5):** a 4-bit `code` beside each
  `flush_bit`, set by `wb_code` or at push.

### Flush codes

| `code` | Meaning | Set by | At the head |
|---|---|---|---|
| 0–11 | An exception; `code` is its `mcause` ([codes](../../control-flow.md#exception-codes)) | Decoder, BRU, LSU, CSR unit | Don't commit it. Flush, go to `mtvec` ([traps](recovery.md#traps)) |
| 13 | `fence.i` | Decoder | Commit, flush, go to `pc + 4` |
| 14 | `mret` | Decoder | Commit, flush, go to `mepc` |
| 15 | Mispredict | BRU | Commit, flush, go to the BRU's address |

Codes 12–15 are page faults in the spec, which this core never raises, so they
are free to reuse. A small multiplexer outside the ROB picks the address from
the code.

Exceptions and `fence.i` need the head's `pc`. Reading it takes the payload
RAM's only read port for one cycle, so the ROB raises `hold_issue` to the issue
queue ([ports](payload-ram.md#ports)).
