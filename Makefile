# Quetzal RV32I core: simulation, tests, benchmarks and synthesis.
# Run `make help` for the list of targets.
#
# Works with or without `source .venv/bin/activate`: tools default to the
# copies inside this repo (tools/, .venv/), with Verilator from your PATH.

SHELL := /bin/bash
ROOT  := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
BUILD := $(ROOT)/build

.DEFAULT_GOAL := help

# ---------------------------------------------------------------------------
# Tools
# ---------------------------------------------------------------------------
TOOLCHAIN_BIN := $(ROOT)/tools/xpack-riscv-none-elf-gcc-15.2.0-1/bin
RISCV_PREFIX := riscv-none-elf-
VERILATOR    ?= verilator
YOSYS        ?= $(shell command -v yosys 2>/dev/null || echo $(ROOT)/.venv/bin/yowasp-yosys)
PYTHON       ?= $(ROOT)/.venv/bin/python3

# ---------------------------------------------------------------------------
# Design
# ---------------------------------------------------------------------------
TOP       := qz_top
TB_TOP    := tb_top
RTL_SRCS  := $(addprefix $(ROOT)/,$(shell grep -Ev '^[[:space:]]*(\#|//|$$)' $(ROOT)/rtl/filelist.f))
TB_SRCS   := $(ROOT)/tb/tb_ext_mem.sv $(ROOT)/tb/tb_top.sv

# Hard macros (SRAMs): rtl/macros.f lists them by name. Simulation compiles
# their Verilog models; synthesis reads their .lib files as black boxes.
MACRO_DIR  := $(ROOT)/ip/sram22_sky130_macros
MACROS     := $(shell grep -Ev '^[[:space:]]*(\#|//|$$)' $(ROOT)/rtl/macros.f)
SIM_MODELS := $(foreach m,$(MACROS),$(MACRO_DIR)/$(m)/$(m).v)
VLT_FILE   := $(ROOT)/rtl/verilator.vlt

include $(ROOT)/sw/sw.mk

# ---------------------------------------------------------------------------
# Simulation (Verilator)
# ---------------------------------------------------------------------------
# BP_ENTRIES=<n> overrides the branch predictor size (0 = none); each size
# gets its own simulator build.
BP_ENTRIES ?=
SIM_DIR    := $(BUILD)/sim$(if $(BP_ENTRIES),-bp$(BP_ENTRIES))
SIM_BIN    := $(SIM_DIR)/obj_dir/V$(TB_TOP)
PROG       ?= hello
MAX_CYCLES ?= 100000000
TEST_MAX_CYCLES ?= 100000
SEED       ?= 1

BREW_PREFIX := $(shell brew --prefix 2>/dev/null)

# FST tracing needs lz4 (Homebrew installs it in its own prefix).
VERILATOR_FLAGS := --binary --timing --timescale 1ns/1ps -j 0 --trace-fst \
                   $(if $(BREW_PREFIX),-CFLAGS -I$(BREW_PREFIX)/include -LDFLAGS -L$(BREW_PREFIX)/lib) \
                   -Wall -Wno-fatal -Wno-DECLFILENAME \
                   --x-assign unique --x-initial unique \
                   $(if $(BP_ENTRIES),-GBP_ENTRIES=$(BP_ENTRIES)) \
                   --top-module $(TB_TOP) -Mdir $(SIM_DIR)/obj_dir

# +verilator+rand+reset+2 starts every flop at a random value, so missing
# resets show up in simulation instead of on silicon.
SIM_RUN_ARGS := +verilator+rand+reset+2 +verilator+seed+$(SEED)

$(SIM_BIN): $(RTL_SRCS) $(TB_SRCS) $(SIM_MODELS) $(VLT_FILE) $(ROOT)/rtl/filelist.f $(ROOT)/rtl/macros.f
	@mkdir -p $(SIM_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) $(VLT_FILE) $(SIM_MODELS) $(RTL_SRCS) $(TB_SRCS)

.PHONY: build-sim
build-sim: $(SIM_BIN)

.PHONY: sim
sim: $(SIM_BIN) $(SW_BUILD)/$(PROG).hex $(SW_BUILD)/$(PROG).dump
	$(SIM_BIN) +hex=$(SW_BUILD)/$(PROG).hex +max_cycles=$(MAX_CYCLES) $(SIM_RUN_ARGS) \
	  $(if $(WAVES),+trace=$(SIM_DIR)/$(PROG).fst) $(SIM_ARGS)

