# Conventions and shared contracts

These rules are what make separately written modules fit together. If a module
page disagrees with this page, this page wins: fix the module page (or change
this page on purpose, and every module it affects).

## Files and names

- **One module per file** in `src/core/`. The file name is the module name
  (`ReorderBuffer.sv` contains `module ReorderBuffer`). The Makefile relies on
  this: `make synth MODULE=X` uses `X` as the top module, and
  `make test MODULE=X` compiles `tb/core/tb_X.sv`.
- **Testbenches** are `tb/core/tb_<Module>.sv`. Each one writes its waveform
  to `dump.vcd`, which is what `make test` opens.
- **Signal names:** the existing modules mix camelCase (`instructionA`) and
  snake_case (`delayed_pc`). Pick one style for new modules (snake_case is the
  most common in SystemVerilog). Keep existing ports as they are until you
  rework that module.

## Clock and reset

- **One clock, `clk`.** All state changes on the rising edge. The only
  exception is the [Register File](modules/register-file.md), which reads on
  the falling edge.
- **Reset is synchronous and active-high:** `if (rst) ...` inside
  `always_ff @(posedge clk)`. The fetcher's input is named `reset` and the
  buffer's `rst`. Use `rst` in new modules.
- **After reset:** the fetcher starts at PC `0x0000_0000`, and every queue
  (buffer, ROB, reservation stations, LSU queue) is empty.
- **The Register File has no reset.** In simulation registers start as `x`,
  which makes reading a register before writing it easy to spot.

## Parameters

