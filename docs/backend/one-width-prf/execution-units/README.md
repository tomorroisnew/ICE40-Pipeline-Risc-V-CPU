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
| [Immediate generator](immediate-generator.md) | Not a unit: a small module inside the ALU, BRU and LSU | 0 | [2](../roadmap.md#phase-2-minimal-core) |

These pages cover how the units work in this back end. The exact RISC-V rules
for each instruction are the same for every back end, so they stay in
[functional units](../../../shared/functional-units.md).

## Interface every unit shares

| Signal | Dir | From / to | Meaning |
|---|---|---|---|
| `valid` | in | Issue queue | `execute_ready`, and `unit` is this unit |
| `rs1_value`, `rs2_value` | in | [PRF](../physical-register-file.md) | The operands |
| `instr`, `pc`, `pred_taken` | in | [Payload RAM](../payload-ram.md) | Each unit picks the bits it needs |
| `pd`, `rob_idx` | in | Issue queue | Copied to the result bus |
| `flush` | in | [ROB](../reorder-buffer.md) | Drop what it is doing |
| `result` | out | [Result bus](../result-bus.md#the-packet) | One `prf_exec_result_t` per instruction |
| `taken` | in | Result bus | The result went out. If not, the unit holds it ([how](../result-bus.md#two-results-in-one-cycle)) |
| `unit_ready` | out | Issue queue | It can take an instruction this cycle |

The operands and payload come straight from the RAMs, the rest from a small
register shared by all units ([below](#the-register-before-execute)). Each unit page lists only its extra signals.

```mermaid
flowchart LR
    IQ[Issue queue] -- "ps1, ps2" --> PRF[(PRF)]
    IQ -- rob_idx --> PL[(Payload RAM)]
    IQ -- "valid, unit, pd, rob_idx" --> R[Register<br/>before execute]
    PRF -- operands --> U[ALU · BRU · LSU<br/>CSR unit · MDU]
    PL -- "instr, pc, pred_taken" --> U
    R --> U
    U --> RB{{Result bus}}
```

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

### The register before execute

The units work in the cycle after issue, so everything they need must be held
until then. The PRF and payload RAM do that themselves: their outputs change only
at the rising edge ([read edge](../physical-register-file.md#read-edge)). The rest
comes from the issue queue and needs a register: `valid`, `unit`, `pd` and
`rob_idx`, 13 flip-flops.

`valid` is cleared by `rst` and `flush`, so a wrong-path instruction never reaches
a unit after a flush.

## Tests to have

- Back-to-back independent ALU instructions issue every cycle.
- A dependent chain issues every 2 cycles and gets the right values.
- An instruction issuing in the same cycle as a flush produces no result.
