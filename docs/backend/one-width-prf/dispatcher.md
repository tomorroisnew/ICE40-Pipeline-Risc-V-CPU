# one-width-prf: dispatcher (rename)

**Status:** ✅ implemented and tested for phase 2, flush included (phase 3
needs it); the LSU fields come in phase 4 ·
**Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core) ·
**Module:** `PrfDispatcher` ([source](../../../src/core/backend/one-width-prf/PrfDispatcher.sv),
[test](../../../tb/core/tb_PrfDispatcher.sv))

The rename/dispatch stage takes one instruction per cycle from the front end,
gives its registers physical names, and sends it into the ROB and the issue
queue. One module holds the tables and the stage: the tables are small, and
separate modules would mostly add ports. Synthesis flattens the hierarchy
anyway.

The module is called a dispatcher, not an issuer: *dispatch* puts an
instruction into the issue queue in program order; *issue* is the
[issue queue](issue-queue.md) picking a ready one later, in any order.

## Why rename

Without renaming, `x1` always lives in one place, and two kinds of false
dependency stop instructions from running out of order:

| Hazard | Example | After renaming |
|---|---|---|
| **RAW** (read after write) | `add x2, x1, x3` reads the `x1` an older `lw` writes | Real: the `add` waits |
| **WAW** (write after write) | two instructions write `x1` | Gone: they write different physical registers |
| **WAR** (write after read) | a later instruction writes `x3` while an older one still has to read it | Gone: the write goes to a new register |

Rename never compares an instruction with the ones in flight. It gives every
write a fresh physical register, whether or not the architectural register is
in use, and turns every source into the physical register holding its newest
value. What is left is RAW, and two table reads find it: `RAT[rs]` gives the
register, `busy[...]` says whether its value exists yet.

Rename must run in program order: each instruction must see the RAT exactly as
the instructions before it left it. After rename, every dependency is written in
the issue-queue entry as "wait for pN", so execution order no longer matters.

### Worked example

At reset `xN → pN`, free: p32–p39. The first `lw` is slow.

| # | Instruction | Sources | `pd` | `old_pd` | RAT after |
|---|---|---|---|---|---|
| I1 | `lw x1, 0(x5)` | p5 | p32 | p1 | x1 → p32 |
| I2 | `add x2, x1, x3` | **p32** (busy), p3 | p33 | p2 | x2 → p33 |
| I3 | `lw x1, 8(x0)` | p0 | p34 | p32 | x1 → **p34** |
| I4 | `sub x3, x1, x8` | **p34** (busy), p8 | p35 | p3 | x3 → p35 |

- I2 copied p32 into its issue-queue entry when it was renamed, so I3
  overwriting `RAT[x1]` doesn't affect it.
- I4 reads `x1` after I3, so it waits for I3, not I1. I3 and I4 can finish
  before I1.
- I4 writes `x3` while I2 still has to read it; they use p35 and p3, so both
  values exist at once.
- p32 is freed when I3 commits. Commit is in order, so by then I2 has read it.

(`PrfDispatcher` takes the **highest** free register, so it would hand out p39,
p38, … instead; any free register works.)

## Tables

| Table | Size | Written at | Meaning |
|---|---|---|---|
| **RAT** | 32 × 6 bits | rename, flush | Newest physical register for each architectural register, including uncommitted ones |
| **Free list** | 40-bit mask | rename (allocate), commit (free), flush | Physical registers not in use |
| **Busy table** | 40 bits | rename (set), write-back (clear) | The physical register's value hasn't been written yet |
| **Committed RAT** | 32 × 6 bits | commit | Physical register holding each register's *committed* value |
| **Committed free list** | 40-bit mask | commit | Physical registers free as of the committed state |

- **RAT: 32 entries, not 31.** Indexing it directly with `rs1`/`rs2`/`rd` needs
  no `-1`. Entry 0 holds p0 and is never written (`write_register` is 0 when
  `rd = x0`), so Yosys turns it into a constant.
- **6 bits** because there are 40 physical registers.
- **All three are flip-flops**, not block RAM: the RAT is read three times in
  one cycle (`rs1`, `rs2`, and `rd` for `old_pd`) and combinationally, and a
  flush copies whole tables at once.
- **Reads are combinational, writes are on the clock edge.** An instruction sees
  the tables as the instructions before it left them, and its own writes are
  seen by the next one. That is program order with no extra logic:
  `add x1, x1, x1` reads the old `x1` and writes a new one. A clocked read would
  add a cycle and a bypass for back-to-back dependent instructions.
