# CPU documentation

These pages are the design reference for the core: what each part does, how
the parts talk to each other, and the order to build them in. When the code and
these pages disagree, change one of them so they match again.

## Where to start

1. **[Overview](overview.md):** the big picture. Front end, back end, and the
   back ends planned.
2. **[Conventions](conventions.md):** the rules every module shares: files and
   names, the front-end/back-end boundary, handshakes and coding rules. Read
   this before writing a new module.
3. **[Roadmap](roadmap.md):** the README checklist in build order, phase by
   phase.
4. The back end you're building: **[one-width-prf](backend/one-width-prf/README.md)**.
   Its own conventions are in its README.
5. The page for the module you're working on (below).

## Layout

| Folder | What's in it |
|---|---|
| [`frontend/`](frontend/README.md) | Fetcher, branch predictor, instruction buffer. Shared by every back end; mostly finished. |
| [`shared/`](shared/decoder.md) | Parts any back end uses: [Decoder](shared/decoder.md), [functional units](shared/functional-units.md) (what each unit computes), [memory system](shared/memory-system.md) |
| [`backend/`](backend/README.md) | One folder per back end, each with its README, roadmap and module pages |

## Module pages

| Module | Status | Page |
|---|---|---|
| Instruction Fetcher | ✅ | [frontend/instruction-fetcher.md](frontend/instruction-fetcher.md) |
| Static Branch Predictor | ✅ | [frontend/branch-predictor.md](frontend/branch-predictor.md) |
| Instruction Buffer | ✅ | [frontend/instruction-buffer.md](frontend/instruction-buffer.md) |
| `FrontEnd` wrapper | ✅ | [frontend/README.md](frontend/README.md) |
| Decoder | 🟡 | [shared/decoder.md](shared/decoder.md) |
| Functional units (ALU, MDU, BRU, LSU, CSR) | ⬜ | [shared/functional-units.md](shared/functional-units.md) |
| Memory system and Memory Mapper | ⬜ | [shared/memory-system.md](shared/memory-system.md) |
| **one-width-prf:** dispatcher (`PrfDispatcher`, rename: RAT in block RAM with `spec_bit`, free list, busy table, committed copies, flush) | ✅ | [dispatcher.md](backend/one-width-prf/dispatcher.md) |
| **one-width-prf:** physical register file | ✅ | [physical-register-file.md](backend/one-width-prf/physical-register-file.md) |
| **one-width-prf:** reorder buffer (`PrfReorderBuffer`) | ✅ | [reorder-buffer.md](backend/one-width-prf/reorder-buffer.md) |
| **one-width-prf:** issue queue (`PrfIssueQueue`) | ✅ | [issue-queue.md](backend/one-width-prf/issue-queue.md) |
| **one-width-prf:** payload RAM (`PrfPayloadRam`) | ✅ | [payload-ram.md](backend/one-width-prf/payload-ram.md) |
| **one-width-prf:** execute register (`PrfExecuteRegister`) | ✅ | [execute-register.md](backend/one-width-prf/execute-register.md) |
| **one-width-prf:** execution units (ALU, BRU, LSU, CSR unit, MDU, immediate generator) | ⬜ | [execution-units/](backend/one-width-prf/execution-units/README.md) |
| **one-width-prf:** result bus (`PrfResultBus`, write-back) | ✅ | [result-bus.md](backend/one-width-prf/result-bus.md) |
| **one-width-prf:** recovery | 🟡 | [recovery.md](backend/one-width-prf/recovery.md) |
| **two-width-ooo:** Register File (architectural) | ✅ | [register-file.md](backend/two-width-ooo/register-file.md) |

Status: ✅ implemented and tested · 🟡 partly implemented, or needs rework · ⬜ planned.
The future back ends' pages are listed in their READMEs:
[two-width-ooo](backend/two-width-ooo/README.md), [in-order](backend/in-order/README.md).

## Topics that span several modules

- **[Control flow](control-flow.md):** stalls, flushes, mispredicts and traps.
- **[Verification](verification.md):** how to test, how to build test programs
  with `riscv-none-elf-gcc`, the commit trace, riscv-tests.
- **[FPGA](fpga.md):** the iCE40 UP5K, measured results, and memory on it.

## Keeping the docs current

- **Finished a module:** update the *Status* line on its page, the table above,
  and the checklist in the [project README](../README.md#status).
- **Changed a port or behavior:** update the module's page. If other modules
  depend on it, update the conventions too: [project-wide](conventions.md) for
  the boundary, the back end's own pages otherwise.
- **Made a design choice:** write it, with the reason, on the page of the part
  it affects, so the choice and its reason stay together.
