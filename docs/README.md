# CPU documentation

These pages are the design reference for the core: what each part does, how
the parts talk to each other, and the order to build them in. When the code and
these pages disagree, change one of them so they match again.

## Where to start

1. **[Overview](overview.md):** the big picture. Block diagram, pipeline
   stages, and how an instruction moves through the core.
2. **[Conventions](conventions.md):** the rules every module shares.
   Parameters, tags, the front-end/back-end boundary, the Common Data Bus
   packet, flush, handshakes and coding rules. Read this before writing a new module.
3. **[Roadmap](roadmap.md):** what to build next, step by step, and how to
   tell when each step is done.
4. The **module page** for the unit you're working on (below).

## Module pages

| Module | Status | Page | Roadmap step |
|---|---|---|---|
| Instruction Fetcher | ✅ | [instruction-fetcher.md](modules/instruction-fetcher.md) | done (tests: step 1) |
| Static Branch Predictor | ✅ | [branch-predictor.md](modules/branch-predictor.md) | done |
| Instruction Buffer | 🟡 | [instruction-buffer.md](modules/instruction-buffer.md) | 2 |
| Register File | ✅ | [register-file.md](modules/register-file.md) | done |
| Decoder / Dispatcher | ⬜ | [decoder-dispatcher.md](modules/decoder-dispatcher.md) | 4, widened in 7 |
| Scoreboard (rename table) | ⬜ | [scoreboard.md](modules/scoreboard.md) | 4 |
| Reorder Buffer (ROB) | ⬜ | [reorder-buffer.md](modules/reorder-buffer.md) | 4 |
| Reservation stations | ⬜ | [reservation-stations.md](modules/reservation-stations.md) | 4 |
| Execution units (SIU0, SIU1, Branch, Control, FPU) | ⬜ | [execution-units.md](modules/execution-units.md) | 4, 5, 7, 8 |
| Load/Store Unit | ⬜ | [load-store-unit.md](modules/load-store-unit.md) | 6 |
| Memory system and Memory Mapper | ⬜ | [memory-system.md](modules/memory-system.md) | 3, 6 |

Status: ✅ implemented and tested · 🟡 implemented, needs rework · ⬜ planned

## Topics that span several modules

- **[Control flow](control-flow.md):** stalls, flushes, mispredicts and traps,
  and which unit does what for each.
- **[Decisions](decisions.md):** what is decided and why, and what is still
  open (with a recommended starting point for each).
- **[Verification](verification.md):** how to test, how to build test programs
  with `riscv-none-elf-gcc`, the commit trace, riscv-tests.
- **[FPGA](fpga.md):** the iCE40 UP5K resource budget, measured results, and
  options for running the core on hardware later.

## Keeping the docs current

- **Finished a module:** update the *Status* line on its page, the table above,
  and the checklist in the [project README](../README.md#status).
- **Changed a port or behavior:** update the module's page. If other modules
  depend on it (tags, CDB, flush, handshakes), update
  [conventions.md](conventions.md) too.
- **Made a design choice:** record it in [decisions.md](decisions.md) with the
  date, the reason, and what it changes.
