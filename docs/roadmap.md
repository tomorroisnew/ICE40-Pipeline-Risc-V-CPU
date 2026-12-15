# Roadmap

The [README checklist](../README.md#status) in build order. The items are the
same, grouped into phases; the README is where they get ticked.

- **Every module comes with its own self-checking testbench**
  (`tb/core/tb_<Module>.sv`); a module isn't done until its testbench passes.
  What to test is listed under *Tests to have* on each module page, and how in
  [verification](verification.md).
- **Each phase ends with a milestone:** something the whole core can do once
  the phase is complete. Finish a phase before starting the next.
- Phase 1 is the front end, shared by every back end. Phases 2–6 build the
  first back end, [one-width-prf](backend/one-width-prf/README.md); its
  [own roadmap](backend/one-width-prf/roadmap.md) has the details.

| Phase | Builds | Milestone |
|---|---|---|
| [1](#phase-1-front-end) | Front end | A `FrontEnd` that fetches a program in order, with a prediction for each instruction |
| [2](#phase-2-minimal-core) | Minimal core | Runs straight-line ALU programs |
| [3](#phase-3-branches) | Branches | Runs loops, calls and returns |
| [4](#phase-4-loads-and-stores) | Loads and stores | Passes `rv32ui`; runs compiled C programs |
| [5](#phase-5-system-instructions-and-m-extension) | System instructions and M | Traps work; passes `rv32ui` with the standard environment and `rv32um` |
| [6](#phase-6-fit-the-up5k) | Fit the UP5K | Place and route succeeds on the UP5K |
| [Later](#later) | Faster; other back ends | |

## Phase 1. Front end

- **Instruction Fetcher** ([page](frontend/instruction-fetcher.md)). Done. Its
  testbench prints a trace but doesn't check it yet; add checks while working
  on this phase.
- **Static Branch Predictor** ([page](frontend/branch-predictor.md)). Done.
- **Instruction Buffer** ([page](frontend/instruction-buffer.md)): in-order
  pops only (none, `pop0`, `pop0 + pop1`), and each entry carries its
  prediction ([rework](frontend/instruction-buffer.md#rework)).
- **`FrontEnd`** ([boundary](conventions.md#front-end-and-back-end)): a module
  wrapping fetcher and buffer, with exactly the
  [boundary signals](conventions.md#boundary-signals). The fetcher reports a
  prediction for each slot: taken + target for a predicted-taken branch,
  otherwise not taken + `address + 4`.

**Milestone:** fed from a memory model, `FrontEnd` delivers every instruction
once, in order, with the right prediction, under random pops and redirects.

## Phase 2. Minimal core

Simulation memory, the shared Decoder, and one-width-prf's rename tables,
physical register file, reorder buffer, issue queue, payload RAM, immediate
generator, ALU and result bus,
joined into `CorePrf` ([details](backend/one-width-prf/roadmap.md#phase-2-minimal-core)).

**Milestone:** straight-line ALU programs give the same commit trace as the
[reference model](verification.md#reference-model).

## Phase 3. Branches

The BRU and recovery at commit
([details](backend/one-width-prf/roadmap.md#phase-3-branches)).

**Milestone:** loops, calls and returns match the reference trace, including
mispredicts with the ROB full.

## Phase 4. Loads and stores

The LSU and the Memory Mapper
([details](backend/one-width-prf/roadmap.md#phase-4-loads-and-stores)).

**Milestone:** `rv32ui` passes with a minimal test environment
([riscv-tests](verification.md#riscv-tests)). Compiled C programs run.

## Phase 5. System instructions and M extension

The CSR unit, traps, and the MDU
([details](backend/one-width-prf/roadmap.md#phase-5-system-instructions-and-m-extension)).

**Milestone:** `rv32ui` with the standard environment and `rv32um` pass.

## Phase 6. Fit the UP5K

The circular Instruction Buffer, FPGA memory and an FPGA top level
([details](backend/one-width-prf/roadmap.md#phase-6-fit-the-up5k)).

**Milestone:** the core places and routes on the UP5K, and the tests still
pass in simulation.

## Later

In any order:

- `jal` prediction in fetch ([branch predictor](frontend/branch-predictor.md#later)), then a dynamic branch predictor
- one-width-prf: an operand bypass ([timing](backend/one-width-prf/execute.md#timing)), faster loads ([LSU](backend/one-width-prf/load-store-unit.md#how-it-works))
- Interrupts ([control flow](control-flow.md#not-covered-yet))
- FPU, the F extension ([functional units](shared/functional-units.md#fpu))
- Caches (not needed while programs run from on-chip memory: [memory system](shared/memory-system.md#caches))
- The [in-order](backend/in-order/README.md) back end, for comparison
- The [two-width-ooo](backend/two-width-ooo/README.md) back end ([its roadmap](backend/two-width-ooo/roadmap.md))
