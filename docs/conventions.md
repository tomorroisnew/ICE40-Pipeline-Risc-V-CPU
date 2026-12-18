# Conventions and shared contracts

Rules that hold for the whole project, whatever back end is used. Each back end
adds its own rules (tags, result bus, queues) in its folder: for example
[one-width-prf](backend/one-width-prf/README.md). If a page disagrees with this
one, this page wins: fix the other page, or change this one on purpose, along
with everything it affects.

## Files and names

- **One module per file** in `src/core/`. The file name is the module name
  (`IssueQueue.sv` contains `module IssueQueue`). The Makefile relies on this:
  `make synth MODULE=X` uses `X` as the top module, and `make test MODULE=X`
  compiles `tb/core/tb_X.sv`.
- **Module names are unique across back ends.** The Makefile compiles every
  file in `src/core/` and `src/core/backend/*/` together, so two back ends can't both have a
  `ReorderBuffer`. Prefix back-end-specific modules with their back end:
  `PrfReorderBuffer`, `PrfIssueQueue` for one-width-prf. Front-end and shared
  modules have no prefix.
- **Testbenches** are `tb/core/tb_<Module>.sv`. Each one writes its waveform
  to `dump.vcd`, which is what `make test` opens.
- **Signal names:** the existing modules mix camelCase (`instructionA`) and
  snake_case (`delayed_pc`). Pick one style for new modules (snake_case is the
  most common in SystemVerilog). Keep existing ports as they are until you
  rework that module.

## Clock and reset

