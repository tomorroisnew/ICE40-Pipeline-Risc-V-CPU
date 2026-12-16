# Verification

Out-of-order bugs often show up only under one particular timing of stalls,
flushes and wake-ups, and the final register values can even come out right by
luck. So the core is checked at three levels:

1. **Unit testbenches:** each module on its own.
2. **Commit-trace comparison:** whole programs, instruction by instruction,
   against a reference model.
3. **Conformance tests:** riscv-tests, which check every instruction against
   the spec.

## Unit testbenches

- One per module: `tb/core/tb_<Module>.sv`, run with `make test MODULE=<Module>`
  (Icarus Verilog). Add `WAVES=0` to skip opening GTKWave.
- **Self-checking:** compare outputs with expected values and print PASS/FAIL,
  like [`tb_BranchPredictor.sv`](../tb/core/tb_BranchPredictor.sv). A test
  that only prints values relies on someone reading them.
- **Queues** (buffer, ROB, reservation stations, LSU queue): drive random
  push/pop/flush patterns for thousands of cycles, and compare against a simple
  model written in the testbench (a *scoreboard*, in verification language,
  not to be confused with the CDC 6600 scoreboard, an old scheduling scheme).
  [`tb_InstructionBuffer.sv`](../tb/core/tb_InstructionBuffer.sv) is an example.
- Each module page lists its **Tests to have**.

Verilator is much faster than Icarus for long programs, but on Windows it needs
a C++ compiler; Icarus is enough to start.

## Building test programs

The install scripts set up `riscv-none-elf-gcc`. A program needs a linker
script for the [memory map](shared/memory-system.md#memory-map) and a few
lines of startup code.

`link.ld`:

```ld
OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY { RAM (rwx) : ORIGIN = 0x00000000, LENGTH = 64K }
SECTIONS {
    .text   : { *(.text.start) *(.text*) } > RAM
    .rodata : { *(.rodata*) *(.srodata*) } > RAM
    .data   : { *(.data*) *(.sdata*) } > RAM
    .bss    : { *(.bss*) *(.sbss*) *(COMMON) } > RAM
    _stack_top = ORIGIN(RAM) + LENGTH(RAM);
}
```

`start.S` (needs stores, so it works from [phase 4](roadmap.md#phase-4-loads-and-stores) on):

```asm
    .section .text.start
    .globl _start
_start:
    la   sp, _stack_top
    call main
    li   t0, 0x10000000     # TOHOST
    li   t1, 1              # 1 = pass
    sw   t1, 0(t0)
1:  j    1b
```

The startup code doesn't clear `.bss`, so the memory model should fill memory
with zeros before loading the program.

Build, convert to hex, and disassemble:

```sh
riscv-none-elf-gcc -march=rv32i -mabi=ilp32 -O1 -ffreestanding -nostdlib -T link.ld -o prog.elf start.S prog.c -lgcc
riscv-none-elf-objcopy -O verilog prog.elf prog.hex
riscv-none-elf-objdump -d prog.elf > prog.dis
```

- `-march`: `rv32i` for the base ISA; `rv32im` once the M extension works.
  GCC 12 and later need `_zicsr` to assemble CSR instructions:
  `rv32i_zicsr`.
- `-lgcc`: without the M extension, GCC turns `*`, `/` and `%` into calls to
  library routines (`__mulsi3`, `__divsi3`, ...) in libgcc.
- `-nostdlib`: there's no C library, so no `printf`. Print by writing bytes to
  the `CONSOLE` register.
- The hex file has one byte per entry with `@address` markers, which
  `$readmemh` loads straight into a byte array
  ([memory model](shared/memory-system.md#simulation-memory-model)).

## Commit trace

Once the core runs programs ([roadmap phase 2](roadmap.md#phase-2-minimal-core)),
the testbench prints one line per committed instruction. Suggested format
(hex, 8 digits):

```
00000010 00500093 x1=00000005        register write
00000014 0000a023 mem[10000000]=1    store (data masked to its size)
00000018 fe0008e3                    no register write (branch, rd = x0)
0000001c 00000073 trap cause=11      exception: nothing committed
```

Printing in the testbench (watching the ROB's commit signals through
hierarchical names such as `dut.rob.commit_valid`) keeps `$display` out of
`src/core` ([coding rules](conventions.md#coding-rules)).

## Reference model

Run the same program on a model that executes one instruction at a time, print
the same trace format, and compare:

```sh
git diff --no-index ref.trace core.trace
```

The first differing line points at the bug: the PC tells you where, the value
tells you what.

Options for the model:

- **Your own instruction-set simulator in Python.** About 300 lines for RV32I:
  read the hex file, loop fetch → decode → execute, print the trace. It runs
  on Windows, uses the same memory map and MMIO registers, and writing it is
  a good way to learn the ISA. Being written by the same person, it can share
  a misunderstanding with the RTL; riscv-tests (below) catch those.
- **[Spike](https://github.com/riscv-software-src/riscv-isa-sim),** the
  official reference simulator, with `--log-commits`. Authoritative, but it
  is built from source (on Windows, inside WSL), and its log needs a small
  script to convert it to this format.

## riscv-tests

[riscv-tests](https://github.com/riscv-software-src/riscv-tests) has one small
assembly test per instruction (`isa/rv32ui/*.S` for RV32I, `isa/rv32um/*.S`
for M). Each test reports pass or fail through `tohost`, which this core maps
to the `TOHOST` register.

The tests include `riscv_test.h` from the `env` submodule
(`git clone --recursive`), which defines how a test starts and ends.

- **Before the CSR unit exists** ([phase 4](roadmap.md#phase-4-loads-and-stores)):
  the standard `env/p/riscv_test.h` sets up CSRs and enters the test with
  `mret`, which the core can't do yet. Make a copy and change it:
  - `RVTEST_CODE_BEGIN` only defines `_start`, with no CSR setup;
  - `RVTEST_PASS` stores 1 to `TOHOST`;
  - `RVTEST_FAIL` stores `(TESTNUM << 1) | 1` to `TOHOST` (`TESTNUM` is
    register `gp`).
- **With the CSR unit** ([phase 5](roadmap.md#phase-5-system-instructions-and-m-extension)):
  use the standard environment. It writes to CSRs this core doesn't have
  (`satp`, PMP registers, `medeleg`), and expects those writes to trap so it
  can skip them, so unknown CSRs must raise an illegal-instruction exception.
  Its `tohost` variable is in a `.tohost` section; place that section at
  `0x1000_0000` in the linker script.

Build each test with the same linker script as your programs, plus
`-I riscv-tests/isa/macros/scalar -I <folder with riscv_test.h>`. The
`fence_i` test needs `fence.i`, which arrives in phase 5.

[riscv-arch-test](https://github.com/riscv-non-isa/riscv-arch-test) is the
official compliance suite: more thorough, and more setup.

## Formal checks (optional)

OSS CAD Suite includes SymbiYosys (`sby`), which proves properties for every
possible input sequence up to a depth, instead of the sequences a testbench
happens to try. Good properties for this core:

- the buffer and ROB never lose or duplicate an instruction;
- commits happen in program order;
- after a flush, no stale entry survives;
- a tag is never broadcast twice.

The fetcher and buffer fixes were verified this way (with Yosys `sat`, in a
scratch setup that isn't in the repo).
