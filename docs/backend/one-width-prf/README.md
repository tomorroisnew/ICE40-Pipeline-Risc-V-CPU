# Back end: one-width-prf

**Status:** planned, the first back end to build ([why](../README.md#why-one-width-prf-first))
· **Module prefix:** `Prf` · **Top level:** `CorePrf` (`FrontEnd` + `PrfBackEnd`)
· **Goal:** fit the iCE40 UP5K

An out-of-order back end that renames registers onto a **physical register
file (PRF)**. It handles one instruction per cycle at each end: one renamed and
dispatched, one issued, one committed. Instructions still execute out of order
between those points.

## The idea

In a Tomasulo design, a value can sit in three places: the ROB (finished, not
committed), the reservation stations (captured operands) and the register file
(committed). The first two are flip-flops, which is where most logic cells go.

With a PRF there is **one array that holds every value**, committed or not, in
block RAM. Architectural registers (`x0`–`x31`) become names that point into it:

- **40 physical registers**, `p0`–`p39`: 32 for the committed state plus one
  per ROB entry (8).
- The **RAT** (register alias table) maps each architectural register to the
  physical register holding its newest value, e.g. `x5 → p17`.
- The **free list** holds the physical registers not in use. At reset,
  `x0`–`x31` map to `p0`–`p31`, and `p32`–`p39` are free.
- **`x0` always maps to `p0`**, which always reads 0 and is never renamed.
- The ROB and the issue queue hold only **small numbers** (register numbers,
  ROB indexes, a few decode bits), never values. The wide fields that are
  written once and read once (the instruction bits, `pc`) go to a block-RAM
  [payload RAM](payload-ram.md) instead.

**Why:** values stop being copied into the ROB and the reservation stations,
which saves most of the flip-flops a Tomasulo design needs. Commit no longer
copies values either; it only updates a mapping. 40 = 32 + one per ROB entry,
so the free list can only run out when the ROB is full of instructions that
write a register.

## Main choices

| Choice | Why | Details |
|---|---|---|
| Physical register file, 40 registers | Values in block RAM, not flip-flops | [above](#the-idea), [PRF](physical-register-file.md) |
| One instruction issued per cycle, across all units | The PRF needs only 2 read ports (4 block RAMs) | [PRF](physical-register-file.md#why-2-read-ports) |
| One shared issue queue | Fewer entries and comparators than one station per unit | [issue queue](issue-queue.md#why-one-queue) |
| Units: ALU, MDU, BRU, CSR unit, LSU, sharing one result bus | One PRF write port | [result bus](result-bus.md) |
| Recovery at commit, from a committed RAT | No per-branch snapshots, no partial flushes | [recovery](recovery.md#why-at-commit) |
| Payload RAM for the instruction, `pc`, `pred_taken` | About 380 flip-flops moved into 4 block RAMs | [payload RAM](payload-ram.md#why-a-payload-ram) |
| Raw instruction bits instead of a decoded `imm` and `op` | Units read `funct3`/`funct7` and build the immediate from the bits, instead of a 32-bit `imm` per entry | [immediate generator](execution-units/immediate-generator.md) |
| ROB holds only metadata, no values or addresses | 20 bits per entry, 18 of them in block RAM | [reorder buffer](reorder-buffer.md#entry) |
| Only the predicted direction stored | 32 bits less per payload entry | [payload RAM](payload-ram.md#predicted-direction) |
| One redirect register instead of a target per ROB entry | 7 × 32 flip-flops less; it sits in the BRU, so the ROB knows nothing about branches | [BRU](execution-units/bru.md#redirect-register) |
| No operand bypass at first | Simpler; dependent chains run at 1 per 2 cycles | [timing](execution-units/README.md#timing) |

## Block diagram

![Block diagram: the front end feeds the dispatcher, which fills the issue queue, the payload RAM and the ROB. The issue queue reads the PRF and payload RAM for the units, their results go on the result bus, and the ROB commits in order.](block-diagram.svg)

Each shaded or white band is one stage of the pipeline, with the cycles for a
simple `add` that never has to wait
([cycle by cycle](#one-instruction-cycle-by-cycle)). At the rising edge that ends a
cycle, its results are stored for the next one:

| Cycle | Stage | Stored at the edge that ends it |
|---|---|---|
| 1–2 | Fetch | The instruction, in the Instruction Buffer |
| 3 | Rename / dispatch | Its entries in the issue queue, ROB and payload RAM; the new RAT mapping |
| 4 | Issue / read | The PRF and payload RAM outputs, and the execute register |
| 5 | Execute + write-back | The value in the PRF, `ready` in the ROB, the wake-up in the issue queue |
| 6 | Commit | The committed RAT; the ROB head moves on |

The ROB is under all of them because an instruction sits in it from the end of
cycle 3 until it commits.

- **Black** is an instruction's way through: left to right, then down to the ROB.
- **Blue** is write-back: the result bus writes the PRF, wakes up the issue queue
  and clears the dispatcher's busy bit.
- **Red** is commit and recovery. The ROB tells the front end **when** to restart,
  and the BRU tells it **where**. A flush also empties the issue queue and cancels
  the units.

Green boxes are implemented and tested, yellow partly, dashed grey planned. The
drawing is a hand-written SVG ([block-diagram.svg](block-diagram.svg)): change a
box's `class` to `done` when its module is finished.

The handshakes are left out of the diagram to keep it readable:

| Signal | From → to | What it does |
|---|---|---|
| `count`, `pop0` | Instruction Buffer ↔ dispatcher | How many instructions are waiting; the dispatcher takes `entry0` |
| `issue_valid` | Dispatcher → issue queue | Store `issue_entry`: `pop0`, unless the instruction needs no unit |
| `issue_full` | Issue queue → dispatcher | No free entry: stall dispatch |
| `unit_ready` | Units → issue queue | One bit per unit: it can take an instruction this cycle |
| `taken` | Result bus → units | One bit per unit: its result went out |
| `execute_ready`, `execute_payload` | Issue queue → PRF, payload RAM, execute register | The instruction issuing this cycle |
| `unit_valid` | Execute register → units | One bit per unit: the instruction that issued last cycle is for it |
| `rob_head` | ROB → issue queue | Oldest instruction in flight, for picking the oldest ready one |
| `rob_push`, `rob_entry` | Dispatcher → ROB | Store the new instruction at the tail: `pop0`, with its `rd`, `pd`, `old_pd`, `write` |
| `rob_full` | ROB → dispatcher | No free entry: stall dispatch |
| `rob_idx` (tail) | ROB → issue queue, payload RAM | The new instruction's ROB entry; also its payload RAM row |
| `wb_done` (their port: `wb_valid`), `wb_pd` | Result bus → dispatcher, issue queue | Clear `pd`'s busy bit; wake up the entries waiting on it |
| `commit`, `commit_entry` | ROB → dispatcher | The retiring instruction's `rd`, `pd`, `old_pd`, `write` (what dispatch sent as `rob_entry`): free `old_pd`; update the committed RAT and free list |
| `flush` | ROB → everyone | The head retires and everything younger is wrong: empty it all. To the front end it is `redirect_valid` |
| `redirect_pc` | BRU → front end | Where fetch restarts on `flush` (phase 5 adds the trap addresses) |

## Pipeline

| Stage | What happens | Page |
|---|---|---|
| **Rename / dispatch** | Decode `entry0`. Write its instruction bits and `pc` into the payload RAM. Look up the sources' physical registers in the RAT, and whether they're ready in the busy table. If it writes `rd`, take a free physical register and point `rd` at it. Allocate a ROB entry and an issue-queue entry (plus a load/store-queue entry for memory operations). Pop. | [dispatcher](dispatcher.md) |
| **Issue** | The oldest issue-queue entry whose sources are ready, and whose unit can take it, is selected. Its sources are read from the PRF, and its instruction bits and `pc` from the payload RAM. | [issue queue](issue-queue.md), [payload RAM](payload-ram.md) |
| **Execute** | The unit builds its immediate from the instruction, if it uses one, and computes. ALU, BRU and CSR take 1 cycle; the MDU and loads take longer. | [execution units](execution-units/README.md) |
| **Write-back** | One result per cycle on the result bus: the value is written to the PRF, the destination is marked ready, waiting entries wake up, and the ROB entry is marked done. | [result bus](result-bus.md) |
| **Commit** | The oldest finished instruction retires: the committed RAT is updated and the register `rd` used to point to is freed. Stores write memory, and traps and mispredicts flush. | [reorder buffer](reorder-buffer.md), [recovery](recovery.md) |

### One instruction, cycle by cycle

The fastest path for an `add` whose sources are already ready, from the front
end's two stages to commit:

| Cycle | Stage | Where it is | What happens |
|---|---|---|---|
| 1 | IF1 | [Fetcher](../../frontend/instruction-fetcher.md) | `pc` goes to the instruction memory |
| 2 | IF2 | Fetcher, [predictor](../../frontend/branch-predictor.md) | The 64-bit block arrives; the instruction and its prediction are pushed into the [buffer](../../frontend/instruction-buffer.md) at the end of the cycle |
| 3 | Rename / dispatch | `entry0` of the buffer | Decoded; `ps1`/`ps2` looked up in the RAT, a free `pd` taken for `rd`; ROB, issue-queue and payload-RAM entries written; popped |
| 4 | Issue | Issue queue | Selected (sources ready, ALU free); `ps1`/`ps2` sent to the PRF as read addresses |
| 5 | Execute + write-back | ALU, result bus | Operands arrive, the ALU computes; the result is written to the PRF, `pd` marked ready, waiting instructions woken, the ROB entry marked done |
| 6 | Commit | ROB head | Retires: the committed RAT now points `rd` at `pd`, and the register `rd` pointed to before is freed |

Waiting stretches this: in the buffer when rename is blocked (ROB, issue queue
or free list full), in the issue queue until the sources are ready, and in the
ROB until every older instruction has committed. A dependent instruction can
issue in cycle 6 at the earliest, the cycle after the write-back
([timing](execution-units/README.md#timing)).

Three points that are easy to mix up:

- **No register is read at rename.** Rename only finds out *which* physical
  registers hold the sources. The values are read at issue, once they exist.
- **The ROB is not a stage.** It is a queue that every instruction sits in
  from rename to commit, so they retire in program order whatever order they
  execute in.
- **Write-back and commit are different.** Write-back puts the value in the
  PRF as soon as the unit finishes, out of order, so dependent instructions can
  use it. Commit writes no register: it makes the result architectural by
  updating the committed RAT. Stores are the exception: memory can't be undone,
  so a store writes memory only at commit.

## Parameters

| Parameter | Value | Meaning |
|---|---|---|
| `ROB_SIZE` | 8 | ROB entries. A power of 2, so ages wrap simply ([ages](reorder-buffer.md#indexes-and-age)). |
| `ROB_W` | 3 | `$clog2(ROB_SIZE)`: width of a ROB index |
| `NUM_PREGS` | 40 | `32 + ROB_SIZE` physical registers |
| `PREG_W` | 6 | Width of a physical register number |
| `IQ_SIZE` | 4 | Issue-queue entries |
| `LSQ_SIZE` | 4 | Load/store-queue entries |

Two kinds of identifiers travel through this back end:

- a **ROB index** (`rob_idx`) names an *instruction*: its place in program
  order. Every instruction has one.
- a **physical register** (`pd`, `ps1`, `ps2`) names a *value*. Only
  instructions that write a register have a `pd`.

## Pages

| Page | What it covers |
|---|---|
| [roadmap.md](roadmap.md) | Build order, phases 2–6 |
| [dispatcher.md](dispatcher.md) | `PrfDispatcher`: RAT, committed RAT, free list, busy table; the rename/dispatch stage |
| [physical-register-file.md](physical-register-file.md) | The 40-entry register file |
| [reorder-buffer.md](reorder-buffer.md) | In-flight instructions in order; commit |
| [issue-queue.md](issue-queue.md) | Waiting for operands; wake-up and select |
| [payload-ram.md](payload-ram.md) | Instruction bits, `pc` and prediction in block RAM |
| [execute-register.md](execute-register.md) | The border between issue and execute: `unit`, `pd`, `rob_idx` |
| [execution-units/](execution-units/README.md) | What the units share, then one page each: [ALU](execution-units/alu.md), [BRU](execution-units/bru.md), [LSU](execution-units/lsu.md), [CSR unit](execution-units/csr-unit.md), [MDU](execution-units/mdu.md), [immediate generator](execution-units/immediate-generator.md) |
| [result-bus.md](result-bus.md) | Write-back: what it carries, who listens, how units share it |
| [recovery.md](recovery.md) | Flush, mispredicts and traps |

It also uses the shared [Decoder](../../shared/decoder.md),
[functional units](../../shared/functional-units.md) and
[memory system](../../shared/memory-system.md).

## Budget

Rough estimates (±50%) in iCE40 logic cells, each a LUT4 plus a flip-flop:

| Block | Logic cells |
|---|---:|
| Front end (measured: fetcher + circular [buffer](../../frontend/instruction-buffer.md#cost)) | ~1,050 |
| Dispatcher (measured): decoder, `spec_bit`/`old_pd_valid`, free lists, busy table, flush | ~860, plus 6 block RAMs (both RATs) |
| ROB (measured) | ~117, plus 2 block RAMs |
| Issue queue (measured): 4 entries, wake-up and select | ~210 |
| PRF (measured) | 3, plus 4 block RAMs |
| Payload RAM (measured) | 1, plus 5 block RAMs (4 with `pc[1:0]` dropped) |
| [Execute register](execute-register.md) (measured) | ~20 |
| Immediate generator (inside the units) | ~70 |
| ALU | 300 – 450 |
| MDU (multiply on DSPs, iterative divide) | 250 – 450 |
| BRU | 150 – 250 |
| CSR unit (32-bit counters) | 250 – 450 |
| LSU with a 4-entry queue | 400 – 700 |
| Result bus (measured with 3 units: 88) | 90 – 150 |
| Memory Mapper and MMIO | 50 – 150 |
| **Total** | **~3,850 – 5,000** (the UP5K has 5,280), plus 17 block RAMs |

The dispatcher first came in at 1,398 LUTs with the RAT in flip-flops; moving
both RATs into block RAM ([why](dispatcher.md#lookup))
brought it to 858, inside its estimate of 600 – 1,000. If space runs out
again, the free list could become a FIFO
([later](dispatcher.md#later-free-list-as-a-fifo)). Run
`make synth MODULE=<module>` on each module as you build it and compare with
this table. The ROB, issue queue and rename tables are where flip-flops add up;
the [payload RAM](payload-ram.md), the slim [ROB entry](reorder-buffer.md#entry)
and the [redirect register](execution-units/bru.md#redirect-register) are there to
keep them small.
