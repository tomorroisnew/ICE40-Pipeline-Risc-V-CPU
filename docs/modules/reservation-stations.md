# Reservation stations

**Status:** ⬜ planned · **Roadmap:** [phase 2](../roadmap.md#phase-2-minimal-out-of-order-core)

A small buffer (2–4 entries, `RS_SIZE`) in front of each execution unit, where
instructions wait until their operands are ready. Write **one parameterized
module** and instantiate it once per unit. The LSU's queue is a variant of it
([LSU](load-store-unit.md)).

## Entry

A valid bit plus one [micro-op](../conventions.md#micro-op): tag, op, two
[operands](../conventions.md#operand) (each a value or a tag to wait for),
immediate, PC.

## Interface (proposed)

| Signal | Dir | Meaning |
|---|---|---|
| `clk`, `rst`, `flush` | in | |
| `insert_valid`, `insert_uop` | in | From the dispatcher |
| `full` (or `free_count`) | out | Back-pressure to the dispatcher |
| `cdb` packets | in | For wake-up |
| `rob_head` | in | For picking the oldest |
| `issue_valid`, `issue_uop` (both operands ready) | out | To the unit |
| `unit_ready` | in | The unit can accept an operation this cycle |

## How it works

- **Insert** into any free entry.
- **Wake-up:** every cycle, each waiting operand compares its tag with every
  CDB packet's tag. On a match it takes the value and becomes ready.
- **Missed wake-up:** an operand being inserted in the same cycle that its tag
  is on the CDB must take the value right away. The dispatcher handles this
  ([step 3](decoder-dispatcher.md#how-it-works)); if it doesn't, the station
  must, or the entry waits forever.
- **Select:** among entries with both operands ready, pick the **oldest**
  (smallest [age](../conventions.md#tags-and-age), not smallest tag) and issue
  it when `unit_ready`. The entry is freed.
- **Flush:** invalidate everything.

Oldest-first isn't required for correctness, since commit restores the order.
It is the usual choice because the oldest instruction is the one blocking
commit.

## Cost

Wake-up compares every waiting operand with every CDB port:
entries × 2 operands × CDB ports comparators, plus a capture multiplexer for
each. This is why reservation stations get expensive quickly on an FPGA
([FPGA budget](../fpga.md)).

## Tests to have

- Insert with both operands ready → issues next cycle.
- Insert waiting on a tag → issues only after that tag is broadcast.
- Tag on the CDB in the insert cycle → doesn't hang.
- Several ready entries → the oldest goes first, also after the tags wrap.
- `unit_ready = 0` → nothing issued, nothing lost.
