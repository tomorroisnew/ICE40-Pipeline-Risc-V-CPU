# FPGA notes (iCE40 UP5K)

The core is developed in simulation first, but the first back end,
[one-width-prf](backend/one-width-prf/README.md), is meant to fit this device
([why](backend/README.md#why-one-width-prf-first)). This page
holds what is measured so far and how memory works on it.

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
| `InstructionFetcher` (includes the predictor) | 400 | 0 | |
| `InstructionBuffer` | 689 | 0 | Circular buffer, 4 × 65-bit entries; mostly multiplexers ([cost](frontend/instruction-buffer.md#cost)). The old shifting queue was 967. |
| `RegisterFile` | 133 | 8 | 4 copies × 2 blocks |
| `PrfRegFile` (one-width-prf) | 3 | 4 | 2 copies × 2 blocks; `p0` holds 0 instead of being forced, which was 71 LUTs ([cost](backend/one-width-prf/physical-register-file.md#cost)). Not in `top` yet. |
| `PrfDispatcher` (one-width-prf rename/dispatch) | 961 | 0 | 272 flip-flops (RAT 32 × 6, free list, busy table), with the real decoder. Most LUTs are the RAT's three combinational reads (`rs1`, `rs2`, and `rd` for `old_pd`, about 180 LUTs each) and its variable-index write ([why](backend/one-width-prf/dispatcher.md#tables)). The committed RAT and free list are removed by synthesis until a flush reads them; expect about 230 more flip-flops then. Not in `top` yet. |
| `top` (front end + register file) | 1,311 logic cells (25%) | 8 (26%) | f<sub>max</sub> ≈ 23–25 MHz |

`top` (`src/core/top.sv`) is a utilization harness: it feeds the modules from a
shift register driven by one input pin and XORs every output into one LED pin,
so synthesis can't remove any logic. Reproduce with `make pnr MODULE=top`.

The critical path runs from the buffer's `count` through the `stall`
comparison into the fetcher's registers.

## Budgets

- **one-width-prf:** ~3,800 – 5,900 logic cells and 8 block RAMs, so it should
  fit if most blocks land in the lower half of their estimate
  ([budget](backend/one-width-prf/README.md#budget)). The measured front end
  is about 1,050 cells; the circular buffer came out larger than the 550 – 750
  first estimated for the whole front end, so the
  [buffer's later steps](frontend/instruction-buffer.md#later) may be needed.
- **two-width-ooo:** ~4,350 – 7,550 without an FPU, so it doesn't fit
  ([budget](backend/two-width-ooo/README.md#budget)).

Wake-up and select logic is also slow on iCE40 LUTs, and the front end
already tops out around 25 MHz.

## Options for hardware

- **one-width-prf on the UP5K:** the plan. If it doesn't fit, its structure
  sizes ([parameters](backend/one-width-prf/README.md#parameters)) can shrink,
  e.g. a 4-entry ROB and 36 physical registers.
- **A larger FPGA** with the same open-source toolchain: a Lattice ECP5 (e.g.
  the ULX3S board, up to 85k LUTs, with `nextpnr-ecp5`, included in OSS CAD
  Suite). two-width-ooo fits there, FPU included.

## Memory on the UP5K

The simulation uses one RAM with two ports
([why](shared/memory-system.md#why-one-ram)). On the UP5K:

- **SPRAM is single-ported**, so fetch and the LSU can't share it in the same
  cycle. Split the memory: instructions in one memory, data in another.
- **64-bit fetch:** 4 block RAMs side by side (16 bits each) give 64 bits ×
  256 words = 2 KB of instruction memory; 4 SPRAMs side by side give 64 bits ×
  16K = 128 KB, but then no SPRAM is left for data.
- A workable split:
  - **Instructions in block RAM:** 4 blocks per 2 KB at 64 bits wide; about
    10 KB using the 22 blocks the physical register file and payload RAM
    leave.
  - **Data in SPRAM:** 2 SPRAMs give 64 KB at 32 bits wide; all 4 give 128 KB.
  - The two memories sit at different addresses, so the linker script places
    `.data`, `.bss` and the stack in the data RAM. The startup code copies the
    initial `.data` values there.
- Program images go into block RAM at configuration time (Yosys
  `$readmemh`); SPRAM can't be initialized that way and starts empty.
