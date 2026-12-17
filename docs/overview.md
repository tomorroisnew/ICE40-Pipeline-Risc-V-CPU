# Overview

- **ISA:** RV32I first, then M (multiply/divide) and Zicsr (CSRs). F (floating
  point) is deferred until the integer core works.
- **Structure:** a shared **front end** that fetches up to two instructions
  per cycle and predicts branches, and a **back end** that executes them.
  There are several back ends, each in its own folder
  ([back ends](backend/README.md)):
  - **[one-width-prf](backend/one-width-prf/README.md)** (first to build):
    out of order, 1-wide, physical register file, aimed at the iCE40 UP5K;
  - [two-width-ooo](backend/two-width-ooo/README.md) (future): out of order,
    2-wide, Tomasulo style;
  - [in-order](backend/in-order/README.md) (future): a classic pipeline.
- **Development:** simulation first, with all RTL in `src/core` kept
  synthesizable so it can go onto an FPGA ([FPGA notes](fpga.md)).

## Block diagram

Green boxes exist; grey dashed boxes are planned. Dotted arrows are control
signals. What's inside the back end depends on which back end is used; each
one draws its own diagram.

```mermaid
flowchart TB
    classDef done fill:#d4f7d4,stroke:#2e7d32,color:#000
    classDef planned fill:#eeeeee,stroke:#888,stroke-dasharray:4 3,color:#000
    classDef box fill:#e3f2fd,stroke:#1565c0,color:#000

    IMEM[(Instruction memory<br/>64-bit read, 1 cycle)]:::planned

    subgraph FE[Front end]
        IF[Instruction Fetcher<br/>+ Static Branch Predictor]:::done
        IB[Instruction Buffer<br/>4 entries]:::done
    end

    BE[[Back end<br/>implementation-specific]]:::box
    MAP[Memory Mapper<br/>RAM / MMIO]:::planned
    DMEM[(Data memory)]:::planned

    IMEM <-->|pc / 2 instructions| IF
    IF -- 2 instructions + predictions --> IB
    IB -. stall .-> IF
    IB -- "entry0/1: instruction, pc, prediction" --> BE
    BE -. pop0 / pop1 .-> IB
    BE -. "redirect (pc)" .-> FE
    BE <-->|loads / stores| MAP
    MAP <--> DMEM
```

## Pipeline stages

The front end's stages are the same for every back end:

| Stage | Unit(s) | What happens |
|---|---|---|
| **IF1** | [Fetcher](frontend/instruction-fetcher.md) | `pc` goes to the instruction memory as an 8-byte aligned address. |
| **IF2** | [Fetcher](frontend/instruction-fetcher.md) + [Branch Predictor](frontend/branch-predictor.md) | The 64-bit block arrives. Valid slots are picked, backward branches are predicted taken, and up to 2 instructions go to the buffer, each with its prediction. |
| **IB** | [Instruction Buffer](frontend/instruction-buffer.md) | A queue that separates fetch from the back end. It raises `stall` when it can't take another pair. |
| **Back end** | One of the [back ends](backend/README.md) | Decodes, executes and retires. The [one-width-prf pipeline](backend/one-width-prf/README.md#pipeline) is rename → issue → execute → write-back → commit ([one instruction, cycle by cycle](backend/one-width-prf/README.md#one-instruction-cycle-by-cycle)). |

## Front end and back end

The two halves have a fixed contract between them
([conventions](conventions.md#front-end-and-back-end)):

- **Front end** (`FrontEnd`, [pages](frontend/README.md)): fetcher, branch
  predictor and instruction buffer. It produces a stream of instructions, each
  with its prediction, and restarts when told to.
- **Back end:** everything else. It takes instructions from the buffer,
  executes them, and sends a redirect when fetch went the wrong way.
- **Shared parts** any back end can use: the [Decoder](shared/decoder.md),
  what each [functional unit](shared/functional-units.md) computes, and the
  [memory system](shared/memory-system.md). Registers are not shared: each
  back end keeps them its own way.

## Precise exceptions

Whatever the back end, the result must look as if instructions ran one at a
time in program order. An out-of-order back end gets there by letting
instructions **enter** in order, **execute** in any order, and **retire** in
order: nothing becomes permanent before retirement, so an instruction on a
wrong path, or after one that faults, can be thrown away without a trace.
Each back end's README shows how it does this.

## Glossary

General terms. Each back end's pages define their own structures (ROB, RAT,
issue queue, ...).

| Term | Meaning here |
|---|---|
| **Front end / back end** | Fetch and prediction / everything after the buffer |
| **Prediction** | `pred_taken` (later also `pred_next_pc`): what the front end assumed about the instruction's next PC. Travels with it in its `instruction_entry_t`. |
| **Dispatch** | Moving an instruction from the buffer into the back end |
| **Issue** | Sending an instruction with its operands to a unit |
| **Commit** (retire) | Making an instruction's effect permanent, in program order |
| **Redirect** | Restarting fetch at a new PC after a mispredict or trap |
| **Flush** | Throwing away every in-flight instruction |
| **Wrong path** | Instructions fetched after a mispredicted branch. They must never commit. |
| **Precise exception** | A trap where every older instruction has finished and no younger one has changed anything |
| **Bubble** | A cycle in which a stage has no valid instruction |
