# Instruction Fetcher

**Status:** ✅ implemented · **Source:** [`src/core/InstructionFetcher.sv`](../../src/core/InstructionFetcher.sv)
· **Tests:** [`tb/core/tb_FrontEnd.sv`](../../tb/core/tb_FrontEnd.sv) (self-checking, with the buffer; [below](#tests)), [`tb/core/tb_InstructionFetcher.sv`](../../tb/core/tb_InstructionFetcher.sv) (prints a trace)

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
| `redirect_valid`, `redirect_pc[31:0]` | in | Restart fetch at `redirect_pc`: a mispredict, a trap, `mret` or `fence.i`. Wins over everything else, including `stall`. The names are the [boundary signals](../conventions.md#boundary-signals)': the front end doesn't know which part of the back end sends it (in the out-of-order back ends, commit). |
| `instructionA`, `instructionB` | out | `cpu_pkg::instruction_entry_t`: up to 2 instructions in program order, each with its `address` and `pred_taken` |
| `instructionA_valid`, `instructionB_valid` | out | Which slots are real |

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
   one bubble per predicted-taken branch. The prediction is also reported, as
   `pred_taken` on the slot that holds the branch: A if only the upper word
   is valid or A is the branch (B is then skipped), otherwise B. So a taken
   prediction is always on the last valid instruction of the pair.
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

[`tb_FrontEnd`](#tests) checks them on every run.

## Limits

- **`jal` isn't predicted**, although its target is known at fetch. Every
  `jal` currently costs a redirect at commit
  ([predicting `jal`](branch-predictor.md#later)).
- **`jalr`** (function returns) would need a return-address stack.
- **Reset PC is fixed at `0x0`.** A parameter would let tests linked elsewhere
  run unchanged ([memory system](../shared/memory-system.md)).
- **It assumes the memory answers every cycle.** On the FPGA, code and data
  share one single-ported SPRAM, and a load or store takes the port for a
  cycle ([arbiter](../fpga.md#one-port-the-arbiter)). The fetcher will need a
  "not granted" input that holds `pc` like `stall`, with IF2 knowing that no
  data comes back for that cycle.

## Tests

`make test MODULE=FrontEnd WAVES=0`: the fetcher and the
[Instruction Buffer](instruction-buffer.md), wired as `FrontEnd` will wire them
(`redirect_valid` also flushes the buffer). There is no `FrontEnd` module yet,
so the testbench does the wiring.

- **Program:** 256 random words in a memory with a one-cycle read; about 1 in
  8 is a branch, half of them backward, so the predictor makes loops.
- **Back end stand-in:** pops 0, 1 or 2 entries at random, and redirects at
  random to any address, including the upper half of a block and while the
  buffer is full and fetch is stalled.
- **Checks, every cycle:** `entry0` and `entry1` (address, instruction,
  `pred_taken`) against the fetch order the predictor implies (`a + imm` after
  a backward branch, else `a + 4`; the target after a redirect). An
  instruction lost, repeated, reordered or left over from before a redirect
  fails. The buffer must not stay empty for 10 cycles.
- **Checked against bugs:** each of these, put in on purpose, makes it fail: a
  redirect that keeps the pair in flight, `stall` beating a redirect, the saved
  pair re-captured on every stall cycle, the buffer ignoring `flush`, forward
  branches predicted taken.

After a redirect the buffer is empty for 2 cycles (address out, data back),
plus the redirect cycle itself.

`make test MODULE=InstructionFetcher` only prints a trace of the fetcher alone.
