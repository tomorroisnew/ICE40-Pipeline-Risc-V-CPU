# one-width-prf: physical register file

**Status:** ⬜ planned · **Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core)
· **Module:** `PrfRegFile`

Holds every value in the core, committed or not: 40 registers × 32 bits, with
**2 read ports** (the issuing instruction's two sources) and **1 write port**
(the [result bus](execute.md#result-bus)).

## Why 2 read ports

Each block-RAM copy gives one read port. Letting every unit issue in the same
cycle would need up to 10 read ports (about 20 block RAMs). So **at most one
instruction, across all units, issues per cycle**, which needs only 2 ports:
2 copies, 4 block RAMs. It matches a 1-wide design anyway: on average no more
than one instruction per cycle enters or leaves. A long operation (divide)
and short ones still overlap; two short ones just can't start in the same
cycle.

## Interface (proposed)

| Signal | Dir | Meaning |
|---|---|---|
| `clk` | in | |
| `raddr1`, `raddr2` [5:0] | in | Physical registers to read (from the issuing instruction) |
| `rdata1`, `rdata2` [31:0] | out | Their values |
| `we`, `waddr[5:0]`, `wdata[31:0]` | in | From the result bus |

## How to build it

The same way as the existing [Register File](../two-width-ooo/register-file.md),
with 2 copies instead of 4:

- one block-RAM copy per read port, every write going to both; 40 × 32 bits
  needs 2 blocks of 16 bits per copy, so **4 block RAMs**;
- write on the rising edge, read on the falling edge, so a value written at a
  rising edge can be read in the cycle that follows it
  (the [timing](execute.md#timing) relies on this);
- `p0` reads as 0 by forcing the output, like `x0` in the existing file.

The existing `RegisterFile` could also become one parameterized module (number
of registers, number of read ports) used by every back end.

## Rules

- Only the result bus writes it, and only to a `pd` that rename allocated.
- Nothing is ever written to `p0`.
- No reset: registers start as `x` in simulation, except that `p0`–`p31` must
  read as the initial architectural registers. Programs don't rely on register
  values at reset, so `x` is fine for those too; the startup code sets `sp`.

## Tests to have

- Write and read back every register through both ports.
- A write and a read of the same register in the same cycle: the read sees
  the new value in the next cycle.
- `p0` reads 0 even after a write to it.
