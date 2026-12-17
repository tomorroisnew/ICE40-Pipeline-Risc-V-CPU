# Front end

The part of the core shared by every back end: it fetches instructions,
predicts branches, and hands instructions to the back end in program order,
each with its prediction. It knows nothing about the back end
([boundary](../conventions.md#front-end-and-back-end)).

| Module | Status | Page |
|---|---|---|
| Instruction Fetcher | ✅ | [instruction-fetcher.md](instruction-fetcher.md) |
| Static Branch Predictor | ✅ | [branch-predictor.md](branch-predictor.md) |
| Instruction Buffer | ✅ | [instruction-buffer.md](instruction-buffer.md) |
| `FrontEnd` wrapper | ⬜ | [boundary signals](../conventions.md#boundary-signals) |

Each instruction travels as a `cpu_pkg::instruction_entry_t` (instruction,
address, `pred_taken`) from the fetcher through the buffer to the back end.
What's left of [roadmap phase 1](../roadmap.md#phase-1-front-end) is the
`FrontEnd` wrapper. [`tb_FrontEnd`](instruction-fetcher.md#tests) already tests
the fetcher and buffer wired together the way it will wire them.

The front end hands over **two** instructions per cycle. A 1-wide back end
takes only `entry0`; the extra one costs little and keeps the front end the
same for a 2-wide back end.
