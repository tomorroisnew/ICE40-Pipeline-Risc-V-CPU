# Memory system and Memory Mapper

**Status:** ⬜ planned · **Roadmap:** simulation memory in
[step 3](../roadmap.md#step-3-simulation-harness), Memory Mapper in
[step 6](../roadmap.md#step-6-load-store-unit-and-memory-mapper)

## Memory ports

The core has two memory ports. Both have a **one-cycle read delay**: data comes
back on the cycle after the address, like iCE40 block RAM and SPRAM.

| Port | Used by | Width | Signals |
|---|---|---|---|
| Fetch | [Instruction Fetcher](instruction-fetcher.md) | 64-bit read | `instructionAddress` (8-byte aligned) → `fetchedInstruction`. Lower address in `[31:0]` (little-endian). |
| Data | [LSU](load-store-unit.md) via the Memory Mapper | 32-bit read/write | `addr` (word aligned), `we`, `wstrb[3:0]` (byte mask), `wdata` → `rdata` |

## Memory map

The plan for simulation ([D7](../decisions.md#d7-simulation-memory-layout)):
one RAM holds code and data, so a program built by GCC can be loaded as one
image.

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

## Memory Mapper

Decodes each LSU address into a region, sends the access there, and returns
that device's read data. It also tells the LSU when an address is unmapped,
**when the address is computed**, so the fault is reported before commit
([LSU](load-store-unit.md#how-it-works)).

| Signal | Dir | Meaning |
|---|---|---|
| `addr`, `we`, `wstrb`, `wdata` | in | From the LSU |
| `rdata` | out | From the selected region, one cycle later |
| `is_mmio` | out | The address is I/O: loads must not run speculatively |
| `fault` | out | The address is unmapped |
| per-region ports | out/in | RAM data port; MMIO registers |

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

Fetching 64 bits while the LSU accesses data needs two memories or two ports.
The UP5K's SPRAM is single-ported, so the FPGA layout differs from the
simulation map: see [FPGA notes](../fpga.md#memory-on-the-up5k).
