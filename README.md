# Pipelined RISC-V CPU

An out-of-order RISC-V (RV32I) CPU in SystemVerilog, built as a learning project. It is developed in
simulation first and sized for the Lattice iCE40 UP5K FPGA (iCEBreaker board).

- **Front end:** fetches two instructions per cycle and predicts branches.
- **Back end:** renames registers, runs instructions out of order and commits them in order.

![CorePrfV1 running an array sum through fetch, rename, issue, execution, write-back and in-order retirement.](docs/pipeline.svg)

**[How it works](docs/README.md)** is the place to start.

## Status

It runs programs with loops, function calls, loads and stores, through an instruction and a data cache, from a
64 KB RAM on a Wishbone bus. Next: the devices on that bus.

- [x] **Front end:** fetcher, branch predictor, instruction buffer
- [x] **Back end:** dispatcher, issue queue, register file, payload RAM, execute register, write-back, reorder buffer
- [x] **ALU**
- [x] **Branches:** BRU, loops and function calls
- [x] **Loads and stores:** LSU, the simplest one: correct but [slow](docs/execution-units.md#its-slow)
- [x] **[ICache](docs/memory.md#icache):** 2 KB, fills its lines over a 32-bit Wishbone bus
- [x] **[DCache](docs/memory.md#dcache):** 1 KB, write-through; device addresses go around it
- [x] **[Arbiter](docs/memory.md#arbiter):** joins the two caches' buses into one
- [x] **[RAM](docs/memory.md#ram):** 64 KB of SPRAM on the bus
- [x] **[Memory system](docs/memory.md#memory-system):** address decoder and RAM behind the arbiter; compiled C programs run on it in simulation
- [ ] **Devices:** UART first, then flash and VGA ([address map](docs/mmio.md#address-map)). *Goal: a program that prints, `rv32ui` tests*
- [ ] **Rename stage:** `PrfDispatcherV2` reads the RAT on the rising edge, one cycle before dispatch, so one of the [two slowest paths](docs/development.md#sizes-and-speed) gets a whole clock cycle instead of half. *Goal: a faster clock than 15.9 MHz*
- [ ] **System:** CSR unit, traps, MDU (multiply, divide). *Goal: `rv32um` tests*
- [ ] **FPGA:** fit the UP5K, SPRAM memory, boot loader, pins

Later ideas: predicting `jal`, a faster LSU (early loads, store forwarding), forwarding results straight to
the next instruction, a smaller free list (a queue of register numbers), interrupts, floating point, and
other back ends behind the same front end (a simple in-order one, a 2-wide one).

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

### 2. Run something

```bash
make test MODULE=CorePrfV2 WAVES=0
```

This runs random programs on the whole CPU and checks every result. Any other module with a testbench in
`tb/core/` works the same way. All commands are in [development](docs/development.md).

## Project layout

```
src/core/                the CPU
├── cpu_pkg.sv           shared types
├── cores/
│   ├── CorePrfV1.sv     the whole CPU: front end + back end, fixed fetch timing
│   └── CorePrfV2.sv     the same with an instruction and a data cache
├── cache/
│   ├── ICache.sv        instruction cache
│   ├── DCache.sv        data cache
│   └── Arbiter.sv       joins their two buses into one
├── memory/
│   ├── MemorySystem.sv  the RAM and devices behind one bus, wrapped
│   ├── MemoryDecoder.sv picks the device from the address
│   └── Spram.sv         64 KB RAM
├── frontend/
│   ├── FrontEndV1.sv    front end, wrapped (V2: waits for each fetch answer)
│   └── ...              modules inside them
└── backend/
    ├── PrfBackEnd.sv    back end, wrapped
    ├── one-width-prf/   modules inside PrfBackEnd (and execution-units/)
    └── shared/          modules any back end can use
src/fpga/                the board's top level: Soc.sv
tb/core/                 testbenches, tb_<Module>.sv
docs/                    how it works
scripts/                 tool installers
```
