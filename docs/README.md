# How the CPU works

A RISC-V (RV32I) CPU that runs instructions **out of order**: one that is ready can run
before an older one that is still waiting. They finish in program order, so programs
never notice.

It has two halves:

```mermaid
flowchart LR
    M[(Memory)] -- 2 instructions --> FE[FrontEnd<br/>fetches and predicts]
    FE -- "oldest instruction" --> BE[PrfBackEnd<br/>runs them]
    BE -- "pop, redirect" --> FE
    BE <-- "loads, stores" --> M
```

## The life of an instruction

1. **Fetch:** the front end reads two instructions per cycle, guesses which branches jump,
   and puts them in a small buffer.
2. **Dispatch:** the back end takes the oldest one, gives its result a place to live (a
   physical register), and puts it in the issue queue and the reorder buffer.
3. **Issue:** once its inputs are ready, it leaves the issue queue and reads them.
4. **Execute:** a unit, such as the ALU, computes the result.
5. **Write-back:** the result is stored, and instructions waiting for it wake up.
6. **Commit:** once every older instruction has finished, it becomes permanent.

If the front end guessed wrong, the branch waits until it is the oldest instruction. Then
everything younger is thrown away and fetch restarts at the right address.

## Pages

| Page | What it covers |
|---|---|
| [Front end](frontend.md) | Fetcher, branch predictor, instruction buffer, and their interfaces |
| [Back end](backend.md) | How out of order works here, and the interface of every module |
| [Pipeline](pipeline.md) | What happens in each cycle, with examples |
| [Execution units](execution-units.md) | What a unit must do; the ALU, BRU and LSU; plans for the CSR unit and MDU |
| [Adding a unit](adding-a-unit.md) | Step by step, with code to start from |
| [Memory](memory.md) | Memory ports, the caches and the Wishbone bus, address map, plans for the FPGA |
| [Development](development.md) | Coding rules, testing, sizes |

## Top level interfaces

The wrappers are all only connections: `CorePrfV1` and `CorePrfV2` in `src/core/cores/`, `FrontEndV1` and
`FrontEndV2` in `frontend/`, `PrfBackEnd` in `backend/`.

**`CorePrfV2`**: the whole CPU. `CorePrfV1` is the same without `fetch_request` and `fetch_done`: its memory must
answer every `instructionAddress` one cycle later.

| Signal | Dir | Meaning |
|---|---|---|
| `clk`, `rst` | in | Clock, and synchronous active-high reset. Fetch starts at address 0 |
| `instructionAddress` [31:0] | out | 8-byte block to read |
| `fetch_request` | out | The memory takes `instructionAddress` at this clock edge |
| `fetchedInstruction` [63:0] | in | That block, with `fetch_done`. The lower address is in `[31:0]` |
| `fetch_done` | in | The answer, one or more cycles after the request. One request waits at a time |
| `fetch_blocked` | out | The LSU uses the memory this cycle, so the memory must ignore `instructionAddress` |
| `mem_address`, `write_enable`, `data_write`, `maskwren` | out | The LSU's request |
| `data_read`, `read_done`, `write_done` | in | The answer. See [memory](memory.md#ports) |

**Between the front end and `PrfBackEnd`**: the only signals the two halves share. Another
back end can replace `PrfBackEnd` if it uses the same ones.

| Signal | Direction | Meaning |
|---|---|---|
| `entry0`, `entry1` | front → back | The two oldest instructions ([`instruction_entry_t`](#shared-types)). `PrfBackEnd` uses only `entry0` |
| `count` [2:0] | front → back | How many are waiting, 0–4. `entry0` is valid from 1, `entry1` from 2 |
| `pop0`, `pop1` | back → front | Taken this cycle, gone in the next. Never more than `count`, never `pop1` without `pop0` |
| `redirect_valid` | back → front | Throw away everything fetched and restart. Wins over everything else |
| `redirect_pc` [31:0] | back → front | Where to restart |
| `fetch_blocked` | back → front | The back end uses the memory this cycle, so [fetch waits](frontend.md#giving-the-memory-to-the-back-end) |

## Shared types

In [`cpu_pkg.sv`](../src/core/cpu_pkg.sv):

| Type | Fields | Used for |
|---|---|---|
| `instruction_entry_t` | `instruction`, `address`, `pred_taken` | An instruction from the front end |
| `execution_units_e` | `NONE` 0, `ALU1` 1, `ALU2` 2, `MDU` 3, `BRU` 4, `CSR` 5, `LSU` 6 | Which unit runs it |
| `prf_issue_entry_t` | `unit`, `ps1`, `ready1`, `ps2`, `ready2`, `pd`, `rob_idx` | An instruction in the issue queue |
| `prf_rob_entry_t` | `rd`, `pd`, `old_pd`, `write` | An instruction in the ROB |
| `prf_exec_result_t` | `done`, `rob_idx`, `flush`, `pd`, `value` | A unit's result |

## Words used

| Word | Meaning |
|---|---|
| `x5`, `rd`, `rs1`, `rs2` | Architectural registers: the 32 the program sees |
| `p17`, `pd`, `ps1`, `ps2` | Physical registers: the 40 that really hold values |
| RAT | Table that says which physical register holds each architectural one |
| ROB, `rob_idx` | Reorder buffer: every instruction in flight, in program order. `rob_idx` is an instruction's place in it |
| Commit | Making an instruction's effect permanent, oldest first |
| Flush | Throwing away every instruction in flight |
