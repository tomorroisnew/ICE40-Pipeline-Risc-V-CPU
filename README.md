# Pipelined RISC-V CPU

An out-of-order RISC-V (RV32I) CPU in SystemVerilog, built as a learning project. It is developed in
simulation first and sized for the Lattice iCE40 UP5K FPGA (iCEBreaker board). It runs at 18 MHz, about 7 million
instructions per second in a small C program, with 64 KB of RAM, 3 KB of cache, and programs in the board's flash chip. It
has a 1 Mbit/s UART, a VGA output of 320 × 200 pixels in 256 colours, a timer, system calls and interrupts. There is no
multiply, divide or `fence` instruction. It fills 99% of the FPGA. Pretty slow and unoptimized

- **Front end:** fetches two instructions per cycle and predicts branches.
- **Back end:** renames registers, runs instructions out of order and commits them in order.

**[How it works](docs/README.md)** is the place to start.

## The whole chip

`Soc` is everything inside the FPGA: the CPU, the bus, and the devices. The gray boxes are parts of the board.

![Soc: CorePrfV2 with FrontEndV2, PrfBackEnd, ICache and DCache. Both caches go through the Arbiter to MemorySystem, where the MemoryDecoder picks the RAM, the flash controller, the UART, the VGA or the timer. The flash controller connects to the flash chip, the UART to the USB chip and the PC.](docs/soc.svg)

Back-end modules have the prefix `Prf` in the code. Not drawn: the clock and reset inside the chip, and the signals that make
a module wait or throw away wrong instructions. The [docs](docs/README.md) have every port.

## Status

It runs programs with loops, function calls, loads and stores, through an instruction and a data cache, from a
64 KB RAM on a Wishbone bus. It reads the board's flash chip, exchanges text with a PC, and draws on a monitor.

