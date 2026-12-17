# one-width-prf: payload RAM

**Status:** ⬜ planned, as an optimization · **Roadmap:** [phase 6](roadmap.md#phase-6-fit-the-up5k)
· **Module:** `PrfPayloadRam`

Holds the wide fields of each instruction in flight, which are written once at
rename and read once at issue. They live in block RAM, indexed by ROB index,
so the [issue queue](issue-queue.md) and the [ROB](reorder-buffer.md) don't
keep them in flip-flops.

## Entry

Written at rename, at the instruction's ROB index:

| Field | Width | Meaning |
|---|---|---|
| `instr[31:7]` | 25 | Everything after the opcode: `rd`, `funct3`, `rs1`, `rs2`, `funct7`, and with them every immediate format, the CSR address and `zimm` |
| `pc[31:2]` | 30 | The instruction's address (the low 2 bits are always 0) |
| `pred_taken` | 1 | The front end's prediction, for the BRU ([predicted direction](#predicted-direction)) |

56 bits, so **4 block RAMs** side by side (16 bits wide each). Only 8 of their
256 rows are used.

The immediate isn't stored decoded: the raw bits contain every format, and the
single [immediate generator](execute.md#immediate-generator) after this RAM
builds it at issue. The units also read their operation (`funct3`, `instr[30]`)
straight from these bits, so the issue queue needs no `op` field.

## First version: without it

The payload RAM saves space; it isn't needed for the core to work. Until it
exists, the [issue-queue](issue-queue.md) entries carry these fields
themselves: the dispatcher sends the whole `instruction` in
`cpu_pkg::prf_issue_entry_t`, and `pc` and `pred_taken` join it when the BRU,
`auipc` and `jal` need them. The entry and the code reading it change in one
place each when the fields move out, because they travel as one struct.

| Version | Bits per issue-queue entry | 4 entries |
|---|---:|---:|
| Now: `instruction`, no `pc` | 61 | 244 flip-flops |
| With `pc` and `pred_taken` | 94 | 376 flip-flops |
| Wide fields in the payload RAM, `rob_idx` in the entry | ~32 | ~128 flip-flops |

Each wide field also needs a 4-to-1 multiplexer to read out the issuing entry.
Moving them saves roughly 250 flip-flops and a couple of hundred LUTs, for 4
block RAMs. It needs `rob_idx`, so it comes after the ROB; it is planned for
when the core has to [fit the UP5K](roadmap.md#phase-6-fit-the-up5k).

## Why a payload RAM

Kept in flip-flops, these fields would cost about 380 of them: a 32-bit
immediate in each of the 4 issue-queue entries and a 32-bit `pc` in each of the
8 ROB entries, plus the multiplexers to read them. That's about 7% of the UP5K
for values that are written once and read once. The iCE40 has no small
distributed RAM, so block RAM is the place for them, even with most of its
depth unused. The cost is 4 block RAMs that the instruction memory can't use
on the FPGA (about 2 KB, [memory on the UP5K](../../fpga.md#memory-on-the-up5k)).

## Ports

- **Write** (1 per cycle): from the [dispatcher](dispatcher.md), at `alloc_idx`.
- **Read** (1 per cycle), shared by two users:
  - **Issue:** the issuing instruction's `rob_idx`, read on the same edge as
    the [PRF](physical-register-file.md). The output goes to the immediate
    generator and to the units.
  - **Commit:** an exception needs `pc` for `mepc`, and `fence.i` needs
    `pc + 4`. When the ROB head is one of those, the ROB takes the read port
    for one cycle and the issue queue issues nothing in that cycle. Both are
    rare, so the cost is negligible. Mispredicts don't need it: their target is
    in the [redirect register](reorder-buffer.md#redirect-register).

Build it like the PRF: write on the rising edge, read on the falling edge. An
instruction renamed in one cycle issues at the earliest in the next one, so a
read always sees its write. Its read address also comes from the issue queue's
select, so the PRF's [read-edge trade-off](physical-register-file.md#read-edge)
applies here too.

No reset and no flush: an entry is only read for a ROB index that is in use,
and every such entry was written at rename.

### Predicted direction

The front end sends `pred_taken` and `pred_next_pc`
([boundary](../../conventions.md#boundary-signals)). This back end keeps only
`pred_taken`, and the BRU rebuilds the predicted next PC as
`pred_taken ? pc + imm : pc + 4`. That holds as long as the front end only
predicts direct targets (`pc + imm`). If it ever predicts `jalr` targets (a
return-address stack), store `pred_next_pc` too: 30 more bits, still 4 block
RAMs.

## Interface (proposed)

| Signal | Dir | Meaning |
|---|---|---|
| `clk` | in | |
| `we`, `waddr[2:0]`, `wdata[55:0]` | in | From rename |
| `raddr[2:0]` | in | Issuing `rob_idx`, or the ROB head when commit needs `pc` |
| `rdata[55:0]` | out | To the immediate generator, the units and the ROB |

## Later: 2-wide

A 2-wide rename writes two entries per cycle, but a block RAM has one write
port. The two instructions of a pair always get consecutive ROB indexes, one
even and one odd, so split the RAM into an even bank and an odd bank: each
gets exactly one write.

## Tests to have

- Write every index, read it back.
- Write and read in consecutive cycles: the read sees the new data.
- A commit-side read holds issue for exactly that cycle.
