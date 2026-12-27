# Memory

The CPU has a cache for instructions and one for data. An arbiter joins them on one **32-bit Wishbone bus**, and behind
it is the [memory system](#memory-system) with the RAM, the flash and the UART. `Soc` connects all of it.

Every memory and I/O device is a plain 32-bit Wishbone slave, so adding or swapping one doesn't touch the CPU.

The caches are L1 caches, part of the core. `CorePrfV2` contains both. The arbiter, the decoder and the
devices are outside the core.

![Memory system: FrontEnd reads 64 bits from the ICache, the LSU 32 bits from the DCache. Both caches go into the interconnect, where the arbiter picks one and the decoder picks the device. The decoder drives the Wishbone bus to SPRAM, the UART, the flash and, later, TOHOST.](memory-system.svg)

## Ports

Of `CorePrfV2`, both 32-bit Wishbone masters. Both wait for their answer, so a memory may take one cycle or many.

| Port | Signals |
|---|---|
| Instructions | `ibus_*`: the [signals below](#wishbone-bus), without `DAT_O` and `ERR_I` |
| Data | `dbus_*`: the same, with `DAT_O` |

The [arbiter](#arbiter) joins them, so they can share one memory with one port. `Soc` and `tb_CorePrfV2` connect
them that way.

## Caches

Both are built and part of `CorePrfV2`.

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
| Tag | the address bits above, up to 25: `[25:11]` | `[25:10]` |
| Towards the core | 64 bits | 32 bits |
| Refill | 8 words, 11 cycles | 4 words, 7 cycles |
| Writes | none | write-through, no write-allocate |
| Block RAMs | 5, tags and data together | 3, tags and data together |

On the SPRAM a hit isn't faster than the memory itself. The ICache still pays off, because a 32-bit bus can't deliver
two instructions per cycle. The DCache only does once slow memory, such as the flash, sits on the bus: on the SPRAM a
load that misses waits for the whole line, and every store takes one cycle more than without it.

### ICache

It is one array of 256 rows, and a line is 4 rows. A row holds the tag and
two instructions (`[78:64]` tag, `[63:32]` odd word, `[31:0]` even word), so one read answers a fetch. The tag is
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
- **It ignores address bits 26 and up**, so fetch can never read a [device](mmio.md#address-map), not even after a wrong
  prediction.
- **Missing: `fence.i`**, which must clear every valid bit. Code written by stores (a boot loader) reaches memory,
  but the ICache may still hold the old code. **Missing: `ERR_I`.** A failed read would wait forever.

| Signal | Dir | Meaning |
|---|---|---|
| `read_address` [31:0] | in | 8-byte block to read |
| `read_request` | in | Take `read_address` at this clock edge. Not while a request waits, except with `read_done` |
| `fetched_data` [63:0] | out | The block, with `read_done`. The lower address is in `[31:0]` |
| `read_done` | out | The answer: 1 cycle after the request on a hit, 12 on a miss when the bus answers in one cycle |
| `CYC_O`, `STB_O`, `WE_O`, `ADR_O`, `SEL_O` | out | [Wishbone](#wishbone-bus) master, only reads. `ADR_O` is a byte address |
| `DAT_I`, `ACK_I`, `STALL_I` | in | The bus's answers |

### DCache

Loads work as in the ICache, with one 32-bit word per row. Two more states send a single request and end with its
`ACK`: `WRITE` for every store, `READ` for a load from a [device](mmio.md).

- **Write-through, no write-allocate.** Every store goes on the bus, and the LSU waits for its `ACK`. A store
  that hits also updates the line; one that misses leaves the cache alone. Memory is always up to date, so a
  line can be dropped at any time and nothing is ever written back.
- **Byte stores:** the LSU's `maskwren` becomes Wishbone `SEL_O`, and the block RAM's write mask changes only
  those bytes in the cache.
- **Store data isn't saved.** The LSU keeps `data_write` and `maskwren` the same until `write_done`. The address
  is saved, because the request lasts one cycle.
- **Devices go around it.** Address bit 26 says so (`uncached`, see the [address map](mmio.md#address-map)). Such an
  address skips the lookup, so it never hits and a store never changes a cached word. A load sends one read with the
  full address, and `DAT_I` goes straight to the LSU. The cache looks at the bit itself: the address decoder comes after
  it, too late to skip the lookup.
- **The tag stops at bit 25** because its 16 bits and the 32 data bits fill three block RAMs exactly.
- **A load from a device must not be speculative**, because reading a device can change it. The LSU only sends the
  oldest instruction, so this holds today. A faster LSU must keep these loads waiting until they are the oldest.
- **The LSU still picks a half of 64 bits**, so `CorePrfV2` gives it the word twice.

| Port | Dir | Meaning |
|---|---|---|
| `mem_address` [31:0], `mem_request` | in | A load or store, for one cycle. The next one only after its answer; after a store or a device load, one cycle later or more |
| `write_enable` | in | With `mem_request`. 1: store, 0: load |
| `data_write` [31:0], `maskwren` [3:0] | in | What to store and which bytes. Must stay the same until `write_done` |
| `fetched_data` [31:0] | out | The loaded word, with `read_done` |
| `read_done` | out | The load's answer: 1 cycle after the request on a hit, 8 on a miss and 2 from a device when the bus answers in one cycle |
| `write_done` | out | The store is in memory: 2 cycles after the request when the bus answers in one cycle |
| `CYC_O`, `STB_O`, `WE_O`, `ADR_O`, `SEL_O`, `DAT_O` | out | [Wishbone](#wishbone-bus) master. `ADR_O` is a byte address |
| `DAT_I`, `ACK_I`, `STALL_I` | in | The bus's answers |

### Block RAMs

| | Block RAMs |
|---|---:|
| `PrfBackEnd` | 22 |
| ICache | 5 |
| DCache | 3 |
| **Total** | **30 of 30** |

None are left, so a boot ROM can't be block RAM.

## Wishbone bus

Wishbone B4, **pipelined mode**, 32-bit data. Each cache is a master.

- **Pipelined, not classic.** Classic waits for each `ACK` before sending the next address, so a refill takes at
  least two cycles per word. In pipelined mode a master sends an address every cycle while `STALL` is 0, and the
  `ACK`s follow in order: the SPRAM delivers one word per cycle.
- **The [arbiter](#arbiter)** joins the two caches into one master.
- **The [address decoder](#address-decoder)** picks the slave from the address.
- **A slave needs only the signals below**, so a new memory or device is one small module.
  [Devices](mmio.md) has the address map and how to add one.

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

### Arbiter

`Arbiter` is a slave to the caches and one master to the bus. It starts nothing itself: it passes on the requests of
the cache that has the bus, and holds the other one back with `STALL`. The memory can't tell that there are two.

- **The DCache goes first**: the back end is waiting for it, while fetch still has instructions in its buffer.
- **It may not interrupt a refill of the ICache.** Requests go out before their `ACK`s are back, so the words on
  their way would go to the wrong cache. One flip-flop, `icache_had_bus`, remembers that a refill is running, and the
  ICache keeps the bus until its `CYC` drops. Everything else is combinational, so the arbiter adds no cycle.
- **The DCache needs no flip-flop**: it always goes first, so nothing can interrupt it.
- **Read data goes to both caches.** Only the one that gets the `ACK` uses it.

| Port | Dir | Meaning |
|---|---|---|
| `ibus_CYC_I`, `ibus_STB_I`, `ibus_ADR_I` | in | The ICache's requests. It only reads, so there is no `WE`, `SEL` or data |
| `ibus_DAT_O`, `ibus_ACK_O`, `ibus_STALL_O` | out | Its answers |
| `dbus_CYC_I`, `dbus_STB_I`, `dbus_WE_I`, `dbus_ADR_I`, `dbus_SEL_I`, `dbus_DAT_I` | in | The DCache's requests |
| `dbus_DAT_O`, `dbus_ACK_O`, `dbus_STALL_O` | out | Its answers |
| `CYC_O`, `STB_O`, `WE_O`, `ADR_O`, `SEL_O`, `DAT_O` | out | To the memory: the requests of the cache that has the bus |
| `DAT_I`, `ACK_I`, `STALL_I` | in | The memory's answers |

### Memory system

`MemorySystem` is everything behind the arbiter: the [address decoder](#address-decoder), the [RAM](#ram), the
[flash](mmio.md#flash), the [UART](mmio.md#uart), the [VGA](mmio.md#vga) and the [timer](mmio.md#timer). It contains only connections. The CPU sees one Wishbone slave.

- **Every request signal except `STB` goes to all devices.** The decoder makes a separate `STB` for each.
- **`INITIAL_SETUP(18)`** sets the UART's speed: 1 Mbit per second at 18 MHz. Change it together with the
  [clock](#clock-and-reset).

| Port | Dir | Meaning |
|---|---|---|
| `clk`, `rst` | in | `rst` is for the devices: the RAM has no reset |
| `CYC_I`, `STB_I`, `WE_I`, `ADR_I` [31:0], `SEL_I` [3:0], `DAT_I` [31:0] | in | The arbiter's [request](#wishbone-bus) |
| `DAT_O` [31:0], `ACK_O`, `STALL_O` | out | The answer. From the RAM: one cycle later, and `STALL_O` is 0. The [flash](mmio.md#flash) is slower and stalls, the [VGA](mmio.md#vga) stalls while the screen reads |
| `spi_cs_n`, `spi_sck_on`, `spi_mosi` | out | To the [flash chip](mmio.md#flash). `spi_sck_on` asks for a clock pulse; `Soc` makes it |
| `spi_miso` | in | From the flash chip |
| `uart_rx`, `uart_tx` | in, out | From and to the [PC](mmio.md#uart) |
| `vga_hs`, `vga_vs`, `vga_r`, `vga_g`, `vga_b` [3:0] | out | To the [monitor](mmio.md#vga) |
| `timer_interrupt`, `external_interrupt` | out | To the [CPU](execution-units.md#interrupts): from the timer and the UART |

### Address decoder

`MemoryDecoder` gives `STB` to one device, picked by address bits `[26:23]` (see the [address map](mmio.md#address-map)).
The other request signals go to every device: one without `STB` ignores them.

- **The numbers are in `cpu_pkg`** (`UART_BASE`, ...), so moving a device changes one line there.
- **An empty place goes to the RAM**, because every request needs an `ACK`. Even a correct program can fetch from such an
  address after a wrong prediction, and without an answer the ICache would wait forever. Later it becomes `ERR`, which
  causes an access fault trap.
- **The answer comes from the addressed device**, whatever `STB` is: an `ACK` is at least one cycle later than its
  request, and by then `STB` is often 0.
- **So a master must keep the address on the same device until its last `ACK`.** Both caches do: a refill stays inside
  one line, and everything else is a single request.

| Port | Dir | Meaning |
|---|---|---|
| `ADR_I` [26:0], `STB_I` | in | The arbiter's request |
| `DAT_O` [31:0], `ACK_O`, `STALL_O` | out | The answer to the arbiter |
| `ram_STB`, `flash_STB`, `uart_STB`, `vga_STB`, `timer_STB` | out | The request is for this device |
| `ram_DAT_I` [31:0], `ram_ACK_I`, `ram_STALL_I`, and the same for the others | in | The device's answer. Tie `ACK` and `STALL` to 0 for a device that doesn't exist yet |

### RAM

`Spram` is the 64 KB RAM, a Wishbone slave made of two SPRAM blocks side by side: 16,384 rows of 32 bits.

- **It takes a request every cycle and answers in the next one**, so `STALL_O` is always 0 and there is no state
  machine. One flip-flop, `ACK_O`, remembers that there was a request.
- **One port:** a cycle reads or writes, never both. Yosys only makes SPRAM if the code says so too (`else`).
- **`SEL_I` picks the bytes of a write.** A read always returns the whole word; the LSU takes what it needs.
- **It only sees the low 16 address bits.** The [address map](mmio.md#address-map) gives it more room, so it repeats every
  64 KB there. A program must stay below `0x0001_0000`: the DCache sees a repeated address as a different word, so it can
  return old data for it.
- **No reset, and it starts with unknown contents**, as SPRAM does.

| Port | Dir | Meaning |
|---|---|---|
| `CLK_I` | in | The clock |
| `CYC_I`, `STB_I`, `WE_I`, `SEL_I` [3:0], `DAT_I` [31:0] | in | The [request](#wishbone-bus) |
| `ADR_I` [15:0] | in | Byte address. Bits `[15:2]` pick the row |
| `DAT_O` [31:0], `ACK_O` | out | The answer, one cycle after the request |
| `STALL_O` | out | Always 0 |

## On the FPGA

The iCE40 UP5K has 128 KB of SPRAM in four blocks of 16K × 16 bits.

- **The other two blocks hold the [VGA](mmio.md#vga)'s picture.**
- **Two blocks side by side make the RAM**: one 32-bit Wishbone slave of 64 KB. It answers one cycle after the
  address and never stalls.
- **It has one port.** The arbiter shares it; the caches mean that happens only on misses.
- **It starts empty.** A boot loader copies the program from the board's flash chip. It runs
  from the flash through the ICache, so it needs no block RAM. The CPU starts there after a reset.
- **The flash's clock pin is an `SB_IO`** in `Soc`, because it changes on both edges of the clock.

### Clock and reset

The board's crystal gives 12 MHz. A PLL, a circuit in the FPGA that makes one clock out of another, turns it into the
18 MHz of everything inside `Soc`, `cpu_clk`.

- **It makes 36 MHz and halves it**, so both halves of the cycle are equally long, which the flash's clock pin needs. A
  clock below 16 MHz isn't possible without halving.
- **The CPU stays in reset until the PLL's `LOCK` is 1.** Before that the clock isn't stable. So it also starts by itself
  after a power-on.
- **Reset goes through two flip-flops**, because the button and `LOCK` can change at any moment. Without them one part of
  the CPU could leave reset a cycle before another.
- **For another clock,** change the PLL's settings (`icepll` calculates them) and the UART's `INITIAL_SETUP`.
