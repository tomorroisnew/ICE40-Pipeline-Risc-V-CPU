# Development

## Commands

```bash
make test MODULE=PrfIssueQueue            # simulate one module, then show the waves
make test MODULE=PrfIssueQueue WAVES=0    # without the waves
make synth MODULE=PrfIssueQueue           # build it for the iCE40, print its size
make pnr MODULE=Soc PCF=programs/icebreaker.pcf    # place and route the top level in src/fpga
make simulate PROGRAM=prog.bin            # run a compiled program on the whole chip
```

`MODULE=CorePrfV2` (or `CorePrfV1`) tests the whole CPU: random programs, with every commit compared to a simple model. It takes under a
minute. For a longer run, do this afterwards:

```bash
vvp build/CorePrfV2_sim.out +programs=20
vvp build/CorePrfV2_sim.out +profile     # repeatable programs, cycles, empty buffer, fetch stalls and average ROB occupancy
```

## Coding rules

- One module per file, with the same name. Modules of a back end start with its prefix (`Prf`).
- State in `always_ff @(posedge clk)`, with a synchronous, active-high `rst`.
- In `always_comb`, give every output a default value first. Otherwise you get a latch.
- Front ends, back ends and cores (`FrontEndV2`, `PrfBackEnd`, `CorePrfV2`) contain only connections.
- Every module gets a self-checking testbench, `tb/core/tb_<Module>.sv`, that prints `PASS` or `FAIL`.

## Yosys

It accepts less than the simulator, and some of these fail **silently**. Check the size after `make synth`.

- Write package types in full: `cpu_pkg::instruction_entry_t`. `import` only works in testbenches.
- No arrays of structs: the circuit comes out wrong, without an error. Use one array per field, or plain
  bits.
- No `$bits` of a type. That is why `cpu_pkg` adds up `RESULT_BITS` by hand: change it there too if
  `prf_exec_result_t` changes.
- No `'{field: value}`. Assign the fields one by one.
- **Block RAM** needs one write and one clocked read per array, and no reset. Otherwise it turns into
  thousands of flip-flops. `(* no_rw_check *)` saves logic when the same address is never read and written
  on the same edge.

## Sizes and speed

The iCE40 UP5K has 5,280 logic cells and 30 block RAMs.

| Module | LUTs | Block RAMs | MHz alone |
|---|---:|---:|---:|
| `FrontEndV1` | 892 | 0 | |
| `FrontEndV2` | 412 | 0 | |
| `InstructionBuffer` (4 entries) | 689 | 0 | |
| `InstructionBufferV2` (2 entries) | 72 | 0 | |
| `PrfInterrupt` | 11 | 0 | |
| `PrfDispatcherV3` | 535 | 6 | |
| `PrfDispatcherV2` (not used) | 892 | 6 | |
| `PrfDispatcher` (not used) | 857 | 6 | 19 |
| `PrfIssueQueue` | 165 | 0 | |
| `PrfReorderBuffer` | 107 | 2 | 59 |
| `PrfRegFile` | 3 | 4 | 93 |
| `PrfPayloadRam` | 1 | 5 | 128 |
| `PrfExecuteRegister` | 14 | 0 | 68 |
| `PrfALU_optimized` | 558 | 0 | 23 |
| `PrfALU` (not used) | 774 | 0 | |
| `PrfBRU` | 260 | 0 | 21 |
| `PrfLSUV2` | 345 | 5 | |
| `PrfLSU` (not used) | 366 | 5 | 38 |
| `PrfCSRV3` | 371 | 0 | |
| `PrfCSRV2` (not used) | 327 | 0 | |
| `PrfCSR` (not used) | 210 | 0 | |
| `PrfWriteBack` (4 units connected) | 131 | 0 | |
| `ICache` | 268 | 5 | 39 |
| `DCache` | 364 | 3 | 40 |
| `Arbiter` | 45 | 0 | 107 |
| `MemoryDecoder` | 179 | 0 | |
| `Spram` | 8 | 0 (2 SPRAM) | 74 |
| `spixpress` | 106 | 0 | |
| `wbuart` (4-byte buffers, as used) | 316 | 0 | |
| `vid_top` (the VGA) | 187 | 0 (2 SPRAM) | |
| `Timer` | 228 | 0 | |
| `MemorySystem` (RAM, flash, UART, VGA and timer) | 911 | 0 (4 SPRAM) | |
| **`CorePrfV1`** | **3,010** | **22** | |
| **`CorePrfV2`** (with both caches) | **3,332** | **30** | |

Both buffer rows give standalone sizes with both outputs available. The one-wide back end uses only
the oldest output of the instruction buffer, so synthesis can remove the second read port.

The whole chip (`Soc`) uses 4,260 LUTs and 5,217 of 5,280 logic cells (98.8%), all 30 block RAMs, all 4 SPRAMs
and the PLL. That leaves 63 logic cells. The CPU runs at [18 MHz](memory.md#clock-and-reset). That is close to the maximum: depending on
the layout, the estimate is 18.9 to 19.5 MHz. If a layout says `FAIL`, try another one with `--seed 2` for `nextpnr`, or
`NEXTPNR="nextpnr-ice40 --seed 2"` for `make pnr`.

**The chip is almost full, so `nextpnr` needs patience:** 4 to 8 minutes, and with some seeds longer, because it hardly
finds free wires. The speed that it shows first is only an estimate. The one at the end counts.

**MHz alone** is one module placed between registers, its best case. Together they are slower, because a signal passes
through several modules in one cycle. The slowest path is almost always **payload RAM to write-back**, through the ALU.
Next comes the LSU's result, which goes through write-back to the ALU.

Two older modules have a slower path, which their new version cuts in two with a register, and both are needed for 18 MHz:

- **`PrfDispatcher`** reads the RAT on the falling edge, so the way to the issue queue has only half a cycle.
- **`PrfLSU`** sends the memory's `ACK` through write-back and the ALU to the issue queue in one cycle.

## Test programs

The install script sets up the compiler:

```bash
riscv-none-elf-gcc -march=rv32i -mabi=ilp32 -ffreestanding -nostdlib -T link.ld -o prog.elf start.S prog.c -lgcc
riscv-none-elf-objcopy -O verilog prog.elf prog.hex      # load with $readmemh, one byte per entry
```

Then [riscv-tests](https://github.com/riscv-software-src/riscv-tests) checks every instruction. Its standard
setup code uses CSRs that don't exist here, so use a simpler `riscv_test.h`. A program that uses CSRs needs
`-march=rv32i_zicsr`.