# Switching activity for power analysis: run ACTIVITY_PROG on a simulator
# built with SAIF tracing, which records how often every signal toggled.
# `make sta` then uses the measured activity instead of a guess.
ACTIVITY_PROG ?= coremark
ACT_DIR       := $(BUILD)/activity$(if $(BP_ENTRIES),-bp$(BP_ENTRIES))
ACT_SIM_BIN   := $(ACT_DIR)/obj_dir/V$(TB_TOP)
SAIF          := $(ACT_DIR)/$(ACTIVITY_PROG).saif

$(ACT_SIM_BIN): $(RTL_SRCS) $(TB_SRCS) $(SIM_MODELS) $(VLT_FILE) $(ROOT)/rtl/filelist.f $(ROOT)/rtl/macros.f
	@mkdir -p $(ACT_DIR)
	$(VERILATOR) $(subst -Mdir $(SIM_DIR)/obj_dir,-Mdir $(ACT_DIR)/obj_dir,$(subst --trace-fst,--trace-saif,$(VERILATOR_FLAGS))) \
	  $(VLT_FILE) $(SIM_MODELS) $(RTL_SRCS) $(TB_SRCS)

.PHONY: activity
activity: $(ACT_SIM_BIN) $(SW_BUILD)/$(ACTIVITY_PROG).hex
	@echo "Recording switching activity of $(ACTIVITY_PROG)..."
	@set -o pipefail; $(ACT_SIM_BIN) +hex=$(SW_BUILD)/$(ACTIVITY_PROG).hex +max_cycles=$(MAX_CYCLES) $(SIM_RUN_ARGS) \
	  +trace=$(SAIF) > $(ACT_DIR)/$(ACTIVITY_PROG).log 2>&1 || \
	  { tail -20 $(ACT_DIR)/$(ACTIVITY_PROG).log; exit 1; }
	@grep -E '\[tb\] (PASS|FAIL|TIMEOUT|stats)' $(ACT_DIR)/$(ACTIVITY_PROG).log | sed 's/^/  /'
	@grep -q '\[tb\] PASS' $(ACT_DIR)/$(ACTIVITY_PROG).log || { echo "$(ACTIVITY_PROG) did not pass"; rm -f $(SAIF); exit 1; }
	@echo "  SAIF:      $(SAIF)"

.PHONY: test
test: $(SIM_BIN) $(addprefix $(SW_BUILD)/,$(addsuffix .hex,$(ISA_PROGS)) $(addsuffix .dump,$(ISA_PROGS)))
	@mkdir -p $(SIM_DIR)/logs
	@pass=0; fail=0; failed=""; \
	for t in $(ISA_PROGS); do \
	  if $(SIM_BIN) +hex=$(SW_BUILD)/$$t.hex +max_cycles=$(TEST_MAX_CYCLES) $(SIM_RUN_ARGS) \
	       > $(SIM_DIR)/logs/$$t.log 2>&1 && grep -q '\[tb\] PASS' $(SIM_DIR)/logs/$$t.log; then \
	    printf '  \033[32mPASS\033[0m  %s\n' $$t; pass=$$((pass+1)); \
	  else \
	    printf '  \033[31mFAIL\033[0m  %-22s %s\n' $$t "$$(grep -m1 -E '\[tb\] (FAIL|TIMEOUT)' $(SIM_DIR)/logs/$$t.log)"; \
	    fail=$$((fail+1)); failed="$$failed $$t"; \
	  fi; \
	done; \
	echo "----------------------------------------"; \
	echo "  $$pass passed, $$fail failed  (logs: build/sim/logs/)"; \
	[ $$fail -eq 0 ]

# Output is also saved to build/sim/logs/<prog>.log for `make report`.
.PHONY: bench
bench:
	@mkdir -p $(SIM_DIR)/logs
	@set -o pipefail; rc=0; for p in dhrystone coremark; do \
	  $(MAKE) --no-print-directory sim PROG=$$p 2>&1 | tee $(SIM_DIR)/logs/$$p.log || rc=1; \
	done; exit $$rc

