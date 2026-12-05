# core_top 全体テスト（frontend / decoder / rename / rob / backend / FPU / memory フル統合）
# WSL2 の Ubuntu で実行する。
#
#   make                        ビルドして全テストケースを実行
#   make CASE=fib               特定のテストケースのみ実行（all / boot_alu / mem_uart / branch / jump / fpu / fbranch / load_viol / fib / stress / random）
#   make SEED=42 RAND_TESTS=5   ランダムテストのシードと回数
#   make TRACE=1                コミットトレースを表示
#   make WAVE=1                 VCD 波形を tb_core_top.vcd に出力
#   make FPU_MODEL=1            本物 FPU RTL の代わりに test/eu_*_top/models の簡易モデルを使用
#   make lint                   テストベンチと RTL を Verilator の -Wall で lint のみ実行
#   make clean                  ビルド結果と波形を消す
#
# RTL は 2 つ上（リポジトリ直下）の src/ から読む。
# memory は src/memory/memory_repository/rtl/、FPU は src/fpu/fpu_repository/src/。
# Vivado IP（clk_wiz_core / fifo_generator_0・1 / mig_7series_0）は models/ip_stubs.sv を使用。

CASE       ?= all
SEED       ?= 1
RAND_TESTS ?= 5
RAND_LEN   ?= 120
TRACE      ?= 0
WAVE       ?= 0
FPU_MODEL  ?= 0
CXXOPT     ?= -Os

TEST_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
RTL_DIR  := $(abspath $(TEST_DIR)/../../src)
MEM_DIR  ?= $(RTL_DIR)/memory/memory_repository/rtl
FPU_DIR  ?= $(RTL_DIR)/fpu/fpu_repository/src

ifeq ($(wildcard $(RTL_DIR)/defs/types.sv),)
  $(error $(RTL_DIR)/defs/types.sv が無い。test/core_top/ はリポジトリ直下の test/ の中に置くこと)
endif
ifeq ($(wildcard $(MEM_DIR)/mem_top.sv),)
  $(error $(MEM_DIR)/mem_top.sv が無い。memory リポジトリを src/memory/memory_repository に clone すること)
endif

# package は使う側より先に読む
PKGS := $(addprefix $(RTL_DIR)/defs/,types.sv ooo_types.sv isa.sv uop_types.sv frontend_defs.sv) \
        $(addprefix $(RTL_DIR)/backend/defs/,back_types.sv iq_types.sv rr_types.sv ex_types.sv rob_types.sv lsu_types.sv) \
        $(MEM_DIR)/memory/dram/master_fifo_slave.sv

# コア本体モジュール（memory_repository / fpu_repository / archive / test は除外）
CORE_MODS := core_top async_to_sync seven_seg \
             find_empty_slot multi_port_ram one_hot_dec one_hot_enc \
             frontend_top br_decoder br_checker brtag_mng btb fetchq ftq ghr gshare ras \
             decoder \
             rename_top rmt freelist alloclist \
             rob \
             backend_top \
             age_matrix selector iq_core iq_i iq_mem iq_f iq_top \
             rf_top \
             ex_top \
             eu_0_top eu_0_fu_0_top eu_0_fu_1_top add sub sra beq blt pc_plus_1_eu_0 br_target \
             eu_1_top eu_1_fu_0_top agu \
             eu_2_top eu_2_fu_0_top eu_2_fu_1_top eu_2_fu_2_top fbeq fblt fbr_target fcsign flhi fli pc_plus_1_eu_2 \
             eu_3_top eu_3_fu_0_top eu_3_fu_1_top eu_3_fu_2_top \
             lsu_top ldq stq lsu_controller lsu_searcher

MEM_MODS := mem_top recv_loader send_loader imem router d_cache dram_buf dram_controller uart_rx uart_tx

find_core_mod = $(shell grep -rlE '^\s*module\s+$(1)\b' --include='*.sv' --exclude-dir=memory_repository --exclude-dir=fpu_repository --exclude-dir=archive --exclude-dir=test $(RTL_DIR) /dev/null)
find_mem_mod  = $(shell grep -rlE '^\s*module\s+$(1)\b' --include='*.sv' --exclude-dir=archive --exclude-dir=test $(MEM_DIR) /dev/null)

