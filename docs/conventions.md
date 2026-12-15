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
  file in `src/core/` together, so two back ends can't both have a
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
  a register file built like the existing
  [Register File](backend/two-width-ooo/register-file.md), which reads on the
  falling edge.
- **Reset is synchronous and active-high:** `if (rst) ...` inside
  `always_ff @(posedge clk)`. The fetcher's input is named `reset` and the
  buffer's `rst`. Use `rst` in new modules.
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
| `entry0_*`, `entry1_*`: `instruction`, `address`, `pred_taken`, `pred_next_pc` | front end → back end | The two oldest instructions, with the front end's prediction for each |
| `entry_count` | front end → back end | How many of them are valid |
| `pop0`, `pop1` | back end → front end | The [pop contract](#handshakes) |
| `redirect_valid`, `redirect_pc` | back end → front end | Restart fetch at `redirect_pc` and empty the buffer |
| Data memory port | back end ↔ memory | Loads and stores |

Inside `FrontEnd`, `redirect_valid` drives both the fetcher's `branchTaken`
and the buffer's `flush`, and `redirect_pc` drives `branchTarget`. A 1-wide
back end only ever uses `entry0_*` and `pop0`.

### Boundary rules

- **The front end knows nothing about the back end:** no tags, ROB, registers
  or units. The back end knows nothing about how fetching works.
- **Predictions travel with the instruction.** The back end checks
  `real next PC == pred_next_pc` and never repeats the predictor's rule, so
  the predictor can change without touching any back end. `pred_next_pc` is
  `address + 4` for anything not predicted taken.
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
  expects them gone in the next cycle. It never pops more than `entry_count`
  entries, and (after the [buffer rework](frontend/instruction-buffer.md#rework)) never
  `pop1` without `pop0`.
- **Queues between units** use `valid` from the sender and `ready` (or
  `full`) from the receiver. A transfer happens on a rising edge where both
  are true.
- **Avoid combinational loops:** a receiver's `ready` must not depend on the
  sender's `valid` if the sender's `valid` depends on `ready`. The buffer had
  this bug (its `stall` depended on the fetcher's valids, which depended on
  `stall`). Yosys reports loops during `make synth`.

## Packages

Put each back end's parameters and data formats in a package, so its modules
use the same definitions: a shared `cpu_pkg` (unit classes, ops, exception
codes) plus one per back end (e.g. `prf_pkg`). Modules then
`import prf_pkg::*;`.

Icarus Verilog (`-g2012`, which the Makefile uses) supports packages and packed
structs, but a package must be compiled **before** the modules that import it.
The Makefile collects sources with `$(wildcard ...)`, whose order isn't
guaranteed, so list packages first:

```make
PKG_FILES = $(SRC_DIR)/cpu_pkg.sv $(SRC_DIR)/prf_pkg.sv
SRC_FILES = $(PKG_FILES) $(filter-out $(SRC_DIR)/top.sv $(PKG_FILES),$(wildcard $(SRC_DIR)/*.sv))
```

The `pnr` target builds its own file list, so give it the same order.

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
