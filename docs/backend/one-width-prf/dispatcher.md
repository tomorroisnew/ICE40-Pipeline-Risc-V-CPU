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

| Table | Size | Where | Written at | Meaning |
|---|---|---|---|---|
| **Speculative RAT** | 32 × 6 bits | block RAM, 3 copies | rename | Newest physical register for each architectural register, including uncommitted ones; valid only where `spec_bit` is 1 |
| **`spec_bit`** | 32 bits | flip-flops | rename (set), flush (clear all) | 1 = the register was renamed since the last flush, so the speculative RAT has its mapping |
| **`old_pd_valid`** | 32 bits | flip-flops | commit (set), reset (clear all) | 1 = the register was committed since reset, so the committed RAT has its mapping |
| **Committed RAT** | 32 × 6 bits | block RAM, 3 copies | commit | Physical register holding each register's *committed* value |
| **Free list** | 40-bit mask | flip-flops | rename (allocate), commit (free), flush | Physical registers not in use |
| **Busy table** | 40 bits | flip-flops | rename (set), write-back (clear) | The physical register's value hasn't been written yet |
| **Committed free list** | 40-bit mask | flip-flops | commit | Physical registers free as of the committed state |

Every RAT lookup (`rs1`, `rs2`, and `rd` for `old_pd`) reads both RATs and
picks one of three:

```
mapping = spec_bit[r]   ? spec_RAT[r]      :
          old_pd_valid[r] ? committed_RAT[r] :
                          pr                  // the reset mapping, xN -> pN
```

The two flag vectors are indexed by **architectural** register and say where
its mapping is. They are not the busy table, which is indexed by **physical**
register and says whether its value is written: the lookup first finds `pN`
with the flags, then asks `busy[pN]`.

- **32 entries, not 31.** Indexing directly with `rs1`/`rs2`/`rd` needs no
  `-1`. `x0` is never renamed or committed as a write (`write_register` is 0
  when `rd = x0`), so both its bits stay 0 and it always reads `x0 → p0`.
- **6 bits** because there are 40 physical registers.
- **Three copies of each RAT**, because a block RAM has one read port and the
  RAT is read three times per instruction. Every write goes to all three, as
  the [PRF](physical-register-file.md) keeps two copies. 6 block RAMs in all,
  each mostly empty (32 × 6 bits of 256 × 16): block RAM is spent for its
  ports, not its size.
- **Reads on the falling edge, writes on the rising edge.** The addresses come
  from `entry0`, a register, through the decoder, so they are ready in the first
  half of the cycle. A rename written at the rising edge is read by the next
  instruction at the following falling edge, so `add x1, x1, x1` and
  back-to-back dependent instructions need no bypass. The cost: the `spec_bit`
  choice, the busy lookup, the free-register pick and `pop0` must fit in the
  second half of the cycle. If that limits the clock, the fix is splitting
  rename into two stages, with a bypass.
- **The flags and the free lists stay in flip-flops:** they are cleared or
  copied whole in one cycle, which block RAM can't do.

### Why `spec_bit`, not copying the committed RAT

A flush has to make the RAT equal the committed RAT. In flip-flops that is one
whole-table copy, but a block RAM writes one entry per cycle, so a copy would
take 32 cycles. Instead the flush clears the 32 `spec_bit`s, and every lookup
then falls through to the committed RAT, which is already right. The
speculative RAT keeps its stale entries; nobody reads them, and the next rename
of each register overwrites it.

**Only rename sets a bit, only a flush clears it.** Commit must not clear
`spec_bit[rd]`: a younger instruction may have renamed the same register after
the committing one, and its mapping is the one in the speculative RAT. A set
bit is never wrong, because the speculative RAT always has the newest mapping;
if nothing younger renamed `rd`, both RATs hold the same value.

| | Flip-flop RAT | Block RAM with `spec_bit` |
|---|---|---|
| LUTs | 1,398 | 858 |
| Flip-flops | 504 | 184 |
| Block RAMs | 0 | 6 |
| Flush | 1 cycle | 1 cycle |
| After reset | ready at once | ready at once |
| Timing | a full cycle after the table read | half a cycle |

### Reset

Block RAM can't be reset, so a reset leaves the committed RAT holding the last
run's rows. Reset clears `old_pd_valid` instead (and `spec_bit`; free =
p32–p39 (`40'hFF_0000_0000`); nothing busy), and every lookup falls to the
third case, `xN → pN`, without writing the RAMs. A register's committed row
counts again only once a commit writes it and sets its bit. Flush leaves
`old_pd_valid` alone: committed rows stay right across a flush.

Two other ways were possible, both worse:

- **An `initial` block** sets the power-on contents for free, but only once,
  when the FPGA loads: a later `rst` would leave the old mapping while the free
  list starts over, so two registers could share one physical register.
- **A 32-cycle init**, writing `committed_RAT[i] ← pi` one row per cycle with
  `pop0` held at 0, costs a 32-cycle bubble after every reset and a second
  writer on the RAM's one write port.

