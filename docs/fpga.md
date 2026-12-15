# FPGA notes (iCE40 UP5K)

The core is developed in simulation
([D1](decisions.md#d1-out-of-order-back-end-simulation-first)). This page keeps
the FPGA budget and options for a later bring-up.

## The device

Lattice iCE40 UP5K, `sg48` package (`make pnr` uses `--up5k --package sg48`):

| Resource | Amount |
|---|---|
| Logic cells (LUT4 + flip-flop) | 5,280 |
| Block RAM (EBR) | 30 × 4 Kbit (15 KB), dual-port, 16-bit max width |
| SPRAM | 4 × 256 Kbit (128 KB total), single-port, 16-bit wide each |
| DSP (`SB_MAC16`) | 8 |

## Measured

Yosys `synth_ice40` and nextpnr, with today's code:

| Module | LUT4s | Block RAMs | Notes |
|---|---:|---:|---|
| `BranchPredictor` | 97 | 0 | Combinational |
| `InstructionFetcher` (includes the predictor) | 399 | 0 | |
| `InstructionBuffer` | 967 | 0 | Shifting queue; a circular buffer would be far smaller ([rework](modules/instruction-buffer.md#rework)) |
| `RegisterFile` | 133 | 8 | 4 copies × 2 blocks |
| `top` (front end + register file) | 1,556 logic cells (29%) | 8 (26%) | f<sub>max</sub> ≈ 23–26 MHz |

`top` (`src/core/top.sv`) is a utilization harness: it feeds the modules from a
shift register driven by one input pin and XORs every output into one LED pin,
so synthesis can't remove any logic. Reproduce with `make pnr MODULE=top`.

The critical path runs from the buffer's `count` through the `stall`
comparison into the fetcher's registers.

## Budget for the out-of-order core

Rough estimates (±50%) for a small configuration (8-entry ROB, 2–4 entries per
reservation station, 2 CDB ports):

| Block | LUT4 estimate |
|---|---:|
| Front end (measured) | 1,550 |
| Decoder/Dispatcher + Scoreboard | 400 – 800 |
| ROB (8 entries, with operand lookup) | 600 – 1,200 |
| Reservation stations (all) | 1,000 – 2,000 |
| SIU0 + SIU1 (mul via DSP, iterative div) | 600 – 1,000 |
| Branch Unit + LSU + Control Unit/CSRs | 700 – 1,500 |
| **Total without FPU** | **~4,850 – 8,050** (the UP5K has 5,280) |
| FPU (single precision, add/mul only) | 2,000 – 4,000+ |

Without the FPU the design is **at or over the limit**; with it, it doesn't
fit. Wake-up and select logic is also slow on iCE40 LUTs, and the front end
already tops out around 25 MHz.

## Options for hardware

- **A reduced configuration on the UP5K:** 1-wide dispatch, 4-entry ROB, one
  shared reservation station, 1 CDB port, circular instruction buffer. The
  [parameters](conventions.md#parameters) exist for this.
- **A larger FPGA** with the same open-source toolchain: a Lattice ECP5 (e.g.
  the ULX3S board, up to 85k LUTs, with `nextpnr-ecp5`, included in OSS CAD
  Suite). The full design fits there, FPU included.

## Memory on the UP5K

The simulation uses one RAM with two ports
([D7](decisions.md#d7-simulation-memory-layout)). On the UP5K:

- **SPRAM is single-ported**, so fetch and the LSU can't share it in the same
  cycle. Split the memory: instructions in one memory, data in another.
- **64-bit fetch:** 4 block RAMs side by side (16 bits each) give 64 bits ×
  256 words = 2 KB of instruction memory; 4 SPRAMs side by side give 64 bits ×
  16K = 128 KB, but then no SPRAM is left for data.
- A workable split:
  - **Instructions in block RAM:** 4 blocks per 2 KB at 64 bits wide; about
    10 KB using the 22 blocks the register file leaves.
  - **Data in SPRAM:** 2 SPRAMs give 64 KB at 32 bits wide; all 4 give 128 KB.
  - The two memories sit at different addresses, so the linker script places
    `.data`, `.bss` and the stack in the data RAM. The startup code copies the
    initial `.data` values there.
- Program images go into block RAM at configuration time (Yosys
  `$readmemh`); SPRAM can't be initialized that way and starts empty.
