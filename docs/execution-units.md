# Execution units

A unit takes an issued instruction, computes, and offers the result to write-back. All units have
the same interface, so the rest of the back end doesn't know which ones exist.
[Adding a unit](adding-a-unit.md) shows how to make one.

## Interface

| Signal | Dir | Meaning |
|---|---|---|
| `clk`, `rst`, `flush` | in | `rst` and `flush` drop everything in the unit |
| `unit_valid` [7:0] | in | Bit of this unit = 1: the inputs below are an instruction for it |
| `rdata0`, `rdata1` [31:0] | in | Values of `rs1` and `rs2` |
| `payload` | in | The instruction, its address and prediction (`instruction_entry_t`) |
| `pd` [5:0], `rob_idx` [2:0] | in | Copy these into the result |
| `result` | out | A `prf_exec_result_t`: `done`, `rob_idx`, `flush`, `pd`, `value` |
| `taken` [7:0] | in | Bit of this unit = 1: the result was accepted |
| `unit_ready` | out | It can take an instruction. Connected to this unit's bit in the issue queue |

## Rules

1. **The inputs are valid for one cycle.** Save what you need longer.
2. **Send exactly one result per instruction**, also when it writes no register. Otherwise the ROB
   waits forever.
3. **Keep `done` and the result until `taken`.**
4. **`unit_ready` = 0 if an instruction arriving in the next cycle would have no room.**
5. **`done` must not depend on `taken`.** That would be a loop.

## Which unit runs what

| Opcode | Instructions | Unit | Immediate |
|---|---|---|---|
| `0110011` | `add`, `sub`, `and`, ... | ALU | – |
| `0110011`, `funct7` = 1 | `mul`, `div`, `rem`, ... | MDU | – |
| `0010011` | `addi`, `slli`, ... | ALU | I |
| `0110111`, `0010111` | `lui`, `auipc` | ALU | U |
| `1100011` | `beq`, `bne`, ... | BRU | B |
| `1101111` | `jal` | BRU | J |
| `1100111` | `jalr` | BRU | I |
| `0000011` | Loads | LSU | I |
| `0100011` | Stores | LSU | S |
| `1110011` | `csrrw`, ... | CSR | `instr[31:20]` is the CSR |

Each unit builds its own immediate, where `i` is the instruction:

| Format | Immediate |
|---|---|
| I | `{{20{i[31]}}, i[31:20]}` |
| S | `{{20{i[31]}}, i[31:25], i[11:7]}` |
| B | `{{20{i[31]}}, i[7], i[30:25], i[11:8], 1'b0}` |
| U | `{i[31:12], 12'b0}` |
| J | `{{12{i[31]}}, i[19:12], i[20], i[30:21], 1'b0}` |

## ALU

Works; 1 cycle. There are two versions with the same ports and the same results. `PrfBackEnd` uses the second:

- **`PrfALU`** is the easy one to read. The shared module **`ALU`** only computes, so another back end can reuse
  it, and `PrfALU` adds the interface above.
- **`PrfALU_optimized`** is about 220 LUTs smaller and does everything in one module.

In both, a result that isn't taken goes into a register, `held`, and is offered again every cycle until it is.

### ALU

| Signal | Dir | Meaning |
|---|---|---|
| `instruction`, `pc` [31:0] | in | The instruction and its address |
| `rs1_value`, `rs2_value` [31:0] | in | Register values |
| `result` [31:0] | out | |

It chooses its two operands first, so register, immediate and upper-immediate instructions share the same
hardware.

### PrfALU_optimized

`ALU` has an adder, a subtractor, two comparators and three shifters. This one has one adder and one shifter,
and changes what goes into them:

- **`a - b` is `a + ~b + 1`**, so the adder can subtract.
- **`a < b` is a subtraction too.** Unsigned, `a` is smaller if there is no carry out. Signed, it is the sign of the
  difference, or, when the signs of `a` and `b` differ, simply the negative one.
- **The shifter only shifts right.** For a left shift, the bits are reversed before and after it. For `sra`, copies of
  the sign come in from the left instead of zeros.

## BRU

Works; 1 cycle. Runs branches and jumps.

- **It works out the real next address:** `address + imm` for `jal` and taken branches, `(rs1 + imm) & ~1`
  for `jalr`, and `address + 4` for branches that aren't taken.
- **It checks the guess:** did it jump, and did `pred_taken` say it would? If the two differ, its result has
  `flush` = 1. Jumps aren't predicted yet, so they always flush.
- **`jal` and `jalr` write `address + 4`** to `rd`. Branches write nothing: their `pd` is already `p0`.
- **It keeps the right address until the flush**, because the flush waits until the branch commits. One
  register is enough: only the oldest wrong branch counts, since it throws away the younger ones. To compare
  ages it keeps that branch's `rob_idx`, not its distance to `rob_head`, because `rob_head` moves.

A result that isn't taken goes into `held`, as in `PrfALU`. That is separate from the saved address: `held`
lasts until `taken`, the address until `flush`.

`PrfBRU` has the interface above, plus:

