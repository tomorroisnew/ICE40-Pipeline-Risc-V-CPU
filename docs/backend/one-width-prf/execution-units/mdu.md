# one-width-prf: MDU (multiply and divide)

**Status:** ⬜ planned ·
**Roadmap:** [phase 5](../roadmap.md#phase-5-system-instructions-and-m-extension)
· **Module:** `PrfMdu`

Runs the M extension. Unlike the 1-cycle units it takes several cycles, and works
on **one operation at a time**.

## Interface

Only the [shared signals](README.md#interface-every-unit-shares). `unit_ready = !busy`.

## What it does

| `funct3` | Instruction | Result | Cycles |
|---|---|---|---|
| `000` | `mul` | Low 32 bits of the product | ~3 |
| `001`, `010`, `011` | `mulh`, `mulhsu`, `mulhu` | High 32 bits | ~3 |
| `100`, `101` | `div`, `divu` | Quotient | ~33 |
| `110`, `111` | `rem`, `remu` | Remainder | ~33 |

| Event | Effect |
|---|---|
| **Start** (`valid`) | Keep the operands, `funct3`, `pd` and `rob_idx`; busy, so `unit_ready = 0` |
| **Working** | Multiply on 4 DSP blocks; divide one bit per cycle |
| **Finish** | Offer the result; not busy once it is `taken` |
| **Another unit gets the bus** (`taken = 0`) | Keep the result, stay busy, offer it again ([why](../result-bus.md#two-results-in-one-cycle)). It needs no extra register: the result is already in the MDU's own |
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
