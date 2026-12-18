# one-width-prf: CSR unit

**Status:** ⬜ planned ·
**Roadmap:** [phase 5](../roadmap.md#phase-5-system-instructions-and-m-extension)
· **Module:** `PrfCsr`

Holds the control and status registers (CSRs): runs the instructions that read
and write them in 1 cycle, and saves the state of a trap. The list of CSRs is in
[functional units](../../../shared/functional-units.md#csr-unit).

## Interface

The [shared signals](README.md#interface-every-unit-shares), plus:

| Signal | Dir | From / to | Meaning |
|---|---|---|---|
| `commit` | in | ROB | Count one more instruction in `minstret` |
| `trap_valid`, `trap_pc`, `trap_cause` | in | ROB | A trap is taken: write `mepc` and `mcause` |
| `mtvec`, `mepc` | out | Redirect multiplexer | Where a trap goes, and where `mret` returns |

## What it does

The CSR address is `instr[31:20]`. The operand is `rs1_value`, or the 5-bit
`instr[19:15]` when `funct3[2]` is 1.

| `funct3[1:0]` | Instruction | New CSR value |
|---|---|---|
| `01` | `csrrw`, `csrrwi` | operand |
| `10` | `csrrs`, `csrrsi` | `csr \| operand` |
| `11` | `csrrc`, `csrrci` | `csr & ~operand` |

- `rd` gets the **old** value.
- Set and clear don't write when `instr[19:15]` is 0.
- A CSR that doesn't exist, or a write to a read-only one, sends `wb_flush` with
  code 2 (illegal instruction) and changes nothing.

**Only as the oldest instruction:** a CSR write can't be undone by a flush, so
the issue queue holds a CSR instruction until `rob_idx == rob_head`
([issue queue](../issue-queue.md#later)). Nothing older can then flush it.

How a trap is taken is on the [recovery](../recovery.md#traps) page.

## Tests to have

- Each instruction form, and that `rd` gets the old value.
- `csrrs` with `x0` only reads, also on a read-only CSR.
- Unknown and read-only CSRs report code 2.
- A CSR instruction behind a mispredicted branch never writes.
