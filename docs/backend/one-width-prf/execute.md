# one-width-prf: execute and write-back

**Status:** ⬜ planned · **Roadmap:** ALU, immediate generator and result bus in
[phase 2](roadmap.md#phase-2-minimal-core), BRU in
[phase 3](roadmap.md#phase-3-branches), arbitration in
[phase 4](roadmap.md#phase-4-loads-and-stores), CSR unit and MDU in
[phase 5](roadmap.md#phase-5-system-instructions-and-m-extension)

What each unit computes is defined once, for every back end, in
[functional units](../../shared/functional-units.md). This page covers how
this back end feeds the units and collects their results.

```mermaid
flowchart TB
    IQ[Issue queue<br/>rob_idx, fmt, ps1, ps2]
    PRF[(PRF)]
    PL[(Payload RAM<br/>instr, pc, pred_taken)]
    IMM[Immediate generator<br/>one copy]
    U[ALU · MDU · BRU · LSU · CSR]

    IQ -- ps1, ps2 --> PRF
    IQ -- rob_idx --> PL
    IQ -- fmt --> IMM
    PL -- "instr" --> IMM
    PRF -- operands --> U
    IMM -- imm --> U
    PL -- "funct bits, pc, pred_taken" --> U
```

## Timing

| Cycle | Stage | What happens |
|---|---|---|
| 1 | Issue / read | The [issue queue](issue-queue.md) selects one instruction. Its `ps1`/`ps2` are read from the PRF, and its `rob_idx` from the [payload RAM](payload-ram.md). |
| 2 | Execute / write-back | The immediate generator builds `imm`; a 1-cycle unit computes and puts the result on the result bus. At the end of the cycle it is written to the PRF. |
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

The immediate generator adds about one level of logic at the start of the
execute cycle, ahead of the ALU's adder. Watch it once the core is
synthesized: the front end already tops out around 25 MHz.

## Immediate generator

One copy for all units: only one instruction issues per cycle. It takes the
instruction bits from the payload RAM and the 3-bit `fmt` the
[Decoder](../../shared/decoder.md) stored in the issue-queue entry, and builds
the 32-bit `imm` exactly as in the
[immediates table](../../shared/decoder.md#immediates):

| `fmt` | Used by | `imm` |
|---|---|---|
| I | ALU immediates, loads, `jalr` | `sext(instr[31:20])` |
| S | Stores | `sext({instr[31:25], instr[11:7]})` |
| B | Branches | `sext({instr[31], instr[7], instr[30:25], instr[11:8], 0})` |
| U | `lui`, `auipc` | `{instr[31:12], 12'b0}` |
| J | `jal` | `sext({instr[31], instr[19:12], instr[20], instr[30:21], 0})` |
| none | R-type, MDU, CSR | 0 |

About 50–100 logic cells. It replaces a 32-bit `imm` in every issue-queue
entry.

The payload bus and the `imm` bus are each driven once and wired to every unit.
Fanning a wire out costs routing, not logic cells, and each unit uses only the
bits it needs:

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
| <a id="bru"></a>BRU | 1 | Rebuilds the predicted next PC from `pred_taken` ([predicted direction](payload-ram.md#predicted-direction)); reports `mispredict` and the real next PC; writes the link register for `jal`/`jalr` |
| <a id="csr-unit"></a>CSR unit | 1 | Holds the CSRs. Issued only as the oldest instruction ([issue queue](issue-queue.md#how-it-works)), so its write can't be on a wrong path. Also takes the trap port from the ROB (`mepc`, `mcause`) and supplies `mtvec`, `mepc`. |
| <a id="mdu"></a>MDU | mul ~3, div ~33 | One operation at a time: `unit_ready = 0` while busy. Cancels on flush. |
| LSU | address 1; load 1–2 more | See [load-store unit](load-store-unit.md) |

## Result bus

One packet per cycle, shared by every unit, so the PRF needs only one write
port:

| Field | Width | Meaning |
|---|---|---|
| `valid` | 1 | A result this cycle |
| `rob_idx` | 3 | Which instruction finished: the ROB marks it done |
| `pd_valid`, `pd` | 1 + 6 | Register to write (if any): the PRF writes it, the busy table clears it, the issue queue wakes up on it |
| `value` | 32 | The value for `pd` |
| `flush`, `code` | 1 + 4 | A fault (`code` = its `mcause`), or a mispredict ([codes](reorder-buffer.md#flush-codes)) |
| `redirect_pc` | 32 | BRU only, on a mispredict: goes to the ROB's [redirect register](reorder-buffer.md#redirect-register) |

Rules:
- **Every instruction issued produces exactly one packet**, stores included
  (no `pd`: it just marks the store ready to commit). Instructions that need
  no unit produce none; they are marked done at rename.
- **Sharing the bus.** A 1-cycle unit uses the bus the cycle after issue. A
  slower unit (MDU, a load) knows a cycle ahead when it will finish, and
  **reserves** the bus for that cycle (`bus_reserved`). While it is reserved,
  the issue queue doesn't issue to a 1-cycle unit. So results never collide
  and no unit needs a waiting register.
- **Flush:** a unit cancels what it is doing; nothing from before a flush
  reaches the bus after it.

## Tests to have

- Immediate generator: every format against the shared Decoder's `imm` for
  the same instruction, including negative immediates.
- Back-to-back independent ALU instructions issue every cycle.
- A dependent chain issues every 2 cycles and gets the right values.
- A divide finishing while ALU instructions are waiting: no two results in one
  cycle, nothing lost.
- A flush during a divide: no result appears afterwards.
