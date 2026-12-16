# Functional units

What each kind of unit computes, as the RISC-V spec defines it. This is the same
for every back end; how units are scheduled, fed and connected is in each
[back end's](../backend/README.md) own pages. The unit classes match the
[Decoder's](decoder.md) `unit` output.

| Class | Executes | Typical latency |
|---|---|---|
| [ALU](#alu) | RV32I arithmetic, logic, shifts, compares, `lui`, `auipc` | 1 |
| [MDU](#mdu-multiply-and-divide) | M extension: `mul*`, `div*`, `rem*` | mul ~3, div ~33 |
| [BRU](#bru-branches-and-jumps) | `beq bne blt bge bltu bgeu`, `jal`, `jalr` | 1 |
| [LSU](#loads-and-stores) | `lb lh lw lbu lhu`, `sb sh sw` | 1–2 |
| [CSR](#csr-unit) | `csrrw csrrs csrrc` and immediate forms | 1 |
| [FPU](#fpu) | F extension | deferred |

## ALU

**Operations:** `ADD SUB SLL SLT SLTU XOR SRL SRA OR AND`. A compact op code is
`{instr[30], funct3}`: `instr[30]` separates `SUB` from `ADD` and `SRA` from
`SRL`.

Careful with the immediate forms: for `addi`, `instr[30]` is part of the
immediate, so it must **not** turn `addi` into a subtract. It only matters for
`srai`. Use `{instr[30], funct3}` for R-type and for shift-immediates, and
`{0, funct3}` for other I-type instructions.

- `lui`: result = `imm`. `auipc`: result = `pc + imm`.
- Shifts use only the low 5 bits of the shift amount.
- `slt` compares signed, `sltu` unsigned.

## MDU (multiply and divide)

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
of the 8 DSP blocks (`SB_MAC16`), and divide is iterative, one bit per cycle.
A multi-cycle unit must be able to **cancel** its operation on a flush, and
must say when it is busy.

## BRU (branches and jumps)

| | Conditional branch | `jal` | `jalr` |
|---|---|---|---|
| Taken? | compare `rs1`, `rs2` (`funct3`: eq, ne, lt, ge, ltu, geu) | always | always |
| Target | `pc + imm` | `pc + imm` | `(rs1 + imm) & ~1` |
| Writes `rd` | no | `pc + 4` | `pc + 4` |

- Real next PC = taken ? target : `pc + 4`.
- `mispredict = (real next PC ≠ predicted next PC)`. The predicted next PC
  is `pred_taken ? pc + imm : pc + 4`, from the `pred_taken` that came from
  the front end with the instruction
  ([boundary rules](../conventions.md#boundary-rules)); once `jalr` is
  predicted it comes as `pred_next_pc` instead. Until `jal`/`jalr` are
  predicted, their `pred_taken` is 0, so they always count as mispredicted
  ([predicting `jal`](../frontend/branch-predictor.md#later)).
- If a taken target isn't 4-byte aligned (`target[1:0] ≠ 0`), raise an
  exception with cause 0 (instruction address misaligned) instead.
- The unit never needs to know how the front end predicts
  ([Branch Predictor](../frontend/branch-predictor.md#checking-predictions-later)).

## Loads and stores

The data port is 32 bits wide, with a byte-write mask
([memory ports](memory-system.md#memory-ports)). For address `a = rs1 + imm`:

| Access | Allowed `a[1:0]` | Write mask | Load result |
|---|---|---|---|
| byte | any | `0001 << a[1:0]` | byte at lane `a[1:0]`, sign- (`lb`) or zero-extended (`lbu`) |
| half | `00`, `10` | `0011 << a[1:0]` | half at `a[1]`, sign- (`lh`) or zero-extended (`lhu`) |
| word | `00` | `1111` | the word |

For a store, the data is copied into the right lane: `sb` puts `rs2[7:0]` into
byte `a[1:0]`, `sh` puts `rs2[15:0]` into the half at `a[1]`.

| Fault | Cause |
|---|---|
| Misaligned load | 4 |
| Load from an unmapped address | 5 |
| Misaligned store | 6 |
| Store to an unmapped address | 7 |

Raising an exception on misaligned accesses is allowed by the spec, and much
simpler than splitting the access in two. Check alignment and ask the
[Memory Mapper](memory-system.md#memory-mapper) whether the address exists when
the address is computed, so the fault is known before the instruction retires.

## CSR unit

| Instruction | Effect | Writes `rd` |
|---|---|---|
| `csrrw` | `csr ← rs1` | old `csr` |
| `csrrs` | `csr ← csr \| rs1` (no write if `rs1 = x0`) | old `csr` |
| `csrrc` | `csr ← csr & ~rs1` (no write if `rs1 = x0`) | old `csr` |
| `csrrwi/si/ci` | same, with the 5-bit zero-extended immediate `instr[19:15]` | old `csr` |

Writing a CSR changes how later instructions behave, so **CSR instructions
must not run speculatively**: an out-of-order back end runs them only once
every older instruction has retired.

**First CSR set** (machine mode only):

| CSR | Address | Notes |
|---|---|---|
| `mstatus` | `0x300` | `MIE`, `MPIE`; the rest reads 0 |
| `misa` | `0x301` | Reports RV32I (+M when added). Writes are ignored. |
| `mtvec` | `0x305` | Trap handler address (direct mode) |
| `mscratch` | `0x340` | Scratch register for trap handlers |
| `mepc` | `0x341` | PC of the trapping instruction (written when the trap is taken) |
| `mcause` | `0x342` | Exception code (written when the trap is taken) |
| `mtval` | `0x343` | May read 0 |
| `mhartid` | `0xF14` | Read-only 0 |
| `mcycle`, `minstret` | `0xB00`, `0xB02` | 64-bit counters: low halves here, high halves at `+0x80` (`mcycleh`, `minstreth`). `minstret` counts retired instructions. |
| `cycle`, `instret` | `0xC00`, `0xC02` | Read-only copies of the counters (high halves at `+0x80`) |

Accessing a CSR that doesn't exist, or writing one whose address marks it
read-only (`csr[11:10] = 11`, e.g. `mhartid`, `cycle`), is an illegal
instruction (cause 2). On a small FPGA the 64-bit counters cost 128 flip-flops;
32-bit counters (high halves reading 0) are a reasonable saving.

When assembling CSR instructions, GCC 12 and later need `_zicsr` in the
architecture: `-march=rv32i_zicsr` ([verification](../verification.md#building-test-programs)).

## FPU

Deferred until the integer core works. The F extension also needs a separate
floating-point register file, renaming for it, and `fcsr`.

## Tests to have

- ALU: every operation against a reference expression in the testbench,
  including `addi` with `imm[10] = 1` and `srai`.
- MDU: the special cases above, and random operands against `*`, `/` and `%`.
- BRU: every condition both ways, both prediction cases, `jalr` with an odd
  target (bit 0 cleared), and a misaligned target.
- Loads/stores: every size and offset against a byte-array model; misaligned
  and unmapped accesses fault.
