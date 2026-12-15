# Roadmap

The [README checklist](../README.md#status) in build order. The items are the
same, grouped into phases; the README is where they get ticked.

- **Every module comes with its own self-checking testbench**
  (`tb/core/tb_<Module>.sv`); a module isn't done until its testbench passes.
  What to test is listed under *Tests to have* on each module page, and how in
  [verification](verification.md).
- **Each phase ends with a milestone:** something the whole core can do once
  the phase is complete. Finish a phase before starting the next.

| Phase | Builds | Milestone |
|---|---|---|
| [1](#phase-1-front-end) | Front end | A `FrontEnd` that fetches a program in order, with a prediction for each instruction |
| [2](#phase-2-minimal-out-of-order-core) | Minimal out-of-order core | Runs straight-line ALU programs |
| [3](#phase-3-branches) | Branches | Runs loops, calls and returns |
| [4](#phase-4-loads-and-stores) | Loads and stores | Passes `rv32ui`; runs compiled C programs |
| [5](#phase-5-two-wide) | Two-wide | Dispatches 2 instructions per cycle |
| [6](#phase-6-system-instructions-and-m-extension) | System instructions and M | Traps work; passes `rv32ui` with the standard environment and `rv32um` |
| [Later](#later) | Faster, bigger, FPGA | |

## Phase 1. Front end

- **Instruction Fetcher** ([page](modules/instruction-fetcher.md)). Done. Its
  testbench prints a trace but doesn't check it yet; add checks while working
  on this phase.
- **Static Branch Predictor** ([page](modules/branch-predictor.md)). Done.
- **Instruction Buffer** ([page](modules/instruction-buffer.md)): in-order
  pops only (none, `pop0`, `pop0 + pop1`), and each entry carries its
  prediction ([rework](modules/instruction-buffer.md#rework)).
- **`FrontEnd`** ([boundary](conventions.md#front-end-and-back-end)): a module
  wrapping fetcher and buffer, with exactly the
  [boundary signals](conventions.md#boundary-signals). The fetcher reports a
  prediction for each slot: taken + target for a predicted-taken branch,
  otherwise not taken + `address + 4`.

**Milestone:** fed from a memory model, `FrontEnd` delivers every instruction
once, in order, with the right prediction, under random pops and redirects.

## Phase 2. Minimal out-of-order core

The smallest complete loop: dispatch → wait → execute → broadcast → commit.
1-wide, ALU instructions only.

- **Simulation memory** ([page](modules/memory-system.md#simulation-memory-model)):
  a model in `tb/` with a fetch port and a data port, loaded from a hex file,
  with the `TOHOST` and `CONSOLE` registers. Plus the linker script, startup
  code and commands to build test programs
  ([building test programs](verification.md#building-test-programs)).
- **Register File** ([page](modules/register-file.md)). Done.
- **Decoder** ([page](modules/decoder-dispatcher.md#decode-table)): its own
  module, shared by any back end. ALU instructions (`lui`, `auipc`, OP-IMM,
  OP); other opcodes can be illegal for now.
- **Dispatcher** ([page](modules/decoder-dispatcher.md)), 1-wide
  ([D2](decisions.md#d2-dispatch-width)).
- **Scoreboard** ([page](modules/scoreboard.md)).
- **Reorder Buffer** ([page](modules/reorder-buffer.md)), 8 entries.
- **Reservation stations** ([page](modules/reservation-stations.md)): one, for
  SIU0.
- **Common Data Bus** ([format](conventions.md#cdb-packet)): 1 port.
- **SIU0** ([page](modules/execution-units.md#siu0-and-siu1)).
- **`BackEndOoO` and `CoreOoO`**: the back end holding all of the above, and
  the top level joining it to `FrontEnd`, with the two memory ports as its
  ports. Its testbench prints the
  [commit trace](verification.md#commit-trace).

**Milestone:** straight-line ALU programs (dependent and independent
instructions mixed, `x0` as a destination) give the same commit trace as the
[reference model](verification.md#reference-model). With no branches or
stores yet, a program can't stop itself: the testbench ends the run when a
chosen PC commits (e.g. an `end` label, from `riscv-none-elf-nm`) or after a
fixed number of commits.

## Phase 3. Branches

- **Branch Unit** ([page](modules/execution-units.md#branch-unit)), with its
  reservation station, and
  [recovery at commit](control-flow.md#branch-mispredict): the ROB's redirect
  to the front end, and flush of the stations and Scoreboard.

**Milestone:** loops and nested loops, forward and backward branches, `jal`
and `jalr` (calls and returns) match the reference trace, including branches
that mispredict while the ROB is full.

## Phase 4. Loads and stores

- **LSU** ([page](modules/load-store-unit.md)): loads only at the queue head
  to start, stores written at commit.
- **Memory Mapper** ([page](modules/memory-system.md#memory-mapper)): RAM and
  MMIO, faults for unmapped addresses.

**Milestone:** the `rv32ui` tests from
[riscv-tests](https://github.com/riscv-software-src/riscv-tests) pass with a
minimal test environment, since there are no CSRs yet
([riscv-tests](verification.md#riscv-tests)); `fence_i` waits for phase 6.
Compiled C programs run.

## Phase 5. Two-wide

- **2-wide dispatch** ([D2](decisions.md#d2-dispatch-width)): dependencies
  within a pair, two allocations per cycle.
- **SIU1** ([page](modules/execution-units.md#siu0-and-siu1)).
- **Second CDB port**, with arbitration
  ([sharing the CDB](modules/execution-units.md#sharing-the-cdb)).

**Milestone:** everything from earlier phases still passes, and independent
pairs are dispatched in the same cycle. Throughput stays at most 1 instruction
per cycle until commit is widened ([D3](decisions.md#d3-commit-width)).

## Phase 6. System instructions and M extension

- **Control Unit** ([page](modules/execution-units.md#control-unit)): the first
  CSR set, [traps](control-flow.md#exceptions-and-traps) at commit, `ecall`,
  `ebreak`, `mret`, `fence.i`.
- **M extension** on SIU1
  ([page](modules/execution-units.md#siu0-and-siu1)).

**Milestone:** `rv32ui` passes with the standard riscv-tests environment
(which sets up CSRs and uses `mret`), and `rv32um` passes. A program that hits
an illegal instruction traps to its handler and continues.

## Later

In any order, each with its own entry in [decisions](decisions.md):

- 2-wide commit and a second register-file write port ([D3](decisions.md#d3-commit-width))
- `jal` prediction in fetch ([D6](decisions.md#d6-predict-jal-in-fetch)), then a dynamic branch predictor
- Recovery at execute ([D5](decisions.md#d5-where-to-recover-from-mispredicts))
- Faster loads: bypassing older stores, store-to-load forwarding ([LSU](modules/load-store-unit.md#when-may-a-load-run))
- Interrupts ([control flow](control-flow.md#not-covered-yet))
- FPU, the F extension ([page](modules/execution-units.md#fpu))
- Caches (not needed while programs run from on-chip memory: [memory system](modules/memory-system.md#caches))
- An in-order back end behind the same front end, for comparison ([D8](decisions.md#d8-separate-front-end-and-back-end))
- FPGA bring-up ([FPGA](fpga.md))
