# Development

## Commands

```bash
make test MODULE=PrfIssueQueue            # simulate one module, then show the waves
make test MODULE=PrfIssueQueue WAVES=0    # without the waves
make synth MODULE=PrfIssueQueue           # build it for the iCE40, print its size
make pnr MODULE=top                       # place and route a top level from src/fpga
```

`MODULE=CorePrf` tests the whole CPU: random programs, with every commit compared to a simple model.

## Coding rules

- One module per file, with the same name. Modules of a back end start with its prefix (`Prf`).
- State in `always_ff @(posedge clk)`, with a synchronous, active-high `rst`.
- In `always_comb`, give every output a default value first. Otherwise you get a latch.
- `FrontEnd`, `PrfBackEnd` and `CorePrf` contain only connections.
- Every module gets a self-checking testbench, `tb/core/tb_<Module>.sv`, that prints `PASS` or `FAIL`.

## Yosys

It accepts less than the simulator, and some of these fail **silently**. Check the size after `make synth`.

- Write package types in full: `cpu_pkg::instruction_entry_t`. `import` only works in testbenches.
- No arrays of structs: the circuit comes out wrong, without an error. Use one array per field, or plain
  bits.
- No `$bits` of a type. That is why `results` has `[42:0]` written out: change it in `PrfWriteBack` and
  `PrfBackEnd` if `prf_exec_result_t` changes.
- No `'{field: value}`. Assign the fields one by one.
- **Block RAM** needs one write and one clocked read per array, and no reset. Otherwise it turns into
  thousands of flip-flops. `(* no_rw_check *)` saves logic when the same address is never read and written
  on the same edge.

## Sizes

The iCE40 UP5K has 5,280 logic cells and 30 block RAMs.

| Module | LUTs | Block RAMs |
|---|---:|---:|
| `FrontEnd` | 892 | 0 |
| `PrfDispatcher` | 858 | 6 |
| `PrfIssueQueue` | 207 | 0 |
| `PrfReorderBuffer` | 117 | 2 |
| `PrfRegFile` | 3 | 4 |
| `PrfPayloadRam` | 1 | 5 |
| `PrfExecuteRegister` | 14 | 0 |
| `PrfAlu` | 774 | 0 |
| `PrfBru` | 260 | 0 |
| `PrfWriteBack` (3 units connected) | 89 | 0 |
| **`CorePrf`** | **2,860** | **17** |

Placed on the chip, the CPU takes about 3,400 logic cells (64%) and runs at about 15 MHz. The slowest path
is in dispatch, from the RAT read to the issue queue.

`make synth MODULE=CorePrf` shows almost the same size: branches use the results, so Yosys can't remove the logic
that computes them. The numbers for the whole CPU come from a copy with the results also connected to outputs.

## Test programs

For when loads and stores work. The install script sets up the compiler:

```bash
riscv-none-elf-gcc -march=rv32i -mabi=ilp32 -ffreestanding -nostdlib -T link.ld -o prog.elf start.S prog.c -lgcc
riscv-none-elf-objcopy -O verilog prog.elf prog.hex      # load with $readmemh, one byte per entry
```

Then [riscv-tests](https://github.com/riscv-software-src/riscv-tests) checks every instruction. Its standard
setup code needs CSRs, so use a simpler `riscv_test.h` until the CSR unit exists.
