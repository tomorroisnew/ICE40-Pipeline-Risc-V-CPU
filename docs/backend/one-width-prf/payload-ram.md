# one-width-prf: payload RAM

**Status:** ⬜ planned · **Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core)
· **Module:** `PrfPayloadRam`

Holds the wide fields of each instruction in flight, which are written once at
rename and read once at issue. They live in block RAM, indexed by ROB index,
so the [issue queue](issue-queue.md) and the [ROB](reorder-buffer.md) don't
keep them in flip-flops.

## Entry

Written at rename, at the instruction's ROB index:

| Field | Width | Meaning |
|---|---|---|
| `instr[31:0]` | 32 | The whole instruction: opcode, `rd`, `funct3`, `rs1`, `rs2`, `funct7`, and with them every immediate format, the CSR address and `zimm` |
| `pc[31:2]` | 30 | The instruction's address (the low 2 bits are always 0) |
| `pred_taken` | 1 | The front end's prediction, for the BRU ([predicted direction](#predicted-direction)) |

63 bits, so **4 block RAMs** side by side (16 bits wide each, 64 bits per
row). Only 8 of their 256 rows are used.

**Why the whole instruction:** the decoder has already used the opcode, and
`unit` and `fmt` travel in the issue-queue entry, but they don't tell `lui`
(`rd = imm`) from `auipc` (`rd = pc + imm`): both go to the ALU with `fmt` U,
and only the opcode (bit 5) differs. Dropping the opcode would save nothing
anyway: 4 block RAMs hold 64 bits per row, and 56 bits would leave 8 unused.
`pc[1:0]` stays out, because instructions are 4-byte aligned (no C extension)
and 65 bits would need a fifth block RAM.

The immediate isn't stored decoded: the raw bits contain every format, and the
single [immediate generator](execute.md#immediate-generator) after this RAM
builds it at issue. The units also read their operation (`funct3`, `instr[30]`)
straight from these bits, so the issue queue needs no `op` field.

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
return-address stack), store `pred_next_pc` too: 30 more bits, 93 in all, so 6
block RAMs.

## Interface (proposed)

| Signal | Dir | Meaning |
|---|---|---|
| `clk` | in | |
| `we`, `waddr[2:0]`, `wdata[62:0]` | in | From rename: `{instr[31:0], pc[31:2], pred_taken}` |
| `raddr[2:0]` | in | Issuing `rob_idx`, or the ROB head when commit needs `pc` |
| `rdata[62:0]` | out | To the immediate generator, the units and the ROB |

## Later: 2-wide

A 2-wide rename writes two entries per cycle, but a block RAM has one write
port. The two instructions of a pair always get consecutive ROB indexes, one
even and one odd, so split the RAM into an even bank and an odd bank: each
gets exactly one write.

## Tests to have

- Write every index, read it back.
- Write and read in consecutive cycles: the read sees the new data.
- A commit-side read holds issue for exactly that cycle.
