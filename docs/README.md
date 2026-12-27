# How the CPU works

A RISC-V (RV32I) CPU that runs instructions **out of order**: one that is ready can run
before an older one that is still waiting. They finish in program order, so programs
never notice.

It has two halves:

```mermaid
flowchart LR
    M[(Memory)] -- "1 instruction" --> IC[ICache]
    IC -- 2 instructions --> FE[FrontEnd<br/>fetches and predicts]
    FE -- "oldest instruction" --> BE[PrfBackEnd<br/>runs them]
    BE -- "pop, redirect" --> FE
    BE <-- "loads, stores" --> DC[DCache]
    DC <-- "1 word" --> M
```

## The life of an instruction

![CorePrfV1 running an array sum through fetch, rename, issue, execution, write-back and in-order retirement.](pipeline.svg)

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
| [Execution units](execution-units.md) | What a unit must do; the ALU, BRU, LSU and CSR unit; plans for traps and the MDU |
| [Adding a unit](adding-a-unit.md) | Step by step, with code to start from |
| [Memory](memory.md) | Memory ports, the caches, the Wishbone bus, the RAM, plans for the FPGA |
| [Devices](mmio.md) | Memory-mapped I/O: address map, rules for a device, and each device |
| [Development](development.md) | Coding rules, testing, sizes |

## Top level interfaces

The wrappers are all only connections: `CorePrfV1` and `CorePrfV2` in `src/core/cores/`, `FrontEndV1` and
`FrontEndV2` in `frontend/`, `PrfBackEnd` in `backend/`.

**`CorePrfV2`**: the whole CPU, with the [ICache](memory.md#icache) and the [DCache](memory.md#dcache) inside. Each cache has its
own [Wishbone](memory.md#wishbone-bus) port; the [arbiter](memory.md#arbiter) outside joins them.

| Signal | Dir | Meaning |
|---|---|---|
| `clk`, `rst` | in | Clock, and synchronous active-high reset. Fetch starts at `RESET_ADDRESS` in `cpu_pkg.sv`: `0x0090_0000`, in the flash |
| `ibus_CYC_O`, `ibus_STB_O`, `ibus_WE_O`, `ibus_ADR_O`, `ibus_SEL_O` | out | The ICache reads a line |
| `ibus_DAT_I`, `ibus_ACK_I`, `ibus_STALL_I` | in | The answers |
| `dbus_CYC_O`, `dbus_STB_O`, `dbus_WE_O`, `dbus_ADR_O`, `dbus_SEL_O`, `dbus_DAT_O` | out | The DCache reads a line or writes a store |
| `dbus_DAT_I`, `dbus_ACK_I`, `dbus_STALL_I` | in | The answers |
| `timer_interrupt`, `external_interrupt` | in | From the devices: 1 as long as they want to [interrupt](execution-units.md#interrupts) the program |

**`CorePrfV1`** has no cache. It reads 8-byte blocks itself: the memory must answer every `instructionAddress` one
cycle later on `fetchedInstruction`, except while `fetch_blocked` (its `mem_request`) is 1.

**Between the front end and `PrfBackEnd`**: the only signals the two halves share. Another
back end can replace `PrfBackEnd` if it uses the same ones.

| Signal | Direction | Meaning |
|---|---|---|
| `entry0`, `entry1` | front → back | The two oldest instructions ([`instruction_entry_t`](#shared-types)). `PrfBackEnd` uses only `entry0` |
| `count` [2:0] | front → back | How many are waiting, 0–2 in V2 or 0–4 in V1. `entry0` is valid from 1, `entry1` from 2 |
| `pop0`, `pop1` | back → front | Taken this cycle, gone in the next. Never more than `count`, never `pop1` without `pop0` |
| `redirect_valid` | back → front | Throw away everything fetched and restart. Wins over everything else |
| `redirect_pc` [31:0] | back → front | Where to restart |
| `fetch_blocked` | back → front | The back end uses the memory this cycle, so [fetch waits](frontend.md#giving-the-memory-to-the-back-end). Only in `CorePrfV1` |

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
