# one-width-prf: ALU

**Status:** ⬜ planned · **Roadmap:** [phase 2](../roadmap.md#phase-2-minimal-core)
· **Module:** `PrfAlu`

Arithmetic, logic, shifts, compares, `lui` and `auipc`, in 1 cycle.
Combinational: it holds no state.

## Interface

Only the [shared signals](README.md#interface-every-unit-shares). It never raises
`wb_flush`. In phase 2 it is the only unit, so its outputs are the result bus.

## What it does

1. Build `imm` with the [immediate generator](immediate-generator.md).
2. Pick the operands and operation from the opcode:

| Instruction | `instr[6:0]` | `a` | `b` | Operation |
|---|---|---|---|---|
| Register (`add`, `sub`, …) | `0110011` | `rs1_value` | `rs2_value` | `{instr[30], funct3}` |
| Immediate (`addi`, …) | `0010011` | `rs1_value` | `imm` | `{0, funct3}`; for `srli`/`srai`, `{instr[30], funct3}` |
| `lui` | `0110111` | 0 | `imm` | add |
| `auipc` | `0010111` | `pc` | `imm` | add |

3. Compute:

| Operation | Result | Operation | Result |
|---|---|---|---|
| `0000` | `a + b` | `0100` | `a ^ b` |
| `1000` | `a - b` | `0101` | `a >> b[4:0]` |
| `0001` | `a << b[4:0]` | `1101` | `a >>> b[4:0]` (signed) |
| `0010` | `a < b` (signed) | `0110` | `a \| b` |
| `0011` | `a < b` (unsigned) | `0111` | `a & b` |

4. Send it: `wb_valid = valid`, `wb_value = result`, `wb_pd = pd`,
   `wb_rob_idx = rob_idx`.

**The classic bug:** in `addi`, `instr[30]` is part of the immediate. Using it as
the subtract bit turns `addi x1, x2, 1024` into a subtraction.

In SystemVerilog, `>>>` only shifts the sign in if the operand is signed:
`$signed(a) >>> b[4:0]`.

## Tests to have

- Every operation with random operands, against an expression in the testbench.
- `addi` with `imm[10] = 1`, `srai` of a negative number, `lui`, `auipc`.
- `slt` and `sltu` where the signed and unsigned answers differ.
