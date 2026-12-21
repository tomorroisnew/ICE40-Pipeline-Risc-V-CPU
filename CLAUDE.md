# CLAUDE.md

A learning project: a pipelined, out-of-order RV32IM CPU in SystemVerilog,
developed in simulation first and sized for the Lattice iCE40 UP5K
(iCEBreaker board). Start with [README.md](README.md) (status checklist, setup,
make targets) and [docs/README.md](docs/README.md) (design docs, module status).

## Working with the owner

- **They are learning CPU design.** Explain how and why things work, with
  trade-offs. When they pick between a practical design and one that teaches
  more, they pick the one that teaches more.
- **Don't write CPU RTL unasked.** They write the modules in `src/core/`; review
  their code and explain problems instead of rewriting it. Testbenches, build
  files and fixes they ask for are fine.
- **Commit and push only when asked**, directly on `main`.
- **Docs are short and top-down:** how a part works and why, then a table of its
  ports. No line-by-line explanation of the code, no test descriptions, no
  decision log, no dates. When code changes, update the module's section and
  ports, the checklist in `README.md`, and the sizes in `docs/development.md`.

## Layout

- Wrappers (`CorePrf`, `FrontEnd`, `PrfBackEnd`) contain connections and no
  logic. `FrontEnd` and `PrfBackEnd` sit at the top of the folder they assemble.
- `src/core/`: only `cpu_pkg.sv` and folders.
- `src/core/cores/`: assembled cores, one per mix of parts. `CorePrf` is
  `FrontEnd` + `PrfBackEnd` (+ `ICache` + `DCache`, planned): the L1 caches are
  part of the core.
- `src/core/frontend/`: `FrontEnd` and the modules inside it.
- `src/core/cache/` (planned): `ICache`, `DCache`.
- `src/core/backend/`: assembled back ends (`PrfBackEnd`).
  `src/core/backend/<back end>/`: back-end modules, prefixed with the back end
  (`PrfRegFile`, `PrfDispatcher`); units are in its `execution-units/`.
  `src/core/backend/shared/`: modules any back end uses (`Decoder`, `ALU`).
- `src/fpga/`: top levels for the board. `top.sv` is an old utilization harness.
- `tb/core/tb_<Module>.sv`: one testbench per module, self-checking where
  possible (print `PASS`/`FAIL`).
- `docs/`: one page per topic; start at `docs/README.md`. The back end is
  `one-width-prf` (1-wide, 40-entry physical register file, 8-entry ROB).

## Build and check

```bash
make test MODULE=X WAVES=0   # simulate tb/core/tb_X.sv with Icarus
make synth MODULE=X          # Yosys synth_ice40, prints cell counts
```

- Run every testbench after changing a shared file (`cpu_pkg.sv`, the
  Makefile). `tb_InstructionFetcher` only prints a trace. `tb_PrfPipeline`
  tests several modules together and has no module of its own:
  `make test MODULE=PrfPipeline` works, `make synth MODULE=PrfPipeline` doesn't.
- `tb_PrfIssueQueueBasic` is a small first test of `PrfIssueQueue`; it has no
  module of its own either.
- After synthesis, check the cell counts: block RAMs (`SB_RAM40_4K*`), LUTs,
  flip-flops. A memory that should be block RAM but shows up as thousands of
  flip-flops (warning `Replacing memory ... with list of registers`) has a
  reset, a combinational read or a second write.
- `make synth` leaves out `src/fpga/`; use `make pnr MODULE=top`.

## Tools

OSS CAD Suite (yosys, nextpnr-ice40, icestorm, iverilog, gtkwave), RISC-V GCC
(`riscv-none-elf-gcc`, for test programs) and make. The install scripts fetch
them and add them to PATH; see [README.md](README.md#1-install-the-tools).

**Linux** (`bash scripts/install-tools.sh`, installs to `~/tools`):

- The script adds a PATH block to `~/.bashrc`; open a new terminal or
  `source ~/.bashrc` before running `make`.
- Flashing the iCEBreaker with `iceprog` needs access to its FTDI USB chip
  (vendor `0403`, product `6010`). Without a udev rule it only works with
  `sudo`. A rule such as
  `ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6010", MODE="0660", GROUP="plugdev", TAG+="uaccess"`
  in `/etc/udev/rules.d/53-lattice-ftdi.rules`, then
  `sudo udevadm control --reload-rules` and replugging the board, fixes it.
  Only needed for the board, not for simulation.

**Windows** (`scripts/install-tools.ps1`, installs to `C:\tools`):

- Put the suite's `lib` and `bin` **first** on PATH before running yosys or
  nextpnr, or they fail with exit code -1073741511 (a DLL clash).
  PowerShell: `$env:PATH = "C:\tools\oss-cad-suite\lib;C:\tools\oss-cad-suite\bin;" + $env:PATH`.
  Git Bash: `export PATH="/c/tools/oss-cad-suite/lib:/c/tools/oss-cad-suite/bin:$PATH"`.
- `make` runs its recipes through Git for Windows' `sh`, so Git must be
  installed.
- Working copies may have CRLF line endings (`core.autocrlf`); scripted edits
  must keep them. `.sh` files are always LF (`.gitattributes`).

**Both:** Yosys `-p` scripts break on paths with spaces; run Yosys from a
folder without spaces, or use a `.ys` script file. File names are
case-sensitive on Linux and in make's wildcards: keep `.sv` lowercase.

## Yosys 0.71 rules

Icarus and Verilator accept more than Yosys; write for Yosys.

- **Write package types in full:** `cpu_pkg::instruction_entry_t`. Yosys can't
  `import` a type. Testbenches may import.
- **No named assignment patterns:** `'{field: value}` fails in Yosys (Icarus
  accepts it). Assign struct fields one by one.
- **No unpacked arrays of structs:** Yosys shrinks each element to 1 bit,
  silently. Store plain vectors (`logic [$bits(sig)-1:0] mem [N]`), or one
  array per field when single fields are read or written (`PrfIssueQueue`).
- **Packages compile first:** add new packages to `PKG_FILES` in the Makefile.
- **Block RAM:** one write and one clocked read per array, no reset; use an
  `initial` block for power-on values. A read and a write on the same clock
  edge make Yosys add bypass logic unless the array is marked
  `(* no_rw_check *)` (see `docs/development.md`).
- Icarus can't make queues of structs; testbench models use plain vectors.
