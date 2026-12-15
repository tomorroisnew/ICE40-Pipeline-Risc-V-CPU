# two-width-ooo: conventions

Rules specific to this back end. The project-wide rules are in
[conventions](../../conventions.md).

## Parameters

| Parameter | Start value | Meaning |
|---|---|---|
| `XLEN` | 32 | Register width |
| `DISPATCH_W` | 1, later 2 | Instructions dispatched per cycle ([dispatch width](dispatcher.md#dispatch-width)) |
| `COMMIT_W` | 1 | Instructions committed per cycle ([commit width](register-file.md#limits)) |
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

## Data formats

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
| `pred_taken` | 1 | The front end predicted this instruction taken |
| `pred_next_pc` | 32 | Where the front end continued fetching after this instruction. The Branch Unit compares it with the real next PC. |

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
| `cause` | 4 | Exception code for `mcause` (see [control flow](../../control-flow.md#exception-codes)) |
| `mispredict` | 1 | Branch Unit only: fetch went the wrong way |
| `redirect_pc` | 32 | Branch Unit only: the correct next PC |

Rules:
- **Every instruction sent to a unit produces exactly one CDB packet**, stores
  included (with no value). Without it, the ROB never marks the instruction
  done and commit stops.
- **Instructions marked done at dispatch produce none:** `ecall`, `ebreak`,
  `mret`, `fence`, `fence.i` and illegal instructions go to no unit
  ([Decoder](../../shared/decoder.md#instructions-that-need-no-unit)). Their
  ROB entry is written with `done = 1`, so they wait only for their turn to
  commit.
- Each CDB port carries one packet per cycle. With more units than ports, an
  arbiter grants the ports and a unit that isn't granted keeps its result (see
  [execution units](execution-units.md#sharing-the-cdb)).

## Redirect and flush

Only the ROB starts a redirect, and only at commit. It drives
`redirect_valid` and `redirect_pc` for one cycle
([boundary](../../conventions.md#boundary-signals)).

| Receiver | Effect |
|---|---|
| Front end | Fetch restarts at `redirect_pc`; the buffer is emptied |
| RAT | Every register marked not busy |
| Reservation stations | Every entry invalidated |
| ROB | Every entry freed; head = tail |
| LSU queue | Emptied. Stores write memory at commit, so no committed store is lost. |
| Multi-cycle units (load, mul, div) | Cancel the operation in flight |

Rules:
- **Cancel, don't just ignore.** A multi-cycle unit that finishes after a flush
  would broadcast a tag that now belongs to a new instruction, and corrupt it.
- After a flush, the Register File holds the correct value of every register,
  because only committed results were ever written there.

## Package

```systemverilog
// src/core/ooo2_pkg.sv
package ooo2_pkg;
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