- **Reset**, not `initial`: `RAT[i] = pi`, free = p32–p39 (`40'hFF_0000_0000`),
  nothing busy. They must return to this state together on every reset, not
  only at power-on. `x0` is always p0, which is never free and never busy.

## The stage

For the instruction in `entry0`, when `count ≥ 1`, all in one cycle:

1. **Decode** it with the shared [Decoder](../../shared/decoder.md):
   `rs1`, `rs2`, `rd`, `unit`, `write_register`.
2. **Sources:** `ps1 = RAT[rs1]`, `ps2 = RAT[rs2]`. Each is ready if it isn't
   busy **or if the result bus is writing it this cycle**
   (`ready1 = !busy[ps1] || (wb_valid && wb_pd == ps1)`). In that cycle the
   instruction is in neither place that notices the write: the busy bit is
   cleared only at the edge, and the issue-queue entry doesn't exist yet to see
   the broadcast. Without the check it would wait forever.
3. **Destination**, if `write_register`: `pd` = a free register, found by a
   priority encoder (a `for` loop over the 40-bit mask, unrolled by synthesis).
4. **Pop** (`pop0`) if there is an instruction, a free register when it needs
   one, and room in the issue queue:
   `pop0 = count ≥ 1 && (!write_register || free != 0) && !issue_full`.
5. **At the clock edge, only if `pop0`:** `RAT[rd] ← pd`, `free[pd] ← 0`,
   `busy[pd] ← 1`, and the issue queue takes the entry.

`pop0` is the single enable for every table update. If the pop and the updates
used different conditions, an instruction could be popped without being renamed
(lost), or renamed without being popped (renamed twice). Instructions that write
no register (stores, branches, `rd = x0`) still pop; they only skip step 3.

Rename takes one pipeline stage; its table writes happen on the same edge that
moves the instruction into the issue queue. Its combinational path (decoder,
RAT read, busy read, ready bits, `pop0` back to the buffer) is long; if it
limits the clock, the fix is splitting rename into two stages.

**Not yet:** the ROB and payload-RAM writes, the ROB room check, `old_pd`
(read as `RAT[rd]` before the write, stored in the ROB), and
`uses_rs1`/`uses_rs2`. Until the decoder gives those, an instruction may wait
on a source it doesn't read; that is only slower, never wrong.

## Write-back

`busy[wb_pd] ← 0` when the result bus writes a register. Waiting issue-queue
entries wake up by comparing their sources with the same broadcast; the busy
table only covers values written *before* an instruction was renamed. Clearing
busy at commit instead would make readers wait until a later write to the same
architectural register commits.

## At commit

At dispatch the dispatcher sends the ROB a `cpu_pkg::prf_rob_entry_t`
(`rob_entry`): `rd`, `pd`, `old_pd` (the RAT entry for `rd` before this
instruction's write) and `write` (`write_register`). When the instruction
commits, the ROB hands the same entry back (`commit_entry`, with `commit`). If
`write` is set:

- `old_pd` goes back to **both** free lists;
- `pd` comes out of the committed free list;
- `committed_RAT[rd] ← pd`.

The last two are the swap rename made at dispatch, applied to the committed
copies: `rd` moves from `old_pd` to `pd`. An instruction without a destination
(`write` = 0) changes nothing; its `old_pd` is meaningless, and freeing it
could put p0 on the free list.

**Why the ROB carries the whole entry:** only the ROB remembers each
instruction from dispatch to commit, in order. Keeping a second in-order list
in the dispatcher would mean two FIFOs that must move in lockstep. One struct
port each way keeps the port list short, and what goes in comes back out.

**Why the dispatcher drives the payload RAM write:** the moment an instruction
enters the back end is one event, `pop0`, and it fills three places: the
issue queue (`issue_entry`), the ROB (`rob_entry`) and the payload RAM
(`wdata`). One module sending all three keeps them together, even though the
payload data is `entry0` unchanged. The issue queue then holds only small
numbers; the instruction bits wait in block RAM until issue.

**Why two free lists:** they free at the same moment but take at different
ones. The free list takes `pd` at dispatch, so it knows about every
instruction in flight and is the one registers are handed out from. The
committed free list takes `pd` only at commit, so it describes the state with
every uncommitted instruction gone, which is what a flush returns to.
Allocating from it would hand out registers that uncommitted instructions are
still using.

**Why `old_pd`:** every write takes a fresh register, so something has to give
registers back. The register this instruction's write replaces (`old_pd`, the
previous `RAT[rd]`) is dead once the instruction commits: every older
instruction has committed and read it, and every younger one reads the new
`pd`. It can't be freed at rename, because older instructions may still need
it, and it can't be looked up at commit, because the RAT has moved on. So
rename reads it and the ROB keeps it.

