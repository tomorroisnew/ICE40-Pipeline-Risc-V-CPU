# Load/Store Unit (LSU)

**Status:** future · **Roadmap:** [phase 3](roadmap.md#phase-3-loads-and-stores)

Executes `lb lh lw lbu lhu` and `sb sh sw`. Memory is the one thing a wrong-path
instruction could change that a flush can't undo, so the LSU follows one rule
above all: **stores write memory only at commit.**

## Load/store queue

Memory operations wait in an **in-order queue** (`LSQ_SIZE` entries),
allocated at dispatch in program order. It replaces the reservation station
for this unit.

| Field | Meaning |
|---|---|
| `valid`, `tag` | Entry in use; ROB tag |
| `is_store`, `size` (byte/half/word), `unsigned` | From decode |
| `base` (operand), `imm` | Address = `base + imm` once `base` is ready |
| `addr_valid`, `addr` | Address computed |
| `data` (operand) | Store data (`rs2`), waits on the CDB like any operand |
| `done` | Load result broadcast, or store reported ready to commit |

## How it works

1. **Address:** when `base` is ready, compute `addr = base + imm`, check
   alignment, and ask the [Memory Mapper](../../shared/memory-system.md#memory-mapper)
   whether the address exists. Report faults now, not when memory is written:
   the ROB has to see the exception before it commits the instruction.
2. **Stores:** when the address and data are both known (or it faults), send a
   CDB packet with no value. The ROB can now commit it.
3. **Store commit:** when the ROB pulses `store_commit`, the store at the head
   of the queue writes memory and leaves the queue. (Stores commit in order and
   the queue is in order, so the head store is always the one committing.)
4. **Loads:** when allowed (rules below), read memory, then sign- or
   zero-extend and broadcast on the CDB.
5. **Flush:** empty the queue and cancel a load in progress. Nothing committed
   is lost, because a committed store has already written memory.

## When may a load run?

Each level is correct; later ones are faster:

1. **Start here:** a load runs only when it is at the **head of the queue**.
   Every older memory operation is then finished, and every older store has
   written memory.
2. **Later:** a load may pass older stores whose addresses are all known and
   don't overlap its own.
3. **Later:** *store-to-load forwarding*: if the youngest older store to the
   same address has its data, return that data without reading memory.

**Memory-mapped I/O loads** (reading a UART, for example) can have side
effects, so they must never run on a wrong path. Run them only when the load is
the oldest instruction (`tag == rob_head`).

## Byte lanes, alignment and faults

Shared by every back end: see [loads and stores](../../shared/functional-units.md#loads-and-stores).

## Tests to have

- Every size and offset for loads and stores, against a byte-array model.
- A load after a store to the same address returns the new data.
- A store on a mispredicted path never reaches memory.
- Misaligned and unmapped accesses trap, and the faulting store doesn't write.
