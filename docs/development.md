# Development

## Commands

```bash
make test MODULE=PrfIssueQueue            # simulate one module, then show the waves
make test MODULE=PrfIssueQueue WAVES=0    # without the waves
make synth MODULE=PrfIssueQueue           # build it for the iCE40, print its size
make pnr MODULE=Soc                       # place and route the top level in src/fpga
make simulate PROGRAM=prog.bin            # run a compiled program on the whole chip
```

`MODULE=CorePrfV2` (or `CorePrfV1`) tests the whole CPU: random programs, with every commit compared to a simple model. It takes under a
minute. For a longer run, do this afterwards:

```bash
vvp build/CorePrfV2_sim.out +programs=20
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
| `FrontEndV2` | 897 | 0 | 23 |
| `PrfDispatcher` | 857 | 6 | 19 |
| `PrfIssueQueue` | 152 | 0 | 29 |
| `PrfReorderBuffer` | 107 | 2 | 59 |
| `PrfRegFile` | 3 | 4 | 93 |
| `PrfPayloadRam` | 1 | 5 | 128 |
| `PrfExecuteRegister` | 14 | 0 | 68 |
| `PrfALU_optimized` | 558 | 0 | 23 |
| `PrfALU` (not used) | 774 | 0 | |
| `PrfBRU` | 260 | 0 | 21 |
| `PrfLSU` | 366 | 5 | 38 |
| `PrfWriteBack` (3 units connected) | 89 | 0 | 68 |
| `ICache` | 268 | 5 | 39 |
| `DCache` | 364 | 3 | 40 |
| `Arbiter` | 45 | 0 | 107 |
| `MemoryDecoder` | 110 | 0 | 85 |
| `Spram` | 8 | 0 (2 SPRAM) | 74 |
| `spixpress` | 106 | 0 | |
| `wbuart` (4-byte buffers, as used) | 316 | 0 | |
| `MemorySystem` (RAM, flash and UART) | 482 | 0 (2 SPRAM) | |
| **`CorePrfV1`** | **2,959** | **22** | |
| **`CorePrfV2`** (with both caches) | **3,591** | **30** | 15 |

Placed on the chip (`make pnr MODULE=Soc`), the CPU with its arbiter, RAM, flash controller and UART takes 4,906 logic cells (92%),
all 30 block RAMs and 2 of the 4 SPRAMs, and runs at about 16 MHz. The board's own clock is 12 MHz.

**MHz alone** is one module placed between registers, its best case. Together they are slower, because a signal passes
through several modules in one cycle. Two paths limit the clock, and they are about equally slow:

- **RAT read to issue queue**, in dispatch. The RAT is read on the falling edge, so this path has only half a cycle.
- **DCache to issue queue:** DCache, arbiter, decoder and back, LSU, write-back, ALU, issue queue. The memory's `ACK`
  decides in the same cycle which instruction issues next.

## Test programs

The install script sets up the compiler:

```bash
riscv-none-elf-gcc -march=rv32i -mabi=ilp32 -ffreestanding -nostdlib -T link.ld -o prog.elf start.S prog.c -lgcc
riscv-none-elf-objcopy -O verilog prog.elf prog.hex      # load with $readmemh, one byte per entry
```

Then [riscv-tests](https://github.com/riscv-software-src/riscv-tests) checks every instruction. Its standard
setup code needs CSRs, so use a simpler `riscv_test.h` until the CSR unit exists.
