# Back end: two-width-ooo

**Status:** future · **Module prefix:** `Ooo2` · **Top level:** `CoreOoo2`

A 2-wide out-of-order back end in the classic Tomasulo style: values are copied
into reservation stations and held in the reorder buffer until commit, and a
Common Data Bus broadcasts `{tag, value}` to everyone waiting. It was the
project's first plan; it doesn't fit the iCE40 UP5K, so it is planned for later, in simulation or on
a larger FPGA ([FPGA](../../fpga.md#options-for-hardware)).

Compared with [one-width-prf](../one-width-prf/README.md), it dispatches two
instructions per cycle and keeps values in flip-flops (ROB and reservation
stations) instead of one physical register file.

## Block diagram

```mermaid
flowchart TB
    classDef planned fill:#eeeeee,stroke:#888,stroke-dasharray:4 3,color:#000

    FE([Front end]):::planned
    DEC[Decoder + Dispatcher<br/>2 per cycle]:::planned
    RF[Register File<br/>4 read, 1 write]:::planned
    RAT[RAT<br/>register → tag]:::planned
    ROB[Reorder Buffer<br/>holds values]:::planned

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
    CU[Control Unit<br/>CSR]:::planned
    CDB{{Common Data Bus}}:::planned

    FE -- instructions --> DEC
    DEC -. pops .-> FE
    DEC <-->|operands| RF
    DEC <-->|rename| RAT
    DEC -- allocate --> ROB
    DEC --> RS0 & RS1 & RSB & RSL & RSC
    RS0 --> SIU0
    RS1 --> SIU1
    RSB --> BU
    RSL --> LSU
    RSC --> CU
    SIU0 & SIU1 & BU & LSU & CU --> CDB
    CDB -. wake up .-> RS
    CDB -- results --> ROB
    ROB -- commit --> RF
    ROB -. redirect .-> FE
```

## Pages

| Page | What it covers |
|---|---|
| [conventions.md](conventions.md) | Parameters, tags, operand / micro-op / CDB formats, flush |
| [roadmap.md](roadmap.md) | Build order for this back end |
| [dispatcher.md](dispatcher.md) | Finding operands, allocating, dispatching up to 2 per cycle |
| [register-alias-table.md](register-alias-table.md) | Register → tag table |
| [register-file.md](register-file.md) | Architectural registers, written at commit (already built) |
| [reorder-buffer.md](reorder-buffer.md) | In-flight instructions and their values; commit |
| [reservation-stations.md](reservation-stations.md) | Waiting for operands; wake-up and select |
| [execution-units.md](execution-units.md) | Which units exist and how they share the CDB |
| [load-store-unit.md](load-store-unit.md) | In-order load/store queue |

Also uses the shared [Decoder](../../shared/decoder.md),
[functional units](../../shared/functional-units.md) and
[memory system](../../shared/memory-system.md).

## Budget

Rough estimates (±50%) for a small configuration (8-entry ROB, 2–4 entries per
reservation station, 2 CDB ports):

| Block | LUT4 estimate |
|---|---:|
| Front end (measured) | 1,550 |
| Decoder, Dispatcher + RAT | 400 – 800 |
| ROB (8 entries, with operand lookup) | 600 – 1,200 |
| Reservation stations (all) | 1,000 – 2,000 |
| SIU0 + SIU1 (mul via DSP, iterative div) | 600 – 1,000 |
| Branch Unit + LSU + Control Unit/CSRs | 700 – 1,500 |
| **Total without FPU** | **~4,850 – 8,050** (the UP5K has 5,280) |
| FPU (single precision, add/mul only) | 2,000 – 4,000+ |

Without the FPU it is **at or over the UP5K's limit**; with it, it doesn't
fit ([FPGA](../../fpga.md#budgets)).
