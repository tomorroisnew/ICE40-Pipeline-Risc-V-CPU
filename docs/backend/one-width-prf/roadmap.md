# one-width-prf: roadmap

Phases 2–6 of the [project roadmap](../../roadmap.md); phase 1 is the
[front end](../../roadmap.md#phase-1-front-end). The items match the
[README checklist](../../../README.md#status), which is where they get ticked.
Every module comes with its own self-checking testbench, and each phase ends
with a milestone for the whole core.

## Phase 2. Minimal core

The smallest complete loop: rename → wait → issue → execute → write back →
commit, for ALU instructions only.

- **Simulation memory** ([page](../../shared/memory-system.md#simulation-memory-model)):
  a model in `tb/` with a fetch port and a data port, loaded from a hex file,
  with the `TOHOST` and `CONSOLE` registers. Plus the linker script, startup
  code and build commands ([building test programs](../../verification.md#building-test-programs)).
- **Decoder** ([page](../../shared/decoder.md)), shared by every back end.
- **Dispatcher (rename)** ([page](dispatcher.md)): RAT, committed RAT, free lists, busy table,
  and the rename/dispatch stage.
- **Physical register file** ([page](physical-register-file.md)).
- **Reorder buffer** ([page](reorder-buffer.md)).
- **Issue queue** ([page](issue-queue.md)).
- **Payload RAM** ([page](payload-ram.md)).
- **Immediate generator** ([page](execution-units/immediate-generator.md)), a module used
  inside the units.
- **Register before execute** ([why](execution-units/README.md#the-register-before-execute)):
  holds `valid`, `unit`, `pd` and `rob_idx` while the RAMs read.
- **ALU** ([page](execution-units/alu.md), [what it computes](../../shared/functional-units.md#alu)).
- **Result bus** ([page](result-bus.md)): picks one unit's result per cycle. With
  only the ALU, it always wins.
- **`PrfBackEnd` and `CorePrf`**: the back end holding all of the above, and
  the top level joining it to `FrontEnd`, with the two memory ports as its
  ports. Its testbench prints the [commit trace](../../verification.md#commit-trace).

**Milestone:** straight-line ALU programs (dependent and independent
instructions mixed, `x0` as a destination, more writes than free registers so
registers get recycled) give the same commit trace as the
[reference model](../../verification.md#reference-model). With no branches or
stores, the testbench ends the run when a chosen PC commits or after a fixed
number of commits.

## Phase 3. Branches

- **BRU** ([page](execution-units/bru.md), [what it computes](../../shared/functional-units.md#bru-branches-and-jumps))
- **Recovery** ([page](recovery.md)): flush at commit, restoring the
  committed RAT and free list; the BRU's
  [redirect register](execution-units/bru.md#redirect-register).

**Milestone:** loops and nested loops, forward and backward branches, `jal`
and `jalr` (calls and returns) match the reference trace, including branches
that mispredict while the ROB is full and no physical register is free.

## Phase 4. Loads and stores

- **LSU** ([page](execution-units/lsu.md)): address generation and the
  load/store queue; loads at the queue head only, stores written at commit.
- **Memory Mapper** ([page](../../shared/memory-system.md#memory-mapper)).
- **Holding results**: a load can now take the bus from the ALU or BRU, so they
  need a holding register and a real `unit_ready`
  ([two results in one cycle](result-bus.md#two-results-in-one-cycle)).

**Milestone:** `rv32ui` from riscv-tests passes with a minimal test
environment ([riscv-tests](../../verification.md#riscv-tests)); `fence_i`
waits for phase 5. Compiled C programs run.

## Phase 5. System instructions and M extension

- **CSR unit** ([page](execution-units/csr-unit.md), [CSRs](../../shared/functional-units.md#csr-unit))
  and **traps** at commit ([recovery](recovery.md#traps)): `ecall`, `ebreak`,
  `mret`, `fence.i`.
- **MDU** ([page](execution-units/mdu.md), [what it computes](../../shared/functional-units.md#mdu-multiply-and-divide)).

**Milestone:** `rv32ui` with the standard riscv-tests environment and
`rv32um` pass. A program that hits an illegal instruction traps to its handler
and continues.

## Phase 6. Fit the UP5K

- **Registered `stall`** in the Instruction Buffer, and smaller entries if
  space is short ([later](../../frontend/instruction-buffer.md#later)).
- **FPGA memory:** one 128 KB SPRAM memory for code and data behind the same
  two ports, with an arbiter for its single port (the fetcher gets a
  "not granted" input), and a boot loader that copies the program from the SPI
  flash ([memory on the UP5K](../../fpga.md#memory-on-the-up5k)).
- **FPGA top level:** pins (`pins.pcf`), clock, reset, an output (LED or UART)
  driven by MMIO.
- **If LUTs run short:** the free list as a FIFO with a committed head
  pointer ([free list as a FIFO](dispatcher.md#later-free-list-as-a-fifo)).
  The RAT is already in block RAM.

**Milestone:** `make pnr MODULE=<FPGA top>` fits the UP5K, and the
riscv-tests still pass in simulation on the same RTL.
