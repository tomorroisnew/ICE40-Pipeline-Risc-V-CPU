# Instruction Buffer

**Status:** ✅ implemented · **Source:** [`src/core/InstructionBuffer.sv`](../../src/core/InstructionBuffer.sv)
· **Test:** [`tb/core/tb_InstructionBuffer.sv`](../../tb/core/tb_InstructionBuffer.sv) (self-checking, random push/pop/flush against a queue model)

A 4-entry queue between the [Instruction Fetcher](instruction-fetcher.md) and
the [back end](../backend/README.md). It lets fetch keep going while the back
end is blocked, and the other way round. Each entry is an
`instruction_entry_t` from [`cpu_pkg`](../../src/core/cpu_pkg.sv): the
instruction, its address and the front end's prediction for it.

```systemverilog
typedef struct packed {
    logic [31:0] instruction;
    logic [31:0] address;
    logic        pred_taken;
} instruction_entry_t;          // 65 bits
```

## Interface

| Signal | Dir | Meaning |
|---|---|---|
| `clk`, `rst` | in | Clock; synchronous active-high reset |
| `instructionA`, `instructionB` | in | `instruction_entry_t` from the fetcher, A older than B |
| `instructionA_valid`, `instructionB_valid` | in | Which of them are real. B is never valid without A (the fetcher guarantees it). |
| `stall` | out | No room for a whole pair after this cycle's pops: `count - pops > 2` |
| `pop0`, `pop1` | in | The back end took entry 0 / entries 0 and 1 **this** cycle ([pop contract](#pop-contract)) |
| `flush` | in | Empty the queue (redirect). Wins over everything else. |
| `entry0`, `entry1` | out | `instruction_entry_t`: the two oldest entries |
| `count[2:0]` | out | How many entries are valid, 0–4 (`entry0` is valid if ≥ 1, `entry1` if ≥ 2) |

## How it works

- **Circular buffer.** Four fixed slots with 2-bit `head` and `tail` pointers
  that wrap around, plus a 3-bit `count` (it must reach 4, which two bits
  can't hold). `entry0` is the slot at `head`, `entry1` the one after it.
  Entries never move; only the pointers do.
- **Same-cycle push and pop.** Pops advance `head` by 0, 1 or 2. A pushes into
  the slot at `tail` and B into the next one; `tail` advances by the number
  pushed. `count` becomes `count - pops + pushes`.
- **Flush** resets `head`, `tail` and `count` exactly like `rst`. In that cycle
  the pair on the fetcher's wires is wrong-path, so it isn't pushed, and pops
  are ignored (the back end is flushing those instructions anyway).

### Why `stall` ignores the valids

`stall` always assumes a full pair is coming, so it stalls whenever fewer than
two slots will be free, even if the fetcher only has one instruction. It can't
look at the pair first: the fetcher's valids are gated by `!stall`, so a
`stall` that depended on them would form a combinational loop (an earlier
version of this buffer had that bug). The cost is an occasional empty slot for
a cycle, which doesn't matter while the back end takes at most one or two
instructions per cycle.

The fetcher holds a pair while `stall` is high and hands it over once the
stall ends ([stall and replay](instruction-fetcher.md#how-it-works)), so the
buffer never sees a pair it has no room for. The push logic still checks the
free space; once `stall` is trusted, those checks are redundant.

### Storage is plain vectors

The slots are declared as `logic [$bits(instructionA)-1:0] kwewe [4]`, not as
an array of `instruction_entry_t`. Yosys 0.71 shrinks every element of an
unpacked array of a struct type to 1 bit, without an error. Simulation is
unaffected, so only the synthesis cell count shows it
([coding rules](../conventions.md#packages)).

## Pop contract

The back end raises `pop0`/`pop1` only for entries it actually took in this
cycle, and the entries are gone in the next cycle (the back end doesn't wait
for an acknowledgement). Rules for the back end:

- never pop more than `count` entries;
- pops are in program order: none, `pop0`, or `pop0 + pop1`. `pop1` is never
  high without `pop0`; the buffer relies on it (`pop1` moves `head` by 2).

## Cost

689 LUT4s and 269 flip-flops (4 × 65 storage bits, plus `head`, `tail` and
`count`) on the iCE40 ([measured](../fpga.md#measured)). Most of the LUTs are
multiplexers: any slot can receive A or B, and both outputs read any slot.

## Later

- **Registered `stall`.** `stall` comes from `count` and the pops, and the pops
  come from the back end's decode logic. That makes one long path
  (back end → pop → stall → fetcher), which is already the critical path on the
  FPGA. Computing `stall` from registered state only (e.g. "fewer than 2 free
  entries after last cycle") cuts it, at the cost of sometimes stalling a
  cycle early.
- **Smaller entries.** Store `address[31:2]`: the low two bits are always 0.
- **`pred_next_pc`.** While every prediction's target can be computed from the
  instruction (`pc + imm`), `pred_taken` is enough. Once `jalr` is predicted
  (return-address stack), add `pred_next_pc` to `instruction_entry_t`
  ([payload RAM](../backend/one-width-prf/payload-ram.md#predicted-direction)).

## Tests

[`tb_InstructionBuffer.sv`](../../tb/core/tb_InstructionBuffer.sv) models the fetcher
(holds a pair until accepted, offers it only while `stall` is low) and the back
end (pops 0–2, in order, never more than `count`), and compares `count`,
`entry0` and `entry1` with a queue model every cycle. It checks:

- every instruction comes out once, in order, with its address and prediction;
- `stall` matches `count - pops > 2`, and doesn't change when the fetcher
  offers a pair (no loop through the valids);
- after a flush the buffer is empty, and the pair offered in the flush cycle
  never comes out.

It runs directed fill, drain and flush steps, then about 1,500 random cycles,
and prints how often each case happened (pushes of 1 and 2, pops of 1 and 2,
push and pop in the same cycle, flushes). Run it with
`make test MODULE=InstructionBuffer`.
