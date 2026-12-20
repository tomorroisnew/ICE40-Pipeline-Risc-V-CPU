# Memory

The CPU has both ports. The memory behind them doesn't exist yet, only a simple one in `tb_CorePrf`.

## Ports

Both answer one cycle after the address, like the FPGA's RAMs.

| Port | Signals |
|---|---|
| Fetch, 64-bit | `instructionAddress` → `fetchedInstruction` |
| Data: reads 64 bits, writes up to 32 | `mem_address`, `write_enable`, `maskwren` [3:0] (which bytes to write), `data_write` → `data_read`, `read_done`, `write_done` |

**They share one memory**, so it serves one of them per cycle. While `fetch_blocked` is 1, it takes the data port's
address, otherwise fetch's. `write_done` is 1 in the cycle of the write, `read_done` in the cycle after a read's
address, together with `data_read`.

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

The iCE40 UP5K has 128 KB of SPRAM, enough for code and data.

- **It has one port.** That is why the LSU goes first and fetch waits a cycle. The instruction buffer
  [hides most of that](frontend.md#giving-the-memory-to-the-back-end).
- **It starts empty.** A small boot loader copies the program from the board's flash chip.