# Summarize whatever `make test`, `make bench` and `make syn` left in build/
# into build/report/summary.md and metrics.json (CI runs this).
.PHONY: report
report:
	@$(PYTHON) -I $(ROOT)/sw/scripts/perf_report.py --build $(BUILD) $(REPORT_ARGS)

.PHONY: lint
lint:
	$(VERILATOR) --lint-only -Wall --top-module $(TOP) $(VLT_FILE) $(SIM_MODELS) $(RTL_SRCS)

# ---------------------------------------------------------------------------
# Synthesis (Yosys + sky130_fd_sc_hd)
# ---------------------------------------------------------------------------
PDK_ROOT         ?= $(ROOT)/pdk
PDK              ?= sky130A
STD_CELL_LIBRARY ?= sky130_fd_sc_hd
CORNER           ?= tt_025C_1v80
LIBERTY          := $(PDK_ROOT)/$(PDK)/libs.ref/$(STD_CELL_LIBRARY)/lib/$(STD_CELL_LIBRARY)__$(CORNER).lib
CLOCK_PERIOD_NS  ?= 10
# Load ABC assumes on every gate output when sizing and buffering (pF).
ABC_LOAD_PF      ?= 0.033442
SYN_DIR          := $(BUILD)/syn
NETLIST          := $(SYN_DIR)/$(TOP).netlist.v
MACRO_LIBS       := $(foreach m,$(MACROS),$(MACRO_DIR)/$(m)/$(m)_$(CORNER).lib)

# Synthesis is quick, so `make syn` always re-runs (picks up changes to
# CLOCK_PERIOD_NS, CORNER, etc. without a clean).
.PHONY: syn
syn:
	@for f in $(LIBERTY) $(MACRO_LIBS); do \
	  test -f $$f || { echo "Liberty file not found: $$f"; exit 1; }; done
	@mkdir -p $(SYN_DIR)
	@sed -e 's|@LIBERTY@|$(LIBERTY)|g' \
	     -e 's|@READ_MACROS@|$(foreach l,$(MACRO_LIBS),read_liberty -lib $(l);)|g' \
	     -e 's|@STAT_LIBS@|-liberty $(LIBERTY)$(foreach l,$(MACRO_LIBS), -liberty $(l))|g' \
	     -e 's|@TOP@|$(TOP)|g' \
	     -e 's|@CLOCK_PERIOD_PS@|$(shell echo '$(CLOCK_PERIOD_NS) * 1000 / 1' | bc)|g' \
	     -e 's|@READ_RTL@|read_slang --threads 1 -D SYNTHESIS --top $(TOP) $(RTL_SRCS)|g' \
	     $(ROOT)/syn/synth.ys > $(SYN_DIR)/synth.ys
	@printf 'set_driving_cell $(STD_CELL_LIBRARY)__inv_2\nset_load $(ABC_LOAD_PF)\n' > $(SYN_DIR)/abc.constr
	@echo "Synthesizing $(TOP) to $(STD_CELL_LIBRARY) ($(CORNER), $(CLOCK_PERIOD_NS) ns)..."
	@cd $(SYN_DIR) && $(YOSYS) -q -l yosys.log synth.ys > /dev/null 2>&1 || \
	  { echo "Yosys failed, see $(SYN_DIR)/yosys.log:"; grep -iE -A3 'error' yosys.log | head -30; exit 1; }
	@awk '/ cells$$/ {print "  Cells:     " $$1} /Chip area/ {print "  Area:      " $$NF " um^2"}' $(SYN_DIR)/area.rpt
	@$(if $(MACROS),awk '/sram22_/ && NF>=3 {print "  Macro:     " $$1 " x " $$NF " (" $$2 " um^2)"}' $(SYN_DIR)/area.rpt)
	@echo "  Netlist:   $(NETLIST)"
	@echo "  Reports:   $(SYN_DIR)/area.rpt, $(SYN_DIR)/yosys.log"

# ---------------------------------------------------------------------------
# Static timing and power (OpenSTA), on the netlist from `make syn`
# ---------------------------------------------------------------------------
STA            ?= $(shell command -v sta 2>/dev/null || echo $(HOME)/opensta/bin/sta)
POWER_ACTIVITY ?= 0.1

