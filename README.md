# Pipelined RISC-V CPU

An out-of-order RISC-V (RV32I) CPU core in SystemVerilog, built as a learning
project. A shared front end fetches two instructions per cycle and predicts
branches; interchangeable back ends execute them. The first back end,
**one-width-prf**, renames registers onto a physical register file, executes
out of order and commits in program order, and is meant to fit the Lattice
iCE40 UP5K FPGA.

| | |
|---|---|
| **ISA** | RV32I; then M and Zicsr; F later |
| **Front end** | 64-bit fetch (2 instructions per cycle), static branch prediction, 4-entry instruction buffer |
| **Back end** | [one-width-prf](docs/backend/one-width-prf/README.md): 1-wide out of order, 40-entry physical register file, 8-entry ROB, unified issue queue, payload RAM. Later: [two-width-ooo](docs/backend/two-width-ooo/README.md), [in-order](docs/backend/in-order/README.md) |
| **Tools** | Icarus Verilog, GTKWave, Yosys, nextpnr-ice40, RISC-V GCC |
| **Target** | Simulation first, then the iCE40 UP5K |

## Status

Ordered as in the [roadmap](docs/roadmap.md), where each phase is explained.
Every module also has its own self-checking testbench.

**Phase 1. Front end**
- [x] [Instruction Fetcher](docs/frontend/instruction-fetcher.md)
- [x] [Static Branch Predictor](docs/frontend/branch-predictor.md)
- [x] [Instruction Buffer](docs/frontend/instruction-buffer.md): circular, in-order pops, carries predictions
- [x] [`FrontEnd`](docs/frontend/README.md): wrapper module, predictions passed to the back end

