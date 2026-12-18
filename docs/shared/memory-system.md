# Memory system and Memory Mapper

**Status:** ⬜ planned · **Roadmap:** simulation memory in
[phase 2](../roadmap.md#phase-2-minimal-core), Memory Mapper in
[phase 4](../roadmap.md#phase-4-loads-and-stores)

## Memory ports

The core has two memory ports. Both have a **one-cycle read delay**: data comes
back on the cycle after the address, like iCE40 block RAM and SPRAM.

| Port | Used by | Width | Signals |
|---|---|---|---|
| Fetch | [Instruction Fetcher](../frontend/instruction-fetcher.md) | 64-bit read | `instructionAddress` (8-byte aligned) → `fetchedInstruction`. Lower address in `[31:0]` (little-endian). |
| Data | The back end's LSU ([one-width-prf](../backend/one-width-prf/execution-units/lsu.md)) via the Memory Mapper | 32-bit read/write | `addr` (word aligned), `we`, `wstrb[3:0]` (byte mask), `wdata` → `rdata` |

## Memory map

In simulation, one RAM holds code and data, so a program built by GCC can be
loaded as one image ([why](#why-one-ram)).

| Region | Address range | Contents |
|---|---|---|
| RAM | `0x0000_0000` – `0x0000_FFFF` (64 KB; size is a parameter) | Code, data, stack. Reset PC = `0x0`. |
| MMIO | `0x1000_0000` – `0x1000_00FF` | Registers below |
| everything else | | Unmapped: access faults (load cause 5, store cause 7) |

**MMIO registers:**

| Address | Name | Write | Read |
|---|---|---|---|
| `0x1000_0000` | `TOHOST` | Ends the simulation. `1` = pass; any other odd value `v` = fail in test number `v >> 1` (the riscv-tests convention). | 0 |
| `0x1000_0004` | `CONSOLE` | The testbench prints the low byte as a character | 0 |
| later | timer (`mtime`, `mtimecmp`), LEDs, UART | | |

### Why one RAM

GCC and riscv-tests produce one image where data follows code. With one RAM,
the testbench loads it as is. Separate instruction and data RAMs need a linker
script that places data at another address, and a loader for each memory.

The UP5K keeps the one RAM, made of its 4 SPRAMs, but SPRAM has a single port,
so fetch and the LSU take turns ([FPGA](../fpga.md#memory-on-the-up5k)). The
core's two ports don't change; only what sits behind them does.

## Memory Mapper

Decodes each LSU address into a region, sends the access there, and returns
that device's read data. It also tells the LSU when an address is unmapped,
**when the address is computed**, so the fault is reported before commit
([LSU](../backend/one-width-prf/execution-units/lsu.md#how-it-works)).

| Signal | Dir | Meaning |
|---|---|---|
| `addr`, `we`, `wstrb`, `wdata` | in | From the LSU |
| `rdata` | out | From the selected region, one cycle later |
| `is_mmio` | out | The address is I/O: loads must not run speculatively |
| `fault` | out | The address is unmapped |
| per-region ports | out/in | RAM data port; MMIO registers |

On the FPGA it also owns the single SPRAM port and arbitrates it: the LSU
first, fetch in every other cycle, and a "not granted" signal to the fetcher
when the LSU takes it ([arbiter](../fpga.md#one-port-the-arbiter)). In
simulation the RAM model has two ports and nothing waits.

## Simulation memory model

Lives in `tb/` (simulation only; see [verification](../verification.md)).

- One byte array (`logic [7:0] mem [0:SIZE-1]`) with the fetch port and the
  data port both reading it.
- Loaded with `$readmemh` from the hex file that
  `riscv-none-elf-objcopy -O verilog` produces. That format is one byte per
  entry with `@address` markers, which matches a byte array directly.
- The fetch port assembles 8 bytes into 64 bits, the data port 4 bytes into
  32, both little-endian.
- The file name can come from the command line:
  `$value$plusargs("hex=%s", file)`, run as `vvp sim.out +hex=prog.hex`
  (the Makefile's `test` target would need to pass it).
- The `TOHOST` and `CONSOLE` registers are also modeled here: print the
  character, or end the run with `$finish` and print PASS/FAIL.

## Caches

Not needed while programs run from on-chip memory, which already answers in one
cycle. Caches only pay off with slow external memory (e.g. running code from
the board's SPI flash, or DRAM on a larger FPGA). The fetch and data ports
above are where an I-cache and D-cache would later go, without changing the
core.

## On an FPGA

The UP5K uses one 128 KB RAM made of its 4 SPRAMs for code and data, with the
same memory map as simulation. The differences: one port instead of two, so
fetch and the LSU take turns, and SPRAM starts empty, so a boot loader copies
the program in from the SPI flash ([FPGA notes](../fpga.md#memory-on-the-up5k)).
