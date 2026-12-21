# Memory

The CPU has both ports. The memory behind them doesn't exist yet, only a simple one in `tb_CorePrf`.

The plan: a cache on each port, and both caches on one **32-bit Wishbone bus**. Every memory and I/O device is
then a plain 32-bit Wishbone slave, so adding or swapping one doesn't touch the CPU.

The caches are L1 caches, part of the core: `CorePrf` will contain them, and its memory ports become two Wishbone
master ports. The arbiter, the decoder and the devices are outside the core.

![Memory system: FrontEnd reads 64 bits from the ICache, the LSU 32 bits from the DCache. Both caches go into the interconnect, where the arbiter picks one and the decoder picks the device. The decoder drives the Wishbone bus to SPRAM, TOHOST, CONSOLE and, later, the flash.](memory-system.svg)

## Ports

Both answer one cycle after the address, like the FPGA's RAMs.

| Port | Signals |
|---|---|
| Fetch, 64-bit | `instructionAddress` → `fetchedInstruction` |
| Data: reads 64 bits, writes up to 32 | `mem_address`, `write_enable`, `maskwren` [3:0] (which bytes to write), `data_write` → `data_read`, `read_done`, `write_done` |

**Today they share one memory**, so it serves one of them per cycle. While `fetch_blocked` is 1, it takes the data
port's address, otherwise fetch's. `write_done` is 1 in the cycle of the write, `read_done` in the cycle after a
read's address, together with `data_read`.

With the caches each port gets its own, and `fetch_blocked` goes away. Fetch gains a signal that makes it wait on
a miss; the data port already has `read_done` and `write_done`.

## Caches (planned)

The bus is 32 bits wide, but fetch reads two instructions, 64 bits, every cycle. The **ICache** keeps fetch at
that speed: it is 64 bits wide towards fetch and fills its lines one 32-bit word at a time. The **DCache** is
32 bits wide, like the bus.

- **Fetch and the LSU only compete on a miss.** A hit is answered by the cache alone, so both can run in the
  same cycle.
- **A hit takes one cycle**, like the memory now. The tag and the data are read together, and the tag is
  compared in the cycle they come out.
- **Direct-mapped:** the index bits of the address pick the only line a block can be in. One block RAM read
  answers, and there is nothing to choose on a refill.
- **Valid bits are flip-flops; tags and data are block RAM.** A block RAM can't be reset or cleared at once, but
  reset and `fence.i` must empty a cache in one cycle.
- **A refill that has started finishes**, even if a flush makes it useless. That is simpler than stopping a bus
  cycle halfway, and the line is often needed again soon.

| | ICache | DCache |
|---|---|---|
| Size | 2 KB | 1 KB |
| Lines | 64 × 32 bytes | 64 × 16 bytes |
| Offset, index | `[4:0]`, `[10:5]` | `[3:0]`, `[9:4]` |
| Tag | the address bits above, up to 16 | the same |
| Towards the core | 64 bits | 32 bits |
| Refill | 8 words, about 10 cycles | 4 words, about 6 cycles |
| Writes | none | write-through, no write-allocate |
| Block RAMs | 4 data + 1 tags | 2 data + 1 tags |

On the SPRAM a hit isn't faster than the memory itself. The caches pay off by giving each port its own path,
and once slow memory, such as the flash, sits on the bus.

### ICache

- **Data in two 32-bit halves**, one for even words and one for odd words. A fetch reads both at the same
  index; a refill writes one word per beat into one half. Each half has one write, as block RAM needs.
- **Fetch addresses are 8-byte aligned**, so both instructions of a fetch are always in the same line.
- **On a miss, fetch waits** and asks for the same address again, as it does for `fetch_blocked` now.
- **A redirect during a refill** lets the refill finish, but its block isn't handed to fetch.
- **`fence.i` clears every valid bit.** Code written by stores (a boot loader) reaches memory, but the ICache
  may still hold the old code.