**Phase 2. Minimal core** (one-width-prf, ALU only)
- [ ] [Simulation memory](docs/shared/memory-system.md#simulation-memory-model): program loading, `TOHOST` and `CONSOLE`
- [ ] [Decoder](docs/shared/decoder.md): unit, registers and `write_register` work; MDU, CSR writes, immediates and exceptions to do
- [x] [Dispatcher](docs/backend/one-width-prf/dispatcher.md) (`PrfDispatcher`, rename): RAT in block RAM with `spec_bit`, free list, busy table, committed copies, one-cycle flush
- [x] [Physical register file](docs/backend/one-width-prf/physical-register-file.md): 2 read ports, 4 block RAMs
- [x] [Reorder buffer](docs/backend/one-width-prf/reorder-buffer.md) (`PrfReorderBuffer`): 8 entries in block RAM, commit in order, flush at commit
- [x] [Issue queue](docs/backend/one-width-prf/issue-queue.md) (`PrfIssueQueue`): 4 entries, wake-up, oldest first
- [x] [Payload RAM](docs/backend/one-width-prf/payload-ram.md): 8 rows, 5 block RAMs (4 once `pc[1:0]` is dropped)
- [x] [Execute register](docs/backend/one-width-prf/execute-register.md) (`PrfExecuteRegister`): `unit`, `pd` and `rob_idx`, one cycle later
- [ ] [Immediate generator](docs/backend/one-width-prf/execution-units/immediate-generator.md), used inside the units
- [ ] [ALU](docs/backend/one-width-prf/execution-units/alu.md)
- [x] [Result bus](docs/backend/one-width-prf/result-bus.md) (`PrfResultBus`): one result per cycle, LSU then BRU then ALU
- [ ] `PrfBackEnd` and `CorePrf` top level

**Phase 3. Branches**
- [ ] [BRU](docs/backend/one-width-prf/execution-units/bru.md)
- [ ] [Recovery at commit](docs/backend/one-width-prf/recovery.md)

**Phase 4. Loads and stores**
- [ ] [LSU](docs/backend/one-width-prf/execution-units/lsu.md)
- [ ] [Memory Mapper](docs/shared/memory-system.md#memory-mapper)

**Phase 5. System instructions and M extension**
- [ ] [CSR unit](docs/backend/one-width-prf/execution-units/csr-unit.md) and traps
- [ ] [MDU](docs/backend/one-width-prf/execution-units/mdu.md) (multiply / divide)

**Phase 6. Fit the UP5K**
- [ ] Registered [Instruction Buffer](docs/frontend/instruction-buffer.md#later) `stall`
- [ ] FPGA memory: code and data in SPRAM, port arbiter, boot loader from flash ([memory on the UP5K](docs/fpga.md#memory-on-the-up5k))
- [ ] FPGA top level: pins, clock, reset, LED/UART

**Later**
- [ ] `jal` prediction, dynamic branch predictor
- [ ] Operand bypass, faster loads
- [ ] Interrupts
- [ ] FPU (F extension)
- [ ] Caches (not needed while programs run from on-chip memory)
- [ ] Dispatcher free list as a [FIFO](docs/backend/one-width-prf/dispatcher.md#later-free-list-as-a-fifo)
- [ ] [in-order](docs/backend/in-order/README.md) back end
- [ ] [two-width-ooo](docs/backend/two-width-ooo/README.md) back end

**Next:** [Phase 2](docs/roadmap.md#phase-2-minimal-core): the ALU and its immediate generator.

## Documentation

The design reference lives in [`docs/`](docs/README.md). It's the place to look
before building or changing a module:

- [Overview](docs/overview.md): front end, back end, glossary
- [Conventions](docs/conventions.md): files and names, the front-end/back-end boundary, handshakes, coding rules
- [Roadmap](docs/roadmap.md): the checklist above in build order, with a milestone for each phase
- [`docs/frontend/`](docs/frontend/README.md), [`docs/shared/`](docs/README.md#layout) and [`docs/backend/`](docs/backend/README.md): one page per module, and one folder per back end

## Getting started

### 1. Install the tools

The install scripts install:
- [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build): yosys,
  nextpnr-ice40, icestorm, iverilog/vvp, gtkwave
- [xPack RISC-V GCC](https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack)
  (`riscv-none-elf-gcc`, `-objcopy`, ...) to build test programs
- GNU make (on Windows; on Linux/macOS the script tells you how if it's
  missing)

They download the latest releases, verify their SHA-256 and add them to your
PATH. Re-running them is safe.

Windows (PowerShell; installs to `C:\tools`):

```powershell
powershell -ExecutionPolicy Bypass -File scripts\install-tools.ps1
```

Linux / macOS (installs to `~/tools`):

```bash
bash scripts/install-tools.sh
```

Options: `-DryRun` / `--dry-run` shows the plan without changing anything, and
`-SkipRiscvGcc` / `--skip-riscv-gcc` leaves out the compiler.

Then open a new terminal. In VS Code, quit it completely (File → Exit) and
reopen it: reloading the window keeps the old PATH.

On Windows, `make` works from PowerShell, cmd or Git Bash. It runs its commands
through Git for Windows' `sh`, so Git must be installed.

### 2. Run a testbench

```bash
make test MODULE=BranchPredictor
```

This compiles the core sources with `tb/core/tb_BranchPredictor.sv`, runs the
simulation, and opens the waveform in GTKWave.

| Command | What it does |
|---|---|
| `make test MODULE=X` | Simulate `tb/core/tb_X.sv` with Icarus Verilog, then open `dump.vcd` in GTKWave |
| `make test MODULE=X WAVES=0` | Same, without opening GTKWave |
| `make synth MODULE=X` | Synthesize `X` for the iCE40 with Yosys and print its resource usage |
| `make pnr MODULE=X` | Synthesize, then place and route for the UP5K with nextpnr (report in `synthesis/X_util.txt`) |
| `make clean` | Delete `build/`, `synthesis/` and `*.vcd` |

`MODULE` defaults to `RegisterFile`. Modules with a testbench:
`BranchPredictor`, `InstructionFetcher`, `InstructionBuffer`, `RegisterFile`,
`PrfRegFile`, `PrfDispatcher`, `PrfPayloadRam`, `PrfIssueQueue`,
`PrfReorderBuffer`, `PrfResultBus`, `PrfExecuteRegister`, `Decoder`,
`FrontEnd` (fetcher + buffer, with redirects). `PrfPipeline` tests the front end and
the dispatcher together, running a program.

## Project layout

```
.
├── Makefile           build, simulate, synthesize
├── docs/              design documentation (start at docs/README.md)
│   ├── frontend/      fetcher, predictor, buffer
│   ├── shared/        decoder, functional units, memory, register file
│   └── backend/       one folder per back end (one-width-prf, two-width-ooo, in-order)
├── scripts/           toolchain install scripts
├── src/
│   ├── core/          CPU RTL, one module per file (synthesizable)
│   │   ├── backend/   one folder per back end (e.g. one-width-prf/)
│   │   └── top.sv     FPGA utilization harness, not part of the CPU
│   └── tests/         small practice modules, not part of the CPU
└── tb/
    └── core/          testbenches, tb_<Module>.sv
```

`build/`, `synthesis/` and `dump.vcd` are generated by `make`.
