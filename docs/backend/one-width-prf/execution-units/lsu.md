# one-width-prf: load-store unit

**Status:** ⬜ planned · **Roadmap:** [phase 4](../roadmap.md#phase-4-loads-and-stores)
· **Module:** `PrfLsu`

Executes loads and stores. Byte lanes, alignment and fault codes are shared by
every back end ([loads and stores](../../../shared/functional-units.md#loads-and-stores)).

One rule above all: **stores write memory only at commit**, because a flush can
undo anything except a write to memory.

## Interface

The [shared signals](README.md#interface-every-unit-shares), plus:

| Signal | Dir | From / to | Meaning |
|---|---|---|---|
| allocate, `lsq_full` | in / out | Dispatcher | Take a queue entry at rename; no room, don't dispatch |
| `store_commit` | in | ROB | The store at the head may write memory |
| `rob_head` | in | ROB | Oldest instruction, for MMIO loads |
| `addr`, `we`, `wstrb`, `wdata`, `rdata` | out / in | [Memory Mapper](../../../shared/memory-system.md#memory-ports) | The data port |

## Two parts

1. **Address generation**, through the normal issue path. A load or store
   waits in the [issue queue](../issue-queue.md) like any instruction. When it
   issues, its base (`rs1`) and, for a store, its data (`rs2`) are read from
   the PRF, and the LSU computes `addr = base + imm`, checks alignment and asks
   the [Memory Mapper](../../../shared/memory-system.md#memory-mapper) whether the
   address exists. The result goes into the instruction's load/store-queue
   entry.
2. **The load/store queue** (`LSQ_SIZE = 4`), allocated in program order at
   rename, decides when memory is touched.

| Field | Meaning |
|---|---|
| `valid`, `rob_idx` | Entry in use; the instruction |
| `is_store`, `size`, `unsigned` | From the Decoder |
| `addr_valid`, `addr` | Filled by address generation |
| `data` | Store data |
| `pd` | Load destination |
| `fault`, `cause` | Misaligned or unmapped |
| `is_mmio` | The address is I/O |

## Immediates

| Format | Used by | `instr[6:0]` | `imm` |
|---|---|---|---|
| I | Loads | `0000011` | `{{20{instr[31]}}, instr[31:20]}` |
| S | Stores | `0100011` | `{{20{instr[31]}}, instr[31:25], instr[11:7]}` |

## How it works

- **Stores:** once the address is known, send a result-bus packet (no `pd`;
  with the fault if there is one). The ROB can now commit it. When the ROB
  pulses `store_commit`, the store at the head of the queue writes memory and
  leaves. Stores commit in order and the queue is in order, so the head store
  is always the one committing.
- **Loads:** a load runs only when it is at the **head of the queue** (every
  older store has written memory). Its data goes out as soon as it comes back,
  because the LSU has priority on the [result bus](../result-bus.md): it sends the
  extended value to `pd`.
- **MMIO loads** can have side effects, so they also wait until the load is
  the oldest instruction (`rob_idx == rob_head`).
- **Faults** are reported through the result bus when the address is
  generated; the instruction never touches memory.
- **Flush:** empty the queue and cancel a load in progress. No committed store
  is lost, because it has already written memory.

Later, faster loads: passing older stores whose addresses are known and
different, then store-to-load forwarding.

## Tests to have

- Positive and negative offsets, for loads and for stores.
- Every size and offset against a byte-array model.
- A load after a store to the same address returns the new data.
- A store on a mispredicted path never reaches memory.
- A misaligned or unmapped access traps and doesn't write.
