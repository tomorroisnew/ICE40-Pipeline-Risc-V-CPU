# one-width-prf: issue queue

**Status:** ⬜ planned · **Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core)
· **Module:** `PrfIssueQueue`

One queue for every unit ([why](#why-one-queue)),
`IQ_SIZE = 4` entries. Instructions wait here until their sources are ready,
and one per cycle is chosen to issue
([why one](physical-register-file.md#why-2-read-ports)).
Entries hold **only small numbers**: physical registers, the ROB index and a
few decode bits. Values are read from the [PRF](physical-register-file.md) at
issue, and the instruction bits, `pc` and prediction from the
[payload RAM](payload-ram.md).

**First version:** until the payload RAM exists, an entry also carries the
instruction bits (and later `pc` and `pred_taken`): the whole
`cpu_pkg::prf_issue_entry_t` from the [dispatcher](dispatcher.md), stored as a
plain vector. The table below is the final entry, with the payload RAM
([cost of each](payload-ram.md#first-version-without-it)).

## Entry

| Field | Width | Meaning |
|---|---|---|
| `valid` | 1 | In use |
| `rob_idx` | 3 | The instruction; gives its age, and indexes the payload RAM |
| `unit` | 3 | Which unit runs it, from the [Decoder](../../shared/decoder.md) |
| `fmt` | 3 | Immediate format, for the [immediate generator](execute.md#immediate-generator) |
| `ps1`, `ready1` | 6 + 1 | First source and whether its value is written |
| `ps2`, `ready2` | 6 + 1 | Second source |
| `pd`, `pd_valid` | 6 + 1 | Destination, if any |
| `lsq_idx` | 2 | Loads and stores: their load/store-queue entry |

33 bits per entry, 132 flip-flops for 4 entries. There is no `imm`, `op` or
`pc`: units read their operation from the instruction bits in the payload RAM,
and the immediate is built from the same bits at issue.

## Why one queue

A single queue needs fewer entries and wake-up comparators in total than one
reservation station per unit, and it goes naturally with issuing one
instruction per cycle.

## How it works

- **Insert:** into any free entry, from the [dispatcher](dispatcher.md).
- **Wake-up:** each cycle, every not-ready source compares its register with
  the result bus's `pd`. On a match it becomes ready. With one result bus port
  that is 2 comparators per entry, 8 in total.
- **Select:** among entries with both sources ready **and** whose unit can
  accept an operation this cycle, issue the **oldest** (smallest
  [age](reorder-buffer.md#indexes-and-age)). The entry is freed, and its
  `ps1`, `ps2` and `rob_idx` go to the PRF and the payload RAM.
- **Extra rules:**
  - a CSR instruction is ready only when `rob_idx == rob_head`: it runs only
    when every older instruction has committed
    ([CSR unit](execute.md#csr-unit));
  - nothing that needs the result bus next cycle is issued while a slower unit
    has reserved it ([result bus](execute.md#result-bus));
  - nothing issues in a cycle where the ROB uses the payload RAM's read port
    ([ports](payload-ram.md#ports)).
- **Flush:** every entry invalidated.

## Interface (proposed)

| Signal | Dir | Meaning |
|---|---|---|
| `insert_valid`, insert fields | in | From rename |
| `iq_full` | out | |
| `rb_valid`, `rb_pd`, `rb_pd_valid` | in | Result bus, for wake-up |
| `rob_head` | in | For age and the CSR rule |
| `unit_ready[...]` | in | Which units can accept now |
| `bus_reserved` | in | A slow unit owns the result bus next cycle |
| `hold_issue` | in | The ROB is using the payload RAM's read port |
| `issue_valid`, `issue_rob_idx`, `issue_unit`, `issue_fmt`, `issue_ps1`, `issue_ps2`, `issue_pd`, `issue_lsq_idx` | out | To the PRF, payload RAM, immediate generator and unit |
| `flush` | in | |

## Tests to have

- Insert with both sources ready → issues next cycle.
- Waiting on a register → issues only after it is written.
- Several ready entries → the oldest goes first, also after ROB indexes wrap.
- A unit that isn't ready → its entries wait, others still issue.
- A CSR instruction waits until it is the oldest.
- `hold_issue` → nothing issues that cycle, nothing is lost.
