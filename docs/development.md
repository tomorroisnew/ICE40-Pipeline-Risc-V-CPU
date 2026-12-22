# Development

## Commands

```bash
make test MODULE=PrfIssueQueue            # simulate one module, then show the waves
make test MODULE=PrfIssueQueue WAVES=0    # without the waves
make synth MODULE=PrfIssueQueue           # build it for the iCE40, print its size
make pnr MODULE=Soc                       # place and route the top level in src/fpga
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

## Sizes

The iCE40 UP5K has 5,280 logic cells and 30 block RAMs.

| Module | LUTs | Block RAMs |
|---|---:|---:|
| `FrontEndV1` | 892 | 0 |
| `FrontEndV2` | 897 | 0 |
| `PrfDispatcher` | 857 | 6 |
| `PrfIssueQueue` | 152 | 0 |
| `PrfReorderBuffer` | 107 | 2 |
| `PrfRegFile` | 3 | 4 |
| `PrfPayloadRam` | 1 | 5 |
| `PrfExecuteRegister` | 14 | 0 |
| `PrfALU_optimized` | 558 | 0 |
| `PrfALU` (not used) | 774 | 0 |
| `PrfBRU` | 260 | 0 |
| `PrfLSU` | 366 | 5 |
| `PrfWriteBack` (3 units connected) | 89 | 0 |
| `ICache` | 238 | 5 |
| `DCache` | 316 | 3 |
| `Arbiter` | 45 | 0 |
| **`CorePrfV1`** | **2,959** | **22** |
| **`CorePrfV2`** (with both caches) | **3,502** | **30** |

Placed on the chip (`make pnr MODULE=Soc`, `CorePrfV2` and the `Arbiter` fed from a shift register), the CPU takes 4,148
logic cells (79%) and all 30 block RAMs, and runs at 15 to 16 MHz.
The slowest path is in dispatch, from the RAT read to the issue queue.

## Test programs

The install script sets up the compiler:

```bash
riscv-none-elf-gcc -march=rv32i -mabi=ilp32 -ffreestanding -nostdlib -T link.ld -o prog.elf start.S prog.c -lgcc
riscv-none-elf-objcopy -O verilog prog.elf prog.hex      # load with $readmemh, one byte per entry
```

Then [riscv-tests](https://github.com/riscv-software-src/riscv-tests) checks every instruction. Its standard
setup code needs CSRs, so use a simpler `riscv_test.h` until the CSR unit exists.
