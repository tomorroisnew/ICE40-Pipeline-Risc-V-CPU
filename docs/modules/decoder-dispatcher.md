# Decoder / Dispatcher

**Status:** ⬜ planned · **Roadmap:** [step 4](../roadmap.md#step-4-minimal-out-of-order-core) (1-wide),
[step 7](../roadmap.md#step-7-two-wide-dispatch) (2-wide)

Takes instructions from the [Instruction Buffer](instruction-buffer.md), in
program order, and sends them into the out-of-order back end. For each one it
decodes the instruction, finds its operands, gives it a ROB entry, and puts it
in its unit's reservation station. Start with **1 instruction per cycle**
([D2](../decisions.md#d2-dispatch-width)).

## Interface (proposed)

| Group | Signals | Dir | Notes |
|---|---|---|---|
| Buffer | `entry0/1_instruction`, `entry0/1_address`, `entry_count` | in | |
| | `pop0`, `pop1` | out | [Pop contract](instruction-buffer.md#pop-contract) |
| Register File | `srcA`–`srcD` | out | rs1/rs2 of entry0 and entry1 |
| | `outputA`–`outputD` | in | Committed values |
| Scoreboard | 2 read ports per instruction: `rs` → `busy`, `tag` | out/in | Combinational read |
| | `set_valid`, `set_rd`, `set_tag` per instruction | out | Mark `rd` as waiting for the new tag |
| ROB | `alloc_valid`, `alloc_pc`, `alloc_rd`, `alloc_kind`, `alloc_exception`, `alloc_cause` | out | |
| | `alloc_tag`, `rob_free` (free entries) | in | Tag the new instruction gets |
| | 2 lookup ports per instruction: `tag` → `done`, `value` | out/in | For operands already computed but not committed |
| Reservation stations / LSU queue | `insert_valid`, micro-op ([format](../conventions.md#micro-op)) per station | out | |
| | `full` (or free count) per station | in | |
| CDB | packets | in | Same-cycle capture, see step 3 below |
| Flush | `flush` | in | Dispatch nothing in this cycle |

## How it works

For entry 0 (and then entry 1, once 2-wide):

1. **Decode** opcode, funct3/funct7, `rd`, `rs1`, `rs2` and the immediate, and
   pick the unit ([table below](#decode-table)).
2. **Check resources:** a free ROB entry, and room in the target reservation
   station (or LSU queue). If an instruction can't go, it and everything after
   it wait: if entry 0 can't go, nothing goes.
3. **Find each source operand** that the instruction uses
   ([table below](#which-sources-an-instruction-reads)):
   1. Scoreboard says **not busy** → the Register File value, `ready = 1`.
   2. Busy, and the ROB entry for that tag is **done** → the value from the
      ROB, `ready = 1`.
   3. Busy, and the tag is **on the CDB this cycle** → the CDB value,
      `ready = 1`. Without this check the result goes past while the
      instruction is still being inserted, and the entry waits forever (a
      *missed wake-up*).
   4. Otherwise → `ready = 0` with the producer's tag.
   5. *2-wide only:* if entry 1 reads entry 0's `rd`, it must use entry 0's
      **new** tag, not the Scoreboard's old answer.
   6. Unused sources are sent as `ready = 1`, so they never cause a wait.
4. **Allocate:** write the ROB entry (`pc`, `rd`, kind), update the Scoreboard
   (`rd` → new tag, unless `rd = x0`), and insert the micro-op into the
   station.
5. **Pop** what was dispatched.

Keep step 1 (decode) in its own `Decoder` module: it is the same for any back
end ([boundary](../conventions.md#front-end-and-back-end)), while steps 2–5
are specific to this out-of-order back end.

All of this can happen in one cycle in a first version. A pipeline register
between decode and dispatch can be added later if timing on an FPGA needs it.

## Decode table

RV32I opcodes (`instr[6:0]`) and where each goes:

| Opcode | Instructions | Format | Unit |
|---|---|---|---|
| `0110111` | `lui` | U | SIU |
| `0010111` | `auipc` | U | SIU |
| `0010011` | `addi slti sltiu xori ori andi slli srli srai` | I | SIU |
| `0110011` | `add sub sll slt sltu xor srl sra or and` | R | SIU (`funct7 = 0000001`: M extension → SIU1) |
| `1101111` | `jal` | J | Branch Unit |
| `1100111` | `jalr` | I | Branch Unit |
| `1100011` | `beq bne blt bge bltu bgeu` | B | Branch Unit |
| `0000011` | `lb lh lw lbu lhu` | I | LSU |
| `0100011` | `sb sh sw` | S | LSU |
| `0001111` | `fence`, `fence.i` | I | No unit, see below |
| `1110011` | `ecall ebreak mret`, `csrr*` | I | CSRs → Control Unit; others see below |
| anything else | | | Illegal instruction, see below |

**Instructions that need no unit** are given a ROB entry already marked *done*,
and commit handles them ([control flow](../control-flow.md)):

| Instruction | ROB entry |
|---|---|
| Unknown opcode / bad funct | `exception = 1`, `cause = 2` (illegal instruction) |
| `ecall` | `exception = 1`, `cause = 11` (environment call from M-mode) |
| `ebreak` | `exception = 1`, `cause = 3` (breakpoint) |
| `mret` | kind `mret`: at commit, redirect to `mepc` |
| `fence` | no effect (single core; stores already write in order at commit) |
| `fence.i` | kind `fence_i`: at commit, flush and refetch from `pc + 4` |

**Immediates** (all sign-extended from `instr[31]`):

| Format | Immediate bits |
|---|---|
| I | `instr[31:20]` |
| S | `{instr[31:25], instr[11:7]}` |
| B | `{instr[31], instr[7], instr[30:25], instr[11:8], 0}` |
| U | `{instr[31:12], 12'b0}` (not sign-extended further: it is already 32 bits) |
| J | `{instr[31], instr[19:12], instr[20], instr[30:21], 0}` |

## Which sources an instruction reads

Waiting on a register an instruction doesn't read creates a false dependency,
so look only at the sources it uses:

| Format | `rs1` | `rs2` | `rd` |
|---|---|---|---|
| R | ✓ | ✓ | ✓ |
| I (ALU, loads, `jalr`) | ✓ | | ✓ |
| S (stores) | ✓ | ✓ | |
| B (branches) | ✓ | ✓ | |
| U, J | | | ✓ |
| CSR (`csrrw/s/c`) | ✓ | | ✓ |
| CSR immediate (`csrrwi/si/ci`) | | | ✓ |

## Tests to have

- Decode: every RV32I instruction maps to the right unit, op, immediate and
  sources (a table-driven testbench).
- Dispatch with dependent instructions: an operand comes from each of the four
  places (register file, ROB, same-cycle CDB, tag).
- Back-pressure: ROB full, station full, buffer empty. Nothing is popped that
  wasn't dispatched.
