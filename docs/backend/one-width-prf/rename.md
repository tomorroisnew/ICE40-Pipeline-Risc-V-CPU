# one-width-prf: rename

**Status:** ⬜ planned · **Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core)
· **Modules:** `PrfRename` (tables), `PrfDispatch` (the stage)

The rename/dispatch stage takes one instruction per cycle from the front end,
gives its registers physical names, and sends it into the ROB and the issue
queue.

## Tables

| Table | Size | Written at | Meaning |
|---|---|---|---|
| **RAT** | 31 × 6 bits (`x1`–`x31`) | rename | Newest physical register for each architectural register, including uncommitted ones |
| **Committed RAT** | 31 × 6 bits | commit | Physical register holding each register's *committed* value |
| **Free list** | 40-bit mask | rename (allocate), commit (free) | Physical registers not in use |
| **Committed free list** | 40-bit mask | commit | Physical registers free as of the committed state |
| **Busy table** | 40 bits | rename (set), write-back (clear) | The physical register's value hasn't been written yet |

`x0` isn't in either RAT: it is always `p0`, which is never free and never
busy.

**At reset:** both RATs map `xN → pN`; both free lists hold `p32`–`p39`;
nothing is busy.

## The rename/dispatch stage

For the instruction in `entry0`, when `entry_count ≥ 1`:

1. **Decode** it with the shared [Decoder](../../shared/decoder.md).
2. **Check room:** a free ROB entry; an issue-queue entry (unless it needs no
   unit); a load/store-queue entry for loads and stores; a free physical
   register if it writes `rd`. If anything is missing, nothing happens this cycle.
3. **Sources:** `ps1 = RAT[rs1]`, `ps2 = RAT[rs2]` (`p0` for `x0`). Each is
   ready if it isn't busy, **or if the result bus is writing it this cycle**.
   Without that second check, a value written in the same cycle is missed and
   the entry waits forever. Unused sources are ready.
4. **Destination**, if it writes `rd` (`rd ≠ x0`):
   - `pd` = the lowest free physical register (a priority encoder on the free
     mask), removed from the free list;
   - `old_pd = RAT[rd]`, kept in the ROB so it can be freed at commit;
   - `RAT[rd] ← pd`, and `pd` is marked busy.
5. **Allocate** the ROB entry ([fields](reorder-buffer.md#entry)), write
   `instr[31:7]`, `pc` and `pred_taken` into the
   [payload RAM](payload-ram.md) at the same index, and insert into the issue
   queue ([fields](issue-queue.md#entry)) and the load/store queue. Instructions that need no unit
   ([list](../../shared/decoder.md#instructions-that-need-no-unit)) go to the
   ROB only, already marked done.
6. **Pop** `entry0` (`pop0`; this back end never uses `pop1`).

## At commit

For the committing instruction, if it wrote a register:

- `committed_RAT[rd] ← pd`;
- `old_pd` goes back to **both** free lists;
- `pd` leaves the committed free list.

Freeing `old_pd` only at commit matters: until then, an older instruction may
still need the value in it, and a flush may need it back.

## On a flush

See [recovery](recovery.md). The RAT is restored from the committed RAT, the
free list from the committed free list, and the busy table is cleared.

## Interface (proposed)

| Group | Signals | Dir |
|---|---|---|
| Front end | `entry0_instruction`, `entry0_address`, `entry0_pred_taken`, `entry_count` | in |
| | `pop0` | out |
| ROB | allocate: `rd` (0 = none), `pd`, `old_pd`, `done`, `flush`, `code`, `is_store` | out |
| | `rob_full`, `alloc_idx` | in |
| | commit: `valid`, `rd`, `pd`, `old_pd`; `flush` | in |
| Payload RAM | `we`, `waddr` (= `alloc_idx`), `instr[31:7]`, `pc[31:2]`, `pred_taken` | out |
| Issue queue | insert: [entry fields](issue-queue.md#entry) | out |
| | `iq_full` | in |
| LSU | allocate: `rob_idx`, `is_store`, `size`, `unsigned`; `lsq_full` | out / in |
| Result bus | `valid`, `pd`, `pd_valid` | in |

## Tests to have

- Rename a sequence and check every `ps1`, `ps2`, `pd`, `old_pd`.
- Write the same register several times in a row: each write gets a new `pd`,
  and the previous one is freed only when the next write commits.
- Run until the free list is empty: dispatch stops, and continues after a
  commit.
- Flush: the RAT and free list equal the committed copies, nothing is busy.
- A source written by the result bus in the rename cycle is marked ready.