- **One clock, `clk`.** All state changes on the rising edge. The exception is
  a block-RAM read whose data is needed in the same cycle: the
  [Register File](backend/two-width-ooo/register-file.md) and the
  [RATs](backend/one-width-prf/dispatcher.md#dispatch) read on the falling edge.
- **Reset is synchronous and active-high:** `if (rst) ...` inside
  `always_ff @(posedge clk)`, with the input named `rst`. Memories meant for
  block RAM have no reset.
- **After reset:** the fetcher starts at PC `0x0000_0000`, and every queue is
  empty.

## Front end and back end

The core is a **front end** and a **back end** with a fixed contract between
them, so different back ends can sit behind the same front end. Same front
end, same tests: a direct comparison of what each back-end design gains and
costs.

| Part | Contains | Docs |
|---|---|---|
| Front end (`FrontEnd`) | Instruction Fetcher, Branch Predictor, Instruction Buffer | [frontend/](frontend/README.md) |
| Back end | Everything after the buffer: decode, scheduling, registers, units, retirement | [backend/](backend/README.md), one folder per back end |
| Shared | Modules any back end can use: `Decoder`, the memory system; and what every unit must compute | [shared/](shared/decoder.md) |
| Top level | One front end + one back end + the two memory ports, named after the back end (e.g. `CorePrf`) | |

### Boundary signals

These are the **only** signals between the two halves:

| Signal | Direction | Meaning |
|---|---|---|
| Fetch memory port | front end ↔ memory | `instructionAddress` / `fetchedInstruction` ([memory ports](shared/memory-system.md#memory-ports)) |
| `entry0`, `entry1`: `cpu_pkg::instruction_entry_t` (`instruction`, `address`, `pred_taken`) | front end → back end | The two oldest instructions, with the front end's prediction for each |
| `count` | front end → back end | How many instructions are waiting; `entry0` is valid from 1, `entry1` from 2 |
| `pop0`, `pop1` | back end → front end | The [pop contract](#handshakes) |
| `redirect_valid`, `redirect_pc` | back end → front end | Restart fetch at `redirect_pc` and empty the buffer |
| Data memory port | back end ↔ memory | Loads and stores |

Inside [`FrontEnd`](../src/core/FrontEnd.sv), `redirect_valid` drives both the fetcher's
`redirect_valid` and the buffer's `flush`, and `redirect_pc` drives the
fetcher's `redirect_pc`. A 1-wide
back end only ever uses `entry0` and `pop0`.

### Boundary rules

- **The front end knows nothing about the back end:** no tags, ROB, registers
  or units. The back end knows nothing about how fetching works.
- **Predictions travel with the instruction.** The back end compares the
  real next PC with the predicted one and never repeats the predictor's rule,
  so the predictor can change without touching any back end. Today the
  prediction is `pred_taken` alone: the predicted next PC is
  `pred_taken ? address + imm : address + 4`, because every predicted target
  is `pc + imm`. Once `jalr` is predicted, `pred_next_pc` joins
  `instruction_entry_t`.
- **The back end decides when to redirect** (at retirement in the out-of-order
  back ends, at execute in an in-order one). The port is the same.
- **`redirect_valid` beats everything else in the same cycle.** The pair the
  fetcher hands over in that cycle is wrong-path; the buffer drops it (it
  already does).
- **Same memory ports for every core**, so the same testbench and memory model
  run against every back end.
- **Plain ports or packed structs** at the boundary. Avoid SystemVerilog
  `interface`s: Icarus Verilog's support for them is limited.

## Handshakes

- **Instruction Buffer pops:** `pop0`/`pop1` mean "the back end took this
  entry *this* cycle". It raises them only for entries it actually took, and
  expects them gone in the next cycle. It never pops more than `count`
  entries, and never `pop1` without `pop0`: pops are in program order, and the
  buffer relies on it ([pop contract](frontend/instruction-buffer.md#pop-contract)).
- **Queues between units** use `valid` from the sender and `ready` (or
  `full`) from the receiver. A transfer happens on a rising edge where both
  are true.
- **Avoid combinational loops:** a receiver's `ready` must not depend on the
  sender's `valid` if the sender's `valid` depends on `ready`. The buffer had
  this bug (its `stall` depended on the fetcher's valids, which depended on
  `stall`). Yosys reports loops during `make synth`.

## Packages

Put shared types and parameters in a package, so every module uses the same
definitions: [`cpu_pkg`](../src/core/cpu_pkg.sv) for what the whole core shares
(today `instruction_entry_t`, the buffer entry; later unit classes, ops,
exception codes) plus one per back end (e.g. `prf_pkg`).

A package must be compiled **before** the modules that use it. The Makefile
collects sources with `$(wildcard ...)`, which sorts them by name, so it lists
packages first; add new packages to `PKG_FILES`:

```make
PKG_FILES  = $(SRC_DIR)/cpu_pkg.sv
BACKEND_FILES = $(wildcard $(SRC_DIR)/backend/*/*.sv)
SRC_FILES  = $(PKG_FILES) $(filter-out $(SRC_DIR)/top.sv $(PKG_FILES),$(wildcard $(SRC_DIR)/*.sv)) $(BACKEND_FILES)
```

Back-end modules live in `src/core/backend/<back end>/` (e.g.
`one-width-prf/PrfRegFile.sv`) and are picked up by `BACKEND_FILES`; their
testbenches stay in `tb/core/`. The `pnr` target builds its own file list in
the same order.

Yosys 0.71 limits how packages and structs can be used. Icarus and Verilator
accept all of these; Yosys is the one to satisfy:

- **Write package types in full** (`cpu_pkg::instruction_entry_t`). Yosys
  can't import a type, neither `import cpu_pkg::*;` nor
  `import cpu_pkg::instruction_entry_t;`, at file scope or in the module
  header. Testbenches aren't synthesized, so they can use `import`.
- **No unpacked arrays of a struct type.** Yosys silently shrinks each element
  to 1 bit. Declare the storage as plain vectors sized from a signal of that
  type, e.g. `logic [$bits(instructionA)-1:0] slots [4]` (Yosys doesn't accept
  `$bits` of a type), and assign structs to and from it.
- **Check the flip-flop count** after `make synth` on any module with structs.
  These problems don't show up in simulation.

## Coding rules

- **`src/core` is synthesizable:**
  - state in `always_ff`;
  - `always_comb` assigns a default to every output first, so no latches are
    inferred;
  - no `#` delays, no `initial` blocks for logic, no `$display`.
- **Simulation-only code** (memory models, trace printing, checks) lives in
  `tb/`.
- **`x0`** is never a real destination: an instruction with `rd = x0` doesn't
  claim a register or a rename, and `x0` always reads 0.
- **Check new modules with `make synth MODULE=<X>`.** It catches latches,
  combinational loops and code that can't be built, and shows what it costs on
  the iCE40.