CORE_RTL := $(foreach m,$(CORE_MODS),$(call find_core_mod,$(m)))
MEM_RTL  := $(foreach m,$(MEM_MODS),$(call find_mem_mod,$(m)))

ifneq ($(words $(CORE_RTL)),$(words $(CORE_MODS)))
  $(error $(RTL_DIR) 以下で CORE_MODS のどれかが見つからないか、2 つ以上ある)
endif
ifneq ($(words $(MEM_RTL)),$(words $(MEM_MODS)))
  $(error $(MEM_DIR) 以下で MEM_MODS のどれかが見つからないか、2 つ以上ある)
endif

ifeq ($(FPU_MODEL),1)
  FPU_RTL := $(addprefix $(TEST_DIR)/../eu_2_top/models/,eu_2_model_pkg.sv fmul.sv ftoi.sv) \
             $(addprefix $(TEST_DIR)/../eu_3_top/models/,eu_3_model_pkg.sv itof.sv fadd.sv fsqrt.sv fdiv.sv)
  EXTRA_DEFS := -DFPU_MODEL
else
  FPU_MODS := fadd fmul ftoi itof fdiv fsqrt
  find_fpu_mod = $(shell grep -rlE '^\s*module\s+$(1)\b' --include='*.sv' --exclude-dir=archive --exclude-dir=test $(FPU_DIR) /dev/null)
  FPU_RTL := $(foreach m,$(FPU_MODS),$(call find_fpu_mod,$(m)))
  ifneq ($(words $(FPU_RTL)),$(words $(FPU_MODS)))
    $(error $(FPU_DIR) 以下で FPU_MODS のどれかが見つからないか、2 つ以上ある。FPU_MODEL=1 で簡易モデルを使用可能)
  endif
  EXTRA_DEFS :=
endif

MODELS := $(TEST_DIR)/models/ip_stubs.sv
TB_PKGS := $(TEST_DIR)/isa_ref_pkg.sv
TB := $(TEST_DIR)/tb_core_top.sv

TRACE_FLAG := $(if $(filter 1,$(WAVE)),--trace,)

# -j 0 だと Verilator 5.020 が終了時に "attempted to destroy locked Thread Pool" で落ちることがある
VFLAGS := --binary --timing --build-jobs 0 --verilate-jobs 1 --top-module tb_core_top -O3 \
          $(TRACE_FLAG) $(EXTRA_DEFS) -Wno-fatal -Wno-TIMESCALEMOD \
          -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND \
          -MAKEFLAGS OPT_FAST=$(CXXOPT) -MAKEFLAGS OPT_SLOW=$(CXXOPT) -MAKEFLAGS OPT_GLOBAL=$(CXXOPT)

.DEFAULT_GOAL := run
.PHONY: run build lint clean

build:
	@command -v verilator >/dev/null || { echo "verilator が無い。WSL で sudo apt install verilator を実行して"; exit 1; }
	verilator $(VFLAGS) --Mdir obj_dir $(PKGS) $(MODELS) $(FPU_RTL) $(CORE_RTL) $(MEM_RTL) $(TB_PKGS) $(TB) -o Vtb_core_top

run: build
	./obj_dir/Vtb_core_top +case=$(CASE) +seed=$(SEED) +rand_tests=$(RAND_TESTS) +rand_len=$(RAND_LEN) +trace=$(TRACE) $(if $(filter 1,$(WAVE)),+wave=1,)

lint:
	verilator --lint-only --timing -Wall -Wno-DECLFILENAME -Wno-TIMESCALEMOD \
	  -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-UNUSEDGENVAR -Wno-PINCONNECTEMPTY \
	  $(EXTRA_DEFS) --top-module tb_core_top \
	  $(PKGS) $(MODELS) $(FPU_RTL) $(CORE_RTL) $(MEM_RTL) $(TB_PKGS) $(TB)

clean:
	rm -rf obj_dir tb_core_top.vcd
