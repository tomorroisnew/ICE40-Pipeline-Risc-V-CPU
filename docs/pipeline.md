# Pipeline

Each stage works for one cycle and stores its result at the clock edge that ends it. The next
stage starts from there.

## One instruction

`addi x1, x0, 5`, with nothing in the way:

| Cycle | Stage | What happens |
|---|---|---|
| 1 | Fetch 1 | The address goes to memory |
| 2 | Fetch 2 | The instruction arrives and goes into the instruction buffer |
| 3 | Rename | It is decoded, and its rows of the RAT are read |
| 4 | Dispatch | `x1` gets a new register, p39. The instruction goes into the issue queue, ROB and payload RAM |
| 5 | Issue | It is the oldest one that is ready, so it leaves the queue and reads its inputs |
| 6 | Execute | The ALU computes 5. Write-back accepts it |
| 7 | Write-back | 5 is written to p39, and instructions waiting for p39 wake up |
| 8 | Commit | It is the oldest and finished, so it becomes permanent |

## Several instructions

R = rename, D = dispatch, I = issue, E = execute, W = write-back, C = commit, `·` = waiting. Taken from a
simulation of `CorePrfV1`.

| Instruction | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `addi x1, x0, 5` | R | D | I | E | **W** | C | | | | | | |
| `addi x2, x1, 1` | | R | D | · | · | **I** | E | **W** | C | | | |
| `addi x3, x0, 32` | | | R | D | I | E | W | · | · | C | | |
| `add x7, x2, x2` | | | | R | D | · | · | · | **I** | E | W | C |

- **Needing a result costs 3 cycles.** `x1` is written at the end of cycle 7, so the second
  instruction can read it in cycle 8.
- **The third overtakes the second**, because it needs nothing from it.
- **It still commits after it**, in program order.

Without dependencies, one instruction commits every cycle.

## Why an instruction waits

| Where | What for |
|---|---|
| Dispatch | The issue queue or ROB is full, or no physical register is free. Rename and the instruction buffer wait behind it |
| Issue queue | An input isn't written yet, its unit is busy, or an older one goes first. A CSR instruction: it isn't the oldest yet |
| Unit | Another unit's result goes first. In the LSU: it isn't the oldest yet |
| ROB | Older instructions haven't committed |

## Loads and stores

The [LSU](execution-units.md#lsu) starts one only when it is the oldest. Counted from that cycle:

| Cycle | Load | Store |
|---|---|---|
| 1 | Its row is read | Its row is read |
| 2 | The address goes to memory | It writes memory |
| 3 | The data arrives, and is saved in `held` | It is finished |
| 4 | It is finished | Write-back |
| 5 | Write-back | Commit |
| 6 | Commit | |

The next one becomes the oldest only after that, so they never overlap. Fetch loses the memory in cycle 2.

That is `CorePrfV1`. In `CorePrfV2` the [DCache](memory.md#dcache) answers: a load that hits takes the same 6 cycles, a
load that misses 13, and a store 7, because it waits for the bus's `ACK`.

## When two units finish together

The ALU has a result in cycle 6, but so does the LSU, which goes first:

| Cycle | What happens |
|---|---|
| 6 | The LSU's result is accepted. The ALU sees `taken` = 0, keeps its result, and says it isn't ready |
| 7 | The LSU's result is written. The ALU's is accepted, so the ALU is ready again |
| 8 | The ALU's result is written |

## A wrong guess

| Cycle | What happens |
|---|---|
| 6 | The BRU sees the guess was wrong and saves the right address |
| 7 | Write-back marks the branch in the ROB |
| 8 | The branch commits. Everything younger is thrown away and fetch gets the right address |
| 11 | The right instruction is renamed |

With a right guess that would have been cycle 4, so a wrong one costs at least 7 cycles.
