# Memory

The CPU has a cache for instructions and one for data, each with its own Wishbone port. The memory behind them doesn't
exist yet, only a simple one in `tb_CorePrfV2`.

The plan: both caches on one **32-bit Wishbone bus**. Every memory and I/O device is
then a plain 32-bit Wishbone slave, so adding or swapping one doesn't touch the CPU.

The caches are L1 caches, part of the core. `CorePrfV2` contains both. The arbiter, the decoder and the
devices are outside the core.

![Memory system: FrontEnd reads 64 bits from the ICache, the LSU 32 bits from the DCache. Both caches go into the interconnect, where the arbiter picks one and the decoder picks the device. The decoder drives the Wishbone bus to SPRAM, TOHOST, CONSOLE and, later, the flash.](memory-system.svg)

## Ports

Of `CorePrfV2`, both 32-bit Wishbone masters. Both wait for their answer, so a memory may take one cycle or many.

| Port | Signals |
|---|---|
| Instructions | `ibus_*`: the [signals below](#wishbone-bus-planned), without `DAT_O` and `ERR_I` |
| Data | `dbus_*`: the same, with `DAT_O` |

In the testbench they share one memory with one port, through a model of the planned arbiter.

## Caches

Both are built and part of `CorePrfV2`. One thing is missing: the DCache can't send device addresses around the
cache yet.

The bus is 32 bits wide, but fetch reads two instructions, 64 bits, every cycle. The **ICache** keeps fetch at
that speed: it is 64 bits wide towards fetch and fills its lines one 32-bit word at a time. The **DCache** is
32 bits wide, like the bus.

- **Fetch and the LSU only compete on a miss.** A hit is answered by the cache alone, so both can run in the
  same cycle.
- **A hit takes one cycle.** The tag and the data are read together, and the tag is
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
| Tag | the address bits above, up to 15 | the same |
| Towards the core | 64 bits | 32 bits |
| Refill | 8 words, 11 cycles | 4 words, 7 cycles |
| Writes | none | write-through, no write-allocate |
| Block RAMs | 5, tags and data together | 3, tags and data together |

On the SPRAM a hit isn't faster than the memory itself. The ICache still pays off, because a 32-bit bus can't deliver
two instructions per cycle. The DCache only does once slow memory, such as the flash, sits on the bus: on the SPRAM a
load that misses waits for the whole line, and every store takes one cycle more than without it.

### ICache

It is one array of 256 rows, and a line is 4 rows. A row holds the tag and
two instructions (`[68:64]` tag, `[63:32]` odd word, `[31:0]` even word), so one read answers a fetch. The tag is
the same in all 4 rows of a line; that costs no extra block RAM.

| State | What it does | Next |
|---|---|---|
| `IDLE` | Looks up what fetch asks for. A hit is answered in the next cycle | A miss: `REFILL` |
| `REFILL` | Reads the 8 words of the line, in order | The 8th `ACK`: `DONE` |
| `DONE` | Looks up the saved address again. Now it hits | `IDLE` |

- **Two counters in `REFILL`:** `sent` makes the address and stops `STB_O` after 8 requests; `received` picks where
  the arriving word goes. They differ, because a request goes out before the last answer is back.
- **One valid bit per line** (`valid_line`). It is cleared when the first word arrives and set by the 8th.
- **It never reads and writes in the same cycle**, so the array is `no_rw_check`. Answering hits during a refill
  would break that.
- **On a miss, fetch waits:** it sends no new request until `read_done`. The cache saves the address, because the
  fetcher's moves on.
- **A redirect during a refill** changes nothing here: the cache still answers, and the fetcher drops the block.
- **Only for addresses below 64 KB:** bits 16 and up are ignored.
- **Missing: `fence.i`**, which must clear every valid bit. Code written by stores (a boot loader) reaches memory,
  but the ICache may still hold the old code. **Missing: `ERR_I`.** A failed read would wait forever.

| Signal | Dir | Meaning |
|---|---|---|
| `read_address` [31:0] | in | 8-byte block to read |
| `read_request` | in | Take `read_address` at this clock edge. Not while a request waits, except with `read_done` |
| `fetched_data` [63:0] | out | The block, with `read_done`. The lower address is in `[31:0]` |
| `read_done` | out | The answer: 1 cycle after the request on a hit, 12 on a miss when the bus answers in one cycle |
| `CYC_O`, `STB_O`, `WE_O`, `ADR_O`, `SEL_O` | out | [Wishbone](#wishbone-bus-planned) master, only reads. `ADR_O` is a byte address |
| `DAT_I`, `ACK_I`, `STALL_I` | in | The bus's answers |

### DCache

Loads work as in the ICache, with one 32-bit word per row. Stores have their own state, `WRITE`: one bus write,
which ends with its `ACK`.

- **Write-through, no write-allocate.** Every store goes on the bus, and the LSU waits for its `ACK`. A store
  that hits also updates the line; one that misses leaves the cache alone. Memory is always up to date, so a
  line can be dropped at any time and nothing is ever written back.
- **Byte stores:** the LSU's `maskwren` becomes Wishbone `SEL_O`, and the block RAM's write mask changes only
  those bytes in the cache.
- **Store data isn't saved.** The LSU keeps `data_write` and `maskwren` the same until `write_done`. The address
  is saved, because the request lasts one cycle.
- **I/O goes around it (planned).** Addresses from `0x1000_0000` are never cached: each load or store is one bus access.
  The core decides this from the address alone. Until then, a device load reads RAM instead, and a device store can
  change a cached word.
- **I/O loads must not be speculative**, because reading a device can change it. The LSU only sends the oldest
  instruction, so this holds today. A faster LSU must keep I/O loads waiting until they are the oldest.
- **The LSU still picks a half of 64 bits**, so `CorePrfV2` gives it the word twice.

| Port | Dir | Meaning |
|---|---|---|
| `mem_address` [31:0], `mem_request` | in | A load or store, for one cycle. The next one only after its answer |
| `write_enable` | in | With `mem_request`. 1: store, 0: load |
| `data_write` [31:0], `maskwren` [3:0] | in | What to store and which bytes. Must stay the same until `write_done` |
| `fetched_data` [31:0] | out | The loaded word, with `read_done` |
| `read_done` | out | The load's answer: 1 cycle after the request on a hit, 8 on a miss when the bus answers in one cycle |
| `write_done` | out | The store is in memory: 2 cycles after the request when the bus answers in one cycle |
| `CYC_O`, `STB_O`, `WE_O`, `ADR_O`, `SEL_O`, `DAT_O` | out | [Wishbone](#wishbone-bus-planned) master. `ADR_O` is a byte address |
| `DAT_I`, `ACK_I`, `STALL_I` | in | The bus's answers |

### Block RAMs

| | Block RAMs |
|---|---:|
| `PrfBackEnd` | 22 |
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
- **It is a slave to the caches and one master to the bus.** It starts nothing itself: it passes on the owner's
  signals, returns `ACK` only to the owner, and holds the other cache back with `STALL`. The memory can't tell that
  there are two caches. The ICache only reads, so its side needs no `WE`, `SEL` or `DAT_O`.
- **The owner is kept until `CYC` drops**, not until the last `STB`: `ACK`s may still be on their way, and they
  would go to the wrong cache.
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

### Using someone else's core

A finished Wishbone core (a UART, for example) may differ from this bus:

| Difference | What to do |
|---|---|
| An extra output (`RTY_O`, tags) | Leave it open, if the core never needs it answered |
| An extra input (`CTI_I`, `BTE_I`, `LOCK_I`) | Tie it to 0. An open input has no defined value |
| `ERR_O` or `RTY_O` can come instead of `ACK_O` | Count it as an answer, or the CPU waits forever. `ERR_O` goes to `ERR_I` once the caches have it |
| Classic mode: no `STALL` | Make it: `stall = cyc && !ack` holds each request until its `ACK` |
| Word addresses | Connect `ADR[31:2]` |
| 8-bit data | Connect the lowest byte, one register per word |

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
