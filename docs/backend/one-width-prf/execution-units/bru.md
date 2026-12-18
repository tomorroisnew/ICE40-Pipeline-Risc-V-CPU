# one-width-prf: BRU (branch unit)

**Status:** ⬜ planned · **Roadmap:** [phase 3](../roadmap.md#phase-3-branches)
· **Module:** `PrfBru`

Works out where a branch or jump really goes, in 1 cycle. If the front end
guessed wrong, it flags the instruction and keeps the right address until the
flush.

## Interface

The [shared signals](README.md#interface-every-unit-shares), plus:

| Signal | Dir | From / to | Meaning |
|---|---|---|---|
| `rob_head` | in | ROB | To compare the ages of two mispredicts |
| `redirect_pc` | out | Front end | Where to restart fetch on `flush` |

## What it does

| | Taken? | Target | Writes `rd` |
|---|---|---|---|
| Conditional branch | Compare `rs1_value` and `rs2_value` (`funct3`) | `pc + imm` | no (p0) |
| `jal` | always | `pc + imm` | `pc + 4` |
| `jalr` | always | `(rs1_value + imm) & ~1` | `pc + 4` |

| `funct3` | `000` | `001` | `100` | `101` | `110` | `111` |
|---|---|---|---|---|---|---|
| Branch | `beq` | `bne` | `blt` | `bge` | `bltu` | `bgeu` |

- **Real next PC** = taken ? target : `pc + 4`.
- **Mispredict** = real next PC ≠ predicted next PC, which the BRU rebuilds as
  `pred_taken ? pc + imm : pc + 4`
  ([predicted direction](../payload-ram.md#predicted-direction)).
- Every instruction sends a result-bus packet. On a mispredict, its `flush` is 1.

The front end doesn't predict `jal` and `jalr` yet, so for now they count as
mispredicted.

## Immediates

| Format | Used by | `instr[6:0]` | `imm` |
|---|---|---|---|
| B | Branches | `1100011` | `{{19{instr[31]}}, instr[31], instr[7], instr[30:25], instr[11:8], 1'b0}` |
| J | `jal` | `1101111` | `{{11{instr[31]}}, instr[31], instr[19:12], instr[20], instr[30:21], 1'b0}` |
| I | `jalr` | `1100111` | `{{20{instr[31]}}, instr[31:20]}` |

B and J end in a 0 because targets are always even, so that bit isn't stored. Their
bits look shuffled so that most of them sit in the same place in every format.

## Redirect register

The [ROB](../reorder-buffer.md) decides **when** to flush: once the mispredicted
branch is the oldest instruction. The BRU remembers **where** to go until then:

| Register | Width | Meaning |
|---|---|---|
| `saved` | 1 | It holds a mispredict |
| `saved_rob` | 3 | Which branch |
| `redirect_pc` | 32 | Its real next PC |

```systemverilog
// age = rob_idx - rob_head in 3 bits, smaller is older
if (rst || flush) saved <= 1'b0;
else if (mispredict && (!saved || age_new < age_saved)) begin
    saved       <= 1'b1;
    saved_rob   <= rob_idx;
    redirect_pc <= real_next_pc;
end
```

`mispredict` includes `valid`.

- **One register is enough, because the oldest mispredict wins.** A younger one
  is on the wrong path of the older one, so it will be flushed and its address
  never needed.
- **It must compare ages:** branches execute out of order, so the older one can
  arrive second.
- **On `flush`, the saved address is the right one.** The ROB flushes at the
  first mispredict in program order, which is the one kept here.
- **Why not in the ROB:** only the BRU produces this address. Here it needs no
  32 bits on the result bus, and the ROB stays independent of the units. One
  register instead of a target per ROB entry also saves 7 × 32 flip-flops.

It holds a result the bus didn't take, like the
[ALU](../result-bus.md#two-results-in-one-cycle). The redirect register is written
when the branch computes, not when the result goes out.

## Later

A taken target that isn't 4-byte aligned raises an exception (cause 0) instead
of a redirect, in phase 5.

## Tests to have

- Forward and backward targets in every format.
- Every condition taken and not taken, with both predictions.
- `jal` and `jalr` write `pc + 4`; `jalr` clears bit 0 of an odd target.
- Two mispredicts, in both orders of arrival and with ROB indexes that wrap: the
  older one's address is kept. After a flush, the next mispredict is saved.
