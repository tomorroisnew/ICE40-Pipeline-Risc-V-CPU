# Pipelined RISC-V CPU

An out-of-order RISC-V (RV32I) CPU in SystemVerilog, built as a learning project. It is developed in
simulation first and sized for the Lattice iCE40 UP5K FPGA (iCEBreaker board).

- **Front end:** fetches two instructions per cycle and predicts branches.
- **Back end:** renames registers, runs instructions out of order and commits them in order.

**[How it works](docs/README.md)** is the place to start.

## Status

It runs programs with loops, function calls, loads and stores, through an instruction and a data cache, from a
64 KB RAM on a Wishbone bus. It reads the board's flash chip and prints text through a UART.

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
- [x] **[Flash](docs/mmio.md#flash):** the CPU reads the board's flash chip and runs code from it, in simulation
- [x] **[UART](docs/mmio.md#uart):** text to and from a PC, in simulation
- [ ] **Devices:** VGA ([address map](docs/mmio.md#address-map)). *Goal: `rv32ui` tests*
- [ ] **Rename stage:** `PrfDispatcherV2` reads the RAT on the rising edge, one cycle before dispatch, so one of the [two slowest paths](docs/development.md#sizes-and-speed) gets a whole clock cycle instead of half. *Goal: a faster clock than 15.9 MHz*
- [ ] **System:** CSR unit, traps, MDU (multiply, divide). *Goal: `rv32um` tests*
- [ ] **FPGA:** the design [fits the chip](docs/development.md#sizes-and-speed). Still missing: starting from the flash after reset, a boot loader, the pin file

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
│   ├── Spram.sv         64 KB RAM
│   ├── spixpress.sv     flash controller, by ZipCPU (LGPL v3)
│   └── wbuart/          UART, by ZipCPU (GPL v3)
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
licenses/                licenses of other people's code
```

## License

Copyright (C) 2025-2026 [tomorroisnew](https://github.com/tomorroisnew)

This project is free software under the [GNU General Public License, version 3](LICENSE): you may use, change and share it,
but what you publish with it must be under the same license. It comes without any warranty. The parts listed under
[Credits](#credits) belong to their author and keep their own licenses.

## Credits

The flash controller and the UART were written by **Dan Gisselquist, Ph.D.** ([ZipCPU](https://zipcpu.com), Gisselquist
Technology, LLC).

**Flash controller**, [`spixpress.sv`](src/core/memory/spixpress.sv). It comes from the project
[A Set of Wishbone Controlled SPI Flash Controllers](https://github.com/ZipCPU/qspiflash), and
[this ZipCPU article](https://zipcpu.com/blog/2018/08/16/spiflash.html) explains how it works.

- Copyright (C) 2018-2021, Gisselquist Technology, LLC
- License: [LGPL v3](licenses/LGPL-3.0.txt) or later, which builds on the [GPL v3](LICENSE)
- The code is unchanged. Only the file name is different: `rtl/spixpress.v` at commit
  [`f0a3d2a`](https://github.com/ZipCPU/qspiflash/blob/f0a3d2ac4c0e2d4bd2a7847bc0df24bb3a7c11ad/rtl/spixpress.v)

**UART**, the four files in [`wbuart/`](src/core/memory/wbuart). They come from the project
[wbuart32](https://github.com/ZipCPU/wbuart32), commit
[`f43a6b8`](https://github.com/ZipCPU/wbuart32/tree/f43a6b83c3a70fb2ac0696a45c5545b233fb860b/rtl).

- Copyright (C) 2015-2024, Gisselquist Technology, LLC
- License: [GPL v3](LICENSE) or later. Because the UART is part of the design, the design as a whole may only be
  published under the GPL v3
- `wbuart.sv` is changed: it uses the smaller transmitter and receiver, and their reset is connected. The other files are
  unchanged, except for their names (`.v`)
