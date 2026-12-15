# Front end

The part of the core shared by every back end: it fetches instructions,
predicts branches, and hands instructions to the back end in program order,
each with its prediction. It knows nothing about the back end
([boundary](../conventions.md#front-end-and-back-end)).

| Module | Status | Page |
|---|---|---|
| Instruction Fetcher | ✅ | [instruction-fetcher.md](instruction-fetcher.md) |
| Static Branch Predictor | ✅ | [branch-predictor.md](branch-predictor.md) |
| Instruction Buffer | 🟡 needs rework | [instruction-buffer.md](instruction-buffer.md) |
| `FrontEnd` wrapper | ⬜ | [boundary signals](../conventions.md#boundary-signals) |

What's left is [roadmap phase 1](../roadmap.md#phase-1-front-end): in-order
pops, predictions carried with each entry, and the `FrontEnd` wrapper. The
circular buffer comes with the one-width-prf
[FPGA phase](../backend/one-width-prf/roadmap.md#phase-6-fit-the-up5k).

The front end hands over **two** instructions per cycle. A 1-wide back end
takes only `entry0`; the extra one costs little and keeps the front end the
same for a 2-wide back end.
