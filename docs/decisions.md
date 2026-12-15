# Decisions

Design choices, with the reason for each. **Decided** ones are the plan. **Open**
ones have a recommended starting point: follow it unless you have a reason not
to, and record what you chose here when you do.

| ID | Decision | Status |
|---|---|---|
| [D1](#d1-out-of-order-back-end-simulation-first) | Out-of-order back end, simulation first | Decided |
| [D2](#d2-dispatch-width) | Dispatch width | Open: start 1-wide |
| [D3](#d3-commit-width) | Commit width | Open: start at 1 per cycle |
| [D4](#d4-instruction-buffer-rework) | Instruction Buffer rework | Open: in-order pops now, the rest later |
| [D5](#d5-where-to-recover-from-mispredicts) | Where to recover from mispredicts | Open: at commit |
| [D6](#d6-predict-jal-in-fetch) | Predict `jal` in fetch | Open: later |
| [D7](#d7-simulation-memory-layout) | Simulation memory layout | Open: one RAM for code and data |
| [D8](#d8-separate-front-end-and-back-end) | Separate front end and back end | Decided |

## D1. Out-of-order back end, simulation first

**Decided 2026-12-16.**

The back end is Tomasulo-style: reservation stations, a Common Data Bus, a
rename table (the [Scoreboard](modules/scoreboard.md)) and a
[reorder buffer](modules/reorder-buffer.md). "Scaled down" means no FPU at
first, small structures (8-entry ROB, 2–4 entries per reservation station),
1–2 CDB ports and 1 commit per cycle to start.

- **Why:** the goal is to learn the concepts large cores use: renaming,
  out-of-order execution, precise exceptions, recovery. An in-order 2-wide
  core would fit the UP5K, but it teaches fewer of them.
- **Consequences:**
  - The UP5K budget ([FPGA](fpga.md)) doesn't constrain development. It
    matters again only for a later FPGA bring-up.
  - Structure sizes are [parameters](conventions.md#parameters), so the same
    RTL can be built small for an FPGA or larger in simulation.
  - `src/core` stays synthesizable ([coding rules](conventions.md#coding-rules)).
- **Rejected:** in-order 2-wide with a classic scoreboard. It fits the UP5K
  and runs faster there, but skips the ROB and renaming.

## D2. Dispatch width

**Recommended:** dispatch **1 instruction per cycle** first, to bring up the
out-of-order machinery with the fewest special cases. Widen to 2 in
[roadmap step 7](roadmap.md#step-7-two-wide-dispatch).

2-wide adds: a dependency check between the two instructions of a pair, two
ROB allocations and Scoreboard updates per cycle, and the "entry 1 can't go"
case ([Dispatcher](modules/decoder-dispatcher.md#how-it-works)).

## D3. Commit width

**Recommended:** **1 commit per cycle**, which the current
[Register File](modules/register-file.md) supports.

Committing 2 per cycle needs a second write port (a *live value table*), and
the commit logic must handle two heads, e.g. "the first one traps, so the
second must not commit". Worth doing only once 2-wide dispatch works and a
benchmark shows commit is the bottleneck.

## D4. Instruction Buffer rework

**Recommended:**
- **Now, before the dispatcher** ([step 2](roadmap.md#step-2-front-end-ready-for-a-back-end)):
  in-order pops only (none, `pop0`, `pop0 + pop1`).
- **Later:** the circular buffer and a registered `stall`. They mainly matter
  for area and timing on an FPGA ([details](modules/instruction-buffer.md#rework)).

## D5. Where to recover from mispredicts

**Recommended:** **at commit.** When the mispredicted branch is the oldest
instruction, "flush everything" is exactly right, so no extra state is needed.

Recovering **at execute** (as soon as the Branch Unit knows) shortens the
penalty, but needs a snapshot of the Scoreboard for every branch in flight,
and every structure must flush only the entries younger than the branch.
That's a good later exercise once everything works.

## D6. Predict `jal` in fetch

**Recommended:** **later**, after branches work end to end. `jal`'s target is
`pc + imm`, known at fetch, so predicting it is cheap: the predictor already
decodes branches. It removes a full redirect at commit from every call and
unconditional jump. `jalr` (returns) would need a return-address stack.

## D7. Simulation memory layout

**Recommended:** **one RAM for code and data** at `0x0000_0000`, with a
64-bit fetch port and a 32-bit data port, plus a small MMIO region at
`0x1000_0000` ([memory map](modules/memory-system.md#memory-map)).

- **Why:** GCC and riscv-tests produce one image where data follows code. With
  one RAM, the testbench loads it as is. Separate instruction and data RAMs
  need a linker script that places data at another address, and a loader for
  each memory.
- **Replaces:** the earlier plan of instruction memory at `0x0000_0000` and
  data RAM at `0x1000_0000`. That split still makes sense on the UP5K, where
  memory ports are limited ([FPGA](fpga.md#memory-on-the-up5k)).

## D8. Separate front end and back end

**Decided 2026-12-16.**

The core is built as a `FrontEnd` and a `BackEndOoO` joined by a fixed
[boundary contract](conventions.md#front-end-and-back-end), with the Register
File inside the back end and the decoder as a module any back end can use.

- **Why:** to keep the option of a simple in-order back end later, behind the
  same front end. Same front end, same tests, two back ends: a direct
  measurement of what out-of-order execution gains.
- **Consequences:**
  - The front end reports its prediction with every instruction
    (`pred_taken`, `pred_next_pc`). Until now the back end would have had to
    repeat the "backward branch = taken" rule, tying every back end to one
    predictor ([Instruction Buffer rework](modules/instruction-buffer.md#rework)).
  - Top-level modules are named per back end: `CoreOoO` now, `CoreInOrder`
    possibly later.
- **Checked:** the existing front end has no out-of-order-specific logic. It
  needs only pops, a redirect and a memory port, which any back end provides.
