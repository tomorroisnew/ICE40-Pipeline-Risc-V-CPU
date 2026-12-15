# Execution units

**Status:** ⬜ planned · **Roadmap:** SIU0 in [step 4](../roadmap.md#step-4-minimal-out-of-order-core),
Branch Unit in [step 5](../roadmap.md#step-5-branch-unit-and-recovery), SIU1 in
[step 7](../roadmap.md#step-7-two-wide-dispatch), Control Unit and M in
[step 8](../roadmap.md#step-8-control-unit-traps-and-m-extension), FPU later

Each unit takes a micro-op with both operands ready from its
[reservation station](reservation-stations.md), computes, and broadcasts a
[CDB packet](../conventions.md#cdb-packet). The Load/Store Unit has
[its own page](load-store-unit.md).

| Unit | Executes | Latency |
|---|---|---|
| [SIU0](#siu0-and-siu1) (simple integer unit) | RV32I ALU instructions, `lui`, `auipc` | 1 |
| [SIU1](#siu0-and-siu1) | Same as SIU0, plus the M extension | 1 / mul ~3 / div ~33 |
| [Branch Unit](#branch-unit) | `beq bne blt bge bltu bgeu`, `jal`, `jalr` | 1 |
| [Control Unit](#control-unit) | `csrrw csrrs csrrc` and immediate forms | 1 |
| [FPU](#fpu) | F extension | many (deferred) |

## SIU0 and SIU1

**ALU operations:** `ADD SUB SLL SLT SLTU XOR SRL SRA OR AND`. A compact op
code is `{instr[30], funct3}`: `instr[30]` separates `SUB` from `ADD` and
`SRA` from `SRL`.

Careful with the immediate forms: for `addi`, `instr[30]` is part of the
immediate, so it must **not** turn `addi` into a subtract. It only matters for
`srai`. Use `{instr[30], funct3}` for R-type and for shift-immediates, and
`{0, funct3}` for other I-type instructions.

- `lui`: result = `imm`. `auipc`: result = `pc + imm`.
- Shifts use only the low 5 bits of the shift amount.
- `slt` compares signed, `sltu` unsigned.

**M extension (SIU1):**

| Instruction | Result |
|---|---|
| `mul` | low 32 bits of `rs1 × rs2` |
| `mulh`, `mulhsu`, `mulhu` | high 32 bits, for signed×signed, signed×unsigned, unsigned×unsigned |
| `div`, `divu` | quotient, rounded toward zero |
| `rem`, `remu` | remainder, with the sign of the dividend |

Special cases defined by the spec (no exceptions are raised):

| Case | Quotient | Remainder |
|---|---|---|
| Divide by zero | all ones (`-1`, or `0xFFFFFFFF` unsigned) | the dividend |
| `-2^31 / -1` (signed overflow) | `-2^31` | 0 |

In simulation the `*` operator is fine. On the iCE40, a 32×32 multiply uses 4
of the 8 DSP blocks (`SB_MAC16`), and divide is iterative, one bit per cycle. A
multi-cycle unit must [cancel on flush](../conventions.md#redirect-and-flush)
and must not accept a new operation while busy (`unit_ready = 0`).

## Branch Unit

For each branch or jump, compute:

| | Conditional branch | `jal` | `jalr` |
|---|---|---|---|
| Taken? | compare `rs1`, `rs2` (`funct3`: eq, ne, lt, ge, ltu, geu) | always | always |
| Target | `pc + imm` | `pc + imm` | `(rs1 + imm) & ~1` |
| Result on CDB (`value`) | none | `pc + 4` | `pc + 4` |

- Actual next PC = taken ? target : `pc + 4`.
- `mispredict = (actual next PC ≠ pred_next_pc)`, and
  `redirect_pc` = actual next PC. `pred_next_pc` comes from the front end with
  the instruction ([micro-op](../conventions.md#micro-op)); for `jal` and
  `jalr` it is `pc + 4` until they are predicted
  ([D6](../decisions.md#d6-predict-jal-in-fetch)), so they always count as
  mispredicted.
- If the instruction is taken and the target isn't 4-byte aligned
  (`target[1:0] ≠ 0`), report an exception with cause 0 (instruction address
  misaligned) instead.
- The Branch Unit doesn't need to know how the front end predicts
  ([Branch Predictor](branch-predictor.md#checking-predictions-later)).

The ROB acts on `mispredict` only at commit
([control flow](../control-flow.md#branch-mispredict)).

## Control Unit

Executes CSR instructions and holds the CSRs. Reading a CSR has no side
effects, but writing one can change how later instructions behave, so CSR
instructions run **non-speculatively**: only once all older instructions have
committed. Two simple ways:

- the Control Unit waits until the instruction's tag equals `rob_head`; or
- the dispatcher stops dispatching after a CSR instruction until it commits.

| Instruction | Effect | Result on CDB |
|---|---|---|
| `csrrw` | `csr ← rs1` | old `csr` |
| `csrrs` | `csr ← csr \| rs1` (no write if `rs1 = x0`) | old `csr` |
| `csrrc` | `csr ← csr & ~rs1` (no write if `rs1 = x0`) | old `csr` |
| `csrrwi/si/ci` | same, with the 5-bit zero-extended immediate `instr[19:15]` | old `csr` |

**First CSR set** (machine mode only):

| CSR | Address | Notes |
|---|---|---|
| `mstatus` | `0x300` | `MIE`, `MPIE`; the rest reads 0 |
| `misa` | `0x301` | Reports RV32I (+M when added). Writes are ignored. |
| `mtvec` | `0x305` | Trap handler address (direct mode) |
| `mscratch` | `0x340` | Scratch register for trap handlers |
| `mepc` | `0x341` | PC of the trapping instruction (written at commit) |
| `mcause` | `0x342` | Exception code (written at commit) |
| `mtval` | `0x343` | May read 0 |
| `mhartid` | `0xF14` | Read-only 0 |
| `mcycle`, `minstret` | `0xB00`, `0xB02` | 64-bit counters: low halves here, high halves at `+0x80` (`mcycleh`, `minstreth`). `minstret` counts commits. |
| `cycle`, `instret` | `0xC00`, `0xC02` | Read-only copies of the counters (high halves at `+0x80`) |

Accessing a CSR that doesn't exist, or writing one whose address marks it
read-only (`csr[11:10] = 11`, e.g. `mhartid`, `cycle`), is an illegal
instruction (cause 2). The trap port from the ROB writes `mepc` and `mcause`,
and the ROB reads `mtvec` and `mepc` for redirects
([ROB interface](reorder-buffer.md#interface-proposed)).

When assembling CSR instructions, GCC 12 and later need `_zicsr` in the
architecture: `-march=rv32i_zicsr` ([verification](../verification.md#building-test-programs)).

## FPU

Deferred until the integer core works
([D1](../decisions.md#d1-out-of-order-back-end-simulation-first)). The F
extension also needs a separate floating-point register file, its own
Scoreboard entries, and `fcsr`.

## Sharing the CDB

With fewer CDB ports than units, an arbiter grants the ports each cycle (oldest
first, or a fixed priority). Each unit keeps its result in an output register
until granted, and reports `unit_ready = 0` while that register is full and
not being granted. Starting with one unit and one port avoids this entirely.

## Tests to have

- ALU: every operation against a reference expression in the testbench,
  including `addi` with `imm[10] = 1` and `srai`.
- M: the special cases above, and random operands against `*`, `/` and `%`.
- Branch Unit: every condition both ways, both prediction cases, `jalr` with
  an odd target (bit 0 cleared), and a misaligned target.
