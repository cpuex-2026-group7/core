`timescale 1ns / 1ps
`default_nettype none

// core_top 全体テストベンチ（frontend / decoder / rename / rob / backend / FPU / memory フル統合）
//
// 実行オプション:
//   +case=<name>       実行するテストケース（all / boot_alu / mem_uart / branch / jump /
//                      fpu / fbranch / load_viol / fib / stress / random、既定 all）
//   +seed=<N>          ランダムテストの乱数シード（既定 1）
//   +rand_tests=<N>    ランダムテストのプログラム本数（既定 5）
//   +rand_len=<N>      ランダムテスト 1 本あたりの本体命令数（既定 120）
//   +trace=1           コミット毎のトレース出力を有効化
//   +wave=1            tb_core_top.vcd に波形を出力（WAVE=1 ビルド時）
//
// 検証内容:
//   1. UART ブートプロトコル（0x99 -> プログラムサイズ & プログラム -> 0xaa -> データ -> boot_done）
//      と IMEM / DRAM 初期値の厳密照合
//   2. コミットごとの Golden ISA v2.3 モデルとの逐次比較（PC / 書き込み有無 / ldst / 結果値）
//   3. halt 後の全アーキテクチャレジスタ（x0..x31, f0..f31）と Golden の照合
//   4. halt 後の D$ + DRAM 合成メモリ（0..1023）と Golden の照合
//   5. UART TX 出力（0xFFFF_FFFF への store -> 外部ピン UART_RXD_OUT のシリアル復号）と Golden の照合
//   6. 分岐誤予測復帰・load violation (excp) 復帰などマイクロアーキテクチャイベントの発生確認

module tb_core_top
  import types::*;
  import isa::*;
  import ooo_types::*;
  import isa_ref_pkg::*;
