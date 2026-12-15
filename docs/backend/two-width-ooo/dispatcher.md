# Dispatcher

**Status:** future · **Roadmap:** [phase 1](roadmap.md#phase-1-minimal-core) (1-wide),
[phase 4](roadmap.md#phase-4-two-wide) (2-wide)

Takes instructions from the front end, in program order, and sends them into
the out-of-order back end. For each one it decodes the instruction with the
shared [Decoder](../../shared/decoder.md), finds its operands, gives it a ROB
entry, and puts it in its unit's reservation station. Start with
**1 instruction per cycle** ([why](#dispatch-width)).

## Interface (proposed)

| Group | Signals | Dir | Notes |
|---|---|---|---|
| Front end | `entry0/1_instruction`, `entry0/1_address`, `entry0/1_pred_*`, `entry_count` | in | |
| | `pop0`, `pop1` | out | [Pop contract](../../conventions.md#handshakes) |
| Register File | `srcA`–`srcD` | out | rs1/rs2 of entry0 and entry1 |
| | `outputA`–`outputD` | in | Committed values |
| RAT | 2 read ports per instruction: `rs` → `busy`, `tag` | out/in | Combinational read |
| | `set_valid`, `set_rd`, `set_tag` per instruction | out | Mark `rd` as waiting for the new tag |
| ROB | `alloc_valid`, `alloc_pc`, `alloc_rd`, `alloc_kind`, `alloc_exception`, `alloc_cause` | out | |
| | `alloc_tag`, `rob_free` (free entries) | in | Tag the new instruction gets |
| | 2 lookup ports per instruction: `tag` → `done`, `value` | out/in | For operands already computed but not committed |
| Reservation stations / LSU queue | `insert_valid`, micro-op ([format](conventions.md#micro-op)) per station | out | |
| | `full` (or free count) per station | in | |
| CDB | packets | in | Same-cycle capture, see step 3 below |
| Flush | `flush` | in | Dispatch nothing in this cycle |

## How it works

For entry 0 (and then entry 1, once 2-wide):

1. **Decode** with the [Decoder](../../shared/decoder.md), and map its unit
   class to a station: `ALU` → SIU0 or SIU1, `MDU` → SIU1, `BRU` → Branch,
   `LSU` → LSU queue, `CSR` → Control.
2. **Check resources:** a free ROB entry, and room in the target reservation
   station (or LSU queue). If an instruction can't go, it and everything after
   it wait: if entry 0 can't go, nothing goes.
3. **Find each source operand** that the instruction uses
   ([which sources](../../shared/decoder.md#which-sources-an-instruction-reads)):
   1. RAT says **not busy** → the Register File value, `ready = 1`.
   2. Busy, and the ROB entry for that tag is **done** → the value from the
      ROB, `ready = 1`.
   3. Busy, and the tag is **on the CDB this cycle** → the CDB value,
      `ready = 1`. Without this check the result goes past while the
      instruction is still being inserted, and the entry waits forever (a
      *missed wake-up*).
   4. Otherwise → `ready = 0` with the producer's tag.
   5. *2-wide only:* if entry 1 reads entry 0's `rd`, it must use entry 0's
      **new** tag, not the RAT's old answer.
   6. Unused sources are sent as `ready = 1`, so they never cause a wait.
4. **Allocate:** write the ROB entry (`pc`, `rd`, kind), update the RAT
   (`rd` → new tag, unless `rd = x0`), and insert the micro-op into the
   station. Instructions that need no unit
   ([list](../../shared/decoder.md#instructions-that-need-no-unit)) get a ROB
   entry already marked done, and nothing else.
5. **Pop** what was dispatched.

All of this can happen in one cycle in a first version. A pipeline register
between decode and dispatch can be added later if timing on an FPGA needs it.

## Dispatch width

Start **1-wide**, to bring up the out-of-order machinery with the fewest
special cases, and widen to 2 in [phase 4](roadmap.md#phase-4-two-wide).
2-wide adds: a dependency check between the two instructions of a pair, two
ROB allocations and RAT updates per cycle, and the "entry 1 can't go" case.

## Tests to have

- Dispatch with dependent instructions: an operand comes from each of the four
  places (register file, ROB, same-cycle CDB, tag).
- Back-pressure: ROB full, station full, buffer empty. Nothing is popped that
  wasn't dispatched.
- 2-wide: entry 1 depends on entry 0; entry 1 can't go while entry 0 can.