# With a SAIF from `make activity` (CoreMark by default), power uses the
# measured toggle rates; without one, every input toggles at POWER_ACTIVITY.
.PHONY: sta
sta:
	@test -f $(NETLIST) || { echo "No netlist at $(NETLIST): run 'make syn' first."; exit 1; }
	@test -x $(STA) || { echo "OpenSTA not found ($(STA)); see .github/scripts/build-opensta.sh"; exit 1; }
	@rm -f $(SYN_DIR)/activity.tcl $(SYN_DIR)/activity_stats.txt
	@if [ -f $(SAIF) ]; then \
	  echo "Annotating measured activity from $(SAIF)..."; \
	  $(PYTHON) -I $(ROOT)/sw/scripts/saif_activity.py --saif $(SAIF) --netlist $(NETLIST) \
	    --scope tb_top/u_dut --clock tb_top/clk --out $(SYN_DIR)/activity.tcl \
	    --stats $(SYN_DIR)/activity_stats.txt && \
	  echo "program $(ACTIVITY_PROG)" >> $(SYN_DIR)/activity_stats.txt; \
	else echo "No $(SAIF) (run 'make activity'): power uses a vectorless estimate."; fi
	@echo "Timing and power of $(TOP) ($(CORNER), $(CLOCK_PERIOD_NS) ns)..."
	@cd $(SYN_DIR) && LIBERTY='$(LIBERTY)' MACRO_LIBS='$(MACRO_LIBS)' NETLIST='$(NETLIST)' TOP='$(TOP)' \
	  CLOCK_PERIOD_NS='$(CLOCK_PERIOD_NS)' ACTIVITY='$(POWER_ACTIVITY)' \
	  ACTIVITY_TCL='$(if $(wildcard $(SAIF)),$(SYN_DIR)/activity.tcl)' \
	  $(STA) -no_init -no_splash -exit $(ROOT)/syn/sta.tcl > sta.log 2>&1 || \
	  { echo "OpenSTA failed, see $(SYN_DIR)/sta.log:"; tail -20 sta.log; exit 1; }
	@cat $(SYN_DIR)/sta_metrics.txt | sed 's/^/  /'
	@awk '/^Total/ {print "  Power:     " $$(NF-1) " W total"}' $(SYN_DIR)/power.rpt
	@echo "  Reports:   $(SYN_DIR)/timing.rpt, $(SYN_DIR)/power.rpt, $(SYN_DIR)/sta.log"

# ---------------------------------------------------------------------------
# Software
# ---------------------------------------------------------------------------
.PHONY: sw
sw: $(foreach p,$(ALL_PROGS),$(SW_BUILD)/$(p).hex $(SW_BUILD)/$(p).dump)

# ---------------------------------------------------------------------------
# Housekeeping
# ---------------------------------------------------------------------------
.PHONY: clean clean-sim clean-sw clean-syn
clean:     ; rm -rf $(BUILD)
clean-sim: ; rm -rf $(SIM_DIR)
clean-sw:  ; rm -rf $(SW_BUILD)
clean-syn: ; rm -rf $(SYN_DIR)

.PHONY: help
help:
	@echo "Quetzal targets:"
	@echo "  make sim [PROG=hello]       build the Verilator model and run one program"
	@echo "      PROG = hello | dhrystone | coremark | rv32ui-p-<test> | <dir in sw/programs>"
	@echo "      WAVES=1                 write build/sim/<PROG>.fst (open with Surfer or GTKWave)"
	@echo "      MAX_CYCLES=<n>          timeout (default $(MAX_CYCLES))"
	@echo "  make test                   run all rv32ui ISA tests and print a summary"
	@echo "  make bench                  run Dhrystone and CoreMark"
	@echo "  make report                 summarize test, benchmark and synthesis results (build/report/)"
	@echo "  make lint                   Verilator -Wall lint of the RTL"
	@echo "  make syn                    synthesize to sky130_fd_sc_hd (CLOCK_PERIOD_NS=$(CLOCK_PERIOD_NS), CORNER=$(CORNER))"
	@echo "  make activity               record switching activity of ACTIVITY_PROG=$(ACTIVITY_PROG) (SAIF) for make sta"
	@echo "  make sta                    timing and power of the synthesized netlist (OpenSTA)"
	@echo "  make sw                     build every program (ELF, hex, disassembly) into build/sw/"
	@echo "  make clean                  remove build/"
	@echo ""
	@echo "RTL files are listed in rtl/filelist.f, SRAM macros in rtl/macros.f."
