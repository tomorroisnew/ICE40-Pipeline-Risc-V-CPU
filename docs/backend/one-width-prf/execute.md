# one-width-prf: execute

**Status:** ⬜ planned · **Roadmap:** ALU (with the immediate generator) in
[phase 2](roadmap.md#phase-2-minimal-core), BRU in
[phase 3](roadmap.md#phase-3-branches), CSR unit and MDU in
[phase 5](roadmap.md#phase-5-system-instructions-and-m-extension)

What each unit computes is defined once, for every back end, in
[functional units](../../shared/functional-units.md). This page covers how
this back end feeds the units. How their results get back is on the
[result bus](result-bus.md) page.

```mermaid
flowchart TB
    IQ[Issue queue<br/>rob_idx, ps1, ps2]
    PRF[(PRF)]
    PL[(Payload RAM<br/>instr, pc, pred_taken)]
    U[ALU · MDU · BRU · LSU · CSR]

    IQ -- ps1, ps2 --> PRF
    IQ -- rob_idx --> PL
    PRF -- operands --> U
    PL -- "instr, pc, pred_taken" --> U
```

## Timing

| Cycle | Stage | What happens |
|---|---|---|
| 1 | Issue / read | The [issue queue](issue-queue.md) selects one instruction. Its `ps1`/`ps2` are read from the PRF, and its `rob_idx` from the [payload RAM](payload-ram.md). |
| 2 | Execute / write-back | A 1-cycle unit computes (building its immediate first, if it uses one) and puts the result on the [result bus](result-bus.md). At the end of the cycle it is written to the PRF. |
| 3 | | A dependent instruction, woken in cycle 2, can issue and read the new value. |

So dependent ALU instructions run one every 2 cycles. Independent ones can
issue every cycle.

There is **no operand bypass** at first: a result reaches a waiting
instruction only through the PRF. A bypass from the result bus straight into
the execute stage (and an earlier wake-up) would bring dependent chains to 1
per cycle, at the cost of multiplexers on every operand. Add it later, once
the core works and the area is known.

The PRF reads on the falling edge, so in cycle 1 the issue queue's select
has half a cycle to produce `ps1`/`ps2`. Reading on the rising edge would give
it the whole cycle with the same timing
([read edge](physical-register-file.md#read-edge)).

Building the immediate adds about one level of logic at the start of the
execute cycle, ahead of the ALU's adder. Watch it once the core is
synthesized: the front end already tops out around 25 MHz.

## Immediate generator

A small combinational module, `ImmediateGenerator`: the instruction goes in,
the 32-bit `imm` comes out. Each unit that uses an immediate (ALU, BRU, LSU) has
its own inside, so a unit only needs the instruction and the register values.
It picks the format from the opcode:

| Format | Instructions | `imm` |
|---|---|---|
| I | ALU immediates, loads, `jalr` | `sext(instr[31:20])` |
| S | Stores | `sext({instr[31:25], instr[11:7]})` |
| B | Branches | `sext({instr[31], instr[7], instr[30:25], instr[11:8], 0})` |
| U | `lui`, `auipc` | `{instr[31:12], 12'b0}` |
| J | `jal` | `sext({instr[31], instr[19:12], instr[20], instr[30:21], 0})` |

**Three copies cost the same as one:** 67 LUTs either way. All copies get the
same instruction bits from the payload RAM, so Yosys sees identical logic and
keeps one. If a unit first stores the instruction in its own register, its copy
is no longer identical and costs its own LUTs. To save more, each unit could
build only the formats it uses: 51 LUTs for all three.

## What each unit reads

| Unit | Payload bits it reads | Uses `imm` |
|---|---|---|
| ALU | `instr[30]`, `funct3` (`[14:12]`): op code `{instr[30], funct3}` ([ALU](../../shared/functional-units.md#alu)); opcode bit 5 to tell `auipc` (`pc + imm`) from `lui` (`imm`); `pc` for `auipc` | yes |
| MDU | `funct3` | no |
| BRU | `funct3` (condition), `pc`, `pred_taken` | yes |
| LSU | `funct3` (size, signed/unsigned) | yes |
| CSR unit | CSR address `[31:20]`, `zimm` `[19:15]`, `funct3` | no |

## Units

| Unit | Latency | Notes |
|---|---|---|
| ALU | 1 | |
| <a id="bru"></a>BRU | 1 | Rebuilds the predicted next PC from `pred_taken` ([predicted direction](payload-ram.md#predicted-direction)); reports a mispredict with `wb_flush` and [keeps the real next PC](#redirect-register); writes the link register for `jal`/`jalr` |
| <a id="csr-unit"></a>CSR unit | 1 | Holds the CSRs. Issued only as the oldest instruction ([issue queue](issue-queue.md#how-it-works)), so its write can't be on a wrong path. Also takes the trap port from the ROB (`mepc`, `mcause`) and supplies `mtvec`, `mepc`. |
| <a id="mdu"></a>MDU | mul ~3, div ~33 | One operation at a time: `unit_ready = 0` while busy. Cancels on flush. |
| LSU | address 1; load 1–2 more | See [load-store unit](load-store-unit.md) |

## Redirect register

The [ROB](reorder-buffer.md) decides **when** to flush: once the mispredicted
branch is the oldest instruction. The BRU remembers **where** to go until then,
in one register: `saved`, `saved_rob` (which branch) and `redirect_pc`.

```systemverilog
// age = rob_idx - rob_head, smaller is older
if (rst || flush) saved <= 1'b0;
else if (mispredict && (!saved || age_new < age_saved)) begin
    saved       <= 1'b1;
    saved_rob   <= rob_idx;
    redirect_pc <= target;
end
```

- **One register is enough, because the oldest mispredict wins.** A younger one
  is on the wrong path of the older one, so it will be flushed and its address
  never needed.
- **It must compare ages:** branches execute out of order, so the older one can
  arrive second.
- **On `flush`, the saved address is the right one.** The ROB flushes at the
  first mispredict in program order, which is the one kept here. Fetch restarts
  at `redirect_pc`, and `saved` clears.
- **Why not in the ROB:** only the BRU produces this address. Here it needs no
  32 bits on the result bus, and the ROB stays independent of the units. One
  register instead of a target per ROB entry also saves 7 × 32 flip-flops.

## Tests to have

- Two mispredicts, in both orders of arrival and with ROB indexes that wrap: the
  older one's address is kept. After a flush, the next mispredict is saved.

- Immediate generator: every format, including negative immediates.
- Back-to-back independent ALU instructions issue every cycle.
- A dependent chain issues every 2 cycles and gets the right values.
