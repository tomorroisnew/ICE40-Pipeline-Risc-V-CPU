# Back end

`PrfBackEnd` runs the instructions: one enters, one starts and one commits per cycle, but
between entering and committing they can overtake each other.

![Datapath of PrfBackEnd: dispatcher, issue queue, payload RAM, execute register and register file feed the ALU, BRU, CSR unit and LSU; write-back returns results to the dispatcher, issue queue, register file and ROB; the ROB commits and flushes.](backend-datapath.svg)

## The main idea: renaming

All values live in one array of **40 physical registers**. The program's registers
(`x0`–`x31`) are only names that point into it, and every instruction that writes a register
gets a **new** physical one:

```
add x1, x2, x3     x1 → p39
sub x4, x1, x5     reads p39
add x1, x6, x7     x1 → p38      a new place, so it doesn't have to wait for the sub
```

- The **RAT** holds the pointers, and the **free list** holds the registers not in use.
- `p0` is `x0`: always 0, never written. An instruction without a result uses `p0`.
- There are 40 because 32 are always in use, plus one for each of the 8 instructions that
  can be in flight.

**Throwing work away** is easy with this. The dispatcher keeps a second, *committed* copy of
the RAT, updated only at commit. A flush goes back to that copy, and the results of wrong
instructions are never seen. The free list needs no copy: see [its ring](#prfdispatcherv3).

## Rules between modules

- **Everything is read and stored on the rising edge.**
- **`rob_idx` is an instruction's name.** It is its place in the ROB and its row in the payload
  RAM. To compare ages, use `rob_idx - rob_head` in `ROB_BITS` bits: smaller is older.
- **`unit_valid`, `unit_ready`, `taken` and `results` have one slot per unit**, indexed by
  `execution_units_e`. No shared module names a unit, except the issue queue for its CSR rule.
- **`flush` comes only from the ROB**, when the instruction that caused it is the oldest. So
  everything else is younger, and every module simply empties itself.
- **`PrfBackEnd` only connects modules.** Logic goes inside them.

## Sizes you can change

Two numbers in [`cpu_pkg.sv`](../src/core/cpu_pkg.sv). Everything else follows from them, the testbenches too.

| Name | Now | Meaning | Limits |
|---|---:|---|---|
| `ROB_SIZE` | 8 | Instructions in flight | A power of two, at least 4, because `rob_idx` counts around |
| `ISSUE_QUEUE_SIZE` | 3 | Instructions waiting for their inputs | From 2 up to `ROB_SIZE` |

- **An instruction spends 5 cycles in the ROB**, so with fewer than 5 entries the CPU can't commit one per cycle.
- **A ROB of more than 8 hardly helps yet.** There are only 8 spare physical registers, and that number doesn't
  follow `ROB_SIZE`. An instruction that writes a register waits when they run out.
- **A fourth issue queue slot** costs about 80 LUTs and makes programs at most 2% faster. Slow units, like a divider,
  will make a bigger queue more useful.

The tables below show the widths for a ROB of 8.

## Modules

Clocked modules also have `clk` and `rst`. Where two modules share a signal, it is listed at
both.

### PrfInterrupt

Puts an interrupt in the place of the next instruction, before it reaches the dispatcher. It has no clock. Why this is
enough: see [interrupts](execution-units.md#interrupts).

| Signal | Dir | Meaning |
|---|---|---|
| `interrupt` | in | From the CSR unit: replace this instruction |
| `entry0` | in | From the front end |
| `entry` | out | To the dispatcher, as its `entry0`. The address is always the same |

### PrfDispatcherV3

Takes the oldest instruction, renames its registers, and sends it to the issue queue, ROB and
payload RAM. It works in two stages, with one instruction in each:

1. **Rename** decodes `entry0` and reads its rows of the RAT.
2. **Dispatch** picks the mapping, takes a free register and sends the instruction. It waits here when the issue queue or
   ROB is full, and then the rename stage waits too.

**The bypass.** An instruction writes the RAT when it leaves dispatch. The next one reads the RAT on that same clock edge,
so it gets the old row. The dispatcher therefore remembers the last register it renamed (`last_rd`, `last_pd`) and uses
that instead. A flush empties the dispatch stage and clears the bypass.

The committed RAT needs no bypass: it is only used for registers that weren't renamed since the last flush, and such a
register can't commit.

**The free list is a ring.** 32 of the 40 registers always hold the committed `x0` to `x31`, so at most 8 are free. The
ring holds the numbers of those 8:

- **Rename** takes the register at `take`, and `take` moves on.
- **Commit** puts `old_pd` at `give`, and `give` moves on. Instructions commit in the order they were renamed, so this is
  the place the committing instruction took its own register from.
- **A flush** sets `take` back to `give`. The registers of the wrong instructions are still in their places.

With a ROB of 8 the ring never runs empty, because every instruction takes at most one register. For a bigger ROB the
dispatcher checks it.

**A reset is like a flush.** It empties the pipeline but keeps the committed RAT and the ring, because a block RAM can't be
cleared in one cycle. After a reset `x1` may therefore be in any register, which no program can see. The RAT and the ring
get their first values from the bitstream. Nothing repairs them later, so both must always change together: an instruction
that commits in the cycle of a reset changes neither.

**Older versions**, with the same ports:

- `PrfDispatcherV2` has one bit per register instead of the ring, and a second copy for flushes. It also has one bit per
  row of the committed RAT, which says if it was written since the reset. It is as fast in cycles, but takes about 360
  LUTs more.
- `PrfDispatcher` also does both stages in one cycle. It reads the RAT on the falling edge, so only half a cycle is left
  for the rest. A wrong guess costs one cycle less, but the clock is slower.

A **busy table** remembers which registers don't have their value yet, so it can tell the issue
queue whether to wait. When an instruction commits, the register its `rd` had before
(`old_pd`) becomes free: nobody can need it anymore.

| Signal | Dir | Meaning |
|---|---|---|
| `entry0`, `count` [2:0] | in | From the front end |
| `pop0` | out | `entry0` moves into the dispatch stage |
| `issue_entry` | out | To the issue queue, stored when `rob_push` is 1 |
| `issue_full` | in | The issue queue has no room |
| `rob_entry`, `rob_push` | out | To the ROB. `rob_push`: the instruction leaves the dispatch stage |
| `rob_idx` [2:0], `rob_full` | in | The ROB place this instruction gets, and whether there is one |
| `wdata`, `we` | out | To the payload RAM: the whole instruction |
| `wb_valid`, `wb_pd` [5:0] | in | This register is being written now |
| `commit`, `commit_entry` | in | This instruction commits now |
| `flush` | in | Go back to the committed copy |

### Decoder

Combinational, inside the dispatcher.

| Signal | Dir | Meaning |
|---|---|---|
| `instruction` [31:0] | in | |
| `rs1`, `rs2`, `rd` [4:0] | out | Register fields |
| `unit` | out | Which unit runs it. `NONE` if it doesn't know |
| `write_register` | out | It writes a register, and that isn't `x0` |

### PrfIssueQueue

A few slots (`ISSUE_QUEUE_SIZE`) where instructions wait for their inputs. Each cycle, the **oldest** one whose inputs
and unit are ready leaves. An older one that is still waiting doesn't block a younger one.
A [CSR instruction](execution-units.md#csr-unit) leaves only when it is the oldest of all, at `rob_head`.

| Signal | Dir | Meaning |
|---|---|---|
| `issue_entry`, `issue_valid` | in | New instruction from the dispatcher (`issue_valid` = `rob_push`) |
| `issue_full` | out | No free slot |
| `wb_valid`, `wb_pd` [5:0] | in | This register is ready: wake up whoever waits for it |
| `unit_ready` [7:0] | in | Which units can take an instruction |
| `rob_head` [2:0] | in | The oldest instruction, to compare ages, and the only one that may be a CSR instruction |
| `flush` | in | Empty all slots |
| `execute_ready`, `execute_payload` | out | An instruction leaves now, and which (`prf_issue_entry_t`) |

### PrfRegFile

The 40 physical registers, in block RAM. The addresses go in during issue, and the values come out
in the execute cycle. Two read ports, which is why only one instruction issues per cycle.

| Signal | Dir | Meaning |
|---|---|---|
| `raddr0`, `raddr1` [5:0] | in | Registers to read |
| `rdata0`, `rdata1` [31:0] | out | Their values, in the next cycle |
| `wrenable`, `waddr` [5:0], `wdata` [31:0] | in | From write-back |

### PrfPayloadRam

Keeps each instruction's bits, address and prediction until a unit needs them. They are wide and
read only once, so block RAM is much cheaper than carrying them through the issue queue.

| Signal | Dir | Meaning |
|---|---|---|
| `we`, `wdata`, `w_rob_idx` [2:0] | in | Store at dispatch, in the row of its `rob_idx` |
| `r_rob_idx` [2:0] | in | Row to read at issue |
| `payload` | out | The `instruction_entry_t`, in the next cycle |

### PrfExecuteRegister

The two RAMs above answer one cycle later. This register delays the rest of the instruction by the
same cycle, so everything reaches the unit together.

| Signal | Dir | Meaning |
|---|---|---|
| `execute_ready`, `execute_payload` | in | From the issue queue |
| `flush` | in | Drop it |
| `unit_valid` [7:0] | out | One bit per unit: this instruction is for you |
| `pd` [5:0], `rob_idx` [2:0] | out | Belong to that instruction |

### Execution units

`PrfALU_optimized`, `PrfBRU`, `PrfCSRV3` and `PrfLSUV2` today. All units have the same interface: see
[execution units](execution-units.md). The BRU and the CSR unit also give an address to restart at, and
`PrfBackEnd` sends one of them to the front end as `redirect_pc`. The LSU has the data memory port and `fetch_blocked`.

### PrfWriteBack

Takes one result per cycle, because the register file has one write port, and sends it to everyone
in the next cycle. If several units finish together, the **highest unit number** goes first, and
the others keep their result until it is their turn.

`taken` answers in the same cycle, so a unit that lost can stop the issue queue in time.

| Signal | Dir | Meaning |
|---|---|---|
| `results` [7:0][42:0] | in | One `prf_exec_result_t` per unit. The width is `RESULT_BITS`, because of [Yosys](development.md#yosys) |
| `taken` [7:0] | out | This unit's result was accepted |
| `flush` | in | Drop the result waiting to go out |
| `wb_done` | out | There is a result. Other modules call it `wb_valid` or `wrenable` |
| `wb_pd` [5:0], `wb_value` [31:0] | out | Register and value |
| `wb_rob_idx` [2:0], `wb_flush` | out | To the ROB: who finished, and whether it must flush |

### PrfReorderBuffer

A queue of the 8 instructions in flight, in program order. They finish in any order, but only the
oldest can commit. It holds no values, only names.

An instruction that needs a flush is marked when it finishes, and the flush happens when it
commits.

| Signal | Dir | Meaning |
|---|---|---|
| `rob_push`, `rob_entry` | in | New instruction from the dispatcher |
| `rob_idx` [2:0], `rob_full` | out | The place it gets, and whether there is one |
| `wb_done`, `wb_rob_idx` [2:0], `wb_flush` | in | This one finished |
| `commit`, `commit_entry` | out | The oldest one commits now |
| `flush` | out | It also flushes. The front end gets this as `redirect_valid` |
| `rob_head` [2:0] | out | Place of the oldest one |

### RegisterFile

Not used by this back end: the plain 32 registers, for a future one without renaming. Reads happen on
the falling edge, so they see a write from the start of the same cycle.

| Signal | Dir | Meaning |
|---|---|---|
| `srcA`, `srcB`, `srcC`, `srcD` [4:0] | in | Registers to read |
| `outputA`, `outputB`, `outputC`, `outputD` [31:0] | out | Their values |
| `writeEnable`, `dest` [4:0], `writeData` [31:0] | in | Write |

## What doesn't work yet

- **An instruction the decoder doesn't know stops the CPU**, `fence` too, because no unit finishes it. It needs a way to
  enter the ROB already finished.
- **Some instructions wait for a register they don't use:** `addi` has no `rs2`, but those bits are
  looked up anyway. The decoder needs `uses_rs1` and `uses_rs2` outputs.
