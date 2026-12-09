# Top-level flow for the 5-stage RV32I core.
#
#   make sim     TEST=<name>   build the test program and run RTL simulation
#   make spike   TEST=<name>   run the same program on Spike (golden model)
#   make compare TEST=<name>   sim + spike + commit-trace diff
#   make regress               compare every test in verif/tests/asm and verif/tests/c
#   make bp_compare            run everything with BP=none and BP=dm, print the CPI table
#   make syn SKY130_LIB=<.lib> [CLK_PERIOD=10] [IO_PCT=0.2]   Genus synthesis (SKY130)
#   make syn_sweep SKY130_LIB=<.lib> [PERIODS="10 8 7 6 5"]  Frequency sweep in Genus
#   make gls TEST=<name> [GLS_NETLIST=<.v>] [SKY130_VERILOG="<files>"]  Gate-level sim
#   make pnr_import                                          snapshot Genus netlist+SDC to pnr/inputs/
#   make pnr CELL_LEF=<.lef> SKY130_LIB=<.lib> [TECH_LEF=<.tlef>]  Innovus PnR (SKY130)
#   make golden                rebuild verif/golden/ (needs RISC-V gcc + Spike)
#   make clean
#
# Machines without a RISC-V toolchain (e.g. the Xcelium server) automatically
# use the committed images and Spike logs in verif/golden/ (PREBUILT=1).
#
# Options:  SIM=xcelium|icarus   BP=dm|none   WAVES=1   MAX_CYCLES=<n>
# Every tool is a variable, e.g.  make compare SPIKE=/path/to/spike RISCV_PREFIX=riscv32-unknown-elf-

ROOT  := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
BUILD ?= $(ROOT)/build

TEST       ?= smoke
SIM        ?= xcelium
BP         ?= dm
WAVES      ?= 0
MAX_CYCLES ?= 10000000

MEM_BASE := 0x80000000
MEM_SIZE := 0x100000

# ---- tools -----------------------------------------------------------------
RISCV_PREFIX ?= riscv64-unknown-elf-
CC      := $(RISCV_PREFIX)gcc
OBJCOPY := $(RISCV_PREFIX)objcopy
OBJDUMP := $(RISCV_PREFIX)objdump
NM      := $(RISCV_PREFIX)nm
SPIKE   ?= spike
PYTHON  ?= python3
XRUN    ?= xrun
GENUS   ?= genus
INNOVUS ?= innovus

# ---- PDK auto-detection (sibling skywater-pdk if present) -----------------
PDK_HD_DIR       ?= $(firstword $(wildcard $(ROOT)/../skywater-pdk/libraries/sky130_fd_sc_hd/latest))
MERGED_CELL_LEF  := $(BUILD)/pdk/sky130_fd_sc_hd.lef
PATCHED_TECH_LEF := $(BUILD)/pdk/sky130_fd_sc_hd.tlef

# ---- synthesis -------------------------------------------------------------
SKY130_LIB ?= $(if $(PDK_HD_DIR),$(firstword $(wildcard $(PDK_HD_DIR)/timing/sky130_fd_sc_hd__tt_025C_1v80.lib)),)
CLK_PERIOD ?= 10
IO_PCT     ?= 0.2
SYN_EFFORT ?= high
TNS_OPTO   ?= true
PERIODS    ?= 10 8 7 6 5

# ---- gate-level simulation -------------------------------------------------
GLS_NETLIST     ?= $(NETLIST)
SKY130_VERILOG  ?=
SDF             ?=
GLS_HALF_PERIOD ?= 5.0
TB_GLS_SRCS     := $(ROOT)/verif/tb/tb_memory.sv $(ROOT)/verif/tb/tb_gls.sv

