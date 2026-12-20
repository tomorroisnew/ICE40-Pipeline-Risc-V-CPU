# Front end

Fetches instructions, guesses where branches go, and hands instructions over in program
order. It knows nothing about the back end.

```mermaid
flowchart LR
    M[(Memory)] -- 64 bits --> F
    subgraph FrontEnd
        F[InstructionFetcher] -- 2 instructions --> B[InstructionBuffer<br/>4 entries]
        P[BranchPredictor] --- F
        B -- stall --> F
    end
    BE -- fetch_blocked --> F
    B -- "entry0, entry1, count" --> BE[Back end]
    BE -- "pop0, pop1, redirect" --> B
```

`FrontEnd` only connects these modules, plus one OR (below). Its ports are the
[top level interface](README.md#top-level-interfaces).

## Giving the memory to the back end

Fetch and the back end share one memory. While `fetch_blocked` is 1, the memory belongs to the back
end, for as many cycles as it needs.

- **Fetch waits** as if the buffer were full: `FrontEnd` gives the fetcher `stall || fetch_blocked`. It keeps
  the block that just arrived and asks for the same address again, so nothing is lost or fetched twice.
- **It costs one fetch per blocked cycle.** The back end keeps running from the buffer, and a fetch brings
  two instructions, so short blocks usually cost nothing.
- **The address and `fetch_blocked` go together.** The memory's answer comes a cycle later, when fetch may
  already have the address port again.
- **Several users need an arbiter.** It picks one, sends its address to the memory, and drives
  `fetch_blocked` with the OR of their requests.
- **It must not depend on `stall` or `instructionAddress`**, or there could be a combinational loop.

The [LSU](execution-units.md#lsu) drives it, for one cycle per load or store.

## InstructionFetcher

Asks for 8 bytes per cycle. The data comes back one cycle later, so it remembers which
address it belongs to.

- **Two instructions per cycle**, or one after jumping into the middle of an 8-byte block.
- **A branch predicted taken** changes the address right away. The block already on its way
  is dropped, which costs one cycle.
- **When the buffer is full or the memory is taken** (`stall`), it waits and keeps the block that just
  arrived.
- **A redirect** wins over everything. The next instruction arrives in the buffer 3 cycles
  later.

| Signal | Dir | Meaning |
|---|---|---|
| `instructionAddress` [31:0] | out | 8-byte block to read |
| `fetchedInstruction` [63:0] | in | The block asked for one cycle ago |
| `stall` | in | Wait: the buffer has no room for two, or `fetch_blocked` |
| `redirect_valid`, `redirect_pc` [31:0] | in | Restart here |
| `instructionA`, `instructionB` | out | Up to two `instruction_entry_t`, A older than B |
| `instructionA_valid`, `instructionB_valid` | out | Which are real. B is never valid without A |

## BranchPredictor

Guesses that backward branches are taken (they are usually loops) and forward ones are
not. Combinational, and used only inside the fetcher. `jal` and `jalr` aren't predicted yet.

The guess travels with the instruction as `pred_taken`. The back end checks that bit and
never repeats the rule, so the predictor can be replaced without changing anything else.

| Signal | Dir | Meaning |
|---|---|---|
| `instruction_low`, `instruction_high` [31:0] | in | The two instructions of the block |
| `delayed_pc` [31:0], `delayed_pc2` | in | The block's address, and whether only the upper one is wanted |
| `take_branch`, `target` [31:0] | out | A branch is predicted taken, and where it goes |
| `instrBSkipped` | out | The first one is that branch, so drop the second |

## InstructionBuffer

A 4-entry queue, so fetch can continue while the back end is busy, and the other way round.

| Signal | Dir | Meaning |
|---|---|---|
| `instructionA`, `instructionB` | in | From the fetcher, A older than B |
| `instructionA_valid`, `instructionB_valid` | in | Which are real |
| `stall` | out | Fewer than two free places after this cycle's pops |
| `entry0`, `entry1`, `count` [2:0] | out | The two oldest entries, and how many are waiting |
| `pop0`, `pop1` | in | The back end took them this cycle |
| `flush` | in | Empty the queue (connected to `redirect_valid`) |

`stall` must not depend on the fetcher's `_valid` signals: those depend on `stall`, so that
would be a loop.
