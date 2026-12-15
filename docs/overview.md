# Overview

- **ISA:** RV32I first, then M (multiply/divide) and Zicsr (CSRs). F (floating
  point) is deferred until the integer core works.
- **Style:** 2-wide superscalar with a **scaled-down out-of-order back end**
  (Tomasulo-style reservation stations and a reorder buffer). It fetches and
  decodes up to two instructions per cycle, executes them out of order, and
  commits them in program order.
- **Development target: simulation.** The out-of-order design doesn't fit the
  iCE40 UP5K, so it is built and verified in simulation first
  ([decision D1](decisions.md#d1-out-of-order-back-end-simulation-first)).
  All RTL in `src/core` stays synthesizable, so it can move to an FPGA later
  ([FPGA notes](fpga.md)).

## Block diagram

Green boxes exist; grey dashed boxes are planned. Dotted arrows are control
signals (stall, pop, wake-up, redirect).

```mermaid
flowchart TB
    classDef done fill:#d4f7d4,stroke:#2e7d32,color:#000
    classDef planned fill:#eeeeee,stroke:#888,stroke-dasharray:4 3,color:#000

    IMEM[(Instruction memory<br/>64-bit read, 1 cycle)]:::planned
    IF[Instruction Fetcher<br/>+ Static Branch Predictor]:::done
    IB[Instruction Buffer<br/>4 entries]:::done
    DEC[Decoder / Dispatcher<br/>2 per cycle]:::planned
    RF[Register File<br/>4 read, 1 write]:::done
    RAT[Scoreboard<br/>register status table]:::planned
    ROB[Reorder Buffer]:::planned

    subgraph RS[Reservation stations]
        RS0[SIU0 RS]:::planned
        RS1[SIU1 RS]:::planned
        RSB[Branch RS]:::planned
        RSL[LSU queue]:::planned
        RSC[Control RS]:::planned
    end

    SIU0[SIU0<br/>ALU]:::planned
    SIU1[SIU1<br/>ALU + mul/div]:::planned
    BU[Branch Unit]:::planned
    LSU[Load/Store Unit]:::planned
    CU[Control Unit<br/>CSR / system]:::planned
    MAP[Memory Mapper<br/>RAM / MMIO]:::planned
    DMEM[(Data memory)]:::planned
    CDB{{Common Data Bus}}:::planned

    REDIR([Redirect fetcher +<br/>flush buffer, RS, Scoreboard]):::planned

    IMEM <-->|pc / 2 instrs| IF
    IF -- A/B + valid --> IB
    IB -. stall .-> IF
    IB -- entry0/1 --> DEC
    DEC -. pop0/pop1 .-> IB
    DEC <-->|read 4 operands| RF
    DEC <-->|rename| RAT
    DEC -- allocate --> ROB
    DEC --> RS0 & RS1 & RSB & RSL & RSC
    RS0 --> SIU0
    RS1 --> SIU1
    RSB --> BU
    RSL --> LSU
    RSC --> CU
    LSU <--> MAP
    MAP <--> DMEM
    SIU0 & SIU1 & BU & LSU & CU --> CDB
    CDB -. wake up .-> RS
    CDB -- results --> ROB
    ROB -- commit --> RF
    ROB -. mispredict / trap .-> REDIR
```

## Pipeline stages

| Stage | Unit(s) | What happens |
|---|---|---|
| **IF1** | [Fetcher](modules/instruction-fetcher.md) | `pc` goes to the instruction memory as an 8-byte aligned address. |
| **IF2** | [Fetcher](modules/instruction-fetcher.md) + [Branch Predictor](modules/branch-predictor.md) | The 64-bit block arrives. Valid slots are picked, backward branches are predicted taken, and up to 2 instructions go to the buffer. |
| **IB** | [Instruction Buffer](modules/instruction-buffer.md) | A queue that separates fetch from decode. It raises `stall` when it can't take another pair. |
| **Dispatch** | [Decoder/Dispatcher](modules/decoder-dispatcher.md), [Register File](modules/register-file.md), [Scoreboard](modules/scoreboard.md), [ROB](modules/reorder-buffer.md) | Instructions are decoded and given a ROB entry (their *tag*). Each source operand becomes a value, or the tag of the instruction that will produce it. The instruction goes into its unit's reservation station. |
| **Issue** | [Reservation stations](modules/reservation-stations.md) | An entry whose operands are all ready goes to its unit, oldest first. |
| **Execute** | [Execution units](modules/execution-units.md), [LSU](modules/load-store-unit.md) | Most operations take 1 cycle; loads, multiply and divide take longer. |
| **Write-back** | Common Data Bus | The result is broadcast with its tag. Waiting reservation-station entries capture it, and the ROB marks the instruction done. |
| **Commit** | [ROB](modules/reorder-buffer.md) | The oldest finished instruction retires: it writes the register file, lets a store write memory, or takes a trap or mispredict ([control flow](control-flow.md)). |

## Front end and back end

The core is two halves with a fixed contract between them
([conventions](conventions.md#front-end-and-back-end)):

- **Front end** (`FrontEnd`): fetcher, branch predictor and instruction
  buffer. It produces a stream of instructions, each with its prediction, and
  restarts when told to.
- **Back end** (`BackEndOoO`): everything else, the Register File included.
  It takes instructions from the buffer, executes them, and sends a redirect
  when fetch went the wrong way.

The front end has no out-of-order logic, so a simple in-order back end could
replace this one behind the same front end
([D8](decisions.md#d8-separate-front-end-and-back-end)).

## In order, out of order, in order

Instructions **enter** in program order (fetch → dispatch), **execute** in any
order (issue → write-back), and **retire** in program order (commit).

Nothing becomes permanent before commit: registers are written and stores reach
memory only then. So an instruction on a wrong path, or after one that faults,
can be thrown away without a trace. This is what makes exceptions *precise*.

Example:

```asm
lw   x1, 0(x10)     # 1: load, takes a few cycles
add  x2, x1, x1     # 2: needs x1, so it waits for 1's result on the CDB
addi x4, x0, 5      # 3: independent
```

- All three are dispatched in order and get ROB tags 1, 2, 3.
- Instruction 2's reservation-station entry holds *tag 1* instead of a value
  for `x1`. It wakes up when tag 1 appears on the Common Data Bus.
- Instruction 3 has its operands right away, so it **executes before 2**, and
  possibly before 1.
- Commit is still 1, then 2, then 3. If 1 faults, 2 and 3 are flushed, and `x2`
  and `x4` are never changed.

## Glossary

| Term | Meaning here |
|---|---|
| **Tag** | An in-flight instruction's ROB index. It names the result that instruction will produce. See [conventions](conventions.md#tags-and-age). |
| **ROB** (reorder buffer) | A queue of in-flight instructions in program order. Results wait there until commit. |
| **RS** (reservation station) | A small buffer in front of a unit, where instructions wait for their operands. |
| **CDB** (Common Data Bus) | The bus on which units broadcast `{tag, value}` results. |
| **Scoreboard** | In this project: the table that says, for each register, whether it is waiting for a result and which tag will produce it (a *register alias table*). Not the CDC 6600 scoreboard. |
| **Dispatch** | Moving an instruction from the buffer into the ROB and a reservation station. |
| **Issue** | Sending a ready instruction from a reservation station to its unit. |
| **Commit** (retire) | Making an instruction's effect permanent, in program order. |
| **Redirect** | Restarting fetch at a new PC after a mispredict or trap. |
| **Flush** | Throwing away every in-flight instruction. |
| **Wrong path** | Instructions fetched after a mispredicted branch. They must never commit. |
| **Bubble** | A cycle in which a stage has no valid instruction. |