### DCache

- **Write-through, no write-allocate.** Every store goes on the bus, and the LSU waits for its `ACK`. A store
  that hits also updates the line; one that misses leaves the cache alone. Memory is always up to date, so a
  line can be dropped at any time and nothing is ever written back.
- **Byte stores:** the LSU's `maskwren` becomes Wishbone `SEL`. Inside the cache, either the block RAM's
  write mask writes only those bytes, or the cache merges them into the word it read for the tag check and
  writes the whole word. Check with `make synth` that the mask costs no extra block RAMs.
- **I/O goes around it.** Addresses from `0x1000_0000` are never cached: each load or store is one bus access.
  The core decides this from the address alone.
- **I/O loads must not be speculative**, because reading a device can change it. The LSU only sends the oldest
  instruction, so this holds today. A faster LSU must keep I/O loads waiting until they are the oldest.
- **The LSU reads 32 bits instead of 64**, so its `data_read` shrinks. Misaligned accesses trap.

### Block RAMs

| | Block RAMs |
|---|---:|
| `CorePrf` now | 22 |
| ICache | 5 |
| DCache | 3 |
| **Total** | **30 of 30** |

None are left, so a boot ROM can't be block RAM.

## Wishbone bus (planned)

Wishbone B4, **pipelined mode**, 32-bit data. Each cache is a master.

- **Pipelined, not classic.** Classic waits for each `ACK` before sending the next address, so a refill takes at
  least two cycles per word. In pipelined mode a master sends an address every cycle while `STALL` is 0, and the
  `ACK`s follow in order: the SPRAM delivers one word per cycle.
- **The arbiter** gives the bus to one master for its whole bus cycle (`CYC` high), so a refill is never split.
  If both ask in the same cycle, the DCache goes first: the back end is waiting for it, while fetch still has
  instructions in its buffer.
- **The address decoder** picks the slave from the address, and answers `ERR` itself when no slave has it. An
  `ERR` becomes an access fault trap.
- **A slave needs only the signals below**, so a new memory or device is one small module.

Signals, as the master sees them:

| Signal | Dir | Meaning |
|---|---|---|
| `CYC_O` | out | A bus cycle is in progress: this master owns the bus. One refill is one bus cycle |
| `STB_O` | out | This cycle carries a request |
| `WE_O` | out | 1: write, 0: read |
| `ADR_O` [31:2] | out | Word address |
| `SEL_O` [3:0] | out | Which bytes. All four for reads |
| `DAT_O` [31:0] | out | Data to write |
| `DAT_I` [31:0] | in | Data read, valid with `ACK_I` |
| `ACK_I` | in | One request is done. One per request, in order |
| `STALL_I` | in | The slave can't take a request this cycle: keep `STB_O` and the address |
| `ERR_I` | in | The request failed. Comes instead of `ACK_I` |

## Address map

| Address | What | Cached |
|---|---|---|
| `0x0000_0000` – `0x0000_FFFF` | RAM: code, data and stack together, as GCC produces them. Reset starts at 0 | yes |
| `0x1000_0000` | `TOHOST`: writing 1 ends a test as passed, any other odd value as failed | no |
| `0x1000_0004` | `CONSOLE`: prints the byte written to it | no |
| anything else | Error: `ERR` on the bus, causes a trap | no |

## On the FPGA

The iCE40 UP5K has 128 KB of SPRAM in four blocks of 16K × 16 bits.

- **Two blocks side by side make the RAM**: one 32-bit Wishbone slave of 64 KB. It answers one cycle after the
  address and never stalls.
- **It has one port.** The arbiter shares it; the caches mean that happens only on misses.
- **It starts empty.** A boot loader copies the program from the board's flash chip. With no block RAM left, it
  is a small hardware state machine, or code run from the flash through the ICache.
- **The flash** can later be a slave too. It takes tens of cycles per word, which only works behind a cache.
