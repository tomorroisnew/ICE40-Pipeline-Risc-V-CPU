# --- Configuration ---
YOSYS      = yosys
SRC_DIR    = src/core
synth_DIR  = synthesis
BUILD_DIR  = build

TB_DIR     = tb/core
# Default module to synthesize if none is provided via command line
MODULE    ?= RegisterFile

IVERILOG   = iverilog
VVP        = vvp
GTKWAVE    = gtkwave
# Open the waveform after `make test`; use `make test WAVES=0` to skip it
WAVES     ?= 1

NEXTPNR    = nextpnr-ice40
PCF        = pins.pcf
DEVICE     = up5k
PACKAGE    = sg48
# Use the pin file if it exists, otherwise let nextpnr place the IOs anywhere
PCF_ARGS   = $(if $(wildcard $(PCF)),--pcf $(PCF),--pcf-allow-unconstrained)

# Every module in src/core, up to three folders deep, compiled together no
# matter which MODULE is tested or synthesized. Packages go first: a package
# must be compiled before the modules that use it, and $(wildcard) sorts by name.
PKG_FILES  = $(SRC_DIR)/cpu_pkg.sv
SRC_FILES  = $(PKG_FILES) $(filter-out $(PKG_FILES),$(wildcard $(SRC_DIR)/*.sv \
               $(SRC_DIR)/*/*.sv $(SRC_DIR)/*/*/*.sv $(SRC_DIR)/*/*/*/*.sv))
# Top levels for the board; only `make pnr` uses them
FPGA_FILES = $(wildcard src/fpga/*.sv)

# --- Windows: run recipes with Git's sh + coreutils -------------------------
# Lets `make` work from PowerShell or cmd, not just Git Bash. The PATH change
# only applies to commands make runs, not to your system PATH.
ifeq ($(OS),Windows_NT)
GIT_ROOT := $(subst /mingw64/libexec/git-core,,$(shell git --exec-path))
ifeq ($(GIT_ROOT),)
$(error Git for Windows not found: install it (it provides the sh/mkdir/rm this Makefile uses))
endif
export PATH := $(GIT_ROOT)/usr/bin;$(GIT_ROOT)/bin;$(PATH)
SHELL := sh.exe
endif

# --- Synthesis Target ---
synth:
	@mkdir -p $(synth_DIR)
	@echo "--- Synthesizing Module: $(MODULE) ---"
	@echo "read_verilog -sv $(SRC_FILES)" > $(synth_DIR)/$(MODULE).ys
	@echo "synth_ice40 -top $(MODULE) -json $(synth_DIR)/$(MODULE).json" >> $(synth_DIR)/$(MODULE).ys
	@echo "stat" >> $(synth_DIR)/$(MODULE).ys
	$(YOSYS) -s $(synth_DIR)/$(MODULE).ys

# --- Testbench Target ---
test:
	@mkdir -p $(BUILD_DIR)
	@echo "--- Simulating Module: $(MODULE) ---"
	$(IVERILOG) -g2012 -o $(BUILD_DIR)/$(MODULE)_sim.out $(SRC_FILES) $(TB_DIR)/tb_$(MODULE).sv
	$(VVP) $(BUILD_DIR)/$(MODULE)_sim.out
ifeq ($(WAVES),1)
	$(GTKWAVE) dump.vcd
else
	@echo "To view waves: $(GTKWAVE) dump.vcd"
endif

# --- Run a compiled program: make simulate PROGRAM=prog.bin ---
CYCLES    ?= 100000
simulate:
	@mkdir -p $(BUILD_DIR)
	@$(IVERILOG) -g2012 -s run_program -o $(BUILD_DIR)/run_program.out $(SRC_FILES) $(FPGA_FILES) $(TB_DIR)/run_program.sv
	@$(VVP) -n $(BUILD_DIR)/run_program.out "+program=$(PROGRAM)" +cycles=$(CYCLES)

pnr:
	@mkdir -p $(synth_DIR)
	@echo "--- Synth + PnR Module: $(MODULE) ---"

	@echo "read_verilog -sv $(SRC_FILES) $(FPGA_FILES)" > $(synth_DIR)/$(MODULE)_pnr.ys
	@echo "synth_ice40 -top $(MODULE) -json $(synth_DIR)/$(MODULE).json" >> $(synth_DIR)/$(MODULE)_pnr.ys

	$(YOSYS) -s $(synth_DIR)/$(MODULE)_pnr.ys

	@echo "--- Running nextpnr ---"
	$(NEXTPNR) --$(DEVICE) --package $(PACKAGE) \
		--json $(synth_DIR)/$(MODULE).json \
		$(PCF_ARGS) \
		--asc $(synth_DIR)/$(MODULE).asc \
		--report $(synth_DIR)/$(MODULE)_util.txt

clean:
	rm -rf $(BUILD_DIR)
	rm -rf $(synth_DIR)
	rm -rf *.vcd

.PHONY: synth test simulate pnr clean
