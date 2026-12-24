# Front end

Fetches instructions, guesses where branches go, and hands instructions over in program
order. It knows nothing about the back end.

```mermaid
flowchart LR
    M[(Memory)] -- 64 bits --> F
    subgraph FrontEnd
        F[InstructionFetcher] -- 2 instructions --> B[Instruction buffer<br/>V1 holds 4, V2 holds 2]
        P[BranchPredictor] --- F
        B -- stall --> F
    end
    BE -- fetch_blocked --> F
    B -- "entry0, entry1, count" --> BE[Back end]
    BE -- "pop0, pop1, redirect" --> B
```

`FrontEndV1` and `FrontEndV2` only connect these modules, plus one OR (below). Their ports are the
[top level interface](README.md#top-level-interfaces).

## Giving the memory to the back end

This is for a core without caches (`CorePrfV1`). In `CorePrfV2` fetch has the ICache to itself, so its front end's
`fetch_blocked` is always 0.

Without caches, fetch and the back end share one memory. While `fetch_blocked` is 1, the memory belongs to the back
end, for as many cycles as it needs.

- **Fetch waits** as if the buffer were full: the front end gives the fetcher `stall || fetch_blocked`. It keeps
  a block that arrives and sends no `fetch_request`, so nothing is lost or fetched twice.
- **It costs one fetch per blocked cycle.** The back end keeps running from the buffer, and a fetch brings
  two instructions, so short blocks usually cost nothing.
- **The address and `fetch_blocked` go together.** While it is 1, `fetch_request` is 0. The memory's answer
  comes a cycle later, when fetch may already have the address port again.
- **Several users need an arbiter.** It picks one, sends its address to the memory, and drives
  `fetch_blocked` with the OR of their requests.
- **It must not depend on `stall` or `instructionAddress`**, or there could be a combinational loop.

The [LSU](execution-units.md#lsu) drives it, for one cycle per load or store.

## InstructionFetcher

`InstructionFetcherV2` (in `FrontEndV2`) asks for 8 bytes at a time, and waits for each answer:
from a cache, it can take one cycle or many. It remembers which address the waited-for block
belongs to. `InstructionFetcherV1` (in `FrontEndV1`) has no `fetch_request` and `read_done`: it
asks every cycle and expects each block one cycle later.

- **One request waits at a time.** `fetch_request` goes out when nothing is waiting, or in the cycle
  the answer (`read_done`) arrives. With one-cycle answers that is still a block per cycle.
- **Two instructions per cycle**, or one after jumping into the middle of an 8-byte block.
- **A branch predicted taken** changes the address right away. The block already on its way
  is dropped, which costs one cycle.
- **When the buffer is full or the memory is taken** (`stall`), it sends no request, and keeps a block
  that arrives until it can hand it over.
- **A redirect** wins over everything. The next instruction arrives in the buffer 3 cycles
  later with one-cycle answers. A request still waiting is answered anyway, and that block is
  dropped, like the one after a branch predicted taken (`fetch_buf_valid`).

| Signal | Dir | Meaning |
|---|---|---|
| `instructionAddress` [31:0] | out | 8-byte block to read |
| `fetch_request` | out | Take `instructionAddress` at this clock edge. Only when nothing is waiting, or `read_done` is 1 |
| `fetchedInstruction` [63:0] | in | The block asked for, valid with `read_done` |
| `read_done` | in | The answer to the waiting request, one or more cycles after it |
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

`FrontEndV2` uses `InstructionBufferV2`, two registers holding one fetch pair. Dispatch takes
the older instruction first. The younger one moves to the first slot. When dispatch takes
that last instruction, the next pair can replace both slots on the same edge. The fetcher
holds an early answer until then.

This keeps up with one dispatch per cycle on cache hits. A miss can leave dispatch waiting
sooner because fewer instructions are queued. `FrontEndV1` uses the original four-entry
`InstructionBuffer`, which can accept another pair with two instructions still queued.

| Signal | Dir | Meaning |
|---|---|---|
| `instructionA`, `instructionB` | in | From the fetcher, A older than B |
| `instructionA_valid`, `instructionB_valid` | in | B requires A. Both stay low during a stall |
| `stall` | out | Fewer than two free places after this cycle's pops |
| `entry0`, `entry1`, `count` [2:0] | out | Oldest first. Count is 0–2 in V2 and 0–4 in V1 |
| `pop0`, `pop1` | in | Take valid entries in order. `pop1` requires `pop0` |
| `clk`, `rst`, `flush` | in | Reset or redirect empties the queue on the rising edge, discarding any incoming pair |

`stall` must not depend on the fetcher's `_valid` signals: those depend on `stall`, so that
would be a loop.