A register freed by a commit can be allocated from the next cycle; one freed
and one allocated in the same cycle are always different registers (the
allocated one is free, `old_pd` is in use). The same holds for setting and
clearing busy bits. Commit must free even while rename is stalled: when the
free list is empty, `pop0` is 0, and only a commit can unblock it.

## Physical register count

PRF = architectural registers + ROB entries = 32 + 8 = 40. The committed
values of x0–x31 always need a home (a flush returns to them), and each
uncommitted writer holds one more. More would never be used (the ROB fills
first); fewer would stall rename while ROB entries are free.

## On a flush

`flush` comes from the ROB, which is the only place that decides to throw
instructions away ([recovery](recovery.md)); the Instruction Buffer is emptied
by `redirect_valid` from the same event, not by the dispatcher. At the edge:

- **RAT ← committed RAT, free list ← committed free list**, then this cycle's
  commit on top: if `commit` and `commit_write`, `RAT[rd] ← pd`, `old_pd`
  freed, `pd` taken. Later nonblocking assignments to the same entry win, so
  the per-entry writes override the whole-table copy.
- **Busy table ← all clear.**
- **No pop:** `pop0` includes `!flush`. The instruction in `entry0` is on the
  wrong path, and its rename would collide with the copy.

**Why this cycle's commit counts:** the instruction that flushes is the ROB
head, and it often commits in the same cycle: a mispredicted branch does, and a
mispredicted `jal` or `jalr` also writes `rd`. The committed copies only take
that commit at the edge, so copying them alone would restore the state from
one instruction too early: `rd` back to `old_pd`, and the `jal`'s `pd` on the
free list while it holds `rd`'s value, ready to be handed out twice. A trap
doesn't commit (`commit` is 0), so nothing is added.

**Why clearing busy is safe, and why it isn't strictly needed:** every register
the committed RAT points to belongs to a committed instruction, and an
instruction commits only after its result is written, so those bits are
already 0. The only busy bits left at 1 belong to wrong-path registers, which
go back to the free list; nobody reads a free register, and dispatch sets the
bit again when it hands one out. Clearing them anyway leaves the tables in a
clean state at no cost.

## Interface

What `PrfDispatcher` has today:

