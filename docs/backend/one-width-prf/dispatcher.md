# one-width-prf: dispatcher (rename)

**Status:** ✅ implemented and tested for phase 2, flush included; the LSU
fields come in phase 4 ·
**Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core) ·
**Module:** `PrfDispatcher` ([source](../../../src/core/backend/one-width-prf/PrfDispatcher.sv),
[test](../../../tb/core/tb_PrfDispatcher.sv))

Takes one instruction per cycle from the Instruction Buffer, replaces its
registers with physical ones, and sends it to the issue queue, the ROB and the
payload RAM.

`xN` is an architectural register (`x0`–`x31`, what the program names); `pN` is
a physical register (`p0`–`p39`, a slot in the [PRF](physical-register-file.md)).

## Interface

| Group | Signal | Dir | Meaning |
|---|---|---|---|
| Front end | `entry0`, `count` | in | Oldest buffered instruction, and how many are buffered |
| | `pop0` | out | Instruction taken this cycle |
| Issue queue | `issue_entry` | out | `unit`, `ps1`, `ready1`, `ps2`, `ready2`, `pd` (p0 = no destination), `rob_idx` |
| | `issue_full` | in | No room, don't pop |
| ROB | `rob_entry` | out | `rd`, `pd`, `old_pd`, `write` |
| | `rob_push` | out | Store `rob_entry`: the same as `pop0` |
| | `rob_idx` | in | ROB tail: the entry this instruction gets |
| | `rob_full` | in | No room, don't pop |
| Payload RAM | `wdata`, `we` | out | `entry0` unchanged, and `pop0` |
| [Result bus](result-bus.md) | `wb_valid`, `wb_pd` | in | Physical register being written this cycle |
| Commit | `commit`, `commit_entry` | in | The `rob_entry` of the instruction retiring this cycle |
| Flush | `flush` | in | From the ROB: drop everything not committed |

Types are in `cpu_pkg`: `prf_issue_entry_t`, `prf_rob_entry_t`,
`instruction_entry_t`. Still to add: `is_store` and the trap fields for the ROB
(phases 4–5), and the LSU signals (phase 4).

## Arrays

| Array | Size | Stored in | Meaning |
|---|---|---|---|
| `rat_rs1`, `rat_rs2`, `rat_rd` | 32 × 6 | block RAM | **Speculative RAT:** newest `xN → pN`, uncommitted instructions included |
| `commited_rat_rs1`, `_rs2`, `_rd` | 32 × 6 | block RAM | **Committed RAT:** `xN → pN` as of the last commit |
| `spec_bit` | 32 | flip-flops | `xN` was renamed since the last flush: its speculative row is valid |
| `old_pd_valid` | 32 | flip-flops | `xN` was committed since reset: its committed row is valid |
| `free` | 40 | flip-flops | `pN` can be handed out |
| `commited_free` | 40 | flip-flops | `free` as of the last commit |
| `busy` | 40 | flip-flops | `pN`'s value isn't written yet |

Each RAT is three identical copies, because a block RAM has one read port and
an instruction needs three lookups (`rs1`, `rs2`, and `rd` for `old_pd`).

### Lookup

```
spec_bit[r]      → speculative RAT row
old_pd_valid[r]  → committed RAT row
neither          → pr   (the reset mapping, xN → pN)
```

The flags exist because block RAM can't be cleared or copied in one cycle.
Clearing a flag makes a whole row stop counting, so leftover rows are harmless.

## What each event does

| Event | RATs and flags | Free lists | `busy` |
|---|---|---|---|
| **Dispatch** (`pop0`, if it writes `rd`) | speculative `[rd] ← pd`, `spec_bit[rd] ← 1` | `free[pd] ← 0` | `[pd] ← 1` |
| **Write-back** (`wb_valid`) | – | – | `[wb_pd] ← 0` |
| **Commit** (`commit`, if `write`) | committed `[rd] ← pd`, `old_pd_valid[rd] ← 1` | `old_pd` freed in both; `commited_free[pd] ← 0` | – |
| **Flush** (`flush`) | `spec_bit ← 0` | `free ← commited_free` | all 0 |
| **Reset** (`rst`) | `spec_bit ← 0`, `old_pd_valid ← 0` | both ← p32–p39 free | all 0 |

Each takes one clock edge, and several can happen on the same one.

### Dispatch

The RATs are the only block RAMs here that read on the falling edge. The mapping is
needed in the **same** cycle as `entry0`, to build the issue-queue and ROB entries.
A rising-edge read would deliver it a cycle later, which needs an extra rename
stage and bypasses between dependent instructions.

- **First half of the cycle:** decode `entry0`; the RATs are read on the falling
  edge.
- **Second half:** pick the mappings, check `busy`, take the highest free
  register as `pd`, decide `pop0`.
- **Rising edge:** the updates above. The next instruction's falling-edge read
  already sees them, so dependent instructions need no bypass.

`pop0` is 1 when there is an instruction, the issue queue and ROB have room,
there is no flush, and a register is free if the instruction writes one. Stores,
branches and writes to `x0` need no register.

A source is ready if it isn't busy **or** is being written back this very cycle.
Without the second check the instruction would miss the broadcast and wait
forever.

### At commit

`old_pd` is the register `rd` lived in before this instruction. Once the
instruction commits, every older reader is done and every younger one uses
`pd`, so `old_pd` can be reused.

Commit does not clear `spec_bit[rd]`: a younger instruction may have renamed
`rd` again, and the speculative row holds that newer mapping.

### On a flush

With `spec_bit` cleared, every lookup falls back to the committed RAT. An
instruction can commit in the same cycle as the flush (a mispredicted `jal`),
and it counts as committed:

- its RAT write lands on the same edge, so the next lookup sees it;
- its `old_pd` and `pd` are applied on top of the copied free list.

Clearing `busy` is safe: committed registers are already written, and the rest
are free again. See [recovery](recovery.md) for the whole flush.

## Tests

`make test MODULE=PrfDispatcher WAVES=0`: directed cases for every event above,
then 20,000 random cycles against a model. The testbench plays the ROB and
drives the decoder's outputs with `force`. Not tested yet: skipping the wait on
a source the instruction doesn't use, which needs `uses_rs1`/`uses_rs2` from the
decoder.

## Later: free list as a FIFO

To save LUTs, the free list could be a circular FIFO of register numbers:
dispatch pops the head, commit pushes `old_pd` at the tail, and a second,
committed head moves at commit. A flush is then just `head ← committed_head`.
