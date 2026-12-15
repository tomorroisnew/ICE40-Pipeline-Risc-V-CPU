# Back end: in-order

**Status:** future · **Module prefix:** `Io` · **Top level:** `CoreInOrder`

A classic in-order pipeline behind the same [front end](../../frontend/README.md):
decode / register read → execute → memory → write-back. Not designed yet; this
page records the outline.

- **Why have it:** the simplest correct back end, a baseline to measure what
  the out-of-order back ends gain, and the smallest option for the UP5K.
- **What it would use:** the shared [Decoder](../../shared/decoder.md),
  [functional units](../../shared/functional-units.md) and
  [memory system](../../shared/memory-system.md), and possibly the existing
  [Register File](../two-width-ooo/register-file.md) (2 read ports are enough
  at 1-wide).
- **What it adds:** forwarding paths from execute and memory back to the
  operands, and a stall when an instruction needs a value that isn't ready
  yet (typically right after a load).
- **Redirects** come from execute, as soon as a branch resolves: the same
  `redirect_valid`/`redirect_pc` port the out-of-order back ends drive from
  commit ([boundary rules](../../conventions.md#boundary-rules)).
- **Stores** write memory in the memory stage; there is nothing younger that
  could have changed state, so no store queue is needed.
