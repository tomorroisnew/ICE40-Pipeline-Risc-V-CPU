# one-width-prf: MDU (multiply and divide)

**Status:** ⬜ planned ·
**Roadmap:** [phase 5](../roadmap.md#phase-5-system-instructions-and-m-extension)
· **Module:** `PrfMdu`

Runs the M extension. Unlike the 1-cycle units it takes several cycles, and works
on **one operation at a time**.

## Interface

The [shared signals](README.md#interface-every-unit-shares), plus:

| Signal | Dir | From / to | Meaning |
|---|---|---|---|
| `unit_ready` | out | Issue queue | 0 while busy: don't issue another MDU instruction |
| `bus_reserved` | out | Issue queue | The result comes next cycle: don't issue a 1-cycle unit now |

## What it does

| `funct3` | Instruction | Result | Cycles |
|---|---|---|---|
| `000` | `mul` | Low 32 bits of the product | ~3 |
| `001`, `010`, `011` | `mulh`, `mulhsu`, `mulhu` | High 32 bits | ~3 |
| `100`, `101` | `div`, `divu` | Quotient | ~33 |
| `110`, `111` | `rem`, `remu` | Remainder | ~33 |

| Event | Effect |
|---|---|
| **Start** (`valid`) | Keep the operands, `funct3`, `pd` and `rob_idx`; busy |
| **Working** | Multiply on 4 DSP blocks; divide one bit per cycle |
| **One cycle before the end** | Raise `bus_reserved` |
| **Finish** | Send the result, not busy |
| **A load finishes in the same cycle** | The load goes first: keep the result, stay busy, reserve again ([sharing the bus](../result-bus.md#sharing-the-bus)) |
| **Flush, reset** | Cancel: not busy, no result sent |

Other units keep working during a divide. Only instructions that need its result
or the MDU wait.

Dividing by zero raises no exception; the results are in
[functional units](../../../shared/functional-units.md#mdu-multiply-and-divide).

## Tests to have

- Every operation with random operands, against `*`, `/` and `%`.
- Divide by zero, and `-2^31 / -1`.
- A flush in the middle of a divide: no result appears, and the next operation is
  right.
- A divide finishing together with a load: both results arrive, the load first.