# ---- place & route ---------------------------------------------------------
TECH_LEF        ?=
TECH_LEF_EFF    := $(if $(TECH_LEF),$(TECH_LEF),$(if $(PDK_HD_DIR),$(PATCHED_TECH_LEF),))
CELL_LEF        ?=
CELL_LEF_EFF    := $(if $(CELL_LEF),$(CELL_LEF),$(if $(PDK_HD_DIR),$(MERGED_CELL_LEF),))
PNR_LEF_DEP     := $(if $(and $(CELL_LEF),$(TECH_LEF)),,$(if $(PDK_HD_DIR),$(PATCHED_TECH_LEF),))
SKY130_LIB_SLOW ?=
SKY130_LIB_FAST ?=
QRC_TECH        ?=
CAP_TABLE       ?=
GDS_MAP         ?=
CORE_UTIL       ?= 0.60
ASPECT_RATIO    ?= 1.0
CORE_MARGIN     ?= 10
NETLIST         ?= $(if $(wildcard $(ROOT)/pnr/inputs/riscv_core.v),$(ROOT)/pnr/inputs/riscv_core.v,$(BUILD)/syn/netlist/riscv_core.v)
SDC             ?= $(if $(wildcard $(ROOT)/pnr/inputs/riscv_core.sdc),$(ROOT)/pnr/inputs/riscv_core.sdc,$(BUILD)/syn/netlist/riscv_core.sdc)
IVERILOG ?= iverilog
VVP     ?= vvp

