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

Works; 1 cycle. Two modules, so another back end can reuse the first:

- **`Alu`** (shared, combinational) only computes.
- **`PrfAlu`**: the interface above around it. A result that isn't taken goes into a register,
  `held`, and is offered again every cycle until it is.

### Alu

| Signal | Dir | Meaning |
|---|---|---|
| `instruction`, `pc` [31:0] | in | The instruction and its address |
| `rs1_value`, `rs2_value` [31:0] | in | Register values |
| `result` [31:0] | out | |

It chooses its two operands first, so register, immediate and upper-immediate instructions share the same
hardware. It can still shrink: `-`, `<` and the shifts could share one adder and one shifter.

## BRU (planned)

Branches and jumps; 1 cycle. Extra ports: `rob_head` in, `redirect_pc` out.

- Works out the real next address: `address + imm`, `(rs1 + imm) & ~1` for `jalr`, or `address + 4`
  if a branch isn't taken.
- Compares it with the guess: `pred_taken ? address + imm : address + 4`. If they differ, its
  result has `flush` = 1.
- `jal` and `jalr` write `address + 4` to `rd`.
- **It remembers the right address until the flush.** One register is enough: if a second wrong
  branch shows up, keep the older one (compare `rob_idx - rob_head`), because the younger one will be
  thrown away.

## LSU (planned)

Loads and stores. **A store may only write memory at commit**, because a flush can't undo a write.

- Memory accesses sit in a 4-entry queue in program order, entered at dispatch.
- **Stores** send their result once the address is known. When the ROB commits them, they write memory.
- **Loads** run when they are the oldest in that queue. A load from an I/O address also waits
  until it is the oldest in the ROB.
- Extra connections: the [data port](memory.md), `rob_head`, a "store commits now" signal from the
  ROB, and queue entry and full signals to the dispatcher.

## CSR unit (planned)

Control registers and traps; 1 cycle. `rd` gets the old value.

- CSR instructions must wait until they are the oldest, because their write can't be undone either.
- **Traps** (illegal instruction, bad address, `ecall`, ...) work like a wrong guess: the instruction
  is marked, and when it is the oldest, everything is flushed. But it doesn't commit. Its address goes
  to `mepc`, the reason to `mcause`, and fetch restarts at `mtvec`. `mret` goes back to `mepc`.

## MDU (planned)

Multiply (about 3 cycles, on the DSP blocks) and divide (about 33, one bit per cycle), one at a time.
Dividing by zero gives all ones, and the remainder is the dividend; it is not an error.
