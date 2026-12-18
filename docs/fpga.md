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
| SPRAM | 4 × 256 Kbit (128 KB total), single-port, 16-bit wide each; used as the core's memory ([below](#memory-on-the-up5k)) |
| DSP (`SB_MAC16`) | 8 |

## Measured

Yosys `synth_ice40` and nextpnr, with today's code:

| Module | LUT4s | Block RAMs | Notes |
|---|---:|---:|---|
| `BranchPredictor` | 97 | 0 | Combinational |
| `InstructionFetcher` (includes the predictor) | 400 | 0 | |
| `InstructionBuffer` | 689 | 0 | Circular buffer, 4 × 65-bit entries; mostly multiplexers ([cost](frontend/instruction-buffer.md#cost)). The old shifting queue was 967. |
| `FrontEnd` (fetcher, predictor and buffer together) | 889 | 0 | 399 flip-flops. Less than the parts added up, because Yosys optimizes across them. |
| `RegisterFile` | 133 | 8 | 4 copies × 2 blocks |
| `PrfRegFile` (one-width-prf) | 3 | 4 | 2 copies × 2 blocks; `p0` holds 0 instead of being forced, which was 71 LUTs ([cost](backend/one-width-prf/physical-register-file.md#cost)). Not in `top` yet. |
| `PrfPayloadRam` (one-width-prf) | 1 | 5 | 8 rows × 65 bits, read on the rising edge (`SB_RAM40_4K`). 4 blocks once `address[1:0]` is dropped ([entry](backend/one-width-prf/payload-ram.md#entry)). Not in `top` yet. |
| `PrfDispatcher` (one-width-prf rename/dispatch) | 858 | 6 | Speculative and committed RAT in block RAM, 3 copies each, read on the falling edge (`SB_RAM40_4KNR`); 184 flip-flops: `spec_bit` and `old_pd_valid` (32 each), free list, committed free list and busy table (40 each). With the real decoder. The flip-flop RAT version was 1,398 LUTs and 504 flip-flops: its three combinational reads were about 180 LUTs each, and the flush copy a choice in front of 232 bits ([why](backend/one-width-prf/dispatcher.md#lookup)). Not in `top` yet. |
| `PrfIssueQueue` (one-width-prf) | 207 | 0 | 108 flip-flops: 4 entries × 26 bits, plus a free bit each. One array per field; an array of structs synthesizes to a broken 21 LUTs ([arrays](backend/one-width-prf/issue-queue.md#arrays)). Not in `top` yet. |
| `PrfReorderBuffer` (one-width-prf) | 117 | 2 | 8 entries × 18 bits in block RAM, 45 flip-flops: `ready`, `flush_bit`, `head`, `tail`, `count` ([arrays](backend/one-width-prf/reorder-buffer.md#arrays)). Not in `top` yet. |
| `PrfResultBus` (one-width-prf) | 88 | 0 | Combinational: a 3-way multiplexer, 43 bits wide ([cost](backend/one-width-prf/result-bus.md#cost)). Not in `top` yet. |
| `PrfExecuteRegister` (one-width-prf) | 14 | 0 | 17 flip-flops ([page](backend/one-width-prf/execute-register.md)). Not in `top` yet. |
| `top` (front end + register file) | 1,311 logic cells (25%) | 8 (26%) | f<sub>max</sub> ≈ 23–25 MHz |

`top` (`src/core/top.sv`) is a utilization harness: it feeds the modules from a
shift register driven by one input pin and XORs every output into one LED pin,
so synthesis can't remove any logic. Reproduce with `make pnr MODULE=top`.

The critical path runs from the buffer's `count` through the `stall`
comparison into the fetcher's registers.

## Budgets

- **one-width-prf:** ~3,850 – 5,000 logic cells and 17 block RAMs, so it should
  fit, but tightly: place and route needs some cells to spare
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
([why](shared/memory-system.md#why-one-ram)). On the UP5K, code and data share
**one RAM made of all 4 SPRAMs**, as in simulation, but with a single port.

| | |
|---|---|
| Layout | 4 SPRAMs side by side: 64 bits × 16K words = **128 KB**, the fetcher's 64-bit block in one access |
| Data accesses | The LSU uses the same 64-bit words: a 32-bit access selects one half, and the SPRAM write mask (`MASKWREN`, one bit per 4-bit nibble) writes only the bytes of `sb`, `sh` and `sw` |
| Block RAM | None for memory: all 30 stay free for the core (9 used today) |

**Why one SPRAM memory instead of instructions in block RAM and data in
SPRAM:**

- **Much more room for programs.** After the core's block RAMs, the rest would
  hold about 10 KB of code (4 blocks per 2 KB at 64 bits wide), and less as
  the payload RAM grows. Unified SPRAM gives code and data 128 KB together.
- **Fetch has bandwidth to spare.** It delivers 2 instructions per cycle and
  the back end dispatches 1, so a cycle lent to a load or store is mostly
  absorbed by the [Instruction Buffer](frontend/instruction-buffer.md).
- **The same memory map as simulation:** one image with code and data, no
  linker script that splits them, no copy of `.data` at startup.
- **Cost:** an arbiter for the single port, and a boot loader, because SPRAM
  can't be loaded from the bitstream.

### One port: the arbiter

SPRAM does one access per cycle, a read or a write. The
[Memory Mapper](shared/memory-system.md#memory-mapper) decides each cycle who
gets it:

- **The LSU first.** Its accesses are older work: a waiting load holds up
  instructions behind it, and a waiting store holds up commit.
- **Fetch otherwise.** When it loses the port, the fetcher holds `pc` as it
  does for `stall`, and IF2 must know that no data comes back for the lost
  cycle ([fetcher](frontend/instruction-fetcher.md#limits)).

The core's two ports stay as they are; the arbiter sits behind them.

### Starting empty: the boot loader

Block RAM gets its contents from the bitstream; SPRAM powers up undefined. The
program is stored in the iCEBreaker's SPI flash, after the bitstream (for
example at 1 MB), and a boot loader copies it into SPRAM after reset, holding
the core in reset until it's done. It can be a small hardware state machine
that reads the flash, or a short program in 1–2 block RAMs. Simulation needs
neither: the testbench loads the hex file directly.

Because stores can now overwrite code that is already fetched, programs that
write code must run `fence.i` before executing it (phase 5).
