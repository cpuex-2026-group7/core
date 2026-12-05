# Run with `make -C test/rob` from the repository root (WSL/Linux).
TEST_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
ROOT_DIR := $(abspath $(TEST_DIR)/../..)
VERILATOR ?= verilator
BUILD_DIR ?= $(TEST_DIR)/obj_dir

RTL := $(ROOT_DIR)/src/defs/types.sv \
       $(ROOT_DIR)/src/defs/isa.sv \
       $(ROOT_DIR)/src/defs/ooo_types.sv \
       $(ROOT_DIR)/src/defs/frontend_defs.sv \
       $(ROOT_DIR)/src/defs/uop_types.sv \
       $(ROOT_DIR)/src/backend/defs/rob_types.sv \
       $(ROOT_DIR)/src/frontend/ftq.sv \
       $(ROOT_DIR)/src/common/multi_port_ram.sv \
       $(ROOT_DIR)/src/rob/rob.sv
SOURCES := $(RTL) $(TEST_DIR)/test_rob.sv
EXE := $(BUILD_DIR)/Vtest_rob

.PHONY: test lint
test: $(EXE)
	$(EXE)

$(EXE): $(SOURCES) $(TEST_DIR)/Makefile
	$(VERILATOR) --binary --timing --top-module test_rob \
	  --Mdir "$(BUILD_DIR)" $(SOURCES)

lint:
	$(VERILATOR) --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL \
	  -Wno-UNUSEDPARAM -Wno-TIMESCALEMOD --top-module rob $(RTL)
