# Pipelined RISC-V CPU

A superscalar, out-of-order RISC-V (RV32I) CPU core in SystemVerilog, built as
a learning project. It fetches two instructions per cycle, executes them out of
order with Tomasulo-style reservation stations and a reorder buffer, and
commits them in program order.

The core is developed and verified in simulation. It started as a design for
the Lattice iCE40 UP5K FPGA, and the RTL stays synthesizable so it can go back
to an FPGA later.

| | |
|---|---|
| **ISA** | RV32I; then M and Zicsr; F later |
| **Front end** | 64-bit fetch (2 instructions per cycle), static branch prediction, 4-entry instruction buffer |
| **Back end** | Out of order: reorder buffer, reservation stations, Common Data Bus, in-order commit |
| **Tools** | Icarus Verilog, GTKWave, Yosys, nextpnr-ice40, RISC-V GCC |
| **Target** | Simulation; iCE40 UP5K for a later bring-up |

## Status

Ordered as in the [roadmap](docs/roadmap.md), where each phase is explained.
Every module also has its own self-checking testbench.

**Phase 1. Front end**
- [x] [Instruction Fetcher](docs/modules/instruction-fetcher.md)
- [x] [Static Branch Predictor](docs/modules/branch-predictor.md)
- [ ] [Instruction Buffer](docs/modules/instruction-buffer.md): in-order pops, carries predictions
- [ ] [`FrontEnd`](docs/conventions.md#front-end-and-back-end): wrapper module, predictions passed to the back end

**Phase 2. Minimal out-of-order core** (1-wide, ALU only)
- [ ] [Simulation memory](docs/modules/memory-system.md#simulation-memory-model): program loading, `TOHOST` and `CONSOLE`
- [x] [Register File](docs/modules/register-file.md) (1 write port)
- [ ] [Decoder](docs/modules/decoder-dispatcher.md#decode-table)
- [ ] [Dispatcher](docs/modules/decoder-dispatcher.md) (1-wide)
- [ ] [Scoreboard](docs/modules/scoreboard.md) (register rename table)
- [ ] [Reorder Buffer](docs/modules/reorder-buffer.md)
- [ ] [Reservation stations](docs/modules/reservation-stations.md)
- [ ] [Common Data Bus](docs/conventions.md#cdb-packet) (1 port)
- [ ] [SIU0](docs/modules/execution-units.md#siu0-and-siu1)
- [ ] `BackEndOoO` and `CoreOoO` top level

**Phase 3. Branches**
- [ ] [Branch Unit](docs/modules/execution-units.md#branch-unit), recovery at commit

**Phase 4. Loads and stores**
- [ ] [LSU](docs/modules/load-store-unit.md)
- [ ] [Memory Mapper](docs/modules/memory-system.md#memory-mapper)

**Phase 5. Two-wide**
- [ ] 2-wide dispatch
- [ ] [SIU1](docs/modules/execution-units.md#siu0-and-siu1)
- [ ] Second CDB port

**Phase 6. System instructions and M extension**
- [ ] [Control Unit](docs/modules/execution-units.md#control-unit): CSRs, traps
- [ ] M extension (on SIU1)

**Later**
- [ ] 2-wide commit
- [ ] `jal` prediction, dynamic branch predictor
- [ ] Recovery at execute
- [ ] Faster loads (store-to-load forwarding)
- [ ] Interrupts
- [ ] FPU (F extension)
- [ ] Caches (not needed while programs run from on-chip memory)
- [ ] In-order back end behind the same front end, for comparison
- [ ] FPGA bring-up

**Next:** [Phase 1](docs/roadmap.md#phase-1-front-end): the Instruction Buffer rework and `FrontEnd`.

## Documentation

The design reference lives in [`docs/`](docs/README.md). It's the place to look
before building or changing a module:

- [Overview](docs/overview.md): block diagram, pipeline stages, glossary
- [Conventions](docs/conventions.md): front-end/back-end boundary, shared parameters, signal formats, flush and handshake rules
- [Roadmap](docs/roadmap.md): the checklist above in build order, phase by phase, with a milestone for each
- [Decisions](docs/decisions.md): what's decided and why, and what's still open
- One page per module, in [`docs/modules/`](docs/README.md#module-pages)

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
`BranchPredictor`, `InstructionFetcher`, `InstructionBuffer`, `RegisterFile`.

## Project layout

```
.
├── Makefile           build, simulate, synthesize
├── docs/              design documentation (start at docs/README.md)
│   └── modules/       one page per hardware unit
├── scripts/           toolchain install scripts
├── src/
│   ├── core/          CPU RTL, one module per file (synthesizable)
│   │   └── top.sv     FPGA utilization harness, not part of the CPU
│   └── tests/         small practice modules, not part of the CPU
└── tb/
    └── core/          testbenches, tb_<Module>.sv
```

`build/`, `synthesis/` and `dump.vcd` are generated by `make`.