# ---- sources ---------------------------------------------------------------
SW_COMMON := $(ROOT)/verif/sw/common
RTL_SRCS  := $(sort $(wildcard $(ROOT)/rtl/core/*.v))
TB_SRCS   := $(ROOT)/verif/tb/tb_memory.sv $(ROOT)/verif/tb/tb_top.sv
ASM_TESTS := $(sort $(basename $(notdir $(wildcard $(ROOT)/verif/tests/asm/*.S))))
C_TESTS   := $(sort $(basename $(notdir $(wildcard $(ROOT)/verif/tests/c/*.c))))
TESTS     ?= $(ASM_TESTS) $(C_TESTS)

CFLAGS  := -march=rv32i -mabi=ilp32 -O2 -static -nostdlib -nostartfiles -ffreestanding \
           -fno-tree-loop-distribute-patterns \
           -I$(SW_COMMON) $(RV_CFLAGS_EXTRA)
LDFLAGS := -T$(SW_COMMON)/link.ld -lgcc

T      := $(BUILD)/tests/$(TEST)
RUN    := $(BUILD)/run_$(BP)/$(TEST)
GOLDEN := $(ROOT)/verif/golden

# Where the program image and Spike log come from: built here, or prebuilt.
PREBUILT ?= $(if $(shell command -v $(CC) 2>/dev/null),0,1)
ifeq ($(PREBUILT),1)
SRC    := $(GOLDEN)/$(TEST)
SW_DEP :=
ISS_DEP :=
else
SRC    := $(T)
SW_DEP := sw
ISS_DEP := spike
endif

# Branch predictor configuration: dm = 2-bit direct-mapped (default), none = always not-taken
ifeq ($(BP),none)
SIM_DEFS_XRUN := -define NO_BP
SIM_DEFS_IVL  := -DNO_BP
else ifeq ($(BP),dm)
SIM_DEFS_XRUN :=
SIM_DEFS_IVL  :=
else
$(error BP must be dm or none)
endif

PLUSARGS = +hex=$(SRC)/prog.hex +tohost=$$(cat $(SRC)/tohost.addr) +trace=$(RUN)/rtl_trace.log \
           +max_cycles=$(MAX_CYCLES) $(if $(filter 1,$(WAVES)),+vcd)

.PHONY: sw sim spike compare regress bp_compare syn syn_sweep gls gls_regress pdk_lef pnr_import pnr golden clean
.SECONDARY:

# ---- software --------------------------------------------------------------
sw: $(T)/prog.hex $(T)/tohost.addr

$(BUILD)/tests/%/prog.elf: $(ROOT)/verif/tests/asm/%.S $(SW_COMMON)/crt0.S $(SW_COMMON)/link.ld $(SW_COMMON)/test_macros.h
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) $(SW_COMMON)/crt0.S $< -o $@ $(LDFLAGS)
	$(OBJDUMP) -d $@ > $(@D)/prog.dis

$(BUILD)/tests/%/prog.elf: $(ROOT)/verif/tests/c/%.c $(SW_COMMON)/crt0.S $(SW_COMMON)/link.ld
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) $(SW_COMMON)/crt0.S $< -o $@ $(LDFLAGS)
	$(OBJDUMP) -d $@ > $(@D)/prog.dis

$(BUILD)/tests/%/prog.hex: $(BUILD)/tests/%/prog.elf
	$(OBJCOPY) -O binary $< $(@D)/prog.bin
	$(PYTHON) $(ROOT)/verif/scripts/bin2hex.py $(@D)/prog.bin $@

$(BUILD)/tests/%/tohost.addr: $(BUILD)/tests/%/prog.elf
	$(NM) $< | awk '$$3 == "tohost" { print $$1 }' > $@

# ---- golden model ----------------------------------------------------------
spike: $(T)/spike.log

$(BUILD)/tests/%/spike.log: $(BUILD)/tests/%/prog.elf
	-$(SPIKE) --isa=rv32i_zicsr -m$(MEM_BASE):$(MEM_SIZE) --log-commits $< 2> $@

# ---- RTL simulation --------------------------------------------------------
sim: $(SW_DEP)
	@mkdir -p $(RUN)
ifeq ($(SIM),xcelium)
	cd $(RUN) && $(XRUN) -64bit -sv -timescale 1ns/1ps -access +r -top tb_top $(SIM_DEFS_XRUN) \
	    -xmlibdirname $(BUILD)/xcelium_$(BP).d -l xrun.log \
	    $(RTL_SRCS) $(TB_SRCS) $(PLUSARGS) | tee sim.log
else ifeq ($(SIM),icarus)
	@mkdir -p $(BUILD)/icarus_$(BP)
	$(IVERILOG) -g2012 $(IVERILOG_FLAGS_EXTRA) $(SIM_DEFS_IVL) -s tb_top -o $(BUILD)/icarus_$(BP)/tb.vvp $(RTL_SRCS) $(TB_SRCS)
	cd $(RUN) && $(VVP) $(VVP_FLAGS_EXTRA) $(BUILD)/icarus_$(BP)/tb.vvp $(PLUSARGS) | tee sim.log
else
	$(error SIM must be xcelium or icarus)
endif

# ---- comparison ------------------------------------------------------------
compare: sim $(ISS_DEP)
	$(PYTHON) $(ROOT)/verif/scripts/spike_diff.py $(RUN)/rtl_trace.log $(SRC)/spike.log \
	    --tohost $$(cat $(SRC)/tohost.addr) --base $(MEM_BASE) --sim-log $(RUN)/sim.log

regress:
	@mkdir -p $(BUILD)
	@fails=0; for t in $(TESTS); do \
	    if $(MAKE) --no-print-directory compare TEST=$$t > $(BUILD)/regress_$(BP)_$$t.log 2>&1; then \
	        echo "PASS  $$t  [BP=$(BP)]"; \
	    else \
	        echo "FAIL  $$t  [BP=$(BP)]  (log: build/regress_$(BP)_$$t.log)"; fails=$$((fails + 1)); \
	    fi; \
	done; \
	echo "$$fails failing test(s)"; [ $$fails -eq 0 ]

bp_compare:
	-@$(MAKE) --no-print-directory regress BP=none
	-@$(MAKE) --no-print-directory regress BP=dm
	@$(PYTHON) $(ROOT)/verif/scripts/bp_report.py $(BUILD)/run_none $(BUILD)/run_dm $(TESTS)

SYN_LIB_EFF := $(if $(SKY130_LIB),$(SKY130_LIB),$(SKY130_LIB_SLOW))
SYN_DIR     ?= $(BUILD)/syn

syn:
ifeq ($(SYN_LIB_EFF),)
	$(error set SKY130_LIB=/path/to/sky130_fd_sc_hd__ss_100C_1v60.lib (or _tt_025C_1v80.lib))
endif
	@mkdir -p $(SYN_DIR)
	cd $(SYN_DIR) && ROOT=$(ROOT) \
	    SKY130_LIB="$(abspath $(SYN_LIB_EFF))" \
	    CLK_PERIOD=$(CLK_PERIOD) IO_PCT=$(IO_PCT) \
	    SYN_EFFORT=$(SYN_EFFORT) TNS_OPTO=$(TNS_OPTO) \
	    TECH_LEF="$(if $(CELL_LEF),$(abspath $(TECH_LEF)),)" CELL_LEF="$(abspath $(CELL_LEF))" \
	    CAP_TABLE="$(abspath $(CAP_TABLE))" QRC_TECH="$(abspath $(QRC_TECH))" \
	    $(GENUS) -files $(ROOT)/syn/scripts/genus.tcl -log genus

syn_sweep:
ifeq ($(SYN_LIB_EFF),)
	$(error set SKY130_LIB=/path/to/sky130_fd_sc_hd__ss_100C_1v60.lib)
endif
	@for p in $(PERIODS); do \
	    echo "=== Sweeping CLK_PERIOD=$${p} ns ==="; \
	    $(MAKE) --no-print-directory syn CLK_PERIOD=$$p SYN_DIR=$(BUILD)/syn_sweep/p_$$p > $(BUILD)/syn_sweep_p$${p}.log 2>&1 || exit 1; \
	done
	@echo ""; echo "=== Genus Frequency Sweep Summary ==="
	@for p in $(PERIODS); do \
	    echo "--- CLK_PERIOD=$${p} ns ---"; \
	    grep -E "Timing|Slack|Area|Leaf Instance|Total Area|Worst Neg|Total Neg" $(BUILD)/syn_sweep/p_$$p/reports/qor.rpt || true; \
	done

# ---- gate-level simulation -------------------------------------------------
GLS_RUN := $(BUILD)/gls/$(TEST)
GLS_PLUSARGS = +hex=$(SRC)/prog.hex +tohost=$$(cat $(SRC)/tohost.addr) \
               +max_cycles=$(MAX_CYCLES) +half_period=$(GLS_HALF_PERIOD) $(if $(filter 1,$(WAVES)),+vcd)
GLS_DEFS_XRUN := $(if $(SDF),-define SDF_FILE=\"$(abspath $(SDF))\",-define FUNCTIONAL -define UNIT_DELAY)
GLS_DEFS_IVL  := $(if $(SDF),-DSDF_FILE=\"$(abspath $(SDF))\",-DFUNCTIONAL -DUNIT_DELAY)

gls: $(SW_DEP)
	@mkdir -p $(GLS_RUN)
ifeq ($(SIM),xcelium)
	cd $(GLS_RUN) && $(XRUN) -64bit -sv -timescale 1ns/1ps -access +r -top tb_gls $(GLS_DEFS_XRUN) \
	    -xmlibdirname $(BUILD)/xcelium_gls.d -l xrun.log \
	    $(abspath $(SKY130_VERILOG)) $(abspath $(GLS_NETLIST)) $(TB_GLS_SRCS) $(GLS_PLUSARGS) | tee sim.log
else ifeq ($(SIM),icarus)
	@mkdir -p $(BUILD)/icarus_gls
	$(IVERILOG) -g2012 $(IVERILOG_FLAGS_EXTRA) $(GLS_DEFS_IVL) -s tb_gls -o $(BUILD)/icarus_gls/tb.vvp \
	    $(abspath $(SKY130_VERILOG)) $(abspath $(GLS_NETLIST)) $(TB_GLS_SRCS)
	cd $(GLS_RUN) && $(VVP) $(VVP_FLAGS_EXTRA) $(BUILD)/icarus_gls/tb.vvp $(GLS_PLUSARGS) | tee sim.log
else
	$(error SIM must be xcelium or icarus)
endif

gls_regress:
	@mkdir -p $(BUILD)
	@fails=0; for t in $(TESTS); do \
	    if $(MAKE) --no-print-directory gls TEST=$$t > $(BUILD)/gls_regress_$$t.log 2>&1 && grep -q "\[tb\] PASS" $(BUILD)/gls_regress_$$t.log; then \
	        echo "PASS  $$t  [GLS]"; \
	    else \
	        echo "FAIL  $$t  [GLS]  (log: build/gls_regress_$$t.log)"; fails=$$((fails + 1)); \
	    fi; \
	done; \
	echo "$$fails failing test(s)"; [ $$fails -eq 0 ]

pdk_lef: $(PATCHED_TECH_LEF) $(MERGED_CELL_LEF)

$(PATCHED_TECH_LEF): $(ROOT)/pnr/scripts/merge_sky130.py
ifeq ($(PDK_HD_DIR),)
	$(error set PDK_HD_DIR=/path/to/sky130_fd_sc_hd/latest)
endif
	$(PYTHON) $(ROOT)/pnr/scripts/merge_sky130.py $(PDK_HD_DIR) $(MERGED_CELL_LEF) --tlef-out $(PATCHED_TECH_LEF)

$(MERGED_CELL_LEF): $(PATCHED_TECH_LEF)
	@test -f $@ || $(PYTHON) $(ROOT)/pnr/scripts/merge_sky130.py $(PDK_HD_DIR) $(MERGED_CELL_LEF) --tlef-out $(PATCHED_TECH_LEF)

pnr_import:
	@if [ ! -f "$(BUILD)/syn/netlist/riscv_core.v" ] || [ ! -f "$(BUILD)/syn/netlist/riscv_core.sdc" ]; then \
	    echo "ERROR: Run 'make syn' first to generate $(BUILD)/syn/netlist/riscv_core.{v,sdc}"; \
	    exit 1; \
	fi
	@mkdir -p $(ROOT)/pnr/inputs
	cp $(BUILD)/syn/netlist/riscv_core.v $(BUILD)/syn/netlist/riscv_core.sdc $(ROOT)/pnr/inputs/
	@echo "Copied Genus netlist and SDC into pnr/inputs/"

pnr: $(PNR_LEF_DEP)
ifeq ($(CELL_LEF_EFF),)
	$(error set CELL_LEF=/path/to/sky130_fd_sc_hd.lef (or PDK_HD_DIR=/path/to/sky130_fd_sc_hd/latest))
endif
ifeq ($(SKY130_LIB),)
	$(error set SKY130_LIB=/path/to/sky130_fd_sc_hd__tt_025C_1v80.lib)
endif
	@if [ ! -f "$(abspath $(NETLIST))" ] || [ ! -f "$(abspath $(SDC))" ]; then \
	    echo "ERROR: Missing netlist ($(NETLIST)) or SDC ($(SDC))."; \
	    echo "       Run 'make syn' (and optionally 'make pnr_import'), or pass NETLIST=... SDC=..."; \
	    exit 1; \
	fi
	@mkdir -p $(BUILD)/pnr
	cd $(BUILD)/pnr && ROOT=$(ROOT) \
	    NETLIST="$(abspath $(NETLIST))" SDC="$(abspath $(SDC))" \
	    TECH_LEF="$(abspath $(TECH_LEF_EFF))" CELL_LEF="$(abspath $(CELL_LEF_EFF))" \
	    SKY130_LIB="$(abspath $(SKY130_LIB))" \
	    SKY130_LIB_SLOW="$(abspath $(SKY130_LIB_SLOW))" \
	    SKY130_LIB_FAST="$(abspath $(SKY130_LIB_FAST))" \
	    QRC_TECH="$(abspath $(QRC_TECH))" CAP_TABLE="$(abspath $(CAP_TABLE))" \
	    GDS_MAP="$(abspath $(GDS_MAP))" \
	    CORE_UTIL=$(CORE_UTIL) ASPECT_RATIO=$(ASPECT_RATIO) CORE_MARGIN=$(CORE_MARGIN) \
	    $(INNOVUS) -no_gui -init $(ROOT)/pnr/scripts/innovus.tcl -log innovus

golden:
	@for t in $(TESTS); do \
	    $(MAKE) --no-print-directory PREBUILT=0 TEST=$$t sw spike || exit 1; \
	    mkdir -p $(GOLDEN)/$$t; \
	    cp $(BUILD)/tests/$$t/prog.hex $(BUILD)/tests/$$t/tohost.addr \
	       $(BUILD)/tests/$$t/spike.log $(BUILD)/tests/$$t/prog.dis $(GOLDEN)/$$t/; \
	done

clean:
	rm -rf $(BUILD)