| Group | Signals | Dir |
|---|---|---|
| Front end | `entry0`, `count` | in |
| | `pop0` | out |
| Issue queue | `issue_entry` (`cpu_pkg::prf_issue_entry_t`, 26 bits): `unit`, `ps1`, `ready1`, `ps2`, `ready2`, `pd` (p0 = no destination), `rob_idx` | out |
| | `issue_full` | in |
| Result bus | `wb_valid`, `wb_pd` | in |
| ROB | `rob_full`: no free ROB entry, no pop | in |
| ROB | `rob_entry` (`cpu_pkg::prf_rob_entry_t`): `rd`, `pd`, `old_pd`, `write`; the ROB pushes it when `pop0` is 1 | out |
| | `rob_idx`: the ROB's tail register, the entry this instruction gets; goes into `issue_entry` | in |
| Commit | `commit`, `commit_entry` (the same struct, for the instruction retiring) | in |
| Flush | `flush`: back to the committed state ([on a flush](#on-a-flush)) | in |
| Payload RAM | `wdata` (`cpu_pkg::instruction_entry_t`, `entry0` as is), `we` (= `pop0`); the payload RAM writes it at `rob_idx` | out |

Still to add:

| Group | Signals | Dir |
|---|---|---|
| ROB | `is_store` and the trap fields (phases 4–5) | out |
| LSU | `rob_idx`, `is_store`, `size`, `unsigned`; `lsq_full` (phase 4) | out / in |

## Tests

`make test MODULE=PrfDispatcher WAVES=0`. The testbench drives the decoder's
outputs inside the DUT with `force`, so it tests the dispatcher alone. It also
plays the ROB: it keeps every popped `rob_entry` in order and hands the oldest
back as `commit_entry`, and its tail (pushes counted mod 8) drives `rob_idx`.
`rob_full` is set when it holds 8, and sometimes at random; a flush empties it
and moves the tail back to the head.

- **Directed:** reset mapping; `instruction`/`unit` pass through; no pop with an
  empty buffer or a full issue queue; instructions without a destination;
  `add x1, x1, x1`; write after write; `x0`; write-back clears busy, counts in
  the same cycle, and an unrelated write-back wakes nothing; write-back and
  allocation together; the free list running out (writers stall, non-writers
  still pop); a commit during the stall; commit and allocation in one cycle;
  commit with an empty buffer; reset in the middle of a run; the committed
  copies change only at commit, as a swap; a commit without a destination
  frees nothing (never p0); reset restores the committed copies; no pop when
  the ROB is full; a flush restores the RAT and free list and blocks the pop in
  its cycle; a flush in the same cycle as a committing `jal` keeps the `jal`'s
  mapping.
- **Random:** 20,000 cycles against a model with its own RAT, free list and
  busy table, committing in order after write-back like the ROB. It checks
  `pop0`, `ps1`, `ps2`, the ready bits and that `pd` is free every cycle, and
  compares the whole free list and busy table with the model. It checks
  `rob_entry` (`old_pd` is the previous mapping) and compares the committed
  RAT and free list after every cycle; about 15% of commits have no
  destination. Every cycle it also checks that `issue_entry` carries `rob_idx`
  and that the payload write is `entry0` with `we = pop0`. About 1 cycle in 40
  flushes, with or without a commit in the same cycle. Busy bits are compared
  for registers in use only (see [on a flush](#on-a-flush)). It doesn't assume
  which free register is picked.
- **Checked against bugs:** each of these, put in on purpose, makes it fail:
  no same-cycle write-back check, `issue_full` missing from `pop0`, no free
  check, `free[pd]` or `busy[pd]` not updated, busy not cleared at write-back,
  wrong free-list reset, tables updated without `pop0`, commit only while
  popping; committing without checking `write`, the committed RAT indexed by
  `old_pd`, `pd` not taken from the committed free list, the committed RAT not
  reset, `old_pd` read after the write; `we` without `pop0`, `rob_idx` not
  passed on, `pred_taken` dropped from `wdata`; `rob_full` ignored, the pop
  not blocked during a flush, the RAT or the free list not restored, a flush
  ignoring the commit of its own cycle.

Still to test: an unused source is ready (needs the decoder to say which
sources an instruction uses).

## Later: RAT in block RAM

An alternative module for phase 6, if LUTs run short: same ports, same
behavior at the interface, a different inside. In `PrfDispatcher` the RAT's
three combinational read ports cost about 540 LUTs and the one-cycle flush
copy about 300 ([fpga](../../fpga.md#measured)); in block RAM most of
that goes away, and block RAMs are spare now that program memory lives in
SPRAM.

| Block RAM needs | How the RAT can meet it |
|---|---|
| One write port | The RAT already writes one entry per cycle |
| One read port per block | Three copies, each written alike, one per read (`rs1`, `rs2`, `rd` for `old_pd`), as the [PRF](physical-register-file.md) keeps two |
| A clocked read | Read on the **falling edge**, as the PRF does: `rs1`/`rs2`/`rd` come from `entry0`, a register, so they are ready early; a write at the rising edge is seen by the next cycle's read, so back-to-back instructions need no bypass. The cost: the busy lookup, the free-register pick and `pop0` must fit in the second half of the cycle |
| No reset | Power-on values from an `initial` block; a later reset runs a 32-cycle loop writing `RAT[i] = pi` |
| One write per cycle | A flush can't rewrite 32 entries at once: see below |

**The flush becomes several cycles.** The ROB still raises `flush` for one
cycle; the module then restores the RAT on its own while holding `pop0` at 0,
so the interface doesn't change. Two ways to restore it:

- **Copy from the committed RAT**, one entry per cycle: 32 cycles. The
  committed RAT can live in block RAM too (one write at commit, one read for
  the copy). Simple, and needs nothing new from the ROB.
- **Walk the ROB backwards:** undo each younger instruction's rename
  (`RAT[rd] ← old_pd`), newest first. At most 8 cycles, and no committed RAT at
  all, but the ROB must hand out its entries in reverse, which changes its
  interface.

The free list and busy table stay in flip-flops: 40 bits each, restored in one
cycle as today.

| | `PrfDispatcher` (flip-flops) | Block RAM RAT |
|---|---|---|
| LUTs | 1,398 | roughly 500 – 600 |
| Block RAMs | 0 | 3 (4 with the committed RAT) |
| Flush | 1 cycle | 32 cycles (copy) or up to 8 (ROB walk) |
| Timing | a full cycle after the table read | half a cycle |

A mispredict already waits for the branch to reach commit, and the front end
needs a few cycles to refill after the redirect, so part of a short restore
hides behind the refill. The same testbench checks it, with the model
holding `pop0` at 0 while the restore runs.
