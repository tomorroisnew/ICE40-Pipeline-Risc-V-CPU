# one-width-prf: execution units

**Status:** ⬜ planned

The units that do the work: they take an issued instruction and put its result
on the [result bus](../result-bus.md). Each has its own page:

| Page | Runs | Cycles | Phase |
|---|---|---|---|
| [ALU](alu.md) | Arithmetic, logic, shifts, compares, `lui`, `auipc` | 1 | [2](../roadmap.md#phase-2-minimal-core) |
| [BRU](bru.md) | Branches, `jal`, `jalr` | 1 | [3](../roadmap.md#phase-3-branches) |
| [LSU](lsu.md) | Loads and stores | address 1, load 1–2 more | [4](../roadmap.md#phase-4-loads-and-stores) |
| [CSR unit](csr-unit.md) | CSR instructions, trap registers | 1 | [5](../roadmap.md#phase-5-system-instructions-and-m-extension) |
| [MDU](mdu.md) | Multiply, divide | mul ~3, div ~33 | [5](../roadmap.md#phase-5-system-instructions-and-m-extension) |

These pages cover how the units work in this back end. The exact RISC-V rules
for each instruction are the same for every back end, so they stay in
[functional units](../../../shared/functional-units.md).

## Interface every unit shares

| Signal | Dir | From / to | Meaning |
|---|---|---|---|
| `valid` | in | [Execute register](../execute-register.md) | This unit's `unit_valid` bit: an instruction for it |
| `rs1_value`, `rs2_value` | in | [PRF](../physical-register-file.md) | The operands |
| `instr`, `pc`, `pred_taken` | in | [Payload RAM](../payload-ram.md) | Each unit picks the bits it needs |
| `pd`, `rob_idx` | in | Execute register | Copied to the result bus |
| `flush` | in | [ROB](../reorder-buffer.md) | Drop what it is doing |
| `result` | out | [Result bus](../result-bus.md#the-packet) | One `prf_exec_result_t` per instruction |
| `taken` | in | Result bus | The result went out. If not, the unit holds it ([how](../result-bus.md#two-results-in-one-cycle)) |
| `unit_ready` | out | Issue queue | It can take an instruction this cycle |

All inputs belong to the instruction that issued in the cycle before. Each unit page
lists only its extra signals.

```mermaid
flowchart LR
    IQ[Issue queue] -- "ps1, ps2" --> PRF[(PRF)]
    IQ -- rob_idx --> PL[(Payload RAM)]
    IQ -- "unit, pd, rob_idx" --> R[Execute register]
    PRF -- operands --> U[ALU · BRU · LSU<br/>CSR unit · MDU]
    PL -- "instr, pc, pred_taken" --> U
    R --> U
    U --> RB{{Result bus}}
```

## Immediates

Each unit builds its own immediates from `instr`, only in the formats it uses:

| Unit | Formats |
|---|---|
| [ALU](alu.md#immediates) | I, U |
| [BRU](bru.md#immediates) | B, J, and I for `jalr` |
| [LSU](lsu.md#immediates) | I, S |

A shared module with all five formats would be written once, but the three units
together then take 67 LUTs instead of 51, and the only repeated line is the I
format. `instr[31]` is the sign bit in every format; copying it into the upper bits
makes the immediate 32 bits wide.

## Timing

| Cycle | Stage | What happens |
|---|---|---|
| 1 | Issue / read | The [issue queue](../issue-queue.md) selects one instruction. The PRF and payload RAM read on the rising edge that ends the cycle |
| 2 | Execute / write-back | A 1-cycle unit computes and drives the result bus. The PRF stores the value at the end of the cycle |
| 3 | | A dependent instruction, woken in cycle 2, can issue |

So dependent ALU instructions run one every 2 cycles, and independent ones every
cycle.

**No operand bypass** at first: a result reaches a waiting instruction only
through the PRF. A bypass would bring dependent chains to 1 per cycle, at the
cost of multiplexers on every operand. Add it once the core works.

## Tests to have

- Back-to-back independent ALU instructions issue every cycle.
- A dependent chain issues every 2 cycles and gets the right values.
- An instruction issuing in the same cycle as a flush produces no result.