- [x] **Front end:** fetcher, branch predictor, [two-entry instruction buffer](docs/frontend.md#instructionbuffer) in the cached core
- [x] **Back end:** dispatcher, issue queue, register file, payload RAM, execute register, write-back, reorder buffer
- [x] **ALU**
- [x] **Branches:** BRU, loops and function calls
- [x] **Loads and stores:** LSU, the simplest one: correct but [slow](docs/execution-units.md#its-slow)
- [x] **[ICache](docs/memory.md#icache):** 2 KB, fills its lines over a 32-bit Wishbone bus
- [x] **[DCache](docs/memory.md#dcache):** 1 KB, write-through; device addresses go around it
- [x] **[Arbiter](docs/memory.md#arbiter):** joins the two caches' buses into one
- [x] **[RAM](docs/memory.md#ram):** 64 KB of SPRAM on the bus
- [x] **[Memory system](docs/memory.md#memory-system):** address decoder and RAM behind the arbiter; compiled C programs run on it on the real board
- [x] **[Flash](docs/mmio.md#flash):** the CPU reads the board's flash chip and runs code from it, on the real board
- [x] **[UART](docs/mmio.md#uart):** text to and from a PC, on the real board
- [x] **[VGA](docs/mmio.md#vga):** a picture of 320 × 200 pixels in 256 colours, on a real monitor
- [x] **[Timer](docs/mmio.md#timer):** counts clock cycles, for programs that need a clock and for interrupts, on the real board
- [x] **Rename stage:** [`PrfDispatcherV3`](docs/backend.md#prfdispatcherv3) reads the RAT one cycle before dispatch, which allows a [faster clock](docs/development.md#sizes-and-speed), and keeps its free registers in a small ring
- [x] **[CSR unit](docs/execution-units.md#csr-unit):** the CSR instructions, `mscratch`, `mtvec`, `mepc`, `mcause` and `mstatus`, and system calls (`ecall`, `mret`), on the real board
- [x] **[Interrupts](docs/execution-units.md#interrupts):** the timer and the UART can interrupt a program, on the real board
- [x] **FPGA:** the design [fits the chip](docs/development.md#sizes-and-speed) and runs on the real board at 18 MHz, a clock made by the [PLL](docs/memory.md#clock-and-reset)

Later ideas: predicting `jal`, a faster LSU (early loads, store forwarding), forwarding results straight to
the next instruction, floating point, and other back ends behind the same front end (a simple in-order one, a 2-wide one).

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

### 3. Compile a program

The examples are in [`programs/`](programs):

| File | What it does |
|---|---|
| [`hello.c`](programs/hello.c) | Prints one line |
| [`primes.c`](programs/primes.c) | Prints the prime numbers below 100 |
| [`donut.c`](programs/donut.c) | Draws a spinning 3D donut. Needs a real terminal, such as PuTTY |
| [`julia.c`](programs/julia.c) | Draws a moving fractal in colour and shows how fast the CPU calculates it. Needs a real terminal, and the board: it is too slow to simulate |
| [`syscalls.c`](programs/syscalls.c) | Tests system calls with a tiny OS, and prints `PASS`. Compile it with `-march=rv32i_zicsr`; the simulation needs `CYCLES=150000` |
| [`sunset.c`](programs/sunset.c) | Draws a calm sunset over the sea on the [VGA](docs/mmio.md#vga), with slow waves and a boat. Only on the board |
| [`snake.c`](programs/snake.c) | The game Snake, on the [VGA](docs/mmio.md#vga). Steer with the arrow keys or WASD in the terminal. The timer and the keys [interrupt](docs/execution-units.md#interrupts) it. Compile it with `-march=rv32i_zicsr`. Only on the board |
| [`echo.c`](programs/echo.c) | Sends back everything you type. Only on the board |
| [`start.S`](programs/start.S) | The boot loader, the first part of every program: it copies the program from the flash to the RAM and calls `main` |
| [`uart.h`](programs/uart.h) | `print`, `print_char`, `print_number` and `read_char` |

Compile one with `riscv-none-elf-gcc`, which the install script sets up:

```bash
riscv-none-elf-gcc -march=rv32i -mabi=ilp32 -O2 -ffreestanding -nostartfiles "-Wl,-N,--no-warn-rwx-segments,--section-start=.init=0" -o build/hello.elf programs/start.S programs/hello.c
riscv-none-elf-objcopy -O binary build/hello.elf build/hello.bin
```

`hello.bin` is what goes into the flash chip. `rv32i` matters: the CPU has no multiply or divide instructions. A program that uses CSRs needs `rv32i_zicsr`. Code, data and
stack share 64 KB of RAM. The `build` folder comes from step 2.

**Your own program** is a `.c` file with a `main`: put its name in place of `hello`. The C library that comes with GCC works
too, for example `memcpy` and `memset` from `<string.h>`. `printf` doesn't: it needs functions of an operating system.

### 4. Simulate it

No board needed:

```bash
make simulate PROGRAM=build/hello.bin
```

This runs the whole chip and shows what the program prints. It stops after 100,000 cycles, about 20 seconds; for a longer
program, add `CYCLES=500000`.

### 5. Load it onto the board

For the [iCEBreaker](https://github.com/icebreaker-fpga/icebreaker). First, once:

- **The pins.** Which pin does what depends on your board, so you supply your own pin file, `pins.pcf`, next to the Makefile.
  It has one line for every port of [`Soc`](src/fpga/Soc.sv):

  ```
  set_io <port> <pin>
  set_io <port>[0] <pin>        # a port with several bits: one line per bit
  set_frequency clk <MHz>       # the board's clock
  ```

  The names must be the same as in `Soc`, and a port without a line stops `nextpnr`. The pin numbers are in your board's
  schematic, or in the `.pcf` file its maker publishes. To move something to another pin, change its number and repeat
  from step 2 below.

  The file can have any name and place: pass it with `--pcf <file>` to `nextpnr-ice40`, or with `PCF=<file>` to `make pnr`.

- **Windows: the USB driver.** In [Zadig](https://zadig.akeo.ie), turn on *Options → List All Devices*, pick the board's
  **Interface 0** and install **WinUSB**. Leave Interface 1 alone: it is the serial port.
- **Linux: access to the board.** `iceprog` needs `sudo`, or a udev rule for USB device `0403:6010`.

Four tools turn the SystemVerilog into a running CPU. They all come with OSS CAD Suite:

```mermaid
flowchart LR
    V[.sv files] -- yosys --> J[Soc.json] -- "nextpnr-ice40<br/>+ pins.pcf" --> A[Soc.asc] -- icepack --> B[Soc.bin] -- iceprog --> F[(Flash chip)]
```

In PowerShell, run this first in every new window, or `nextpnr-ice40` crashes without a message:

```powershell
$env:PATH = "C:\tools\oss-cad-suite\lib;C:\tools\oss-cad-suite\bin;" + $env:PATH
```

**1. `yosys`: synthesis.** Turns the code into the parts the FPGA has: LUTs, flip-flops, block RAMs. `cpu_pkg.sv` must be the
first file, because the others use it.

Bash:

```bash
yosys -p "synth_ice40 -top Soc -json build/Soc.json" src/core/cpu_pkg.sv src/core/*/*.sv src/core/*/*/*.sv src/core/*/*/*/*.sv src/fpga/*.sv
```

PowerShell, which doesn't fill in the `*` itself:

```powershell
$files = @("src/core/cpu_pkg.sv") + (Get-ChildItem src -Recurse -Filter *.sv | Where-Object Name -ne "cpu_pkg.sv" | Resolve-Path -Relative)
yosys -p "synth_ice40 -top Soc -json build/Soc.json" $files
```

**2. `nextpnr-ice40`: place and route.** Gives every part a place on the chip and connects them.

```bash
nextpnr-ice40 --up5k --package sg48 --json build/Soc.json --pcf pins.pcf --asc build/Soc.asc
```

`--up5k --package sg48` is the board's chip. The last `Max frequency` it prints must say `PASS at 18.00 MHz`, the CPU's
clock. If it says `FAIL`, add `--seed 2`, or another number: it then tries another layout.

**3. `icepack`: make the bitstream,** the file the FPGA loads when it starts.

```bash
icepack -s build/Soc.asc build/Soc.bin
```

`-s` keeps the flash chip awake afterwards. Without it the CPU can't read its program.

**4. `iceprog`: write it to the flash chip.** The FPGA then restarts with the new CPU.

```bash
iceprog build/Soc.bin
```

You only repeat these four after changing the CPU.

**5. `iceprog` again: write the program,** after every change to it. `-o 1M` puts it 1 MB into the flash chip, behind the CPU.

```bash
iceprog -o 1M build/hello.bin
```

**Run it.** Open the board's serial port at 1000000 baud, then press **BTN2**, on the part of the board that can break off.
The program also starts by itself after a power-on or an `iceprog`, but often before the serial port is open.

Other useful commands:

| Command | What it does |
|---|---|
| `iceprog -t` | Checks the connection: reads the flash chip's ID and writes nothing |
| `iceprog -c build/Soc.bin` | Compares the flash chip with a file, without writing. For a program, add `-o 1M` |
| `iceprog -o 1M -R 64k old.bin` | Reads 64 KB back from the flash chip into a file |
| `icetime -d up5k -P sg48 -p pins.pcf -t build/Soc.asc` | Shows the slowest path through the chip, and the highest clock speed |
| `icebox_stat build/Soc.asc` | Counts the parts used |
| `icepll -i 12 -o 36` | Calculates the settings for a PLL: here from 12 to 36 MHz, which `Soc` halves |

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
│   ├── Timer.sv         counts clock cycles
│   ├── spixpress.sv     flash controller, by ZipCPU (LGPL v3)
│   ├── wbuart/          UART, by ZipCPU (GPL v3)
│   └── vga/             VGA, by Sylvain Munaut (CERN-OHL-P v2, BSD)
├── frontend/
│   ├── FrontEndV1.sv    front end, wrapped (V2: waits for each fetch answer)
│   └── ...              modules inside them
└── backend/
    ├── PrfBackEnd.sv    back end, wrapped
    ├── one-width-prf/   modules inside PrfBackEnd (and execution-units/)
    └── shared/          modules any back end can use
src/fpga/                the board's top level: Soc.sv
programs/                example C programs and the boot loader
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
Technology, LLC). The VGA was written by **Sylvain Munaut** ([smunaut](https://github.com/smunaut)).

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

**VGA**, the three files in [`vga/`](src/core/memory/vga). They come from the project
[ice40-playground](https://github.com/smunaut/ice40-playground), commit
[`d2fa005`](https://github.com/smunaut/ice40-playground/tree/d2fa0050129c14a7fc42f64f115366f6f2a51669): `vid_top` and `vid_framebuf` from
[`projects/riscv_doom/rtl`](https://github.com/smunaut/ice40-playground/tree/d2fa0050129c14a7fc42f64f115366f6f2a51669/projects/riscv_doom/rtl), `vid_tgen` from
[`cores/video/rtl`](https://github.com/smunaut/ice40-playground/tree/d2fa0050129c14a7fc42f64f115366f6f2a51669/cores/video/rtl).

- Copyright (C) 2019-2021, Sylvain Munaut
- License: `vid_top.sv` and `vid_framebuf.sv` [CERN-OHL-P v2](licenses/CERN-OHL-P-2.0.txt), `vid_tgen.sv` the BSD 3-clause
  license at the top of the file
- All three are changed. `vid_top` has another screen mode, no palette, and this project's Wishbone bus; the other two
  have smaller changes. Each file lists its changes at the top
