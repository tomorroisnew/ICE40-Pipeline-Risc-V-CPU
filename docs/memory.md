# Memory

Only the fetch port exists today. The rest is the plan.

## Ports

Both answer one cycle after the address, like the FPGA's RAMs.

| Port | Signals |
|---|---|
| Fetch, 64-bit | `instructionAddress` → `fetchedInstruction` |
| Data, 32-bit (with the LSU) | `addr`, `we`, `wstrb` [3:0] (which bytes to write), `wdata` → `rdata` |

## Address map

| Address | What |
|---|---|
| `0x0000_0000` – `0x0000_FFFF` | RAM: code, data and stack together, as GCC produces them. Reset starts at 0 |
| `0x1000_0000` | `TOHOST`: writing 1 ends a test as passed, any other odd value as failed |
| `0x1000_0004` | `CONSOLE`: prints the byte written to it |
| anything else | Error: causes a trap |

A **memory mapper** between the LSU and memory picks the region, and tells the LSU early whether an
address is I/O or doesn't exist.

## On the FPGA

The iCE40 UP5K has 128 KB of SPRAM, enough for code and data. Two differences from simulation:

- **One port instead of two.** The LSU goes first, and fetch waits a cycle. The instruction buffer hides
  most of that. The back end takes the memory with
  [`fetch_blocked`](frontend.md#giving-the-memory-to-the-back-end).
- **It starts empty.** A small boot loader copies the program from the board's flash chip.
