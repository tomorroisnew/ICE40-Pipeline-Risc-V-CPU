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
3. **[Roadmap](roadmap.md):** the README checklist in build order, phase by
   phase, with what the core can do after each phase.
4. The **module page** for the unit you're working on (below).

## Module pages

| Module | Status | Page | Roadmap phase |
|---|---|---|---|
| Instruction Fetcher | ✅ | [instruction-fetcher.md](modules/instruction-fetcher.md) | 1 (done) |
| Static Branch Predictor | ✅ | [branch-predictor.md](modules/branch-predictor.md) | 1 (done) |
| Instruction Buffer | 🟡 | [instruction-buffer.md](modules/instruction-buffer.md) | 1 |
| Register File | ✅ | [register-file.md](modules/register-file.md) | 2 (done) |
| Decoder / Dispatcher | ⬜ | [decoder-dispatcher.md](modules/decoder-dispatcher.md) | 2, widened in 5 |
| Scoreboard (rename table) | ⬜ | [scoreboard.md](modules/scoreboard.md) | 2 |
| Reorder Buffer (ROB) | ⬜ | [reorder-buffer.md](modules/reorder-buffer.md) | 2 |
| Reservation stations | ⬜ | [reservation-stations.md](modules/reservation-stations.md) | 2 |
| Execution units (SIU0, SIU1, Branch, Control, FPU) | ⬜ | [execution-units.md](modules/execution-units.md) | 2, 3, 5, 6 |
| Load/Store Unit | ⬜ | [load-store-unit.md](modules/load-store-unit.md) | 4 |
| Memory system and Memory Mapper | ⬜ | [memory-system.md](modules/memory-system.md) | 2, 4 |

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