`old_pd_valid` costs 32 flip-flops and one more choice per lookup.

## The stage

For the instruction in `entry0`, when `count ≥ 1`, all in one cycle:

1. **Decode** it with the shared [Decoder](../../shared/decoder.md):
   `rs1`, `rs2`, `rd`, `unit`, `write_register`.
2. **Sources:** `ps1`, `ps2` are the lookups of `rs1`, `rs2` (above). Each is ready if it isn't
   busy **or if the result bus is writing it this cycle**
   (`ready1 = !busy[ps1] || (wb_valid && wb_pd == ps1)`). In that cycle the
   instruction is in neither place that notices the write: the busy bit is
   cleared only at the edge, and the issue-queue entry doesn't exist yet to see
   the broadcast. Without the check it would wait forever.
3. **Destination**, if `write_register`: `pd` = a free register, found by a
   priority encoder (a `for` loop over the 40-bit mask, unrolled by synthesis).
4. **Pop** (`pop0`) if there is an instruction, a free register when it needs
   one, room in the issue queue and the ROB, and no flush:
   `pop0 = count ≥ 1 && (!write_register || free != 0) && !issue_full && !rob_full && !flush`.
5. **At the clock edge, only if `pop0`:** `spec_RAT[rd] ← pd` (all three
   copies), `spec_bit[rd] ← 1`, `free[pd] ← 0`, `busy[pd] ← 1`, and the issue
   queue, ROB and payload RAM take the instruction.

`pop0` is the single enable for every table update. If the pop and the updates
used different conditions, an instruction could be popped without being renamed
(lost), or renamed without being popped (renamed twice). Instructions that write
no register (stores, branches, `rd = x0`) still pop; they only skip step 3.

Rename takes one pipeline stage; its table writes happen on the same edge that
moves the instruction into the issue queue. The first half of the cycle is the
decoder and the RAT read; the second half (`spec_bit` choice, busy read, ready
bits, `pop0` back to the buffer) is the part that has to be fast.

**Not yet:** `uses_rs1`/`uses_rs2`. Until the decoder gives those, an
instruction may wait on a source it doesn't read; that is only slower, never
wrong.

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
- `committed_RAT[rd] ← pd` (all three copies) and `old_pd_valid[rd] ← 1`.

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
rename reads it (the same lookup as a source, with `rd`) and the ROB keeps it.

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

- **`spec_bit` ← all 0**, so every lookup reads the committed RAT (or
  `xN → pN` for a register never committed since reset). `old_pd_valid` stays.
- **Free list ← committed free list**, then this cycle's commit on top: if
  `commit` and `commit_write`, `old_pd` freed, `pd` taken. Later nonblocking
  assignments to the same entry win, so the per-entry writes override the
  whole-mask copy.
- The RAT needs nothing for this cycle's commit: the commit writes the
  committed RAT at the same edge, and the next lookup reads it on the
  following falling edge.
- **Busy table ← all clear.**
- **No pop:** `pop0` includes `!flush`. The instruction in `entry0` is on the
  wrong path, and its rename would collide with the copy.

**Why this cycle's commit counts:** the instruction that flushes is the ROB
head, and it often commits in the same cycle: a mispredicted branch does, and a
mispredicted `jal` or `jalr` also writes `rd`. The committed copies only take
that commit at the edge, so copying the committed free list alone would put
the `jal`'s `pd` back on the free list while it holds `rd`'s value, ready to be
handed out twice. (The RAT side takes care of itself, as above.) A trap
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
and moves the tail back to the head. The RAT is read on the falling edge, so
the outputs are checked just after it. The committed RAT is compared as the
dispatcher would read it (`old_pd_valid ? row : pr`), since rows not committed
since reset hold leftovers. "Reset in the middle" resets after a run that
committed, so stale rows are there to ignore.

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
  RAT (all three copies) and free list after every cycle; about 15% of commits have no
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
  ignoring the commit of its own cycle; with the block RAM RAT: commit clearing
  `spec_bit`, a flush not clearing it, `old_pd` read from the speculative RAT
  only, one committed copy not written; commit not setting `old_pd_valid`, reset
  not clearing it, a flush clearing it, the fallback giving p0 instead of `pr`,
  `old_pd` ignoring `old_pd_valid`, the committed RAT checked before the
  speculative one.

Still to test: an unused source is ready (needs the decoder to say which
sources an instruction uses).

## Later: free list as a FIFO

The free list and committed free list are 80 flip-flops, and the flush copy is
a choice in front of each of 40 bits. Many CPUs keep the free list as a
circular FIFO of register numbers instead: allocate pops the head, commit
pushes `old_pd` at the tail, and a second pointer, the committed head, moves
when an instruction commits. A flush is `head ← committed_head`: the registers
the wrong path took are still in the FIFO between the two heads, so moving the
pointer back hands them back. The FIFO itself could be a small RAM, and the
priority encoder goes away.
