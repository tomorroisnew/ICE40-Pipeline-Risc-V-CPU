# one-width-prf: payload RAM

**Status:** ✅ implemented and tested · **Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core)
· **Module:** `PrfPayloadRam` ([source](../../../src/core/backend/one-width-prf/PrfPayloadRam.sv),
[test](../../../tb/core/tb_PrfPayloadRam.sv))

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

**Today the module stores the whole 65-bit `cpu_pkg::instruction_entry_t`,
`address[1:0]` included, so it takes 5 block RAMs.** Storing
`{instruction, address[31:2], pred_taken}` and putting `2'b00` back on the
read side brings it to 4.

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
depth unused. Block RAM isn't needed for program memory on the FPGA (code and
data live in SPRAM, [memory on the UP5K](../../fpga.md#memory-on-the-up5k)), so
the blocks are free to spend here.

## Ports

- **Write** (1 per cycle): from the [dispatcher](dispatcher.md) (`wdata`, `we`),
  at `rob_idx`, the ROB's tail.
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

## Interface

| Signal | Dir | Meaning |
|---|---|---|
| `clk` | in | |
| `rst` | in | Unused: block RAM has no reset |
| `we`, `wdata`, `w_rob_idx[2:0]` | in | From the dispatcher: `we = pop0`, `wdata` a `cpu_pkg::instruction_entry_t`; `w_rob_idx` is the ROB's tail |
| `r_rob_idx[2:0]` | in | The issuing instruction's `rob_idx` (later also the ROB head, when commit needs `pc`) |
| `payload` | out | `cpu_pkg::instruction_entry_t`, registered on the falling edge; to the immediate generator, the units and the ROB |

The array is declared `logic [$bits(wdata)-1:0] paylods [8]`: plain vectors,
because Yosys shrinks an array of structs to 1 bit per row, and `$bits` of
the signal, because Yosys can't parse `$bits` of a package type.

## Tests

`make test MODULE=PrfPayloadRam WAVES=0`. Inputs change after the rising
edge, as in the core; the testbench checks the read after the falling edge
against a model of the 8 rows, and that `payload` doesn't change between
falling edges.

- **Directed:** all 8 rows written and read back; all-ones and all-zeros rows
  and `address[1:0]` survive; `we = 0` writes nothing; a write changes only its
  row; a write and a read of different rows in one cycle, the written row
  readable the next cycle; the same row written and read in one cycle (the
  read sees the old value: the read is mid-cycle, the write at the end); the
  output holds between reads.
- **Random:** 20,000 cycles of random writes and reads against the model.
- **Checked against bugs:** each of these, put in on purpose, makes it fail:
  `we` ignored, 4 rows instead of 8, read on the rising edge, a combinational
  read, a wrong write index, `pred_taken` dropped.

## Later: 2-wide

A 2-wide rename writes two entries per cycle, but a block RAM has one write
port. The two instructions of a pair always get consecutive ROB indexes, one
even and one odd, so split the RAM into an even bank and an odd bank: each
gets exactly one write.

## Tests to have

- Write every index, read it back.
- Write and read in consecutive cycles: the read sees the new data.
- A commit-side read holds issue for exactly that cycle.
