# Register File

**Status:** ✅ implemented and tested · **Source:** [`src/core/RegisterFile.sv`](../../../src/core/RegisterFile.sv)
· **Test:** [`tb/core/tb_RegisterFile.sv`](../../../tb/core/tb_RegisterFile.sv) (3 self-checking cases)

The 32 architectural registers, 32 bits each, with **4 read ports**
(2 instructions × 2 sources) and **1 write port**. In this back end it holds
only *committed* values: the [Dispatcher](dispatcher.md) reads it, and the
[ROB](reorder-buffer.md) writes it at commit.

The module is already built (`RegisterFile`). The [in-order](../in-order/README.md)
back end can reuse it, and the
[physical register file](../one-width-prf/physical-register-file.md) of
one-width-prf is built the same way.

## Interface

| Signal | Dir | Meaning |
|---|---|---|
| `clk` | in | Clock |
| `srcA`, `srcB`, `srcC`, `srcD` [4:0] | in | Read addresses (entry0 rs1/rs2, entry1 rs1/rs2) |
| `outputA`–`outputD` [31:0] | out | Read data, valid from the falling edge of the same cycle |
| `writeEnable`, `dest[4:0]`, `writeData[31:0]` | in | Write port, used at commit |

## How it works

- Each block RAM has one read port, so the file is stored **4 times**, one
  copy per read port, and every write goes to all 4. That uses 8 RAM blocks on
  the iCE40 (a 32-bit-wide memory needs 2 blocks of 16 bits).
- **Writes on the rising edge, reads on the falling edge.** A read in the same
  cycle as a write sees the new value, with no forwarding logic. The price:
  read addresses must be ready half a cycle into the cycle. They come from
  buffer entries, which are registers, so they are.
- `x0` reads as 0 because the output is forced to 0, not because writes are
  blocked.
- No reset: registers start as `x` in simulation.

## Limits

With one write port, at most one result commits per cycle. For a 2-wide core
that caps throughput at about 1 instruction per cycle for instructions that
write a register. A second write port comes later, as a *live value table*:
two banks of 4 copies, plus a small table recording which bank has the newest
value of each register.

Committing 2 per cycle also needs commit logic for two heads, e.g. "the first
one traps, so the second must not commit". Start at **1 commit per cycle**;
widen only once 2-wide dispatch works and a benchmark shows commit is the
bottleneck.
