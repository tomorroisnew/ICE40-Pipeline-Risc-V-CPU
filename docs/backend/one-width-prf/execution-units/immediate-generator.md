# one-width-prf: immediate generator

**Status:** ⬜ planned · **Roadmap:** [phase 2](../roadmap.md#phase-2-minimal-core)
· **Module:** `ImmediateGenerator`

Turns the instruction bits into the 32-bit immediate. Combinational. The ALU, BRU
and LSU each have one inside, so they only need the instruction and the register
values.

## Interface

| Signal | Dir | Meaning |
|---|---|---|
| `instr[31:0]` | in | The instruction |
| `imm[31:0]` | out | Its immediate |

## Formats

The opcode picks the format:

| Format | Instructions | `imm` |
|---|---|---|
| I | ALU immediates, loads, `jalr` | `sext(instr[31:20])` |
| S | Stores | `sext({instr[31:25], instr[11:7]})` |
| B | Branches | `sext({instr[31], instr[7], instr[30:25], instr[11:8], 0})` |
| U | `lui`, `auipc` | `{instr[31:12], 12'b0}` |
| J | `jal` | `sext({instr[31], instr[19:12], instr[20], instr[30:21], 0})` |

`sext` copies the sign bit, always `instr[31]`, into the upper bits.

## Cost

**Three copies cost the same as one:** 67 LUTs. All copies read the same
[payload RAM](../payload-ram.md) output, so Yosys sees identical logic
and keeps one. A unit that stores the instruction in its own register first pays
for its own copy. Building only the formats each unit uses would bring the three
to 51 LUTs.

It adds about one level of logic ahead of the ALU's adder.

## Tests to have

- Every format, with positive and negative immediates.
