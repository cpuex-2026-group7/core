# Run with `make -C test/rename_top` from the repository root (WSL/Linux).
TEST_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
ROOT_DIR := $(abspath $(TEST_DIR)/../..)
VERILATOR ?= verilator
BUILD_DIR ?= $(TEST_DIR)/obj_dir

RTL := $(ROOT_DIR)/src/defs/types.sv \
       $(ROOT_DIR)/src/defs/isa.sv \
       $(ROOT_DIR)/src/defs/ooo_types.sv \
       $(ROOT_DIR)/src/defs/frontend_defs.sv \
       $(ROOT_DIR)/src/defs/uop_types.sv \
       $(ROOT_DIR)/src/backend/defs/back_types.sv \
       $(ROOT_DIR)/src/backend/defs/ex_types.sv \
       $(ROOT_DIR)/src/backend/defs/rob_types.sv \
       $(ROOT_DIR)/src/backend/defs/lsu_types.sv \
       $(ROOT_DIR)/src/common/find_empty_slot.sv \
       $(ROOT_DIR)/src/common/one_hot_dec.sv \
       $(ROOT_DIR)/src/decoder/decoder.sv \
       $(ROOT_DIR)/src/rename/rmt.sv \
       $(ROOT_DIR)/src/rename/alloclist.sv \
       $(ROOT_DIR)/src/rename/freelist.sv \
       $(ROOT_DIR)/src/rename/rename_top.sv
SOURCES := $(RTL) $(TEST_DIR)/test_rename_top.sv
EXE := $(BUILD_DIR)/Vtest_rename_top

.PHONY: test lint
test: $(EXE)
	$(EXE)

$(EXE): $(SOURCES) $(TEST_DIR)/Makefile
	$(VERILATOR) --binary --timing --top-module test_rename_top \
	  --Mdir "$(BUILD_DIR)" $(SOURCES)

lint:
	$(VERILATOR) --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL \
	  -Wno-UNUSEDPARAM -Wno-TIMESCALEMOD --top-module rename_top $(RTL)
