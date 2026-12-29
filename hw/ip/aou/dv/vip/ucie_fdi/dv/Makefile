# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
#
# Self-test of the UCIe FDI model (README.md "Self-test"). Needs a simulator and
# an Accellera uvm-core checkout, nothing else:
#
#   make UVM_HOME=<uvm-core> [SIM=vcs|verilator] [TEST=ucie_fdi_smoke_test] [SEED=1] [PLUSARGS=...]
#
# `make build` compiles, `make run` runs one test (in build/<sim>/<test>.seed<n>[.<RUN_TAG>]),
# `make test` does both. A run passes when the simulator exits 0 and the log
# ends with no UVM_ERROR and no UVM_FATAL; `make run` exits non-zero otherwise,
# and the FAIL line gives the simulator's exit status when it is not 0 (128+N is
# death by signal N). Builds and runs stay under build/ (git-ignored). Verilator
# solves randomize() with z3: put it on PATH or set VERILATOR_SOLVER="<z3> --in".
#
#   make regress UVM_HOME=<uvm-core> [SIM=...] [SEED=1] [JOBS=4] [RUNS="all|ci|<names>"]
#
# runs the list in tests.txt on the simulator `make build` compiled, JOBS at a time
# (regress.sh); it exits non-zero when a run failed or RUNS selects none.
#
#   make lint UVM_HOME=<uvm-core>
#
# needs python3, verible-verilog-lint and verilator.

UCIE_FDI_HOME := $(abspath ..)
SELFTEST      := $(abspath .)
export UCIE_FDI_HOME
UVM_HOME ?= $(error set UVM_HOME to an Accellera uvm-core checkout (src/uvm_pkg.sv))
# On macOS uvm-core's <malloc.h> is in the SDK's malloc/ directory.
MACOS_SDK := $(if $(filter Darwin,$(shell uname -s)),$(shell xcrun --show-sdk-path 2>/dev/null))
SDK_CFLAGS := $(if $(MACOS_SDK),-isystem $(MACOS_SDK)/usr/include/malloc)
# The build runs in its own directory: a relative path would not hold there.
UVM_ABS   = $(abspath $(UVM_HOME))
SIM      ?= vcs
TEST     ?= ucie_fdi_smoke_test
SEED     ?= 1
PLUSARGS ?=
JOBS     ?= 4
BUILD    := $(SELFTEST)/build/$(SIM)
RUN_TAG  ?=
RUN_DIR  := $(SELFTEST)/build/$(SIM)/$(TEST).seed$(SEED)$(if $(RUN_TAG),.$(RUN_TAG))
TOP      := ucie_fdi_selftest_top
SRCS      = +incdir+$(UVM_ABS)/src $(UVM_ABS)/src/uvm_pkg.sv -f $(UCIE_FDI_HOME)/uvm/ucie_fdi.f \
            +incdir+$(SELFTEST) $(SELFTEST)/ucie_fdi_selftest_pkg.sv $(SELFTEST)/ucie_fdi_selftest_top.sv

ifeq ($(SIM),vcs)
SIMV := $(BUILD)/simv
BUILD_CMD = cd $(BUILD) && vcs -full64 -sverilog -timescale=1ns/1ps -debug_access+r $(SRCS) \
  $(UVM_ABS)/src/dpi/uvm_dpi.cc -CFLAGS "-DVCS -I$(UVM_ABS)/src/dpi" -top $(TOP) -o $(SIMV) -l $(BUILD)/build.log
RUN_CMD = $(SIMV) +UVM_TESTNAME=$(TEST) +ntb_random_seed=$(SEED) $(PLUSARGS)
else ifeq ($(SIM),verilator)
SIMV := $(BUILD)/V$(TOP)
BUILD_CMD = verilator --binary --timing --vpi -Wno-fatal --timescale 1ns/1ps --top-module $(TOP) \
  --Mdir $(BUILD) -j $(JOBS) -CFLAGS "-DVM_TIMING=1 -I$(UVM_ABS)/src/dpi $(SDK_CFLAGS)" $(SRCS) $(SELFTEST)/uvm_dpi_verilator.cc \
  > $(BUILD)/build.log 2>&1
RUN_CMD = $(SIMV) +UVM_TESTNAME=$(TEST) +verilator+seed+$(SEED) $(PLUSARGS)
else
$(error SIM=$(SIM): use vcs or verilator)
endif

RUNS     ?= all

.PHONY: build run test regress lint clean
build:
	mkdir -p $(BUILD)
	$(BUILD_CMD)

run:
	@mkdir -p $(RUN_DIR)
	@cd $(RUN_DIR) && $(RUN_CMD) > sim.log 2>&1; rc=$$?; \
	  if [ $$rc -ne 0 ]; then echo "FAIL: $(RUN_DIR)/sim.log (simulator exit $$rc)"; exit 1; \
	  elif grep -q 'UVM_ERROR : *0$$' sim.log && grep -q 'UVM_FATAL : *0$$' sim.log; then \
	    echo "PASS: $(RUN_DIR)/sim.log"; else echo "FAIL: $(RUN_DIR)/sim.log"; exit 1; fi

test: build
	@$(MAKE) --no-print-directory run

regress:
	@SIM=$(SIM) SEED=$(SEED) UVM_HOME=$(UVM_ABS) MAKE=$(MAKE) MAKEFLAGS= ./regress.sh $(JOBS) $(RUNS)

# The rule list against the code, Verible's style rules, and Verilator's lint of
# the model with its self-test. Warnings are errors.
lint:
	python3 -I $(UCIE_FDI_HOME)/scripts/check_rules.py
	verible-verilog-lint --rules_config=$(UCIE_FDI_HOME)/lint/verible.rules \
	  $$(find $(UCIE_FDI_HOME) -path $(SELFTEST)/build -prune -o -type f \( -name '*.sv' -o -name '*.svh' \) -print)
	@mkdir -p $(SELFTEST)/build
	@printf '%s\n' '`verilator_config' 'lint_off -file "$(UVM_ABS)/*"' > $(SELFTEST)/build/uvm.vlt
	verilator --lint-only -Wall --timing --top-module $(TOP) $(SELFTEST)/build/uvm.vlt \
	  $(UCIE_FDI_HOME)/lint/verilator.vlt $(SRCS)

clean:
	rm -rf $(SELFTEST)/build