| Signal | Dir | Meaning |
|---|---|---|
| `rob_head` [2:0] | in | The oldest instruction, to compare ages |
| `redirect_valid` | out | It holds the address of a wrong guess. That branch may be younger than an `ecall`, so the [CSR unit's address goes first](#ecall-and-mret) |
| `redirect_pc` [31:0] | out | Where to restart. Only valid in the cycle of the flush it caused |

## LSU

Works. Runs loads and stores, **one at a time and in program order**.

- **Each one waits in a row of its own.** When a load or store executes, the LSU works out its address, store
  data and byte mask, and saves them in row `rob_idx` of a block RAM. There is one row for each
  instruction in the ROB, so there is always room. `entry_free` remembers which rows still have work to do.
- **Only the oldest instruction uses the memory:** the LSU reads row `rob_head` and sends it, if it has work.
- **That makes stores safe.** A write can't be undone, but when a store is the oldest, every branch before it
  has committed, so no flush can remove it anymore.
- **It also makes the order right.** A load can't miss the value of an older store, because that store has
  already written. So the LSU never compares addresses.
- **Loads** pick their byte, half or word out of the 8-byte block and extend it with zeros or the sign.
  **Stores** copy their byte or half to every position, and `maskwren` picks the ones to write. Their `pd` is
  already `p0`.
- **Every result waits one cycle in `held`** before it goes to write-back. That costs a cycle per load and store, but the
  memory's answer no longer has to reach the issue queue in the same cycle, which allows a faster clock. The older
  `PrfLSU` gives its result at once, and uses `held` only when write-back doesn't take it.

Addresses that aren't a multiple of the access size aren't supported until traps exist.

`PrfLSUV2` has the interface above, plus:

| Signal | Dir | Meaning |
|---|---|---|
| `rob_head` [2:0] | in | The oldest instruction: the only row that may run |
| `fetch_blocked` | out | The LSU uses the memory this cycle. The signals below count only while it is 1 |
| `mem_address` [31:0] | out | Address of the word |
| `write_enable` | out | 1: store, 0: load |
| `data_write` [31:0], `maskwren` [3:0] | out | The word to write, and which of its bytes |
| `data_read` [63:0] | in | The 8-byte block, one cycle after the address |
| `read_done` | in | `data_read` is the load's data |
| `write_done` | in | The store is written at the end of this cycle |

### It's slow

This is the simplest LSU that works, and it's bad for speed: back to back, a load takes
[6 cycles and a store 5](pipeline.md#loads-and-stores), or 7 with the DCache. A load waits for *every* older instruction, even ones
it has nothing to do with, and everything that needs its value waits too. Out of order execution hardly helps
here.

Ways to make it faster:

- **Let loads run early.** A load only has to wait for older stores to the same address. The LSU would compare
  its address with theirs, and wait as long as one of them is unknown. In a trial with two waiting stores, small
  C programs took about 30% fewer cycles, for about 300 more logic cells.
- **Store forwarding.** If an older store to the same address is still waiting, give its data straight to the
  load, without the memory. This builds on the same comparison. If the store covers only some of the load's
  bytes, the load still has to wait.
- **Overlap loads.** Send the next load while the first one's data is on its way.

The first two need all store addresses at once. A block RAM shows one row at a time, so those addresses would
have to move to flip-flops.

## CSR unit

Works for the registers below, `ecall`, `mret` and interrupts; 1 cycle. CSRs are the CPU's control registers. They are separate from
`x0`–`x31`, and only the CSR instructions reach them. `rd` gets the old value, and the register changes in the same cycle:

| `funct3[1:0]` | Instruction | New value |
|---|---|---|
| `01` | `csrrw` | `src` |
| `10` | `csrrs` | `old \| src`: sets bits |
| `11` | `csrrc` | `old & ~src`: clears bits |

`src` is `rs1`, or, if `funct3[2]` is 1 (`csrrwi`, ...), the 5 bits of the `rs1` field as a number.

- **A CSR instruction waits in the issue queue until it is the oldest**, because its write can't be undone, like a store's.
  Waiting inside the unit doesn't work: it has room for one instruction, so a younger one could take the place while the
  older one still waits for its input. Then both wait forever.
- **It has no `held` register**, because its result is always taken. Only the LSU goes first in write-back, and it also runs
  only the oldest instruction, so the two never finish together. If loads ever run early, or a unit gets a higher number
  than the LSU, `held` has to come back.
- **A flush doesn't change the registers.**

| Address | Register | Bits that exist | For |
|---|---|---|---|
| `0x340` | `mscratch` | All | Anything the program wants to keep |
| `0x305` | `mtvec` | `[31:2]` | Where a trap jumps to |
| `0x341` | `mepc` | `[31:2]` | Where the trap happened |
| `0x342` | `mcause` | 31, `[3:0]` | Why it happened |
| `0x300` | `mstatus` | 3 (`MIE`), 7 (`MPIE`) | Interrupts on or off, now and before the trap. `[12:11]` is always `11` |
| `0x304` | `mie` | 7 (timer), 11 (UART) | Which interrupts may happen |
| `0x344` | `mip` | 7 (timer), 11 (UART) | Which devices want one now. Read only: these are their wires |

The other bits always read the same, so they need no flip-flops. Any other address reads 0, and writing it does nothing.

### ecall and mret

`ecall` calls the OS, and `mret` goes back to the program. Each changes a few registers and jumps:

| Instruction | Registers | Jumps to |
|---|---|---|
| `ecall` | `mepc` = its own address, `mcause` = 11, `MPIE` = `MIE`, `MIE` = 0 | `mtvec` |
| `mret` | `MIE` = `MPIE`, `MPIE` = 1 | `mepc` |

- **The jump is a flush**, like a wrong guess. The instructions behind an `ecall` are already in the CPU, so the result has
  `flush` = 1, and the ROB throws them away when the `ecall` commits, two cycles later. A register keeps the address until then.
- **Its address goes before the BRU's.** A branch behind the `ecall` may have run already and saved an address, but it is thrown
  away too. A wrong branch before the `ecall` has flushed long ago, or the `ecall` wouldn't be the oldest. `PrfBackEnd` chooses.
- **`mepc` is the `ecall` itself**, so the OS adds 4 to it before `mret`. Otherwise the same `ecall` runs again.
- **Set `mtvec` first.** It is 0 after a reset.

### Interrupts

A device can stop the program at any moment, without the program asking. The CPU jumps to `mtvec`, and `mret` goes back as if
nothing had happened. Two devices can do it, each with one wire that stays 1 as long as it wants something:

| Wire | From | `mcause` | Until |
|---|---|---|---|
| `external_interrupt` | [UART](mmio.md#uart): a letter has arrived | `0x8000_000B` | The program has read every letter |
| `timer_interrupt` | [Timer](mmio.md#timer): the time has come | `0x8000_0007` | The program moves `mtimecmp` into the future |

It happens only if `MIE` is 1, and the device's bit in `mie` too. If both want one, the UART goes first.

**The problem:** at any moment up to 9 instructions are half done, some of them out of order. The handler must see all
instructions before one point as finished, and none after it as started.

**The solution: the interrupt is an instruction.** `PrfInterrupt` sits between the front end and the dispatcher, and puts an
interrupt in the place of the next instruction, with the same address. From there it travels like an `ecall`:

1. It waits in the issue queue until it is the oldest. So everything before it finishes normally.
2. The CSR unit saves `mepc` and `mcause`, copies `MIE` to `MPIE`, turns `MIE` off, and jumps to `mtvec` with a flush.
3. The flush throws away everything behind it.

- **`mepc` is the instruction that was replaced.** It didn't run, so the handler doesn't add 4, unlike for an `ecall`.
- **It can be called off.** An older instruction may turn interrupts off while this one is on its way. So the CSR unit looks
  again. If it isn't allowed anymore, no register changes, and the CPU restarts at the replaced instruction.
- **Its mark is `pred_taken` = 1** on an instruction for the CSR unit. The front end sets that bit only for branches, so
  no program can contain one.
- **Another interrupt can't come in the handler**, because `MIE` is 0 until `mret`. A handler that turns it on must save
  `mepc` and `mstatus` first.
- **It takes 13 cycles** from the wire to the jump in a short loop, and longer if a slow load or store is before it. The
  first instructions of the handler usually miss the ICache.

In C, GCC writes a handler that saves the registers it uses and ends with `mret`:

```c
__attribute__((interrupt("machine"), aligned(4))) void handler(void) {
    unsigned cause;
    asm volatile("csrr %0, mcause" : "=r"(cause));
    if (cause == 0x80000007) { /* move mtimecmp */ }
    if (cause == 0x8000000B) { /* read UART[2] until bit 8 is 1 */ }
}

asm volatile("csrw mtvec, %0" :: "r"(handler));
asm volatile("csrw mie, %0" :: "r"(1 << 7 | 1 << 11));   // the timer and the UART
asm volatile("csrsi mstatus, 8");                        // on
```

`PrfCSRV3` has the interface above, plus:

| Signal | Dir | Meaning |
|---|---|---|
| `timer_interrupt`, `external_interrupt` | in | The devices' wires |
| `interrupt` | out | To `PrfInterrupt`: an interrupt that is allowed is waiting |
| `redirect_valid` | out | This flush comes from an `ecall`, `mret` or interrupt |
| `redirect_pc` [31:0] | out | Where to restart. Only valid with `redirect_valid` |

The older `PrfCSRV2` has no interrupts. `PrfCSR` has no `redirect` ports either, and `ecall` and `mret` do nothing in it.

### Other traps (planned)

An illegal instruction or a bad address can use the same way: `mepc`, `mcause`, a flush, and a jump to `mtvec`. But that
instruction must not commit. `ebreak` does nothing yet.

## MDU (planned)

Multiply (about 3 cycles, on the DSP blocks) and divide (about 33, one bit per cycle), one at a time.
Dividing by zero gives all ones, and the remainder is the dividend; it is not an error.
