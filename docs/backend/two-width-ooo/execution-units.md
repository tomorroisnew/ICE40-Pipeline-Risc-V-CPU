# Execution units

**Status:** future · **Roadmap:** SIU0 in [phase 1](roadmap.md#phase-1-minimal-core),
Branch Unit in [phase 2](roadmap.md#phase-2-branches), SIU1 in
[phase 4](roadmap.md#phase-4-two-wide), Control Unit and M in
[phase 5](roadmap.md#phase-5-system-instructions-and-m-extension), FPU later

Each unit takes a micro-op with both operands ready from its
[reservation station](reservation-stations.md), computes, and broadcasts a
[CDB packet](conventions.md#cdb-packet). What each computes is defined, for
every back end, in [functional units](../../shared/functional-units.md). The
Load/Store Unit has [its own page](load-store-unit.md).

| Unit | Executes | Computes as |
|---|---|---|
| SIU0 (simple integer unit) | RV32I ALU instructions, `lui`, `auipc` | [ALU](../../shared/functional-units.md#alu) |
| SIU1 | Same as SIU0, plus the M extension | [ALU](../../shared/functional-units.md#alu) + [MDU](../../shared/functional-units.md#mdu-multiply-and-divide) |
| Branch Unit | Branches, `jal`, `jalr` | [BRU](../../shared/functional-units.md#bru-branches-and-jumps) |
| Control Unit | CSR instructions | [CSR unit](../../shared/functional-units.md#csr-unit) |
| FPU | F extension | [deferred](../../shared/functional-units.md#fpu) |

## Specific to this back end

- **SIU1** is busy for the whole of a multiply or divide: `unit_ready = 0`
  until it finishes, and it [cancels on flush](conventions.md#redirect-and-flush).
- **Branch Unit:** reports `mispredict` and `redirect_pc` (the real next PC)
  in its CDB packet, and the link value for `jal`/`jalr`. The ROB acts on it
  only at commit ([why](reorder-buffer.md#why-recover-at-commit)).
- **Control Unit:** runs CSR instructions non-speculatively, in one of two
  ways:
  - the Control Unit waits until the instruction's tag equals `rob_head`; or
  - the dispatcher stops dispatching after a CSR instruction until it commits.

  The trap port from the ROB writes `mepc` and `mcause`, and the ROB reads
  `mtvec` and `mepc` for redirects
  ([ROB interface](reorder-buffer.md#interface-proposed)).
- **FPU:** would also need its own RAT entries for the floating-point
  registers.

## Sharing the CDB

With fewer CDB ports than units, an arbiter grants the ports each cycle (oldest
first, or a fixed priority). Each unit keeps its result in an output register
until granted, and reports `unit_ready = 0` while that register is full and
not being granted. Starting with one unit and one port avoids this entirely.
