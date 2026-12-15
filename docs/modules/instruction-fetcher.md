# Instruction Fetcher

**Status:** ✅ implemented · **Source:** [`src/core/InstructionFetcher.sv`](../../src/core/InstructionFetcher.sv)
· **Test:** [`tb/core/tb_InstructionFetcher.sv`](../../tb/core/tb_InstructionFetcher.sv) (prints a trace, doesn't check it yet; [roadmap step 1](../roadmap.md#step-1-self-checking-front-end-tests))

Fetches **8 bytes (two instructions) per cycle** from a memory with a
**one-cycle read delay**, which is how iCE40 block RAM and SPRAM behave. It
contains the [Static Branch Predictor](branch-predictor.md) and hands up to two
instructions per cycle to the [Instruction Buffer](instruction-buffer.md). It is
part of the [front end](../conventions.md#front-end-and-back-end).

## Interface

| Signal | Dir | Meaning |
|---|---|---|
| `clk`, `reset` | in | Clock; synchronous active-high reset (PC ← `0x0`) |
| `instructionAddress[31:0]` | out | `{pc[31:3], 3'b000}`, the 8-byte block to read |
| `fetchedInstruction[63:0]` | in | Data for the address sent one cycle earlier. `[31:0]` is the word at the lower address, `[63:32]` the upper. |
| `stall` | in | The buffer can't take a pair this cycle |
| `branchTaken`, `branchTarget[31:0]` | in | Redirect from the ROB at commit (mispredict or trap). Wins over everything else. The source code comment says "from Branch Unit"; it comes from commit ([conventions](../conventions.md#redirect-and-flush)). |
| `instructionA/B[31:0]`, `addressA/B[31:0]`, `instructionA/B_valid` | out | Up to 2 instructions, in program order |
| `predA/B_taken`, `predA/B_next_pc[31:0]` | out | *Planned:* the prediction for each slot: taken + target for the predicted-taken branch, otherwise not taken + `address + 4` ([boundary](../conventions.md#front-end-and-back-end)) |

## How it works

1. **PC and alignment.** If `pc[2] = 0`, both words of the block are wanted, so
   `pc += 8`. If `pc[2] = 1` (after jumping into the middle of a block), only
   the upper word is wanted, so `pc += 4` to realign.
2. **Matching data to its PC.** Data comes back one cycle after the address
   goes out. `delayed_pc` and `delayed_pc2` record which PC the arriving data
   belongs to. `fetch_buf_valid` says whether that data should be used at all:
   it is 0 after reset, and for the one wrong-path block that arrives after
   any redirect.
3. **Slot selection.** If `delayed_pc2 = 0`, A = lower word and B = upper word.
   If it is 1, A = upper word and B is invalid.
4. **Prediction.** The predictor looks at the arriving block. If it predicts a
   taken branch **and** the pair is valid **and** it is being handed off this
   cycle (`predict_taken = take_branch && fetch_buf_valid && !stall`), `pc` is
   loaded with the target. The block already requested from the sequential
   path is then wrong-path, so it is dropped (`fetch_buf_valid <= 0`). Cost:
   one bubble per predicted-taken branch.
5. **Stall and replay.** While `stall` is high, `pc`, `delayed_pc` and
   `delayed_pc2` hold. On the **first** stall cycle the arriving block is saved
   in `savedInstruction`, and kept (not overwritten) until the stall ends.
   While `delayed_stall` is high, the outputs and the predictor read the saved
   copy. When the stall ends, the saved pair is handed off, and the next
   cycle's block is the one for the held `pc`.

Example: a 2-cycle stall while the pair at `0x08` is waiting.

| Cycle | `pc` | Memory output | `delayed_pc` | `stall` | Handed off |
|---|---|---|---|---|---|
| k | 0x10 | data(0x08) | 0x08 | 1 | nothing (block saved) |
| k+1 | 0x10 | data(0x10) | 0x08 | 1 | nothing (saved copy kept) |
| k+2 | 0x10 | data(0x10) | 0x08 | 0 | **data(0x08) @ 0x08**, from the saved copy |
| k+3 | 0x18 | data(0x10) | 0x10 | 0 | **data(0x10) @ 0x10** |

## Rules it guarantees

- B is never valid without A, and B's address is A's + 4.
- Every instruction on the predicted path is handed off exactly once, in order,
  however long a stall lasts.
- In the cycle after a redirect, no instruction is handed off (the block in
  flight belonged to the old path).

These were checked with random simulation and bounded formal proofs while
fixing the fetcher; the tests in the repo don't check them yet.

## Limits

- **Predictions aren't reported yet.** The fetcher acts on its prediction but
  doesn't pass it on, so the back end can't check it without repeating the
  rule ([D8](../decisions.md#d8-separate-front-end-and-back-end)).
- **`jal` isn't predicted**, although its target is known at fetch. Every
  `jal` currently costs a redirect at commit
  ([D6](../decisions.md#d6-predict-jal-in-fetch)).
- **`jalr`** (function returns) would need a return-address stack.
- **Reset PC is fixed at `0x0`.** A parameter would let tests linked elsewhere
  run unchanged ([memory system](memory-system.md)).

## Tests to have

- A self-checking testbench with a memory model: compare every handed-off
  `{address, instruction}` with the expected program order, with random
  `stall` patterns, predicted-taken backward branches and redirects.
