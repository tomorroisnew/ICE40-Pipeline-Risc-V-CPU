# one-width-prf: result bus (write-back)

**Status:** ✅ implemented and tested for the ALU, BRU and LSU; the CSR unit and
MDU join in phase 5 ([later](#later)) ·
**Roadmap:** [phase 2](roadmap.md#phase-2-minimal-core) ·
**Module:** `PrfResultBus` ([source](../../../src/core/backend/one-width-prf/PrfResultBus.sv),
[test](../../../tb/core/tb_PrfResultBus.sv))

When a unit finishes, the result bus announces its result to the whole back end.
It carries **one result per cycle**, because the PRF has one write port. It is
purely combinational: a multiplexer that picks one unit. The listeners store the
result at the rising edge that ends the cycle.

## Interface

| Signal | Dir | From / to | Meaning |
|---|---|---|---|
| `ALU1`, `BRU`, `LSU` | in | [Units](execution-units/README.md) | Each unit's result, a `cpu_pkg::prf_exec_result_t` (below) |
| `taken` [7:0] | out | Units | This unit's result went out. One bit per unit number: `taken[cpu_pkg::LSU]` |
| `wb_done` | out | Everyone | There is a result this cycle. The PRF calls it `wrenable`, the dispatcher and issue queue `wb_valid` |
| `wb_rob_idx`, `wb_flush` | out | ROB | Which instruction, and whether it must flush at commit |
| `wb_pd` | out | PRF, dispatcher, issue queue | Register it writes |
| `wb_value` | out | PRF | The value |

### The packet

Every unit has the same output, `prf_exec_result_t`:

| Field | Width | Meaning |
|---|---|---|
| `done` | 1 | A result is ready this cycle |
| `rob_idx` | 3 | Copied from the issued instruction |
| `flush` | 1 | A mispredict (later also a fault) |
| `pd` | 6 | Copied from the issued instruction; p0 = writes nothing |
| `value` | 32 | What the unit computed |

`pd` and `value` travel with `rob_idx`, because all of them need the same choice
of unit. An instruction without a destination needs no extra flag: the PRF
ignores writes to p0, p0 is never busy, and nothing waits on it.

A mispredict's target is not in the packet: the BRU
[keeps it](execution-units/bru.md#redirect-register) and sends it straight to the
front end.

## Who listens

| Listener | Uses | What it does |
|---|---|---|
| [PRF](physical-register-file.md) | `wb_pd`, `wb_value` | Stores the value |
| [Issue queue](issue-queue.md) | `wb_pd` | Wakes up entries waiting on that register |
| [Dispatcher](dispatcher.md) | `wb_pd` | Clears `busy[wb_pd]`, for instructions renamed later |
| [ROB](reorder-buffer.md) | `wb_rob_idx`, `wb_flush` | Marks the instruction done, and whether it must flush at commit |

**Why not wait for commit?** Write-back says a value is ready to use, in any
order. Commit says an instruction is permanent, in program order. Waiting for
commit would leave a finished value unused behind a slow, unrelated
instruction.

## Two results in one cycle

The priority is **LSU, then BRU, then ALU**. The winner gets its `taken` bit. A
unit that is `done` but not `taken` **holds its result** in a register and offers
it again the next cycle. Until it is taken, the unit can't start another
instruction, so it tells the [issue queue](issue-queue.md):

```
unit --done--> result bus --taken--> unit --unit_ready--> issue queue
```

| The unit is… | `done` | `taken` | `unit_ready` |
|---|---|---|---|
| Idle | 0 | 0 | 1 |
| Finished, result went out | 1 | 1 | 1 |
| Finished, lost the bus | 1 | 0 | **0** |
| Still working (MDU, LSU) | 0 | 0 | **0** |

The issue queue doesn't read `taken` itself: 0 can mean idle or stuck, and only
the unit knows which. It just looks up one bit per unit, so it knows nothing about
latencies or the bus, and adding a unit doesn't change it.

A 1-cycle unit does it like this
([ALU](execution-units/alu.md#holding-a-result)):

```systemverilog
assign result     = held.done ? held : computed;
assign unit_ready = !(result.done && !taken[cpu_pkg::ALU1]);

always_ff @(posedge clk)
    if (rst || flush)     held <= '0;
    else if (!unit_ready) held <= result;   // lost the bus: keep it
    else                  held <= '0;
```

- **The register is only used after losing.** A result that wins goes straight
  out, so holding costs no time when there is no collision. Sending every result
  through a register would delay dependent instructions by a cycle.
- **The result is held, not the inputs:** the operands come straight from the PRF
  and change at the next edge.
- **The cost** is about 43 flip-flops per 1-cycle unit, and a long path:
  `done` → `taken` → `unit_ready` → the issue queue's choice, all in one cycle.

**The alternative** is to reserve the bus: a slow unit says one cycle ahead that it
will finish, and 1-cycle units then refuse new instructions. It needs no holding
registers, and the results come out in the same cycles, but every slow unit must
know its finish a cycle early. Switch to it if the path above limits the clock; the
issue queue stays the same.

In phase 2 the ALU is alone and always taken: tie `BRU` and `LSU` to 0 and
`unit_ready` to 1.

## Rules

- **One result per issued instruction**, stores included (with p0: it only
  marks the store ready to commit). Instructions that need no unit never use
  the bus; they will be marked done at dispatch
  ([later](reorder-buffer.md#later)).
- **After a flush, nothing older reaches the bus:** each unit cancels what it
  was doing.

## Cost

88 LUTs with three units, most of them the 32-bit `value` multiplexer. No
flip-flops.

## Tests

`make test MODULE=PrfResultBus WAVES=0`: every combination of finished units,
every packet bit of every unit, 20,000 random cases, and 20,000 cycles of units
that hold their result until `taken` (each result comes out exactly once, in
order). The synthesized gates pass the same test.

## Later

- **Phase 5:** inputs for the CSR unit and the MDU, and a 4-bit `code` beside
  `flush` for exceptions ([codes](reorder-buffer.md#flush-codes)).
- **Tests for the whole back end:**
  - a divide finishing while ALU instructions are waiting: nothing lost;
  - a divide and a load finishing together: the load first, then the divide;
  - a flush during a divide: no result appears afterwards.
