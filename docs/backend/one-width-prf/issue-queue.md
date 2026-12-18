# one-width-prf: issue queue

**Status:** ✅ implemented and tested; some refinements come with the LSU and
CSR unit ([later](#later)) ·
**Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core) ·
**Module:** `PrfIssueQueue` ([source](../../../src/core/backend/one-width-prf/PrfIssueQueue.sv),
[test](../../../tb/core/tb_PrfIssueQueue.sv))

Four slots where instructions wait until both sources are ready. Each cycle the
oldest ready one leaves for its unit
([why one per cycle](physical-register-file.md#why-2-read-ports)).

## Interface

| Group | Signal | Dir | Meaning |
|---|---|---|---|
| Dispatcher | `issue_entry` | in | The new instruction: `unit`, `ps1`, `ready1`, `ps2`, `ready2`, `pd`, `rob_idx` |
| | `issue_valid` | in | Store it. Wired to `pop0`, except for instructions that need no unit (`unit = NONE`): nothing would ever take them out |
| | `issue_full` | out | All four slots used |
| [Result bus](result-bus.md) | `wb_valid`, `wb_pd` | in | Register being written this cycle |
| ROB | `rob_head` | in | Oldest instruction in flight, to work out ages |
| | `flush` | in | Drop everything |
| Units | `unit_ready` [7:0] | in | This unit can take an instruction this cycle. One bit per unit number (`execution_units_e`) |
| Execute | `execute_ready` | out | An instruction issues this cycle |
| | `execute_payload` | out | That instruction, in the same struct: `ps1`/`ps2` go to the [PRF](physical-register-file.md), `rob_idx` to the [payload RAM](payload-ram.md), and `unit`, `pd`, `rob_idx` to the [execute register](execute-register.md) |

## Arrays

All flip-flops, 108 in total: every slot is looked at every cycle, which block
RAM can't do.

| Array | Size | Meaning |
|---|---|---|
| `free` | 4 | Slot is empty |
| `kwewe_ready1`, `kwewe_ready2` | 4 each | The source's value is in the PRF |
| `kwewe_ps1`, `kwewe_ps2` | 4 × 6 each | Source registers |
| `kwewe_pd` | 4 × 6 | Destination (p0 = none) |
| `kwewe_rob` | 4 × 3 | ROB index: the instruction's age |
| `kwewe_unit` | 4 × 3 | Unit that runs it |

One array per field, not an array of structs: Yosys accepts the struct version
but builds a broken circuit from it (8 flip-flops instead of 108), with only
warnings.

## What each event does

| Event | Effect at the rising edge |
|---|---|
| **Insert** (`issue_valid`) | Stored in any free slot, `free[slot] ← 0` |
| **Wake-up** (`wb_valid`) | Sources equal to `wb_pd` become ready, in used slots only |
| **Issue** (`execute_ready`) | `free[to_execute] ← 1` |
| **Flush, reset** | All slots free |

### How it works

- **Any slot, not a circular buffer:** instructions leave out of order, so
  holes appear in the middle.
- **A slot can issue** when both sources are ready and so is its unit:
  `ready1 && ready2 && unit_ready[unit]`. If the unit isn't, the instruction stays
  and a younger one for another unit can go. Why a unit isn't ready is its own
  business ([result bus](result-bus.md#two-results-in-one-cycle)).
- **Oldest first:** among those slots, the smallest `rob_idx - rob_head`
  wins. The subtraction handles the wrap: with the head at 6, index 7 (age 1) is
  older than index 0 (age 2).
- **The outputs are combinational**, because the PRF and payload RAM read on the
  rising edge that ends the same cycle. A woken instruction issues the cycle after
  the write-back.
- **`execute_payload` reuses the dispatcher's struct.** Its ready bits are
  always 1 and nobody reads them, so they cost no logic.
- **Wake-up skips free slots.** They still hold an old `ps1`, which could
  otherwise mark an instruction being stored there as ready.

## Why one queue

One queue for every unit needs fewer slots and comparators than one station per
unit, and fits issuing one instruction per cycle.

## Tests

`make test MODULE=PrfIssueQueue WAVES=0`: directed cases for every event above,
then 50,000 random cycles in which the testbench plays the dispatcher, the units
and the ROB. The synthesized gates pass the same test.
`MODULE=PrfIssueQueueBasic` is a small test of storing and issuing only.

## Later

- **CSR instructions** issue only when they are the oldest in the ROB
  ([CSR unit](execution-units/csr-unit.md)).
- **`hold_issue`:** issue nothing while the ROB uses the payload RAM's read port
  ([ports](payload-ram.md#ports)).
- **One more field:** the load/store queue index.