();

  // memory の SIM_MODE はデータ受信のタイムアウトが 200 クロックなので、1 バイト（10 bit）をそれより短くする
  localparam int BAUD        = 115200;
  localparam int CLK_PER_BIT = 16;
  localparam int CLK_HZ      = BAUD * CLK_PER_BIT;
  localparam int MEM_WORDS   = 1024;
  localparam int DC_WAY_DEPTH = 2048;
  localparam int DC_TAG_BITS  = 19;  // 32 - log2(2048) - log2(4) = 19
  localparam int DC_META_W    = DC_TAG_BITS + 2;
  localparam int MAX_ERRORS_PER_CASE = 20;

  logic clk;
  logic resetn;
  logic host_tx;  // ホスト -> FPGA（UART_TXD_IN）
  logic host_rx;  // FPGA -> ホスト（UART_RXD_OUT）
  logic [7:0] an;
  logic ca, cb, cc, cd, ce, cf, cg, dp;

  wire [12:0] ddr2_addr;
  wire [ 2:0] ddr2_ba;
  wire        ddr2_cas_n;
  wire [ 0:0] ddr2_ck_n;
  wire [ 0:0] ddr2_ck_p;
  wire [ 0:0] ddr2_cke;
  wire        ddr2_ras_n;
  wire        ddr2_we_n;
  wire [15:0] ddr2_dq;
  wire [ 1:0] ddr2_dqs_n;
  wire [ 1:0] ddr2_dqs_p;
  wire [ 0:0] ddr2_cs_n;
  wire [ 1:0] ddr2_dm;
  wire [ 0:0] ddr2_odt;

  initial clk = 1'b0;
  always #5 clk = ~clk;

  core_top #(
    .CLK_HZ  (CLK_HZ),
    .SIM_MODE(1'b1)
  ) dut (
    .CLK100MHZ   (clk),
    .CPU_RESETN  (resetn),
    .UART_TXD_IN (host_tx),
    .UART_RXD_OUT(host_rx),
    .AN          (an),
    .CA          (ca),
    .CB          (cb),
    .CC          (cc),
    .CD          (cd),
    .CE          (ce),
    .CF          (cf),
    .CG          (cg),
    .DP          (dp),
    .ddr2_addr   (ddr2_addr),
    .ddr2_ba     (ddr2_ba),
    .ddr2_cas_n  (ddr2_cas_n),
    .ddr2_ck_n   (ddr2_ck_n),
    .ddr2_ck_p   (ddr2_ck_p),
    .ddr2_cke    (ddr2_cke),
    .ddr2_ras_n  (ddr2_ras_n),
    .ddr2_we_n   (ddr2_we_n),
    .ddr2_dq     (ddr2_dq),
    .ddr2_dqs_n  (ddr2_dqs_n),
    .ddr2_dqs_p  (ddr2_dqs_p),
    .ddr2_cs_n   (ddr2_cs_n),
    .ddr2_dm     (ddr2_dm),
    .ddr2_odt    (ddr2_odt)
  );

  int cycle;
  initial cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;

  // オプション
  string opt_case;
  int    opt_seed;
  int    opt_rand_tests;
  int    opt_rand_len;
  int    opt_trace;
  int    opt_wave;

  // 全体カウンタ
  int total_cases  = 0;
  int passed_cases = 0;
  int total_errors = 0;
  int case_errors  = 0;

  // =========================================================================
  // 物理レジスタファイル WB シャドウ（multi_port_ram の内部実装非依存）
  // =========================================================================
  logic [31:0] shadow_prf_int  [PREG_NUM_INT];
  logic [31:0] shadow_prf_float[PREG_NUM_FLOAT];

  // Golden ISA 状態
  localparam int MAX_PROG_WORDS = 4096;
  logic        monitor_en = 1'b0;
  pc_t         ref_pc;
  logic [31:0] ref_regs[64];
  logic [31:0] ref_mem[MEM_WORDS];
  logic [31:0] cur_prog[MAX_PROG_WORDS];
  int          cur_prog_len;
  logic [7:0]  exp_tx[$];
  bit          ref_halted;
  int          commit_cnt;
  int          last_commit_cyc;
  int          stat_mispredict;
  int          stat_resolve;
  int          stat_excp;

  task automatic fail_msg(input string msg);
    if (case_errors < MAX_ERRORS_PER_CASE) begin
      $display("  [c=%0d] FAIL: %s", cycle, msg);
    end
    case_errors++;
  endtask

  // =========================================================================
  // ホスト UART 受信（FPGA の UART_RXD_OUT をサンプリング）
  // =========================================================================
  logic        rx_enable = 1'b0;
  logic [7:0]  rx_bytes[$];
  int          rx_cycle[$];

  initial begin
    logic [7:0] b;
    forever begin
      wait (rx_enable && host_rx === 1'b1);
      @(negedge host_rx or negedge rx_enable);
      if (!rx_enable) continue;
      repeat (CLK_PER_BIT / 2) @(posedge clk);
      if (!rx_enable) continue;
      if (host_rx !== 1'b0) begin
        fail_msg("UART RX: start bit が短い（グリッチ）");
        continue;
      end
      for (int i = 0; i < 8; i++) begin
        repeat (CLK_PER_BIT) @(posedge clk);
        b[i] = host_rx;
      end
      repeat (CLK_PER_BIT) @(posedge clk);
      if (!rx_enable) continue;
      if (host_rx !== 1'b1) begin
        fail_msg($sformatf("UART RX: stop bit が 1 でない（データ 0x%02h）", b));
      end
      rx_bytes.push_back(b);
      rx_cycle.push_back(cycle);
    end
  end

  task automatic uart_send(input logic [7:0] b);
    host_tx = 1'b0;
    repeat (CLK_PER_BIT) @(negedge clk);
    for (int i = 0; i < 8; i++) begin
      host_tx = b[i];
      repeat (CLK_PER_BIT) @(negedge clk);
    end
    host_tx = 1'b1;
    repeat (CLK_PER_BIT) @(negedge clk);
  endtask

  task automatic uart_send_word(input logic [31:0] w);
    for (int i = 0; i < 4; i++) uart_send(w[8*i+:8]);
  endtask

  task automatic expect_boot_byte(input int idx, input logic [7:0] want, input int timeout);
    int start;
    start = cycle;
    while (rx_bytes.size() <= idx) begin
      if (cycle - start > timeout) begin
        fail_msg($sformatf("boot %0d バイト目（期待 0x%02h）が %0d サイクル待っても来ない", idx, want, timeout));
        return;
      end
      @(posedge clk);
    end
    if (rx_bytes[idx] !== want) begin
      fail_msg($sformatf("boot %0d バイト目 期待 0x%02h 実際 0x%02h", idx, want, rx_bytes[idx]));
    end
  endtask

  // =========================================================================
  // 毎サイクルモニタ：コミット逐次検証 & WB シャドウ更新
  // =========================================================================
  // 1. WB シャドウ更新（NBA で次サイクルから見えるように反映）
  always_ff @(posedge clk) begin
    if (dut.core_rst_ff) begin
      for (int i = 0; i < PREG_NUM_INT; i++) shadow_prf_int[i] <= 32'd0;
      for (int i = 0; i < PREG_NUM_FLOAT; i++) shadow_prf_float[i] <= 32'd0;
    end else begin
      for (int w = 0; w < 3; w++) begin
        if (dut.u_backend_top.u_rf_top.wb_int[w].valid) begin
          shadow_prf_int[dut.u_backend_top.u_rf_top.wb_int[w].rd.idx]
            <= dut.u_backend_top.u_rf_top.wb_int[w].value;
        end
        if (dut.u_backend_top.u_rf_top.wb_float[w].valid) begin
          shadow_prf_float[dut.u_backend_top.u_rf_top.wb_float[w].rd.idx]
            <= dut.u_backend_top.u_rf_top.wb_float[w].value;
        end
      end
    end
  end

  // 2. コミット検査（ROB がコミットする命令の WB は前サイクル以前の posedge で完了済み）
  initial begin
    forever begin
      @(posedge clk);
      if (!dut.core_rst_ff && monitor_en) begin
        if (dut.br_update_ff.mispredict) stat_mispredict++;
        if (|dut.br_update_ff.resolve_mask) stat_resolve++;
        if (dut.excp) stat_excp++;

        if (opt_trace >= 2) begin
          if (dut.u_frontend_top.fire_instr) begin
            $display("  [c=%0d] FE fire pc=%04h insn=%08h (%s) pred=%04h brmask=%02h brtag=%0d",
                     cycle, dut.u_frontend_top.pcs_F1[0], dut.i_mem_rdata[0],
                     disasm(dut.i_mem_rdata[0]), dut.u_frontend_top.predict_pcs[0],
                     dut.u_frontend_top.brmask_resp[0], dut.u_frontend_top.brtag_resp[0]);
          end
          if (dut.br_update_ff.mispredict || (|dut.br_update_ff.resolve_mask)) begin
            $display("  [c=%0d] BR_UPD mis=%0b tag=%0d pc=%04h tgt=%04h taken=%0b res=%02h kill=%02h",
                     cycle, dut.br_update_ff.mispredict, dut.br_update_ff.tag,
                     dut.br_update_ff.pc, dut.br_update_ff.target, dut.br_update_ff.taken,
                     dut.br_update_ff.resolve_mask, dut.br_update_ff.kill_mask);
          end
          for (int k = 0; k < DISPATCH_W; k++) begin
            if (dut.dis_mask[k]) begin
              $display("  [c=%0d] DISP[%0d] pc=%04h ldst=%0d rd=(%0d,%0d) rs1=(%0d,%0d) rs2=(%0d,%0d) brm=%02h tag=%0d",
                       cycle, k, dut.dis_uops[k].pc, dut.dis_ldst[k],
                       dut.dis_uops[k].rd.typ, dut.dis_uops[k].rd.idx,
                       dut.dis_uops[k].rs1.typ, dut.dis_uops[k].rs1.idx,
                       dut.dis_uops[k].rs2.typ, dut.dis_uops[k].rs2.idx,
                       dut.dis_uops[k].brmask, dut.dis_uops[k].br_tag);
            end
          end
          if (dut.u_backend_top.u_ex_top.rr_ex_i[0].common.valid) begin
            $display("  [c=%0d] EX_I pc=%04h fu=%0d op=%04b rs1=(%0d,%0d:%08h) rs2=(%0d,%0d:%08h) pred=%04h",
                     cycle, dut.u_backend_top.u_ex_top.rr_ex_i[0].payload.pc,
                     dut.u_backend_top.u_ex_top.rr_ex_i[0].common.dest_fu,
                     dut.u_backend_top.u_ex_top.rr_ex_i[0].payload.fu_op,
                     dut.u_backend_top.u_ex_top.rr_ex_i[0].common.rs1.typ,
                     dut.u_backend_top.u_ex_top.rr_ex_i[0].common.rs1.idx,
                     dut.u_backend_top.u_ex_top.rr_ex_i[0].common.rs1_val,
                     dut.u_backend_top.u_ex_top.rr_ex_i[0].common.rs2.typ,
                     dut.u_backend_top.u_ex_top.rr_ex_i[0].common.rs2.idx,
                     dut.u_backend_top.u_ex_top.rr_ex_i[0].common.rs2_val,
                     dut.u_backend_top.u_ex_top.rr_ex_i[0].payload.predict_pc);
          end
          if (dut.u_backend_top.u_ex_top.rr_ex_f[0].common.valid) begin
            $display("  [c=%0d] EX_F1 pc=%04h fu=%0d op=%04b rs1=(%0d,%0d:%08h) rs2=(%0d,%0d:%08h) pred=%04h",
                     cycle, dut.u_backend_top.u_ex_top.rr_ex_f[0].payload.pc,
                     dut.u_backend_top.u_ex_top.rr_ex_f[0].common.dest_fu,
                     dut.u_backend_top.u_ex_top.rr_ex_f[0].payload.fu_op,
                     dut.u_backend_top.u_ex_top.rr_ex_f[0].common.rs1.typ,
                     dut.u_backend_top.u_ex_top.rr_ex_f[0].common.rs1.idx,
                     dut.u_backend_top.u_ex_top.rr_ex_f[0].common.rs1_val,
                     dut.u_backend_top.u_ex_top.rr_ex_f[0].common.rs2.typ,
                     dut.u_backend_top.u_ex_top.rr_ex_f[0].common.rs2.idx,
                     dut.u_backend_top.u_ex_top.rr_ex_f[0].common.rs2_val,
                     dut.u_backend_top.u_ex_top.rr_ex_f[0].payload.predict_pc);
          end
          if (dut.excp) begin
            $display("  [c=%0d] EXCP pc=%04h", cycle, dut.excp_pc);
          end
        end

        for (int i = 0; i < DISPATCH_W; i++) begin
          if (dut.u_rob.com_mask[i]) begin
            ref_step_t st;
            logic [31:0] insn, got_val;
            pc_t got_pc;
            rf_idx_t got_ldst;
            preg_t got_rd;
            logic got_rd_valid;

            got_pc       = dut.u_rob.com_pc[i];
            got_ldst     = dut.u_rob.com_ldst[i];
            got_rd       = dut.u_rob.com_rd[i];
            got_rd_valid = dut.u_rob.com_rd_valid[i];

            if (ref_halted) begin
              fail_msg($sformatf("halt 後に余分なコミット発生 (pc=0x%04h)", got_pc));
            end else if (int'(ref_pc) >= cur_prog_len) begin
              fail_msg($sformatf("Golden PC 範囲外: ref_pc=0x%04h (prog size=%0d), dut_pc=0x%04h",
                                 ref_pc, cur_prog_len, got_pc));
            end else begin
              int pc_idx;
              pc_idx = int'(ref_pc);
              insn   = cur_prog[pc_idx];
              st     = ref_exec_one(ref_pc, ref_regs, ref_mem, insn);

              if (got_pc !== st.pc) begin
                fail_msg($sformatf("commit#%0d PC 不一致: 期待 0x%04h (%s) 実際 0x%04h",
                                   commit_cnt, st.pc, disasm(insn), got_pc));
              end

              if (got_rd_valid !== st.has_wb) begin
                fail_msg($sformatf("commit#%0d pc=0x%04h (%s) rd_valid 不一致: 期待 %0b 実際 %0b",
                                   commit_cnt, st.pc, disasm(insn), st.has_wb, got_rd_valid));
              end else if (st.has_wb) begin
                preg_type_t exp_typ;
                exp_typ = (st.ldst < 6'd32) ? PREG_TYPE_INT : PREG_TYPE_FLOAT;
                got_val = (got_rd.typ == PREG_TYPE_INT) ? shadow_prf_int[got_rd.idx]
                                                        : shadow_prf_float[got_rd.idx];

                if (got_ldst !== st.ldst) begin
                  fail_msg($sformatf("commit#%0d pc=0x%04h (%s) ldst 不一致: 期待 %0d 実際 %0d",
                                     commit_cnt, st.pc, disasm(insn), st.ldst, got_ldst));
                end else if (got_rd.typ !== exp_typ) begin
                  fail_msg($sformatf("commit#%0d pc=0x%04h (%s) preg_type 不一致: 期待 %0d 実際 %0d",
                                     commit_cnt, st.pc, disasm(insn), exp_typ, got_rd.typ));
                end else if (st.ldst >= 6'd32) begin
                  if (!fp32_check(got_val, st.wb_val, st.fp_ulp_tol, st.fp_approx, st.fp_zero_sign)) begin
                    fail_msg($sformatf("commit#%0d pc=0x%04h (%s) f%0d 値不一致: 期待 0x%08h (%g) 実際 0x%08h (%g)",
                                       commit_cnt, st.pc, disasm(insn), int'(st.ldst) - 32,
                                       st.wb_val, fp32_to_real(st.wb_val), got_val, fp32_to_real(got_val)));
                  end else if (got_val !== st.wb_val) begin
                    // 許容誤差内の差は以降の命令へ波及させないよう Golden に実値を同期
                    ref_regs[st.ldst] = got_val;
                  end
                end else begin
                  if (got_val !== st.wb_val) begin
                    fail_msg($sformatf("commit#%0d pc=0x%04h (%s) x%0d 値不一致: 期待 0x%08h 実際 0x%08h",
                                       commit_cnt, st.pc, disasm(insn), int'(st.ldst),
                                       st.wb_val, got_val));
                  end
                end
              end

              if (st.is_tx) exp_tx.push_back(st.tx_byte);
              if (st.is_halt) ref_halted = 1'b1;

              if (opt_trace != 0) begin
                if (st.has_wb) begin
                  $display("  [c=%0d] #%0d pc=%04h %-24s -> %s%0d = 0x%08h",
                           cycle, commit_cnt, st.pc, disasm(insn),
                           (st.ldst < 6'd32) ? "x" : "f",
                           (st.ldst < 6'd32) ? int'(st.ldst) : int'(st.ldst) - 32,
                           ref_regs[st.ldst]);
                end else begin
                  $display("  [c=%0d] #%0d pc=%04h %-24s",
                           cycle, commit_cnt, st.pc, disasm(insn));
                end
              end
            end

            commit_cnt++;
            last_commit_cyc = cycle;
          end
        end
      end
    end
  end

  // =========================================================================
  // メモリ読み出し（D$ valid ライン優先、なければ sim_dram）
  // =========================================================================
  function automatic logic [31:0] read_dut_mem(input int word_addr);
    int idx, ofs;
    logic [DC_META_W-1:0] m0, m1;
    logic [127:0] line;
    idx = (word_addr >> 2) & (DC_WAY_DEPTH - 1);
    ofs = word_addr & 3;
    m0  = dut.u_mem_top.d_cache_inst.meta_ram_0[idx];
    m1  = dut.u_mem_top.d_cache_inst.meta_ram_1[idx];
    if (m0[DC_META_W-1] && m0[DC_TAG_BITS-1:0] == '0) begin
      line = dut.u_mem_top.d_cache_inst.data_ram_0[idx];
    end else if (m1[DC_META_W-1] && m1[DC_TAG_BITS-1:0] == '0) begin
      line = dut.u_mem_top.d_cache_inst.data_ram_1[idx];
    end else begin
      line = dut.u_mem_top.gen_sim_dram.sim_dram[word_addr >> 2];
    end
    return line[32*ofs+:32];
  endfunction

  // =========================================================================
  // 共通テスト実行エンジン：リセット -> UART boot -> 実行 -> 全検証
  // =========================================================================
  task automatic run_program(
    input string       name,
    input logic [31:0] prog[$],
    input logic [31:0] init_data[$],
    input int          max_cycles,
    input int          min_mispredict = 0,
    input int          min_excp       = 0
  );
    int start_cyc, tx_wait_start, n_tx;
    logic [127:0] line;
    logic [31:0] want, got;
    preg_t p;

    total_cases++;
    case_errors = 0;
    $display("=== [%0d] %s (prog=%0d words, data=%0d words) ===",
             total_cases, name, prog.size(), init_data.size());

    // 1. 完全リセット（D$・DRAM・IMEM も電源投入状態へ初期化）
    monitor_en = 1'b0;
    rx_enable  = 1'b0;
    host_tx    = 1'b1;
    resetn     = 1'b0;
    repeat (10) @(negedge clk);

    for (int i = 0; i < DC_WAY_DEPTH; i++) begin
      dut.u_mem_top.d_cache_inst.meta_ram_0[i] = '0;
      dut.u_mem_top.d_cache_inst.meta_ram_1[i] = '0;
      dut.u_mem_top.d_cache_inst.data_ram_0[i] = '0;
      dut.u_mem_top.d_cache_inst.data_ram_1[i] = '0;
      dut.u_mem_top.d_cache_inst.lru_ram[i]    = 1'b0;
    end
    for (int i = 0; i < 256; i++) begin
      dut.u_mem_top.gen_sim_dram.sim_dram[i] = '0;
    end
    for (int i = 0; i < prog.size() + 32; i++) begin
      dut.u_mem_top.imem_inst.ram[i] = 32'd0;
    end

    // Golden 状態初期化
    cur_prog_len = prog.size();
    for (int i = 0; i < cur_prog_len && i < MAX_PROG_WORDS; i++) cur_prog[i] = prog[i];
    ref_pc     = '0;
    ref_halted = 1'b0;
    exp_tx.delete();
    rx_bytes.delete();
    rx_cycle.delete();
    for (int i = 0; i < 64; i++) ref_regs[i] = 32'd0;
    for (int i = 0; i < MEM_WORDS; i++) begin
      ref_mem[i] = (i < init_data.size()) ? init_data[i] : 32'd0;
    end
    commit_cnt      = 0;
    stat_mispredict = 0;
    stat_resolve    = 0;
    stat_excp       = 0;

    repeat (10) @(negedge clk);
    resetn    = 1'b1;
    rx_enable = 1'b1;

    // 2. UART Boot プロトコル実行
    expect_boot_byte(0, 8'h99, 2000);
    uart_send_word(32'(prog.size() * 4));
    for (int i = 0; i < prog.size(); i++) uart_send_word(prog[i]);

    expect_boot_byte(1, 8'haa, 2000);
    // recv_loader はデータモードで最初の 1 バイトを受信してからタイムアウト計時を始めるため、
    // 初期データが空でも最低 1 ワード (0x0) を送る
    if (init_data.size() == 0) begin
      uart_send_word(32'd0);
    end else begin
      for (int i = 0; i < init_data.size(); i++) uart_send_word(init_data[i]);
    end

    start_cyc = cycle;
    while (!dut.boot_done) begin
      if (cycle - start_cyc > 3000) begin
        fail_msg("boot_done が立たない");
        break;
      end
      @(posedge clk);
    end

    // IMEM / DRAM 書き込み検証
    for (int i = 0; i < prog.size(); i++) begin
      got = dut.u_mem_top.imem_inst.ram[i];
      if (got !== prog[i]) begin
        fail_msg($sformatf("boot IMEM[%0d] 期待 0x%08h 実際 0x%08h", i, prog[i], got));
      end
    end
    for (int i = 0; i < ((init_data.size() + 3) / 4) * 4; i++) begin
      line = dut.u_mem_top.gen_sim_dram.sim_dram[i / 4];
      got  = line[32*(i%4)+:32];
      want = (i < init_data.size()) ? init_data[i] : 32'd0;
      if (got !== want) begin
        fail_msg($sformatf("boot DRAM[%0d] 期待 0x%08h 実際 0x%08h", i, want, got));
      end
    end

    // コアリセット解除を待ってからモニタ開始（boot_done の 1〜2 サイクル後）
    // モニタは core_rst_ff == 0 になる前から有効化しておけば初回のコミットも取りこぼさない
    last_commit_cyc = cycle;
    monitor_en      = 1'b1;

    repeat (3) @(posedge clk);
    if (dut.core_rst_ff !== 1'b0) begin
      fail_msg("boot_done の後も core_rst_ff が 0 にならない");
    end

    // 3. halt 待ち（デッドロック・タイムアウト監視）
    start_cyc = cycle;
    while (!dut.u_rob.halted) begin
      if (cycle - start_cyc > max_cycles) begin
        fail_msg($sformatf("タイムアウト (%0d cycles, commits=%0d, ref_pc=0x%04h)",
                           max_cycles, commit_cnt, ref_pc));
        break;
      end
      if (cycle - last_commit_cyc > 4000) begin
        fail_msg($sformatf("デッドロック検知: 4000 サイクル以上コミットなし (commits=%0d, ref_pc=0x%04h, rob_head=%0d, rob_tail=%0d)",
                           commit_cnt, ref_pc, dut.u_rob.rob_head, dut.u_rob.rob_tail));
        break;
      end
      @(posedge clk);
    end

    // halt 後、commit 済みの store を書き終え RMT コミット更新が落ち着くまで数サイクル待つ
    repeat (5) @(posedge clk);
    monitor_en = 1'b0;

    if (dut.u_rob.halted) begin
      if (!ref_halted) begin
        fail_msg($sformatf("DUT は halted したが Golden は halt 未到達 (ref_pc=0x%04h)", ref_pc));
      end
      if (!dut.stq_store_done) begin
        fail_msg("halt 後も commit 済みの store を書き終えていない");
      end
    end

    // 4. 全アーキテクチャレジスタ（x0..x31, f0..f31）最終照合
    for (int r = 0; r < 64; r++) begin
      p = dut.u_rename_top.u_rmt.rmt_commited[r];
      if (p.typ == PREG_TYPE_NONE) begin
        got = 32'd0;
      end else if (p.typ == PREG_TYPE_INT) begin
        got = shadow_prf_int[p.idx];
      end else begin
        got = shadow_prf_float[p.idx];
      end

      if (r == 0 || r == 32) begin
        if (got !== 32'd0) begin
          fail_msg($sformatf("ゼロレジスタ %s0 が 0 でない: 0x%08h", (r == 0) ? "x" : "f", got));
        end
      end else if (got !== ref_regs[r]) begin
        fail_msg($sformatf("最終レジスタ %s%0d 不一致: 期待 0x%08h 実際 0x%08h",
                           (r < 32) ? "x" : "f", (r < 32) ? r : r - 32, ref_regs[r], got));
      end
    end

    // 5. メモリ（D$ + DRAM 合成）最終照合
    for (int a = 0; a < MEM_WORDS; a++) begin
      got = read_dut_mem(a);
      if (got !== ref_mem[a]) begin
        fail_msg($sformatf("最終メモリ[0x%03h] 不一致: 期待 0x%08h 実際 0x%08h", a, ref_mem[a], got));
      end
    end

    // 6. UART TX 出力照合（send_loader -> uart_tx の送出完了を待つ）
    tx_wait_start = cycle;
    while (rx_bytes.size() < 2 + exp_tx.size() &&
           cycle - tx_wait_start < (exp_tx.size() + 8) * 12 * CLK_PER_BIT + 1000) begin
      @(posedge clk);
    end
    // 余分な送信が出ていないか少し待って確認
    repeat (16 * CLK_PER_BIT) @(posedge clk);

    n_tx = (rx_bytes.size() >= 2) ? (rx_bytes.size() - 2) : 0;
    if (n_tx != exp_tx.size()) begin
      fail_msg($sformatf("UART TX バイト数不一致: 期待 %0d 実際 %0d", exp_tx.size(), n_tx));
    end
    for (int i = 0; i < n_tx && i < exp_tx.size(); i++) begin
      if (rx_bytes[i + 2] !== exp_tx[i]) begin
        fail_msg($sformatf("UART TX[%0d] 不一致: 期待 0x%02h 実際 0x%02h", i, exp_tx[i], rx_bytes[i + 2]));
      end
    end

    // 7. 期待イベント発生確認
    if (stat_mispredict < min_mispredict) begin
      fail_msg($sformatf("分岐誤予測回数不足: 期待 >= %0d 実際 %0d", min_mispredict, stat_mispredict));
    end
    if (stat_excp < min_excp) begin
      fail_msg($sformatf("load violation (excp) 回数不足: 期待 >= %0d 実際 %0d", min_excp, stat_excp));
    end

    rx_enable = 1'b0;

    if (case_errors == 0) begin
      passed_cases++;
      $display("  PASS (commits=%0d, exec_cyc=%0d, br_resolve=%0d, br_mispred=%0d, excp=%0d, tx=%0dB)",
               commit_cnt, cycle - start_cyc, stat_resolve, stat_mispredict, stat_excp, exp_tx.size());
    end else begin
      total_errors += case_errors;
      $display("  FAIL (%0d errors, commits=%0d, br_resolve=%0d, br_mispred=%0d, excp=%0d)",
               case_errors, commit_cnt, stat_resolve, stat_mispredict, stat_excp);
    end
  endtask

  // =========================================================================
  // テストケース 1: boot_alu（UART Boot + 整数 ALU 全命令 + ハザード + x0 保護）
  // =========================================================================
  task automatic case_boot_alu();
    logic [31:0] p[$];
    logic [31:0] d[$];

    // 4 の倍数でない初期データで端数 0 埋め経路も確認
    for (int i = 0; i < 10; i++) begin
      d.push_back({8'(4*i+3), 8'(4*i+2), 8'(4*i+1), 8'(4*i)} ^ 32'h5a00_0000);
    end

    p.push_back(enc_nop());
    // x0 への書き込みは無視されること
    p.push_back(enc_addi(0, 0, 1234));
    p.push_back(enc_add(0, 0, 0));
    // 正負の addi
    p.push_back(enc_addi(1, 0, 100));
    p.push_back(enc_addi(2, 0, -45));
    // add / sub + 連続 RAW/WAW 依存連鎖
    p.push_back(enc_add(3, 1, 2));        // 55
    p.push_back(enc_sub(4, 1, 2));        // 145
    p.push_back(enc_sub(5, 2, 1));        // -145
    p.push_back(enc_add(6, 3, 4));        // 200
    p.push_back(enc_add(6, 6, 5));        // 55 (WAW + RAW)
    p.push_back(enc_addi(7, 0, 16383));   // 15bit 符号付き最大値
    p.push_back(enc_addi(8, 0, -16384));  // 15bit 符号付き最小値
    // sra: 正のシフト（算術右シフト）と負のシフト（左シフト）
    p.push_back(enc_addi(9, 0, -256));
    p.push_back(enc_sra(10, 9, 4));       // -256 >>> 4 = -16
    p.push_back(enc_sra(11, 9, 0));       // -256 >>> 0 = -256
    p.push_back(enc_sra(12, 9, 31));      // -1 (符号ビット拡張)
    p.push_back(enc_addi(13, 0, 21));
    p.push_back(enc_sra(14, 13, -4));     // 21 << 4 = 336
    p.push_back(enc_sra(15, 13, -16));    // 21 << 16
    p.push_back(enc_sra(16, 15, 8));      // 21 << 8 = 5376
    p.push_back(enc_sra(17, 13, -32));    // 21 << 32 = 0 (境界: shift = -32)
    // x0 をソースに使った演算
    p.push_back(enc_sub(18, 0, 1));       // -100
    p.push_back(enc_add(19, 18, 1));      // 0
    // 多数の nop を挟んでコミット
    p.push_back(enc_nop());
    p.push_back(enc_nop());
    p.push_back(enc_halt());

    run_program("boot_alu", p, d, 20000);
  endtask

  // =========================================================================
  // テストケース 2: mem_uart（lw/sw/flw/fsw + 初期DRAM + フォワーディング + UART TX）
  // =========================================================================
  task automatic case_mem_uart();
    logic [31:0] p[$];
    logic [31:0] d[$];

    d.push_back(32'h1122_3344);  // mem[0]
    d.push_back(32'h5566_7788);  // mem[1]
    d.push_back(32'h3f80_0000);  // mem[2] = 1.0f
    d.push_back(32'hc020_0000);  // mem[3] = -2.5f
    d.push_back(32'hdead_beef);  // mem[4] (2nd cache line)

    // 初期 DRAM 読み込み (lw / flw)
    p.push_back(enc_lw(1, 0, 0));         // x1 = 0x11223344
    p.push_back(enc_lw(2, 0, 1));         // x2 = 0x55667788
    p.push_back(enc_flw(1, 0, 2));        // f1 = 1.0f
    p.push_back(enc_flw(2, 0, 3));        // f2 = -2.5f
    p.push_back(enc_lw(3, 0, 4));         // x3 = 0xdeadbeef

    // 同一アドレスへの連続 store -> load フォワーディング
    p.push_back(enc_addi(10, 0, 32));     // base = 32
    p.push_back(enc_addi(11, 0, 111));
    p.push_back(enc_addi(12, 0, 222));
    p.push_back(enc_addi(13, 0, 333));
    p.push_back(enc_sw(11, 10, 0));       // mem[32] = 111
    p.push_back(enc_lw(14, 10, 0));       // fwd -> 111
    p.push_back(enc_sw(12, 10, 0));       // mem[32] = 222 (overwrite)
    p.push_back(enc_lw(15, 10, 0));       // fwd -> 222
    p.push_back(enc_sw(13, 10, -4));      // mem[28] = 333 (負オフセット)
    p.push_back(enc_lw(16, 10, -4));      // fwd -> 333

    // fsw -> lw / flw クロスフォワーディング
    p.push_back(enc_fadd(3, 1, 2));       // f3 = -1.5f (0xbfc00000)
    p.push_back(enc_fsw(3, 10, 1));       // mem[33] = 0xbfc00000
    p.push_back(enc_flw(4, 10, 1));       // f4 = -1.5f
    p.push_back(enc_lw(17, 10, 1));       // x17 = 0xbfc00000
    // ゼロレジスタへのロードは無視されること
    p.push_back(enc_lw(0, 10, 0));
    p.push_back(enc_flw(0, 10, 1));

    // 複数キャッシュラインに跨る読み書き（D$ ミス & ヒット混在）
    p.push_back(enc_addi(20, 0, 200));
    p.push_back(enc_sw(1, 20, 0));        // mem[200]
    p.push_back(enc_sw(2, 20, 16));       // mem[216]
    p.push_back(enc_sw(3, 20, 64));       // mem[264]
    p.push_back(enc_lw(21, 20, 0));
    p.push_back(enc_lw(22, 20, 16));
    p.push_back(enc_lw(23, 20, 64));

    // UART TX (0xFFFF_FFFF = x0 + (-1)) へ "OK!\n" (0x4f, 0x4b, 0x21, 0x0a) を送信
    p.push_back(enc_addi(25, 0, 32'h4f));  // 'O'
    p.push_back(enc_sw(25, 0, -1));
    p.push_back(enc_addi(25, 0, 32'h4b));  // 'K'
    p.push_back(enc_sw(25, 0, -1));
    p.push_back(enc_addi(25, 0, 32'h21));  // '!'
    p.push_back(enc_sw(25, 0, -1));
    p.push_back(enc_addi(25, 0, 32'h0a));  // '\n'
    p.push_back(enc_sw(25, 0, -1));

    p.push_back(enc_halt());

    run_program("mem_uart", p, d, 30000);
  endtask

  // =========================================================================
  // テストケース 3: branch（整数条件分岐全種 + 誤予測リカバリ + 投機ストア破棄）
  // =========================================================================
  task automatic case_branch();
    logic [31:0] p[$];
    logic [31:0] d[$];
    int L_loop, L_after_beq, L_after_bne, L_after_blt, L_after_bge, L_end;

    // 初期値
    p.push_back(enc_addi(1, 0, 10));      // x1 = 10
    p.push_back(enc_addi(2, 0, 10));      // x2 = 10
    p.push_back(enc_addi(3, 0, -5));      // x3 = -5
    p.push_back(enc_addi(4, 0, 0));       // 毒レジスタ（誤予測パスで書き換えようとする）
    p.push_back(enc_addi(5, 0, 999));     // 毒値
    p.push_back(enc_addi(6, 0, 100));     // メモリベース

    // beq taken（後ろに毒のレジスタ書込と毒ストアを置いて squash を検証）
    p.push_back(enc_beq(1, 2, 4));        // taken -> +4
    p.push_back(enc_addi(4, 4, 1));       // squashed!
    p.push_back(enc_sw(5, 6, 0));         // squashed store!
    p.push_back(enc_sw(5, 0, -1));        // squashed UART TX!
    L_after_beq = p.size();
    p.push_back(enc_addi(10, 0, 1));

    // beq not-taken
    p.push_back(enc_beq(1, 3, 2));        // not taken
    p.push_back(enc_addi(10, 10, 2));     // x10 = 3

    // bne taken
    p.push_back(enc_bne(1, 3, 3));        // taken
    p.push_back(enc_addi(4, 4, 10));      // squashed!
    p.push_back(enc_sw(5, 6, 1));         // squashed!
    L_after_bne = p.size();
    p.push_back(enc_addi(10, 10, 4));     // x10 = 7

    // bne not-taken
    p.push_back(enc_bne(1, 2, 2));        // not taken
    p.push_back(enc_addi(10, 10, 8));     // x10 = 15

    // blt taken（負数 < 正数 の符号付き比較）
    p.push_back(enc_blt(3, 1, 3));        // -5 < 10 -> taken
    p.push_back(enc_addi(4, 4, 100));     // squashed!
    p.push_back(enc_sw(5, 6, 2));         // squashed!
    L_after_blt = p.size();
    p.push_back(enc_addi(10, 10, 16));    // x10 = 31

    // blt not-taken（同値および正数 < 負数）
    p.push_back(enc_blt(1, 2, 2));        // 10 < 10 -> false
    p.push_back(enc_addi(10, 10, 32));    // x10 = 63
    p.push_back(enc_blt(1, 3, 2));        // 10 < -5 -> false
    p.push_back(enc_addi(10, 10, 64));    // x10 = 127

    // bge taken（同値および正数 >= 負数）
    p.push_back(enc_bge(1, 2, 2));        // 10 >= 10 -> taken
    p.push_back(enc_addi(4, 4, 1000));    // squashed!
    p.push_back(enc_bge(1, 3, 3));        // 10 >= -5 -> taken
    p.push_back(enc_addi(4, 4, 2000));    // squashed!
    p.push_back(enc_sw(5, 6, 3));         // squashed!
    L_after_bge = p.size();
    p.push_back(enc_addi(10, 10, 128));   // x10 = 255

    // bge not-taken
    p.push_back(enc_bge(3, 1, 2));        // -5 >= 10 -> false
    p.push_back(enc_addi(10, 10, 256));   // x10 = 511

    // ループ（予測器が taken を学習したあと最後に not-taken で必ず誤予測復帰する + 内部条件分岐）
    p.push_back(enc_addi(20, 0, 0));      // i = 0
    p.push_back(enc_addi(21, 0, 12));     // N = 12
    p.push_back(enc_addi(22, 0, 0));      // sum = 0
    p.push_back(enc_addi(23, 0, 6));      // half = 6
    L_loop = p.size();
    p.push_back(enc_add(22, 22, 20));     // sum += i
    p.push_back(enc_blt(20, 23, 2));      // i < 6 なら skip
    p.push_back(enc_addi(22, 22, 10));    // i >= 6 なら sum += 10
    p.push_back(enc_sw(22, 6, 10));       // ループ内ストア
    p.push_back(enc_addi(20, 20, 1));     // i++
    p.push_back(enc_blt(20, 21, L_loop - p.size()));  // while (i < 12)
    L_end = p.size();
    p.push_back(enc_lw(24, 6, 10));       // 最終ストア値をロード
    p.push_back(enc_halt());

    // 未使用警告抑止
    if (L_after_beq < 0 || L_after_bne < 0 || L_after_blt < 0 || L_after_bge < 0 || L_end < 0) begin
      $display("unreachable");
    end

    run_program("branch", p, d, 40000, /*min_mispredict=*/2);
  endtask

  // =========================================================================
  // テストケース 4: jump（jal / jalr / RAS ネスト呼出 / BTB 間接ジャンプターゲット変化）
  // =========================================================================
  task automatic case_jump();
    logic [31:0] p[$];
    logic [31:0] d[$];
    int idx_jal_outer, idx_jal_skip, idx_jal_fn1, idx_jal_fn2;
    int L_outer, L_inner, L_t1, L_t2, L_after_tbl, L_done;

    // プレースホルダ用のダミーを置きつつ後でオフセットを埋める
    p.push_back(enc_addi(1, 0, 500));     // x1 = sp = 500
    p.push_back(enc_addi(3, 0, 7));       // 引数 x3 = 7
    idx_jal_outer = p.size();
    p.push_back(enc_nop());               // jal x2, L_outer
    // outer(7) = (7 * 2) + 5 = 19 のはず
    p.push_back(enc_add(10, 4, 0));       // x10 = 19

    // x0 をリンク先に指定した jal（x0 が書き換わらないこと）
    idx_jal_skip = p.size();
    p.push_back(enc_nop());               // jal x0, +3
    p.push_back(enc_addi(10, 0, 9999));   // skipped!
    p.push_back(enc_addi(10, 0, 8888));   // skipped!

    // 非リターン jalr（BTB 学習とターゲット切替での誤予測復帰テスト）
    // ループで同じ jalr 命令を 2 回実行し、1 回目は L_t1、2 回目は L_t2 へ飛ばす
    p.push_back(enc_addi(11, 0, 0));      // 結果アキュムレータ
    p.push_back(enc_addi(12, 0, 0));      // iter = 0
    idx_jal_fn1 = p.size();
    p.push_back(enc_nop());               // addi x13, x0, L_t1
    idx_jal_fn2 = p.size();
    p.push_back(enc_nop());               // addi x14, x0, L_t2

    // indirect call site
    p.push_back(enc_jalr(15, 13, 0));     // x15 = return pc, jump to x13 (L_t1 -> L_t2)
    L_after_tbl = p.size();
    p.push_back(enc_addi(12, 12, 1));     // iter++
    p.push_back(enc_add(13, 14, 0));      // 次回ターゲットを L_t2 へ切替
    p.push_back(enc_addi(16, 0, 2));
    p.push_back(enc_blt(12, 16, -5));     // jalr 命令 (L_after_tbl - 1) へ戻る
    L_done = p.size();
    p.push_back(enc_halt());

    // L_t1: x11 += 100; jalr x0, x15, 0
    L_t1 = p.size();
    p.push_back(enc_addi(11, 11, 100));
    p.push_back(enc_jalr(0, 15, 0));

    // L_t2: x11 += 23; jalr x0, x15, 0
    L_t2 = p.size();
    p.push_back(enc_addi(11, 11, 23));
    p.push_back(enc_jalr(0, 15, 0));

    // L_outer: sp に x2 保存 -> inner 呼び出し -> +5 -> 復帰
    L_outer = p.size();
    p.push_back(enc_addi(1, 1, -1));
    p.push_back(enc_sw(2, 1, 0));
    p.push_back(enc_jal(2, 5));           // call L_inner (5 命令先)
    p.push_back(enc_addi(4, 4, 5));
    p.push_back(enc_lw(2, 1, 0));
    p.push_back(enc_addi(1, 1, 1));
    p.push_back(enc_jalr(0, 2, 0));       // ret (RAS pop)

    // L_inner: x4 = x3 + x3; ret
    L_inner = p.size();
    p.push_back(enc_add(4, 3, 3));
    p.push_back(enc_jalr(0, 2, 0));       // ret (RAS pop)

    // パッチ適用
    p[idx_jal_outer] = enc_jal(2, L_outer - idx_jal_outer);
    p[idx_jal_skip]  = enc_jal(0, 3);
    p[idx_jal_fn1]   = enc_addi(13, 0, L_t1);
    p[idx_jal_fn2]   = enc_addi(14, 0, L_t2);

    if (L_inner < 0 || L_after_tbl < 0 || L_done < 0) $display("unreachable");

    run_program("jump", p, d, 30000, /*min_mispredict=*/1);
  endtask

  // =========================================================================
  // テストケース 5: fpu（全 FP 演算命令 + flhi 全14定数 + fcsign 全4モード + f0 保護 + OoO）
  // =========================================================================
  task automatic case_fpu();
    logic [31:0] p[$];
    logic [31:0] d[$];

    // f0 への書き込みは無視されること
    p.push_back(enc_fli_bits(0, 32'h3f80_0000));  // f0 <- 1.0 (無視)
    p.push_back(enc_flhi(0, 11));                 // f0 <- pi  (無視)

    // fli で即値ロード
    p.push_back(enc_fli_bits(1, 32'h4060_0000));  // f1 = 3.5
    p.push_back(enc_fli_bits(2, 32'hbfc0_0000));  // f2 = -1.5
    p.push_back(enc_fli_bits(3, 32'h4180_0000));  // f3 = 16.0
    p.push_back(enc_fli_bits(4, 32'h4000_0000));  // f4 = 2.0

    // fcsign 全 4 モード（0: x, 1: -x, 2: |x|, 3: -|x|）
    p.push_back(enc_fcsign(5, 2, 0));             // -1.5
    p.push_back(enc_fcsign(6, 2, 1));             // +1.5
    p.push_back(enc_fcsign(7, 2, 2));             // +1.5
    p.push_back(enc_fcsign(8, 1, 3));             // -3.5

    // fadd / fsub / fmul
    p.push_back(enc_fadd(9, 1, 2));               // 3.5 + (-1.5) = 2.0
    p.push_back(enc_fsub(10, 1, 2));              // 3.5 - (-1.5) = 5.0
    p.push_back(enc_fmul(11, 1, 4));              // 3.5 * 2.0 = 7.0
    p.push_back(enc_fmul(12, 2, 10));             // -1.5 * 5.0 = -7.5

    // fdiv / fsqrt（長レイテンシ）＋直後に独立した短レイテンシ整数・FP 命令を並べて OoO 完了を起こす
    p.push_back(enc_fdiv(13, 10, 4));             // 5.0 / 2.0 = 2.5
    p.push_back(enc_fsqrt(14, 3));                // sqrt(16.0) = 4.0
    p.push_back(enc_addi(1, 0, 42));              // 独立 ALU
    p.push_back(enc_addi(2, 0, -17));             // 独立 ALU
    p.push_back(enc_fdiv(15, 11, 1));             // 7.0 / 3.5 = 2.0
    p.push_back(enc_fsqrt(16, 10));               // sqrt(5.0) ~= 2.236068

    // itof / ftoi（正負・四捨五入・|x|<0.5）
    p.push_back(enc_itof(17, 1));                 // itof(42) = 42.0
    p.push_back(enc_itof(18, 2));                 // itof(-17) = -17.0
    p.push_back(enc_itof(19, 0));                 // itof(0) = 0.0
    p.push_back(enc_ftoi(3, 1));                  // ftoi(3.5) = 4
    p.push_back(enc_ftoi(4, 2));                  // ftoi(-1.5) = -2
    p.push_back(enc_ftoi(5, 14));                 // ftoi(4.0) = 4
    p.push_back(enc_flhi(20, 8));                 // f20 = 0.2
    p.push_back(enc_ftoi(6, 20));                 // ftoi(0.2) = 0 (is_small)
    p.push_back(enc_flhi(21, 10));                // f21 = 0.9
    p.push_back(enc_ftoi(7, 21));                 // ftoi(0.9) = 1
    p.push_back(enc_fcsign(22, 21, 1));           // f22 = -0.9
    p.push_back(enc_ftoi(8, 22));                 // ftoi(-0.9) = -1

    // flhi 全 14 定数 + 範囲外 (14, 31) チェック（メモリにも書いて確認）
    p.push_back(enc_addi(28, 0, 64));             // base = 64
    for (int k = 0; k < 16; k++) begin
      int idx = (k == 15) ? 31 : k;
      p.push_back(enc_flhi(23, idx));
      p.push_back(enc_fsw(23, 28, k));
    end

    // f0 (=0.0) をオペランドに使った演算
    p.push_back(enc_fadd(24, 0, 1));              // 0.0 + 3.5 = 3.5
    p.push_back(enc_fsub(25, 0, 1));              // 0.0 - 3.5 = -3.5
    p.push_back(enc_fmul(26, 0, 1));              // 0.0 * 3.5 = 0.0

    p.push_back(enc_halt());

    run_program("fpu", p, d, 30000);
  endtask

  // =========================================================================
  // テストケース 6: fbranch（fbeq / fbne / fblt / fbge + -0.0==+0.0 + 誤予測 squash）
  // =========================================================================
  task automatic case_fbranch();
    logic [31:0] p[$];
    logic [31:0] d[$];

    p.push_back(enc_fli_bits(1, 32'h4020_0000));  // f1 = +2.5
    p.push_back(enc_fli_bits(2, 32'h4020_0000));  // f2 = +2.5
    p.push_back(enc_fli_bits(3, 32'hc020_0000));  // f3 = -2.5
    p.push_back(enc_fcsign(4, 0, 1));             // f4 = -0.0
    p.push_back(enc_addi(1, 0, 0));               // 結果ビットマスク
    p.push_back(enc_addi(2, 0, 0));               // 毒レジスタ
    p.push_back(enc_addi(3, 0, 777));

    // fbeq: +0.0 == -0.0 -> taken
    p.push_back(enc_fbeq(0, 4, 3));
    p.push_back(enc_addi(2, 2, 1));               // squashed
    p.push_back(enc_sw(3, 0, 10));                // squashed
    p.push_back(enc_addi(1, 1, 1));

    // fbeq: +2.5 == -2.5 -> not taken
    p.push_back(enc_fbeq(1, 3, 2));
    p.push_back(enc_addi(1, 1, 2));

    // fbne: +2.5 != -2.5 -> taken
    p.push_back(enc_fbne(1, 3, 2));
    p.push_back(enc_addi(2, 2, 10));              // squashed
    p.push_back(enc_addi(1, 1, 4));

    // fbne: +0.0 != -0.0 -> not taken
    p.push_back(enc_fbne(0, 4, 2));
    p.push_back(enc_addi(1, 1, 8));

    // fblt: -2.5 < +2.5 -> taken
    p.push_back(enc_fblt(3, 1, 2));
    p.push_back(enc_addi(2, 2, 100));             // squashed
    p.push_back(enc_addi(1, 1, 16));

    // fblt: -0.0 < +0.0 -> false (not taken)
    p.push_back(enc_fblt(4, 0, 2));
    p.push_back(enc_addi(1, 1, 32));

    // fbge: +2.5 >= +2.5 -> taken
    p.push_back(enc_fbge(1, 2, 2));
    p.push_back(enc_addi(2, 2, 1000));            // squashed
    p.push_back(enc_addi(1, 1, 64));

    // fbge: -2.5 >= +2.5 -> not taken
    p.push_back(enc_fbge(3, 1, 2));
    p.push_back(enc_addi(1, 1, 128));

    // FP カウンタ付きループ（fadd + fblt で分岐予測学習＆終了時誤予測復帰）
    p.push_back(enc_fli_bits(10, 32'h0000_0000)); // acc = 0.0
    p.push_back(enc_fli_bits(11, 32'h3f80_0000)); // step = 1.0
    p.push_back(enc_fli_bits(12, 32'h40c0_0000)); // limit = 6.0
    p.push_back(enc_fadd(10, 10, 11));            // loop: acc += 1.0
    p.push_back(enc_fblt(10, 12, -1));            // while (acc < 6.0)
    p.push_back(enc_ftoi(5, 10));                 // x5 = 6
    p.push_back(enc_halt());

    run_program("fbranch", p, d, 30000, /*min_mispredict=*/2);
  endtask

  // =========================================================================
  // テストケース 7: load_viol（意図的なメモリ順序違反 excp 発生＆フラッシュ復帰）
  // =========================================================================
  task automatic case_load_viol();
    logic [31:0] p[$];
    logic [31:0] d[$];

    // 初期値: mem[40] = 0x1111_0000（古い値）
    for (int i = 0; i < 48; i++) d.push_back((i == 40) ? 32'h1111_0000 : 32'd0);

    // まず mem[40] を D$ に温めておき、後続の投機 load が 1 サイクルで即ヒットできるようにする
    p.push_back(enc_addi(1, 0, 40));              // x1 = 40 (即準備済み)
    p.push_back(enc_lw(2, 1, 0));                 // D$ ウォームアップ (x2 = 0x1111_0000)
    p.push_back(enc_addi(3, 0, 12345));           // 新しいストア値
    p.push_back(enc_fli_bits(1, 32'h4220_0000));  // f1 = 40.0
    p.push_back(enc_fli_bits(2, 32'h3f80_0000));  // f2 = 1.0

    // ループで複数回トライし、確実に load violation を発生させる
    // 1 回ごとに長い fdiv 連鎖でストアアドレス x4 (= 40) の算出を遅らせ、
    // 直後に準備済み x1 (= 40) で lw を発行して先行させる！
    p.push_back(enc_addi(10, 0, 0));              // iter = 0
    p.push_back(enc_addi(11, 0, 6));              // N = 6
    p.push_back(enc_addi(12, 0, 0));              // sum = 0
    // loop top (pc = 8):
    p.push_back(enc_fdiv(3, 1, 2));               // 40.0 / 1.0 (3cy)
    p.push_back(enc_fdiv(4, 3, 2));               // 40.0 / 1.0 (3cy)
    p.push_back(enc_fdiv(5, 4, 2));               // 40.0 / 1.0 (3cy)
    p.push_back(enc_fdiv(6, 5, 2));               // 40.0 / 1.0 (3cy)
    p.push_back(enc_ftoi(4, 6));                  // x4 = 40 (遅れて確定!)
    p.push_back(enc_addi(3, 3, 1));               // 新しい値 (12346, 12347, ...)
    p.push_back(enc_sw(3, 4, 0));                 // 遅い store: mem[x4] = x3
    p.push_back(enc_lw(5, 1, 0));                 // 速い投機 load: x5 = mem[x1(=40)] -> 古い値を読んで violation!
    p.push_back(enc_add(12, 12, 5));              // sum += x5（復帰後に正しい値で再実行される）
    p.push_back(enc_addi(10, 10, 1));             // iter++
    p.push_back(enc_blt(10, 11, -10));            // while (iter < 6)
    p.push_back(enc_halt());

    run_program("load_viol", p, d, 40000, /*min_mispredict=*/0, /*min_excp=*/1);
  endtask

  // =========================================================================
  // テストケース 8: fib（test/fib.s 相当の再帰フィボナッチ fib(10)=55 + UART 出力）
  // =========================================================================
  task automatic case_fib();
    logic [31:0] p[$];
    logic [31:0] d[$];
    int L_fib, L_end;

    // test/fib.s と同一ロジック + 結果 x4(=55) を UART TX へ出力
    p.push_back(enc_addi(1, 0, 1023));            // sp = 1023
    p.push_back(enc_addi(3, 0, 10));              // arg = 10
    p.push_back(enc_jal(2, 3));                   // call fib (pc=2 -> pc=5)
    p.push_back(enc_sw(4, 0, -1));                // UART TX: 55 (0x37 = '7')
    p.push_back(enc_halt());

    L_fib = p.size();  // pc = 5
    p.push_back(enc_addi(5, 0, 2));
    p.push_back(enc_add(4, 3, 0));
    p.push_back(enc_blt(3, 5, 14));               // if n < 2 goto L_end (7 + 14 = 21)

    p.push_back(enc_addi(1, 1, -3));
    p.push_back(enc_sw(2, 1, 2));
    p.push_back(enc_sw(3, 1, 1));
    p.push_back(enc_addi(3, 3, -1));
    p.push_back(enc_jal(2, L_fib - p.size()));    // fib(n-1)

    p.push_back(enc_sw(4, 1, 0));
    p.push_back(enc_lw(3, 1, 1));
    p.push_back(enc_addi(3, 3, -2));
    p.push_back(enc_jal(2, L_fib - p.size()));    // fib(n-2)

    p.push_back(enc_lw(5, 1, 0));
    p.push_back(enc_add(4, 4, 5));

    p.push_back(enc_lw(2, 1, 2));
    p.push_back(enc_addi(1, 1, 3));
    L_end = p.size();  // pc = 21
    p.push_back(enc_jalr(0, 2, 0));

    if (L_end != 21) fail_msg($sformatf("fib label mismatch: L_end=%0d", L_end));

    run_program("fib", p, d, 80000, /*min_mispredict=*/5);
  endtask

  // =========================================================================
  // テストケース 9: stress（ROB/IQ/LDQ/STQ/Freelist/BRTAG バックプレッシャー）
  // =========================================================================
  task automatic case_stress();
    logic [31:0] p[$];
    logic [31:0] d[$];
    int L_loop;

    p.push_back(enc_addi(1, 0, 128));             // base = 128
    p.push_back(enc_fli_bits(1, 32'h4120_0000));  // f1 = 10.0
    p.push_back(enc_fli_bits(2, 32'h4000_0000));  // f2 = 2.0
    p.push_back(enc_addi(2, 0, 0));               // iter = 0
    p.push_back(enc_addi(3, 0, 8));               // N = 8

    L_loop = p.size();
    // 長レイテンシ fdiv 連鎖で ROB head を塞ぎつつ、後続に大量の ALU / Load / Store / 分岐を投入
    p.push_back(enc_fdiv(3, 1, 2));
    p.push_back(enc_fdiv(4, 3, 2));
    p.push_back(enc_fsqrt(5, 1));
    // 10 連続ストア（STQ_SIZE=8 を超える）
    for (int k = 0; k < 10; k++) begin
      p.push_back(enc_addi(10 + (k % 8), 2, k * 3 + 1));
      p.push_back(enc_sw(10 + (k % 8), 1, k));
    end
    // 18 連続ロード（LDQ_SIZE=16 を超える）
    for (int k = 0; k < 18; k++) begin
      p.push_back(enc_lw(18 + (k % 8), 1, k % 10));
    end
    // 10 連続分岐（MAX_BR=8 を超える）
    for (int k = 0; k < 10; k++) begin
      if (k % 2 == 0) begin
        p.push_back(enc_beq(2, 3, 2));            // not taken (iter < 8)
      end else begin
        p.push_back(enc_bne(2, 3, 1));            // taken to next instruction (pc+1)
      end
    end
    // 多数の物理レジスタ割り当て・解放サイクル（PREG_NUM=64 を大きく超える）
    for (int k = 0; k < 20; k++) begin
      p.push_back(enc_add(26, 26, 18 + (k % 8)));
      p.push_back(enc_fadd(6 + (k % 6), 5, 4));
    end
    p.push_back(enc_addi(2, 2, 1));
    p.push_back(enc_blt(2, 3, L_loop - p.size()));
    p.push_back(enc_halt());

    run_program("stress", p, d, 120000);
  endtask

  // =========================================================================
  // テストケース 10: random（シード駆動ランダム ISA プログラム生成＆Golden 照合）
  // =========================================================================
  function automatic int rand_range(input int lo, input int hi);
    return lo + int'($urandom() % (hi - lo + 1));
  endfunction

  task automatic case_random_one(input int idx, input int body_len);
    logic [31:0] p[$];
    logic [31:0] d[$];
    logic [31:0] safe_fp[8];
    int n_tx_emitted;
    int kind, rd, rs1, rs2, imm, ofs, remain;

    safe_fp = '{
      32'h3f80_0000,  // 1.0
      32'h4000_0000,  // 2.0
      32'h4040_0000,  // 3.0
      32'h4080_0000,  // 4.0
      32'h3f00_0000,  // 0.5
      32'h40a0_0000,  // 5.0
      32'h4110_0000,  // 9.0
      32'h4180_0000   // 16.0
    };

    // 初期 DRAM データ (0..63)
    for (int i = 0; i < 64; i++) begin
      d.push_back($urandom() & 32'h0000_ffff);
    end

    // プロローグ: 安全な初期値を x1..x15, f1..f15 に設定
    // x1 = 0（安全メモリアドレスベース、0..63）
    // x2 = 16（サブベース）
    p.push_back(enc_addi(1, 0, 0));
    p.push_back(enc_addi(2, 0, 16));
    for (int r = 3; r <= 15; r++) begin
      p.push_back(enc_addi(r, 0, rand_range(-500, 500)));
    end
    // f1..f15 を安全な正の正規化数で初期化（f1..f4 は非ゼロ・正の定数枠として維持）
    for (int r = 1; r <= 15; r++) begin
      p.push_back(enc_fli_bits(r, safe_fp[(r + idx) % 8]));
    end

    n_tx_emitted = 0;

    // ランダム本体命令列（前方分岐のみ＋安全ループで確実に halt に到達）
    for (int step = 0; step < body_len; step++) begin
      remain = body_len - step;
      kind   = rand_range(0, 99);

      if (kind < 8) begin
        // addi
        rd  = rand_range(3, 15);
        rs1 = rand_range(0, 15);
        imm = rand_range(-200, 200);
        p.push_back(enc_addi(rd, rs1, imm));
      end else if (kind < 16) begin
        // add / sub
        rd  = rand_range(3, 15);
        rs1 = rand_range(0, 15);
        rs2 = rand_range(0, 15);
        if (rand_range(0, 1) == 0) p.push_back(enc_add(rd, rs1, rs2));
        else                       p.push_back(enc_sub(rd, rs1, rs2));
      end else if (kind < 22) begin
        // sra（正負シフト）
        rd  = rand_range(3, 15);
        rs1 = rand_range(0, 15);
        imm = rand_range(-8, 12);
        p.push_back(enc_sra(rd, rs1, imm));
      end else if (kind < 32) begin
        // lw（x1 or x2 ベース + 0..31 -> 常に 0..47 の範囲内）
        rd  = rand_range(3, 15);
        rs1 = rand_range(1, 2);
        ofs = rand_range(0, 31);
        p.push_back(enc_lw(rd, rs1, ofs));
      end else if (kind < 42) begin
        // sw（x1 or x2 ベース + 0..31、低確率で UART TX）
        rs2 = rand_range(3, 15);
        if (n_tx_emitted < 8 && rand_range(0, 15) == 0) begin
          p.push_back(enc_sw(rs2, 0, -1));
          n_tx_emitted++;
        end else begin
          rs1 = rand_range(1, 2);
          ofs = rand_range(0, 31);
          p.push_back(enc_sw(rs2, rs1, ofs));
        end
      end else if (kind < 48) begin
        // flw / fsw（安全な FP 値が入っている 64..79 領域）
        if (rand_range(0, 1) == 0) begin
          rd  = rand_range(5, 15);
          ofs = rand_range(64, 71);
          p.push_back(enc_flw(rd, 1, ofs));
          // まだ未書込なら 0.0 なので安全
        end else begin
          rs2 = rand_range(1, 15);
          ofs = rand_range(64, 71);
          p.push_back(enc_fsw(rs2, 1, ofs));
        end
      end else if (kind < 54) begin
        // fli / flhi / fcsign
        rd = rand_range(5, 15);
        case (rand_range(0, 2))
          0: p.push_back(enc_fli_bits(rd, safe_fp[rand_range(0, 7)]));
          1: p.push_back(enc_flhi(rd, rand_range(0, 11)));
          default: p.push_back(enc_fcsign(rd, rand_range(1, 15), rand_range(0, 3)));
        endcase
      end else if (kind < 62) begin
        // fadd / fsub / fmul（大きくなりすぎないよう f1..f4 と演算）
        rd  = rand_range(5, 15);
        rs1 = rand_range(1, 8);
        rs2 = rand_range(1, 4);
        case (rand_range(0, 2))
          0: p.push_back(enc_fadd(rd, rs1, rs2));
          1: p.push_back(enc_fsub(rd, rs1, rs2));
          default: p.push_back(enc_fmul(rd, rs1, rs2));
        endcase
      end else if (kind < 68) begin
        // fdiv / fsqrt（除数・被開平数は正の非ゼロ保証枠 f1..f4 から選ぶ）
        rd  = rand_range(5, 15);
        rs1 = rand_range(1, 4);
        rs2 = rand_range(1, 4);
        if (rand_range(0, 1) == 0) p.push_back(enc_fdiv(rd, rs1, rs2));
        else                       p.push_back(enc_fsqrt(rd, rs1));
      end else if (kind < 74) begin
        // itof / ftoi
        if (rand_range(0, 1) == 0) begin
          rd  = rand_range(5, 15);
          rs1 = rand_range(3, 15);
          p.push_back(enc_itof(rd, rs1));
        end else begin
          rd  = rand_range(3, 15);
          rs1 = rand_range(1, 8);
          p.push_back(enc_ftoi(rd, rs1));
        end
      end else if (kind < 86 && remain > 4) begin
        // 整数条件分岐（前方ジャンプ 1..4 命令）
        rs1 = rand_range(3, 15);
        rs2 = rand_range(3, 15);
        ofs = rand_range(1, (remain > 5) ? 4 : (remain - 1));
        case (rand_range(0, 3))
          0: p.push_back(enc_beq(rs1, rs2, ofs));
          1: p.push_back(enc_bne(rs1, rs2, ofs));
          2: p.push_back(enc_blt(rs1, rs2, ofs));
          default: p.push_back(enc_bge(rs1, rs2, ofs));
        endcase
      end else if (kind < 94 && remain > 4) begin
        // FP 条件分岐（前方ジャンプ 1..4 命令）
        rs1 = rand_range(1, 15);
        rs2 = rand_range(1, 15);
        ofs = rand_range(1, (remain > 5) ? 4 : (remain - 1));
        case (rand_range(0, 3))
          0: p.push_back(enc_fbeq(rs1, rs2, ofs));
          1: p.push_back(enc_fbne(rs1, rs2, ofs));
          2: p.push_back(enc_fblt(rs1, rs2, ofs));
          default: p.push_back(enc_fbge(rs1, rs2, ofs));
        endcase
      end else if (kind < 98 && remain > 3) begin
        // 前方 jal
        rd  = (rand_range(0, 1) == 0) ? 0 : rand_range(3, 15);
        ofs = rand_range(1, (remain > 4) ? 3 : (remain - 1));
        p.push_back(enc_jal(rd, ofs));
      end else begin
        p.push_back(enc_nop());
      end
    end

    // 末尾に小さな有限後方ループ（予測器の学習・誤予測もランダムごとに確認）
    p.push_back(enc_addi(28, 0, 0));
    p.push_back(enc_addi(29, 0, rand_range(3, 7)));
    p.push_back(enc_add(3, 3, 28));
    p.push_back(enc_addi(28, 28, 1));
    p.push_back(enc_blt(28, 29, -2));

    p.push_back(enc_halt());

    run_program($sformatf("random_%0d", idx), p, d, 60000);
  endtask

  // =========================================================================
  // メインエントリ
  // =========================================================================
  initial begin
    if (!$value$plusargs("case=%s", opt_case)) opt_case = "all";
    if (!$value$plusargs("seed=%d", opt_seed)) opt_seed = 1;
    if (!$value$plusargs("rand_tests=%d", opt_rand_tests)) opt_rand_tests = 5;
    if (!$value$plusargs("rand_len=%d", opt_rand_len)) opt_rand_len = 120;
    if (!$value$plusargs("trace=%d", opt_trace)) opt_trace = 0;
    if (!$value$plusargs("wave=%d", opt_wave)) opt_wave = 0;

    void'($urandom(opt_seed));

    if (opt_wave != 0) begin
      $dumpfile("tb_core_top.vcd");
      $dumpvars(0, tb_core_top);
    end

    $display("core_top 全体テスト: case=%s seed=%0d FETCH_W=%0d DISPATCH_W=%0d",
             opt_case, opt_seed, frontend_pkg::FETCH_W, DISPATCH_W);

    if (opt_case == "all" || opt_case == "boot_alu")  case_boot_alu();
    if (opt_case == "all" || opt_case == "mem_uart")  case_mem_uart();
    if (opt_case == "all" || opt_case == "branch")    case_branch();
    if (opt_case == "all" || opt_case == "jump")      case_jump();
    if (opt_case == "all" || opt_case == "fpu")       case_fpu();
    if (opt_case == "all" || opt_case == "fbranch")   case_fbranch();
    if (opt_case == "all" || opt_case == "load_viol") case_load_viol();
    if (opt_case == "all" || opt_case == "fib")       case_fib();
    if (opt_case == "all" || opt_case == "stress")    case_stress();
    if (opt_case == "all" || opt_case == "random") begin
      for (int i = 0; i < opt_rand_tests; i++) begin
        case_random_one(i, opt_rand_len);
      end
    end

    if (total_cases == 0) begin
      $fatal(1, "FAIL: 未知のテストケース '%s'", opt_case);
    end

    $display("================================================================");
    if (total_errors == 0) begin
      $display("ALL PASS (%0d/%0d cases)", passed_cases, total_cases);
      $display("================================================================");
      $finish;
    end else begin
      $display("FAIL (%0d/%0d cases passed, %0d total errors)",
               passed_cases, total_cases, total_errors);
      $display("================================================================");
      $fatal(1, "core_top test failed with %0d errors", total_errors);
    end
  end

endmodule

`default_nettype wire