Structure sizes are parameters, so the core can be built small for an FPGA or
larger in simulation ([decision D1](decisions.md#d1-out-of-order-back-end-simulation-first)).

| Parameter | Start value | Meaning |
|---|---|---|
| `XLEN` | 32 | Register width |
| `DISPATCH_W` | 1, later 2 | Instructions dispatched per cycle ([D2](decisions.md#d2-dispatch-width)) |
| `COMMIT_W` | 1 | Instructions committed per cycle ([D3](decisions.md#d3-commit-width)) |
| `ROB_SIZE` | 8 | ROB entries. **Must be a power of 2** (see tags below). |
| `TAG_W` | `$clog2(ROB_SIZE)` | Tag width (3 bits for 8 entries) |
| `RS_SIZE` | 2–4 | Entries per reservation station |
| `CDB_PORTS` | 1, later 2 | Results broadcast per cycle |
| `LSQ_SIZE` | 4 | Load/store queue entries |

## Tags and age

- An in-flight instruction's **tag is its ROB index**. Tags are handed out in
  program order and wrap around.
- Because of the wrap, a smaller tag is not always older. To compare ages,
  measure the distance from the ROB head:
  `age(t) = (t - rob_head) mod ROB_SIZE`. A smaller age is older. With
  `ROB_SIZE` a power of 2, a plain `TAG_W`-bit subtraction wraps by itself:
  `logic [TAG_W-1:0] age = t - rob_head;`.
- A tag is reused only after its instruction commits or is flushed. A unit
  must never broadcast a result for a tag that has been flushed (see
  [flush rules](#redirect-and-flush)).

## Shared data formats

### Operand

How a source operand travels from dispatch to a unit.

| Field | Width | Meaning |
|---|---|---|
| `ready` | 1 | `value` is valid |
| `tag` | `TAG_W` | When not ready: the tag of the instruction that will produce the value |
| `value` | 32 | The operand, when ready |

### Micro-op

What the dispatcher puts into a reservation station.

| Field | Width | Meaning |
|---|---|---|
| `tag` | `TAG_W` | This instruction's ROB tag. Its result is broadcast with it. |
| `op` | unit-specific | Which operation (e.g. ALU op, branch condition, load size) |
| `src1`, `src2` | operand | Source operands. Unused sources are sent as `ready = 1`. |
| `imm` | 32 | Decoded, sign-extended immediate |
| `pc` | 32 | The instruction's address (for `auipc`, branches, `jal`/`jalr`) |
| `pred_taken` | 1 | The front end predicted this instruction taken. Kept for training a dynamic predictor later. |
| `pred_next_pc` | 32 | Where the front end continued fetching after this instruction (`pc + 4` if not predicted taken). The Branch Unit compares it with the real next PC. |

The destination register (`rd`) isn't in the micro-op: it lives in the ROB
entry, because only commit writes registers.

### CDB packet

What every unit broadcasts when an instruction finishes. Units that don't use a
field drive it with 0.

| Field | Width | Meaning |
|---|---|---|
| `valid` | 1 | A result is on the bus this cycle |
| `tag` | `TAG_W` | Which instruction finished |
| `value` | 32 | Result (`rd` value; link address for `jal`/`jalr`; unused for stores) |
| `exception` | 1 | The instruction faulted |
| `cause` | 4 | Exception code for `mcause` (see [control flow](control-flow.md#exception-codes)) |
| `mispredict` | 1 | Branch Unit only: fetch went the wrong way |
| `redirect_pc` | 32 | Branch Unit only: the correct next PC |

Rules:
- **Every instruction sent to a unit produces exactly one CDB packet**, stores
  included (with no value). Without it, the ROB never marks the instruction
  done and commit stops.
- **Instructions marked done at dispatch produce none:** `ecall`, `ebreak`,
  `mret`, `fence`, `fence.i` and illegal instructions go to no unit
  ([Dispatcher](modules/decoder-dispatcher.md#decode-table)). Their ROB entry
  is written with `done = 1`, so they wait only for their turn to commit.
- Each CDB port carries one packet per cycle. With more units than ports, an
  arbiter grants the ports and a unit that isn't granted keeps its result (see
  [execution units](modules/execution-units.md#sharing-the-cdb)).

## Front end and back end

The core is split into two halves with a fixed contract between them, so a
different back end (for example a simple in-order pipeline) can reuse the front
end unchanged ([D8](decisions.md#d8-separate-front-end-and-back-end)).

| Part | Contains | Module |
|---|---|---|
| Front end | [Instruction Fetcher](modules/instruction-fetcher.md), [Branch Predictor](modules/branch-predictor.md), [Instruction Buffer](modules/instruction-buffer.md) | `FrontEnd` |
| Back end | Everything after the buffer, **the [Register File](modules/register-file.md) included** | `BackEndOoO` (this design); a `BackEndInOrder` could come later |
| Shared by back ends | The instruction decoder (unit, op, immediate, sources used) and `cpu_pkg` | `Decoder`, `cpu_pkg` |
| Top level | One front end + one back end + the two memory ports | `CoreOoO` (later also `CoreInOrder`) |

### Boundary signals

These are the **only** signals between the two halves:

| Signal | Direction | Meaning |
|---|---|---|
| Fetch memory port | `FrontEnd` ↔ memory | `instructionAddress` / `fetchedInstruction` ([memory ports](modules/memory-system.md#memory-ports)) |
| `entry0_*`, `entry1_*`: `instruction`, `address`, `pred_taken`, `pred_next_pc` | `FrontEnd` → `BackEnd` | The two oldest instructions, with the front end's prediction for each |
| `entry_count` | `FrontEnd` → `BackEnd` | How many of them are valid |
| `pop0`, `pop1` | `BackEnd` → `FrontEnd` | The [pop contract](#handshakes) |
| `redirect_valid`, `redirect_pc` | `BackEnd` → `FrontEnd` | Restart fetch at `redirect_pc` and empty the buffer |
| Data memory port | `BackEnd` ↔ memory | Loads and stores |

Inside `FrontEnd`, `redirect_valid` drives both the fetcher's `branchTaken`
and the buffer's `flush`, and `redirect_pc` drives `branchTarget`.

### Boundary rules

- **The front end knows nothing about the back end:** no tags, ROB, registers
  or execution units. The back end knows nothing about how fetching works.
- **Predictions travel with the instruction.** The back end checks
  `real next PC == pred_next_pc` and never repeats the predictor's rule. So the
  predictor can change (predicting `jal`, a dynamic predictor) without touching
  any back end.
- **The back end decides when to redirect.** This design redirects at commit;
  an in-order back end would redirect when the branch executes. The port is the
  same.
- **Same memory ports for every core**, so the same testbench and memory model
  run against `CoreOoO` and `CoreInOrder`.
- **Plain ports or packed structs** at the boundary. Avoid SystemVerilog
  `interface`s: Icarus Verilog's support for them is limited.

## Redirect and flush

In this back end, only the ROB starts a redirect, and only at commit. It drives two signals for
one cycle:

- `redirect_valid`: throw away everything in flight
- `redirect_pc`: where fetch restarts

| Receiver | Port | Effect |
|---|---|---|
| Instruction Fetcher | `branchTaken`, `branchTarget` | `pc ← redirect_pc`; the block already requested is dropped |
| Instruction Buffer | `flush` | Emptied |
| Scoreboard | `flush` | Every register marked not busy |
| Reservation stations | `flush` | Every entry invalidated |
| ROB | (internal) | Every entry freed; head = tail |
| LSU queue | `flush` | Emptied. Stores write memory at commit, so no committed store is lost. |
| Multi-cycle units (load, mul, div) | `flush` | Cancel the operation in flight |

Rules:
- **Flush beats every other input in the same cycle.** The pair the fetcher
  hands over in the flush cycle is wrong-path; the buffer must drop it (it
  already does).
- **Cancel, don't just ignore.** A multi-cycle unit that finishes after a flush
  would broadcast a tag that now belongs to a new instruction, and corrupt it.
- After a flush, the Register File holds the correct value of every register,
  because only committed results were ever written there.

## Handshakes

- **Instruction Buffer pops:** `pop0`/`pop1` mean "the dispatcher took this
  entry *this* cycle". The dispatcher raises them only for entries it actually
  dispatched, and expects them gone in the next cycle. It never pops more than
  `entry_count` entries, and (after [D4](decisions.md#d4-instruction-buffer-rework))
  never `pop1` without `pop0`.
- **Queues between units** use `valid` from the sender and `ready` (or
  `full`) from the receiver. A transfer happens on a rising edge where both
  are true.
- **Avoid combinational loops:** a receiver's `ready` must not depend on the
  sender's `valid` if the sender's `valid` depends on `ready`. The buffer had
  this bug (its `stall` depended on the fetcher's valids, which depended on
  `stall`). Yosys reports loops during `make synth`.

## Shared definitions package

Put the parameters and the formats above in one package, so every module uses
the same definitions:

```systemverilog
// src/core/cpu_pkg.sv
package cpu_pkg;
    localparam int ROB_SIZE = 8;
    localparam int TAG_W    = $clog2(ROB_SIZE);

    typedef struct packed {
        logic             ready;
        logic [TAG_W-1:0] tag;
        logic [31:0]      value;
    } operand_t;

    typedef struct packed {
        logic             valid;
        logic [TAG_W-1:0] tag;
        logic [31:0]      value;
        logic             exception;
        logic [3:0]       cause;
        logic             mispredict;
        logic [31:0]      redirect_pc;
    } cdb_t;
endpackage
```

Modules then `import cpu_pkg::*;`. Icarus Verilog (`-g2012`, which the
Makefile uses) supports packages and packed structs, but the package must be
compiled **before** the modules that import it. The Makefile collects sources
with `$(wildcard ...)`, whose order isn't guaranteed, so list the package
first:

```make
SRC_FILES = $(SRC_DIR)/cpu_pkg.sv $(filter-out $(SRC_DIR)/top.sv $(SRC_DIR)/cpu_pkg.sv,$(wildcard $(SRC_DIR)/*.sv))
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
- **`x0`** is never a real destination:
  - the dispatcher treats `rd = x0` as "no destination";
  - the Scoreboard never marks `x0` busy;
  - the Register File always reads `x0` as 0.
- **Check new modules with `make synth MODULE=<X>`** even while targeting
  simulation. It catches latches, combinational loops and code that can't be
  built.
