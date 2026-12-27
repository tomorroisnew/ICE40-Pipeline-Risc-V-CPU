# Devices (MMIO)

A program talks to a device the way it talks to memory: with loads and stores. Some addresses belong to a device
instead of RAM. That is **memory-mapped I/O**, and it needs no new instructions.

```c
#define UART_SEND (*(volatile unsigned *)0x0400000C)
UART_SEND = 'H';               // a store, but it prints a letter
```

`volatile` tells the compiler to really do every access, in order. Without it, it may skip one or keep the value in a
register.

```mermaid
flowchart LR
    C[DCache] --> A[Arbiter] --> D{Address decoder}
    D -- "0x0000_0000" --> R[RAM]
    D -- "0x0400_0000" --> X[Device]
```

## Address map

An address has three parts:

| Bits | Meaning | Who looks at it |
|---|---|---|
| `[31:27]` | Ignored | nobody |
| `[26]` | 0: cached, 1: uncached | the [DCache](memory.md#dcache) and the address decoder |
| `[25:23]` | Which of the 8 devices | the address decoder |
| `[22:0]` | The place inside the device: 8 MB | the device |

That makes 8 cached and 8 uncached places. The base of place `n` is `n × 0x0080_0000`, plus `0x0400_0000` if it is
uncached.

- **A device sees only the low bits**, so it works at any base. They need no subtraction, because every base is a
  multiple of 8 MB.
- **Moving a device changes one line in `cpu_pkg.sv`**, adding one also a line in the
  [address decoder](memory.md#address-decoder). The caches look at bit 26 alone.
- **The cached side is for plain memory**, such as RAM and flash. A device's value can change by itself, so it belongs on
  the uncached side.
- **8 MB is half of the board's flash chip.** Bigger places would need longer tags, and the DCache's block RAMs have no
  bit left.
- **A smaller device appears again and again** inside its 8 MB: the RAM every 64 KB.

| Address | What | Cached | Built |
|---|---|---|---|
| `0x0000_0000` | [RAM](memory.md#ram), 64 KB: code, data and stack together, as GCC produces them | yes | yes |
| `0x0080_0000` | [Flash](#flash), the first 8 MB. Read only | yes | yes |
| `0x0400_0000` | [UART](#uart): text to and from a PC | no | yes |
| `0x0480_0000` | [VGA](#vga): the picture on a monitor | no | yes |
| `0x0500_0000` | `TOHOST`, for simulation: writing 1 ends a test as passed, any other odd value as failed | no | no |
| `0x0580_0000` | [Timer](#timer): counts clock cycles | no | yes |
| an empty place | The RAM answers. Later: `ERR` on the bus, which causes a trap | | |

## Rules for a device

A device is a [Wishbone](memory.md#wishbone-bus) slave.

- **One `ACK_O` for every request it takes**, reads and writes, in order. A request is `CYC_I && STB_I && !STALL_O`.
  A missing `ACK_O` stops the CPU forever.
- **`DAT_O` is valid together with `ACK_O`.**
- **`STALL_O` is 0** if it can take a request every cycle. Never leave it open.
- **One register per word**: offsets `0x0`, `0x4`, `0x8`. Then every register can be read with `lw`.
- **Bit 26 of its base is 1**, unless it is plain memory.
- **A read may change something**, such as taking a character out of a buffer. So a load from a device must not run
  before it is certain.

## Using someone else's core

A finished Wishbone core (a UART, for example) may differ from this bus:

| Difference | What to do |
|---|---|
| An extra output (`RTY_O`, tags) | Leave it open, if the core never needs it answered |
| An extra input (`CTI_I`, `BTE_I`, `LOCK_I`) | Tie it to 0. An open input has no defined value |
| `ERR_O` or `RTY_O` can come instead of `ACK_O` | Count it as an answer, or the CPU waits forever. `ERR_O` goes to `ERR_I` once the caches have it |
| Classic mode: no `STALL` | Make it: `stall = cyc && !ack` holds each request until its `ACK` |
| Word addresses | Connect `ADR[31:2]` |
| 8-bit data | Connect the lowest byte, one register per word |

## The devices

Each device gets a section here: what it does, its registers and its ports.

### Flash

The board's flash chip looks like slow, read-only memory: a load or a fetch from `0x0080_0000 + n` returns byte `n` of the
chip. The controller, `spixpress`, turns each bus read into the chip's read command: 8 bits of command (`03h`), 24 bits of
address, then 32 bits of data come back, one bit per clock cycle. It was
written by Dan Gisselquist of [ZipCPU](https://github.com/ZipCPU/qspiflash) and is used unchanged, under the LGPL v3
([credits](../README.md#credits)).

- **It only makes sense behind the caches.** One word takes 67 cycles. The next word in a row takes 32, because the chip
  keeps sending without a new command: 163 cycles for a DCache line, 291 for an ICache line.
- **It stalls while it reads**, so it holds one request at a time.
- **Stores do nothing** in the chip, but get their `ACK`. A line already in the DCache does change, until it is replaced.
- **Bytes are swapped in `MemorySystem`.** The controller puts the first byte on top, RISC-V wants it at the bottom.
- **`spi_sck_on` isn't the clock.** It asks for one pulse in the next cycle, and the `SB_IO` pin in `Soc` makes it: low in
  the first half of the cycle, high in the second.
- **It doesn't wake the chip up.** The FPGA can put the chip to sleep after loading its bitstream; `icepack -s` turns that
  off. Without it every read returns garbage.
- **The bitstream is at the start of the chip.** Programs go 1 MB in, at `0x0090_0000`.

| Port | Dir | Meaning |
|---|---|---|
| `i_clk`, `i_reset` | in | Clock and reset |
| `i_wb_cyc`, `i_wb_stb`, `i_wb_we`, `i_wb_data` [31:0] | in | The [request](memory.md#wishbone-bus) |
| `i_wb_addr` [21:0] | in | Word address in the chip |
| `i_cfg_stb` | in | Sends other commands, such as erase. Not used: 0, with `OPT_CFG` = 0 |
| `o_wb_data` [31:0], `o_wb_ack`, `o_wb_stall` | out | The answer. The first byte is in `[31:24]` |
| `o_spi_cs_n`, `o_spi_mosi` | out | To the chip: selected when 0, and the command bits |
| `o_spi_sck` | out | 1: one clock pulse in the next cycle |
| `i_spi_miso` | in | The data bits from the chip |

### UART

Text to and from a PC, over the board's USB cable. A UART sends a byte over one wire, one bit after the other: a 0 to start,
8 bits with the lowest first, and a 1 to stop. There is no clock wire, so both sides must agree on the speed: 1 Mbit per
second, which is 18 clock cycles per bit at 18 MHz. A byte takes 180 cycles.

It is `wbuart`, written by Dan Gisselquist of [ZipCPU](https://github.com/ZipCPU/wbuart32), under the GPL v3 and with small
changes ([credits](../README.md#credits)).

| Address | Register | Read | Write |
|---|---|---|---|
| `0x0400_0000` | Setup | The settings | Empties both buffers. The speed can't change |
| `0x0400_0004` | Status | Bit 0: a byte has arrived. Bit 16: there is room to send | Nothing |
| `0x0400_0008` | Receive | Bits `[7:0]`: the oldest byte, and takes it out of the buffer. Bit 8 is 1: there was none | Not needed |
| `0x0400_000C` | Send | Not needed | Bits `[7:0]`: sends this byte |

```c
#define UART ((volatile unsigned *)0x04000000)

void print(const char *s) {
    for (; *s; s++) {
        while (!(UART[1] & 0x10000)) {}     // wait for room
        UART[3] = *s;
    }
}

int read_char(void) {
    unsigned c;
    do c = UART[2]; while (c & 0x100);      // wait for a byte
    return c & 0xFF;
}
```

- **Two small buffers**, one per direction, so the program and the wire don't have to keep the same pace. Each holds 3
  bytes. Bigger ones would become block RAM, and none is left.
- **Bytes can get lost silently.** One that is sent without room, or arrives while the buffer is full, is dropped. When
  the PC sends without a pause, the buffer is full after 540 cycles.
- **It never stalls** and answers after two cycles.
- **It can [interrupt](execution-units.md#interrupts) the CPU** as long as a byte is waiting, so a program doesn't have to
  keep asking. The handler reads until bit 8 is 1. It has 540 cycles before a byte can get lost.

| Port | Dir | Meaning |
|---|---|---|
| `i_clk`, `i_reset` | in | Clock and reset |
| `i_wb_cyc`, `i_wb_stb`, `i_wb_we`, `i_wb_sel` [3:0], `i_wb_data` [31:0] | in | The [request](memory.md#wishbone-bus) |
| `i_wb_addr` [1:0] | in | Which register: address bits `[3:2]` |
| `o_wb_data` [31:0], `o_wb_ack`, `o_wb_stall` | out | The answer |
| `i_uart_rx`, `o_uart_tx` | in, out | The wires from and to the PC |
| `i_cts_n`, `o_rts_n` | in, out | Flow control. Not used |
| `o_uart_rx_int` | out | A byte is waiting. To the CPU, as `external_interrupt` |
| `o_uart_tx_int`, `o_uart_rxfifo_int`, `o_uart_txfifo_int` | out | Other interrupts. Not used |

### VGA

A picture of 320 × 200 pixels on a monitor, through the Digilent VGA Pmod. It is `vid_top`, written by Sylvain Munaut for
[ice40-playground](https://github.com/smunaut/ice40-playground) and adapted to this bus and clock
([credits](../README.md#credits)).

| Address | What | Read | Write |
|---|---|---|---|
| `0x0480_0000` + 320 × y + x | One pixel | Its colour | Its colour: bits `[7:5]` red, `[4:2]` green, `[1:0]` blue |
| `0x0481_0000` | Status | Bits `[15:0]` count the pictures. Bit 16: 1 between two pictures | Nothing |

```c
#define SCREEN ((volatile unsigned char *)0x04800000)
SCREEN[320 * 100 + 160] = 0xE0;     // a red pixel in the middle
```

A monitor has no memory. It draws line after line, 56 times per second, and needs every colour at exactly the right moment.
So the picture has its own memory, the two SPRAMs that the RAM leaves free, and three parts work on it:

- **`vid_tgen` counts** where the monitor is, and makes the two sync signals: a pulse after every line (`vga_hs`) and after
  every picture (`vga_vs`).
- **`vid_framebuf` is the memory**, 64 KB. It has one port, for the screen and the CPU.
- **`vid_top` sends the colours.** One word holds four pixels, so the screen reads only every fourth cycle.

Good to know:

- **The screen goes first.** It can't wait, so `STALL_O` makes the CPU wait for one cycle.
- **The monitor sees 800 × 600 at 56 Hz.** That mode sends 36 million pixels per second, exactly twice the 18 MHz clock.
  Each pixel is 2 wide and 3 high, with a black border of 80 on the left and right. With another clock, the timing in
  `vid_top` must change.
- **The picture starts with unknown contents.** A program clears it first.
- **Draw between two pictures** if a moving thing flickers: wait until the picture counter changes.

| Port | Dir | Meaning |
|---|---|---|
| `clk`, `rst` | in | Clock and reset. The picture stays after a reset |
| `CYC_I`, `STB_I`, `WE_I`, `SEL_I`, `DAT_I` | in | The [request](memory.md#wishbone-bus) |
| `ADR_I` [16:0] | in | Byte address. Bit 16: 0 the picture, 1 the status |
| `DAT_O`, `ACK_O` | out | The answer, one cycle after the request is taken |
| `STALL_O` | out | 1 while the screen reads the memory |
| `vga_hs`, `vga_vs` | out | To the monitor: the end of a line, and of a picture |
| `vga_r`, `vga_g`, `vga_b` [3:0] | out | The colour. 0 outside the picture |

### Timer

`Timer` is the machine timer of the RISC-V specification. `mtime` counts clock cycles, and `interrupt` is 1 while `mtime` is
at least `mtimecmp`. That [interrupts](execution-units.md#interrupts) the CPU: an OS uses it to take the CPU back from a
program. It is also a clock that programs read.

| Address | Register | Read | Write |
|---|---|---|---|
| `0x0580_0000`, `0x0580_0004` | `mtime`, lower and upper half | Cycles since the reset | Nothing |
| `0x0580_0008`, `0x0580_000C` | `mtimecmp`, lower and upper half | The time of the interrupt | The same |

```c
#define TIMER ((volatile unsigned *)0x05800000)
unsigned start = TIMER[0];
work();
unsigned cycles = TIMER[0] - start;     // right up to 2^32 cycles, 4 minutes at 18 MHz
```

- **One second is 18,000,000 cycles.**
- **The bus has 32 bits, the registers 64.** To read all of `mtime`, read the upper half, the lower half, and the upper half
  again. If it changed, the lower half overflowed in between: start again.
- **`mtimecmp` starts at the highest number**, so nothing happens until a program sets it. To change it without an early
  interrupt, write `0xFFFF_FFFF` to the lower half, then the new upper half, then the new lower half.
- **There is no bit to clear.** `interrupt` goes back to 0 when a program moves `mtimecmp` into the future.
- **Whole words only:** it has no `SEL_I`, so an `sb` or `sh` writes the other bytes too.
- **It differs from the specification in one point:** there, `mtime` can be written. Here it can't, which saves logic cells.

| Port | Dir | Meaning |
|---|---|---|
| `clk`, `rst` | in | Clock and reset |
| `CYC_I`, `STB_I`, `WE_I`, `DAT_I` [31:0] | in | The [request](memory.md#wishbone-bus) |
| `ADR_I` [3:2] | in | Which of the four words |
| `DAT_O` [31:0], `ACK_O` | out | The answer, one cycle after the request |
| `STALL_O` | out | Always 0 |
| `interrupt` | out | `mtime` ≥ `mtimecmp`, one cycle later. To the CPU, as `timer_interrupt` |
