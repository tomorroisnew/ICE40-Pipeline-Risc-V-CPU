# one-width-prf: physical register file

**Status:** ✅ implemented · **Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core)
· **Source:** [`src/core/backend/one-width-prf/PrfRegFile.sv`](../../../src/core/backend/one-width-prf/PrfRegFile.sv)
· **Test:** [`tb/core/tb_PrfRegFile.sv`](../../../tb/core/tb_PrfRegFile.sv) (self-checking, random reads and writes against a model)

Holds every value in the core, committed or not: 40 registers × 32 bits, with
**2 read ports** (the issuing instruction's two sources) and **1 write port**
(the [result bus](execute.md#result-bus)).

It knows nothing about renaming: it is read and written by physical register
number (`p0`–`p39`) only. Which numbers those are is decided by the
[rename tables](dispatcher.md).

## Why 40 registers

`32 + ROB_SIZE`. The committed value of every `x0`–`x31` always needs a
register, and each instruction in the ROB can hold one more: the register it
writes is allocated at rename, and the one it replaces is only freed when it
commits. With 8 ROB entries, at most 8 are in flight. Fewer registers would
stall rename while the ROB still has room; more would never be used. Tags are
6 bits, so up to 64 registers fit without changing widths.

## Why 2 read ports

Each block-RAM copy gives one read port. Letting every unit issue in the same
cycle would need up to 10 read ports (about 20 block RAMs). So **at most one
instruction, across all units, issues per cycle**, which needs only 2 ports:
2 copies, 4 block RAMs. It matches a 1-wide design anyway: on average no more
than one instruction per cycle enters or leaves. A long operation (divide)
and short ones still overlap; two short ones just can't start in the same
cycle.

## Interface

| Signal | Dir | Meaning |
|---|---|---|
| `clk` | in | |
| `rst` | in | Unused: a block RAM can't be reset ([below](#no-reset)) |
| `raddr0`, `raddr1` [5:0] | in | Physical registers to read (from the issuing instruction) |
| `rdata0`, `rdata1` [31:0] | out | Their values, from the falling edge of the same cycle |
| `wrenable`, `waddr[5:0]`, `wdata[31:0]` | in | From the result bus |

## How it works

- **Two copies** (`bram0`, `bram1`), one per read port. Every write goes to
  both.
- **Write on the rising edge, read on the falling edge** (`SB_RAM40_4KNR`). A
  value written at a rising edge is read correctly in the cycle after it,
  which is when a woken instruction issues ([timing](execute.md#timing)).
- **`p0` reads 0** because it holds 0: an `initial` block sets every entry to
  0, and writes to `p0` are skipped (`wrenable && waddr != 0`). On the FPGA
  the initial values are baked into the bitstream, so this costs no logic.

Yosys infers the block RAMs from how the arrays are accessed, not from the
declaration: one write per cycle, one clocked read per array, nothing else.
A reset, a loop that writes several entries, a combinational read or a
second write turns the array into flip-flops (about 2,560 here). Yosys then
warns `Replacing memory ... with list of registers`. Check the block-RAM count
after any change.

### Read edge

A block RAM can't read combinationally: it captures the address on a clock
edge, and the data comes out after it. The edge decides how much time the
logic in front of it gets:

| Read edge | Address must be ready by | Data available | Measured cost |
|---|---|---|---|
| Falling (today) | The middle of the issue cycle | Second half of the issue cycle | 4 RAMs, no extra logic |
| Rising | The end of the issue cycle | The execute cycle | 4 RAMs + ~73 flip-flops and ~80 LUTs, or none with `(* no_rw_check *)` |

The read address comes from the [issue queue](issue-queue.md)'s select logic,
which takes most of a cycle. With the falling-edge read, select has to finish
in **half a cycle**, so this may limit f<sub>max</sub> once the issue queue
exists. The rising-edge read gives it the whole cycle with the same
issue → execute timing: the RAM's own output register is the pipeline
register between the two stages.

The catch with a rising-edge read: the read and the write then happen on the
same edge, and the iCE40 RAM doesn't define what a read returns when both use
the same address. To keep the RTL's behaviour (the old value), Yosys adds
bypass logic (its log says `emulate_transparency`). The pipeline never reads a
register on the edge it is written (a woken instruction issues the cycle
after), so marking both arrays `(* no_rw_check *)` removes that logic safely.
In simulation the same-edge read still returns the old value; on the board it
would be undefined.

Switch to the rising edge if select turns out to be the critical path.

### No reset

A block RAM changes one entry per cycle, so it can't be cleared at once.
Programs don't rely on register values at reset (the startup code sets `sp`),
so their contents don't matter. The `initial` block only sets the power-on
values (all 0, which `p0` relies on); it is not a reset and creates no
hardware.

## Cost

Measured with `make synth MODULE=PrfRegFile`:

| Version | LUT4s | Flip-flops | Block RAMs |
|---|---:|---:|---:|
| Today: `p0` holds 0 (initial values, skipped write) | 3 | 0 | 4 (`SB_RAM40_4KNR`) |
| Earlier: `p0` forced in the read (`raddr == 0 ? 0 : ...`) | 71 | 2 | 4 |

Forcing 0 in the read puts logic in front of the RAM's output register, so
Yosys can't use that register and builds a multiplexer in LUTs instead. Making
`p0` hold 0 needs only the `waddr != 0` compare. Rename never allocates `p0`,
so the skipped write only guards against a bug.

## Rules

- Only the result bus writes it, and only to a `pd` that rename allocated.
- Nothing is ever written to `p0`.
- `p1`–`p31` hold the initial architectural registers at reset; their values
  are undefined, which programs don't rely on.

## Tests

[`tb_PrfRegFile.sv`](../../../tb/core/tb_PrfRegFile.sv) checks `rdata0`/`rdata1` early in
the cycle after the read, which is when the execute stage uses them, so it
passes with either read edge. It covers:

- writing every register, then reading each back through both ports;
- a read and a write of the same register in one cycle: the read gets the old
  value, and a read in the next cycle gets the new one;
- `p0` reads 0, also after a write to it;
- 3,000 random cycles of reads and writes against a model.

Run with `make test MODULE=PrfRegFile WAVES=0`. Writing only one copy makes it fail
(checked by editing the RTL), so it catches a missing write.
