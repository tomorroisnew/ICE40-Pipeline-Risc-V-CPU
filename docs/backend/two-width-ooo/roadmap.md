# two-width-ooo: roadmap

**Future back end.** Not started; [one-width-prf](../one-width-prf/README.md)
comes first. It reuses the [front end](../../frontend/README.md) and the
[shared](../../shared/decoder.md) modules, so its roadmap starts at the back
end. Every module comes with its own self-checking testbench.

## Phase 1. Minimal core

1-wide, ALU instructions only.

- [Dispatcher](dispatcher.md), 1-wide ([dispatch width](dispatcher.md#dispatch-width)),
  using the shared [Decoder](../../shared/decoder.md)
- [RAT](register-alias-table.md)
- [Reorder Buffer](reorder-buffer.md), 8 entries
- [Reservation station](reservation-stations.md) for SIU0
- CDB, 1 port ([format](conventions.md#cdb-packet))
- SIU0 ([units](execution-units.md))
- [Register File](register-file.md) (already built)
- `Ooo2BackEnd` and `CoreOoo2` top level

**Milestone:** straight-line ALU programs give the same commit trace as the
[reference model](../../verification.md#reference-model).

## Phase 2. Branches

- Branch Unit with its reservation station; recovery at commit
  ([why](reorder-buffer.md#why-recover-at-commit))

**Milestone:** loops, calls and returns match the reference trace.

## Phase 3. Loads and stores

- [LSU](load-store-unit.md) and the shared
  [Memory Mapper](../../shared/memory-system.md#memory-mapper)

**Milestone:** `rv32ui` passes with a minimal test environment
([riscv-tests](../../verification.md#riscv-tests)).

## Phase 4. Two-wide

- 2-wide dispatch, SIU1, a second CDB port
  ([sharing the CDB](execution-units.md#sharing-the-cdb))

**Milestone:** independent pairs dispatch in the same cycle.

## Phase 5. System instructions and M extension

- Control Unit (CSRs, traps), M extension on SIU1

**Milestone:** `rv32ui` with the standard environment and `rv32um` pass.
