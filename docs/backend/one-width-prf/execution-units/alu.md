# one-width-prf: ALU

**Status:** ⬜ planned · **Roadmap:** [phase 2](../roadmap.md#phase-2-minimal-core)
· **Module:** `PrfAlu`

Arithmetic, logic, shifts, compares, `lui` and `auipc`, in 1 cycle.
Combinational, except for a register that holds a result the bus didn't take.

## Interface

Only the [shared signals](README.md#interface-every-unit-shares). It never raises
`flush`. In phase 2 it is the only unit, so it always gets the result bus. Once the
LSU exists it can lose it ([below](#holding-a-result)).

## What it does

1. Build `imm` ([below](#immediates)).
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

4. Send the [packet](../result-bus.md#the-packet): `done = valid`, `value` = the
   result, `pd` and `rob_idx` copied, `flush = 0`.

**The classic bug:** in `addi`, `instr[30]` is part of the immediate. Using it as
the subtract bit turns `addi x1, x2, 1024` into a subtraction.

In SystemVerilog, `>>>` only shifts the sign in if the operand is signed:
`$signed(a) >>> b[4:0]`.

## Immediates

| Format | Used by | `instr[6:0]` | `imm` |
|---|---|---|---|
| I | `addi`, `andi`, `slli`, … | `0010011` | `{{20{instr[31]}}, instr[31:20]}` |
| U | `lui`, `auipc` | `0110111`, `0010111` | `{instr[31:12], 12'b0}` |

For shifts, the amount is `imm[4:0]`, so the I format works for them too.

## Holding a result

When the result bus takes another unit's result, the ALU keeps its own in `held`,
sets `unit_ready = 0`, and offers it again
([how and why](../result-bus.md#two-results-in-one-cycle)). `flush` clears `held`.

In phase 2 this can't happen, so the ALU can leave it out and keep `unit_ready` at 1.

## Tests to have

- A result that isn't taken for a few cycles: it stays the same, `unit_ready` is 0,
  and it goes out once. A flush meanwhile drops it.
- Every operation with random operands, against an expression in the testbench.
- Positive and negative immediates, `addi` with `imm[10] = 1`, `srai` of a negative number, `lui`, `auipc`.
- `slt` and `sltu` where the signed and unsigned answers differ.
