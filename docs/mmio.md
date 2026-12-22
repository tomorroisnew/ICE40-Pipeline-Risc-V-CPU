# Devices (MMIO)

A program talks to a device the way it talks to memory: with loads and stores. Some addresses belong to a device
instead of RAM. That is **memory-mapped I/O**, and it needs no new instructions.

```c
#define CONSOLE (*(volatile unsigned *)0x04000004)
CONSOLE = 'H';                 // a store, but it prints a letter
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
| `0x0000_0000` | [RAM](memory.md#ram), 64 KB: code, data and stack together, as GCC produces them. Reset starts at 0 | yes | yes |
| `0x0080_0000` | Flash, the first 8 MB. Nothing answers yet, so an access stops the CPU forever | yes | no |
| `0x0400_0000` | `TOHOST`: writing 1 ends a test as passed, any other odd value as failed | no | no |
| `0x0400_0004` | `CONSOLE`: prints the byte written to it | no | no |
| `0x0480_0000` | VGA | no | no |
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

None are built yet. Until then the UART's and the VGA's addresses take every write and read as 0. Each device gets a section
here: what it does, its registers and its ports.
