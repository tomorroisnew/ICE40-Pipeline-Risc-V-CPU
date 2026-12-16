# Back ends

The back end is everything after the [front end](../frontend/README.md): it
takes instructions with their predictions, runs them, and tells the front end
when to restart. Every back end plugs into the same
[boundary](../conventions.md#front-end-and-back-end), so they can be swapped
behind one front end and compared with the same tests.

| Back end | Status | Style | Target |
|---|---|---|---|
| [one-width-prf](one-width-prf/README.md) | **Planned, first** | Out of order, 1-wide, physical register file | Fit the iCE40 UP5K |
| [two-width-ooo](two-width-ooo/README.md) | Future | Out of order, 2-wide, Tomasulo (values in ROB and reservation stations) | Simulation or a larger FPGA |
| [in-order](in-order/README.md) | Future | Classic in-order pipeline | Baseline; smallest |

## Why one-width-prf first

It keeps the out-of-order concepts (renaming, a reorder buffer, precise
exceptions, recovery) while having a real chance of fitting the UP5K. With a
physical register file, every value lives in one block-RAM array; the ROB and
the issue queue hold only small register numbers instead of 32-bit copies,
which is where a Tomasulo design like two-width-ooo spends most of its logic
cells. Fitting the UP5K is a goal for it, so run `make synth` on each new
module and keep its [budget](one-width-prf/README.md#budget) in view.

## What a back end must do

- Take instructions from the front end with the
  [pop contract](../conventions.md#handshakes), in program order.
- Check each branch against the front end's prediction and redirect on a mismatch
  ([boundary rules](../conventions.md#boundary-rules)).
- Take traps precisely ([control flow](../control-flow.md)).
- Use the two memory ports and the shared
  [memory system](../shared/memory-system.md).
- Compute what the spec says each instruction computes
  ([functional units](../shared/functional-units.md)).

## Adding a back end

1. Make a folder here with a `README.md` (status, module prefix, top level,
   diagram, the main design choices and why, pages) and a `roadmap.md`.
2. Pick a module prefix, so its modules don't clash with other back ends'
   ([files and names](../conventions.md#files-and-names)).
3. Add it to the table above and to the [docs index](../README.md).
