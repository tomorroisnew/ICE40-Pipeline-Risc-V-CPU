# Decoder

**Status:** 🟡 partly implemented · **Used by:** every back end ([boundary](../conventions.md#front-end-and-back-end))

**So far** ([source](../../src/core/backend/shared/Decoder.sv),
[test](../../tb/core/tb_Decoder.sv)): `rs1`, `rs2`, `rd`, `unit`
(`cpu_pkg::execution_units_e`) and `write_register` (this page's `writes_rd`),
the outputs the [dispatcher](../backend/one-width-prf/dispatcher.md#dispatch)
uses today. `write_register` comes from the opcode and `rd ≠ 0`: in stores and
branches, bits 11:7 are immediate bits.

**Still to do:**

- Phase 5: send `mul*`/`div*`/`rem*` to the MDU (they go to the ALU now), and
  set `write_register` for CSR instructions. The testbench reports both as
  TODO without failing.
- The other outputs below: `uses_rs1`/`uses_rs2`, immediates, `kind`,
  exceptions.

Turns a 32-bit instruction into the fields a back end needs: which kind of unit
runs it, the operation, the registers it reads and writes, and its immediate.
It is purely combinational and knows nothing about renaming, queues or timing,
so every back end can use the same `Decoder` module. A 2-wide back end uses
two copies.

## Interface (proposed)

| Signal | Dir | Meaning |
|---|---|---|
| `instruction[31:0]` | in | The instruction |
| `unit` | out | Unit class: `ALU`, `MDU`, `BRU` (branch), `LSU`, `CSR`, or `NONE` (see [no-unit instructions](#instructions-that-need-no-unit)) |
| `op` | out | Operation within the unit (see [functional units](functional-units.md)). A back end may skip it and let units read `funct3`/`funct7` from the instruction bits ([one-width-prf](../backend/one-width-prf/execution-units/immediate-generator.md)). |
| `rd`, `rs1`, `rs2` [4:0] | out | Register fields |
| `uses_rs1`, `uses_rs2` | out | The instruction really reads this source ([table](#which-sources-an-instruction-reads)) |
| `writes_rd` | out | The instruction writes a register and `rd ≠ x0` |
| `imm[31:0]` | out | Decoded, sign-extended immediate |
| `fmt` | out | Immediate format: I, S, B, U, J or none. For a back end that builds `imm` later from the stored instruction bits. [one-width-prf](../backend/one-width-prf/execution-units/immediate-generator.md) uses neither `imm` nor `fmt`: its units read the opcode. |
| `kind` | out | `normal`, `branch`, `store`, `mret`, `fence_i` (what commit must do) |
| `exception`, `cause[3:0]` | out | Illegal instruction, `ecall` or `ebreak` |

Each back end maps unit classes to its own units. For example, the
[one-width-prf](../backend/one-width-prf/README.md) back end has one ALU and
one MDU, while [two-width-ooo](../backend/two-width-ooo/README.md) runs `ALU`
work on SIU0 or SIU1 and `MDU` work on SIU1.

## Decode table

RV32I + M opcodes (`instr[6:0]`):

| Opcode | Instructions | Format | Unit |
|---|---|---|---|
| `0110111` | `lui` | U | ALU |
| `0010111` | `auipc` | U | ALU |
| `0010011` | `addi slti sltiu xori ori andi slli srli srai` | I | ALU |
| `0110011` | `add sub sll slt sltu xor srl sra or and` | R | ALU; `funct7 = 0000001`: `mul* div* rem*` → MDU |
| `1101111` | `jal` | J | BRU |
| `1100111` | `jalr` | I | BRU |
| `1100011` | `beq bne blt bge bltu bgeu` | B | BRU |
| `0000011` | `lb lh lw lbu lhu` | I | LSU |
| `0100011` | `sb sh sw` | S | LSU |
| `0001111` | `fence`, `fence.i` | I | NONE |
| `1110011` | `csrrw csrrs csrrc csrrwi csrrsi csrrci` | I | CSR |
| `1110011` | `ecall ebreak mret` | I | NONE |
| anything else | | | NONE, illegal instruction |

## Instructions that need no unit

These have nothing to compute. A back end marks them finished as soon as they
enter it, and acts on them when they retire ([control flow](../control-flow.md)):

| Instruction | Decoder output | At retirement |
|---|---|---|
| Unknown opcode / bad funct | `exception = 1`, `cause = 2` | Trap (illegal instruction) |
| `ecall` | `exception = 1`, `cause = 11` | Trap (environment call from M-mode) |
| `ebreak` | `exception = 1`, `cause = 3` | Trap (breakpoint) |
| `mret` | `kind = mret` | Redirect to `mepc` |
| `fence` | `kind = normal` | Nothing (single core, no caches) |
| `fence.i` | `kind = fence_i` | Flush and refetch from `pc + 4` |

## Immediates

All sign-extended from `instr[31]`:

| Format | Immediate bits |
|---|---|
| I | `instr[31:20]` |
| S | `{instr[31:25], instr[11:7]}` |
| B | `{instr[31], instr[7], instr[30:25], instr[11:8], 0}` |
| U | `{instr[31:12], 12'b0}` (already 32 bits) |
| J | `{instr[31], instr[19:12], instr[20], instr[30:21], 0}` |

CSR instructions use `instr[31:20]` as the CSR address, and the immediate forms
take a 5-bit zero-extended value from `instr[19:15]`.

## Which sources an instruction reads

Waiting on a register an instruction doesn't read creates a false dependency,
so back ends look only at the sources it uses:

| Format | `rs1` | `rs2` | `rd` |
|---|---|---|---|
| R | ✓ | ✓ | ✓ |
| I (ALU, loads, `jalr`) | ✓ | | ✓ |
| S (stores) | ✓ | ✓ | |
| B (branches) | ✓ | ✓ | |
| U, J | | | ✓ |
| CSR (`csrrw/s/c`) | ✓ | | ✓ |
| CSR immediate (`csrrwi/si/ci`) | | | ✓ |

## Tests to have

- A table-driven testbench: every RV32I and M instruction maps to the right
  unit, op, registers, `uses_rs*`, `writes_rd` and immediate.
- Every unused encoding in each opcode (bad `funct3`/`funct7`) is illegal.
- `rd = x0` gives `writes_rd = 0`.
