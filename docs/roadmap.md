# Roadmap

The build order for the out-of-order core, in simulation
([D1](decisions.md#d1-out-of-order-back-end-simulation-first)). Each step ends
with something that runs and is checked; don't start a step until the one
before it passes its *done when*. Progress is ticked off in the
[README checklist](../README.md#status).

| Step | Builds | Status |
|---|---|---|
| [1](#step-1-self-checking-front-end-tests) | Self-checking front-end tests | ⬜ |
| [2](#step-2-front-end-ready-for-a-back-end) | Front end ready for a back end | ⬜ |
| [3](#step-3-simulation-harness) | Simulation harness: memory, programs, commit trace | ⬜ |
| [4](#step-4-minimal-out-of-order-core) | Minimal out-of-order core (1-wide, ALU only) | ⬜ |
| [5](#step-5-branch-unit-and-recovery) | Branch Unit and recovery | ⬜ |
| [6](#step-6-load-store-unit-and-memory-mapper) | Load/Store Unit and Memory Mapper | ⬜ |
| [7](#step-7-two-wide-dispatch) | Two-wide dispatch | ⬜ |
| [8](#step-8-control-unit-traps-and-m-extension) | Control Unit, traps, M extension | ⬜ |
| [Later](#later) | Faster, bigger, FPGA | ⬜ |

## Step 1. Self-checking front-end tests

The fetcher and buffer testbenches print what happens but don't check it, so a
regression would go unnoticed.

- **Build:** checks in [`tb_InstructionFetcher.sv`](../tb/core/tb_InstructionFetcher.sv)
  and [`tb_InstructionBuffer.sv`](../tb/core/tb_InstructionBuffer.sv), as
  listed under *Tests to have* on the
  [fetcher](modules/instruction-fetcher.md#tests-to-have) and
  [buffer](modules/instruction-buffer.md#tests-to-have) pages. Drive random
  `stall`/pop/flush patterns and compare against expected program order.
- **Done when:** `make test` prints PASS/FAIL for every check of all four
  existing modules, and all pass.

## Step 2. Front end ready for a back end

- **Build:**
  - The buffer's [required rework](modules/instruction-buffer.md#rework):
    in-order pops (none, `pop0`, or `pop0 + pop1`), and each entry carries
    the fetcher's prediction (`pred_taken`, `pred_next_pc`).
  - The fetcher reports a prediction for each slot
    ([interface](modules/instruction-fetcher.md#interface)).
  - A `FrontEnd` module wrapping fetcher and buffer, with exactly the
    [boundary signals](conventions.md#boundary-signals).
- **Done when:** the step 1 tests pass with in-order pops, no test uses `pop1`
  alone, and a `FrontEnd` test checks that each instruction comes out with the
  right prediction (a backward branch: taken + its target; everything else:
  `address + 4`).

## Step 3. Simulation harness

Everything needed to run real programs, before the core exists.

- **Build:**
  - A simulation memory model in `tb/` with a fetch port and a data port,
    loaded from a hex file ([memory model](modules/memory-system.md#simulation-memory-model)),
    with the `TOHOST` and `CONSOLE` registers.
  - A linker script and startup code for test programs, and the commands (or
    a Makefile target) to build them
    ([building test programs](verification.md#building-test-programs)).
  - The commit trace format ([commit trace](verification.md#commit-trace)) and
    a way to produce a reference trace.
- **Done when:** a small program compiled with `riscv-none-elf-gcc` loads into
  the memory model, the fetcher (with the buffer) fetches it in order, and the
  instructions match `riscv-none-elf-objdump -d`.

## Step 4. Minimal out-of-order core

The smallest complete loop: dispatch → wait → execute → broadcast → commit.

- **Build:**
  - [Decoder/Dispatcher](modules/decoder-dispatcher.md), 1-wide, for the ALU
    instructions (`lui`, `auipc`, OP-IMM, OP). Other opcodes can be illegal
    for now.
  - [Scoreboard](modules/scoreboard.md), [ROB](modules/reorder-buffer.md) (8
    entries), one [reservation station](modules/reservation-stations.md),
    [SIU0](modules/execution-units.md#siu0-and-siu1), a 1-port CDB, commit to
    the [Register File](modules/register-file.md).
  - The decoder as its own `Decoder` module, so a different back end could
    reuse it.
  - `BackEndOoO` holding all of the above, and the top level `CoreOoO`:
    `FrontEnd` + `BackEndOoO`, with the two memory ports as its ports
    ([boundary](conventions.md#front-end-and-back-end)). Its testbench uses
    the step 3 memory model.
  - The shared package (`cpu_pkg.sv`), if you use one
    ([conventions](conventions.md#shared-definitions-package)).
- **Done when:** straight-line ALU programs (dependent and independent
  instructions mixed, `x0` as a destination) produce the same commit trace as
  the reference. With no branches or stores yet, a program can't stop itself:
  the testbench ends the run when a chosen PC commits (e.g. the address of an
  `end` label, from `riscv-none-elf-nm`), or after a fixed number of commits.

## Step 5. Branch Unit and recovery

- **Build:** the [Branch Unit](modules/execution-units.md#branch-unit) with its
  reservation station, mispredict detection, and
  [recovery at commit](control-flow.md#branch-mispredict): the ROB's
  redirect to the fetcher, and flush of the buffer, stations and Scoreboard.
- **Done when:** loops and nested loops, forward and backward branches, `jal`
  and `jalr` (calls and returns) all match the reference trace, including
  branches that mispredict while the ROB is full.

## Step 6. Load-Store Unit and Memory Mapper

- **Build:** the [LSU](modules/load-store-unit.md) (loads only at the queue
  head, stores written at commit), the
  [Memory Mapper](modules/memory-system.md#memory-mapper), and the `TOHOST`
  register for ending tests.
- **Done when:** the `rv32ui` tests from
  [riscv-tests](https://github.com/riscv-software-src/riscv-tests) pass with a
  minimal test environment (no CSRs needed yet:
  [riscv-tests](verification.md#riscv-tests)). `fence_i` may wait until
  step 8.

The core now runs real compiled C programs.

## Step 7. Two-wide dispatch

- **Build:** dispatch 2 per cycle
  ([D2](decisions.md#d2-dispatch-width)): dependencies within a pair, two
  allocations per cycle. Add SIU1 and a second CDB port, with arbitration
  ([sharing the CDB](modules/execution-units.md#sharing-the-cdb)).
- **Done when:** all earlier tests still pass, and a counter in the testbench
  shows independent pairs being dispatched in the same cycle. Throughput stays
  at most 1 instruction per cycle until commit is widened
  ([D3](decisions.md#d3-commit-width)).

## Step 8. Control Unit, traps and M extension

- **Build:** the [Control Unit](modules/execution-units.md#control-unit) with
  the first CSR set; [traps](control-flow.md#exceptions-and-traps) at commit;
  `ecall`, `ebreak`, `mret`, `fence.i`. Then `mul`/`div` on SIU1.
- **Done when:** the `rv32ui` tests pass with the standard riscv-tests
  environment (which sets up CSRs and uses `mret`), and the `rv32um` tests
  pass. A program that executes an illegal instruction traps to its handler
  and continues.

## Later

Pick in any order, each with its own decision entry:

- 2-wide commit and a second register-file write port ([D3](decisions.md#d3-commit-width))
- `jal` prediction in fetch ([D6](decisions.md#d6-predict-jal-in-fetch)), then a dynamic branch predictor
- Recovery at execute ([D5](decisions.md#d5-where-to-recover-from-mispredicts))
- Faster loads: bypassing older stores, store-to-load forwarding ([LSU](modules/load-store-unit.md#when-may-a-load-run))
- Interrupts ([control flow](control-flow.md#not-covered-yet))
- The F extension ([FPU](modules/execution-units.md#fpu))
- FPGA bring-up ([FPGA](fpga.md))
- An in-order back end (`BackEndInOrder`) behind the same front end, to compare
  against ([D8](decisions.md#d8-separate-front-end-and-back-end))
