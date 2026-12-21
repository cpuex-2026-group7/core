`timescale 1ns / 1ps
`default_nettype none

// lsu_top の通しのテストベンチ（Verilator の --binary --timing で動かす）
//
// 実行時オプション
//   +cycles=N  ランダムテストのサイクル数（既定 300000）
//   +seed=N    乱数の種（既定 1）
//   +trace_from=A +trace_to=B  A〜B サイクルの dispatch / AGU / D$ / WB / commit を表示
//   +st_commit_delay=N  store を commit してよいのを complete_st_ff の N+1 サイクル後からにする（既定 0、調べる用）
//
// テストベンチが ROB・dispatch・AGU・分岐・D$ の役をやる。命令列は決めておかず、毎サイクルでたらめに
// load / store / 分岐 を dispatch する。mispredict や flush で消えた命令は捨てて、新しい命令を続ける。
//
// 期待値は commit の時点で決める（DUT の中の状態は見ない）
//   - store を commit したら「commit 順に書いたメモリ」に書く
//   - load を commit するとき、WB に出た値がそのメモリの値と同じであること
//     （違うなら load_violation が立って flush されていなければならない）
//   - store は commit 順に D$ に出ること（TX の store も同じ順で UART に出る）
//   - stq_store_done のとき、commit した store が全部 D$ に受け付けられていて、D$ のモデルの中身が
//     「commit 順に書いたメモリ」と同じであること
//   - wakeup：WB する load はそのサイクルか、1 つ前のサイクルのヒットで同じポートに 1 回だけ wakeup を出す。
//     ヒットで wakeup したら次のサイクルにそのポートの D$ の返事で WB する
//   - D$ の返事で WB するときは、その返事が今のエントリの load が出した要求のものであること
//   - 先頭の命令が長い間 commit できなければ詰まったとみなす
//
// サイクルの進め方：posedge の 1ns 後に次の入力を決め（FF だけで決まる出力はここで読む）、negedge で DUT に写して、
// その 1ns 後に組合せの出力を確かめてからモデルを進める。
//
// テストの前提にしている仕様
//   - dispatch：スロットが小さい方が古い。rename と同じく、load を含むなら disp_ld_full_all、store を含むなら
//     disp_st_full_all のときは全部止める。mispredict / flush のサイクルは出さない。分岐の tag はそのサイクルの頭に
//     空いているものだけ
//   - ex_ld / ex_st は生きている命令のものだけ（同じサイクルに kill されるものは来ない）で、dispatch の次のサイクル以降。
//     load はアドレスを 1 回、store は STA と STD を別々か同時に 1 回ずつ。ex_ld と ex_st は同じサイクルに来てよい
//   - complete_st_ff は STA と STD が揃った AGU の次のサイクルに出る（flush のサイクルの AGU は来ない）
//   - commit は complete（load は WB、store は complete_st_ff、分岐は解決）の次のサイクル以降
//   - load を commit するとき、load_violation のどれかがその rob_idx で立っていたら commit せず、
//     次のサイクルに flush を出す（flush のサイクルは dispatch / AGU / commit / 分岐の解決をしない）
//   - 分岐は 1 サイクルに 2 つまで解決する。mispredict が 2 つなら古い方の tag を出す
//
// D$ のモデル（ポートごと）
//   - dc_req_valid_ff の要求をでたらめなサイクルに accept する。そのサイクルに kill される load（brmask と kill_mask が
//     重なる、または kill_all）は accept しない
//   - load は accept のときの値を読む。store は accept のときに書く（TX は UART に出す）。同じサイクルに別のポートで
//     accept した load と store の前後はでたらめ
//   - accept の 1 サイクル以上後（たまに数十サイクル後）に dc_hit を出し、その次のサイクルに返事を出す。
//     順番は accept 順でなくてよい。ヒットはそのサイクルに kill される load には出さない
//   - accept した後に kill された load はヒットも返事も出さない。ヒットの次のサイクルの返事は kill されても出す
//   - store もヒットと返事を出すことがある（コアは捨てる）。TX の store はヒット無しで返事だけ

module tb_lsu_top
  import types::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import ex_types::*;
  import rob_types::*;
  import lsu_types::*;
();

  localparam int DISP_W = 2;
  localparam int COMMIT_W = 2;
  localparam int PW = DC_PORT_W;
  localparam int LN = LDQ_SIZE;
  localparam int SN = STQ_SIZE;
  localparam int NID = 1 << $bits(rob_idx_t);
  localparam int ROB_CAP = 24;
  localparam int MEM_N = 6;
  localparam int TX_AI = MEM_N;  // TX を表すアドレスの番号
  localparam int STALL_LIMIT = 4000;
  localparam int MAX_ERRORS = 30;
  localparam int K_LD = 0;
  localparam int K_ST = 1;
  localparam int K_BR = 2;

  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic                           rst;
  logic                           flush;
  disp_ldq_t                      disp_ld              [  DISP_W];
  pc_t                            disp_ld_pc           [  DISP_W];
  ldq_idx_t                       disp_ldq_idx         [  DISP_W];
  logic                           disp_ld_full         [  DISP_W];
  logic                           disp_ld_full_all;
  disp_stq_t                      disp_st              [  DISP_W];
  stq_idx_t                       disp_stq_idx         [  DISP_W];
  logic                           disp_st_full         [  DISP_W];
  logic                           disp_st_full_all;
  logic                           disp_br_valid        [  DISP_W];
  br_tag_t                        disp_br_tag          [  DISP_W];
  ex_ld_t                         ex_ld;
  ex_st_t                         ex_st;
  br_update_t                     br_update_ff;
  logic                           commit_ld            [COMMIT_W];
  logic                           commit_st            [COMMIT_W];
  complete_t                      complete_st_ff;
  logic                           stq_store_done;
  load_violation_t                load_violation       [COMMIT_W];
  lsu_wb_t                        wb_mem               [      PW];
  wakeup_t                        slow_wakeup_mem      [      PW];
  logic                           dc_req_valid_ff      [      PW];
  logic                           dc_req_we_ff         [      PW];
  logic            [        31:0] dc_req_addr_ff       [      PW];
  logic            [        31:0] dc_req_wdata_ff      [      PW];
  logic            [DC_TAG_W-1:0] dc_req_tag_ff        [      PW];
  logic            [  MAX_BR-1:0] dc_req_brmask_ff     [      PW];
  logic                           dc_req_accepted      [      PW];
  logic                           dc_resp_valid_ff     [      PW];
  logic            [        31:0] dc_resp_rdata_ff     [      PW];
  logic            [DC_TAG_W-1:0] dc_resp_tag_ff       [      PW];
  logic                           dc_hit               [      PW];
  logic            [DC_TAG_W-1:0] dc_hit_tag           [      PW];
  logic            [  MAX_BR-1:0] dc_br_kill_mask_ff;
  logic            [  MAX_BR-1:0] dc_br_resolve_mask_ff;
  logic                           dc_kill_all_ff;

  lsu_top #(
    .DISP_W  (DISP_W),
    .COMMIT_W(COMMIT_W)
  ) dut (
    .*
  );

  // テストが書く側。initial の中から DUT の入力を直接書くと Verilator 5.020 の --timing で
  // DUT の組合せ回路が評価し直されないことがあるので、立ち下がりで写す
  logic                  t_flush;
  disp_ldq_t             t_disp_ld          [  DISP_W];
  pc_t                   t_disp_ld_pc       [  DISP_W];
  disp_stq_t             t_disp_st          [  DISP_W];
  logic                  t_disp_br_valid    [  DISP_W];
  br_tag_t               t_disp_br_tag      [  DISP_W];
  ex_ld_t                t_ex_ld;
  ex_st_t                t_ex_st;
  br_update_t            t_br_update_ff;
  logic                  t_commit_ld        [COMMIT_W];
  logic                  t_commit_st        [COMMIT_W];
  logic                  t_dc_req_accepted  [      PW];
  logic                  t_dc_resp_valid    [      PW];
  logic   [        31:0] t_dc_resp_rdata    [      PW];
  logic   [DC_TAG_W-1:0] t_dc_resp_tag      [      PW];
  logic                  t_dc_hit           [      PW];
  logic   [DC_TAG_W-1:0] t_dc_hit_tag       [      PW];

  always @(negedge clk) begin
    flush <= t_flush;
    disp_ld <= t_disp_ld;
    disp_ld_pc <= t_disp_ld_pc;
    disp_st <= t_disp_st;
    disp_br_valid <= t_disp_br_valid;
    disp_br_tag <= t_disp_br_tag;
    ex_ld <= t_ex_ld;
    ex_st <= t_ex_st;
    br_update_ff <= t_br_update_ff;
    commit_ld <= t_commit_ld;
    commit_st <= t_commit_st;
    dc_req_accepted <= t_dc_req_accepted;
    dc_resp_valid_ff <= t_dc_resp_valid;
    dc_resp_rdata_ff <= t_dc_resp_rdata;
    dc_resp_tag_ff <= t_dc_resp_tag;
    dc_hit <= t_dc_hit;
    dc_hit_tag <= t_dc_hit_tag;
  end

  // ---------------- 乱数とアドレス ----------------

  function automatic int rnd(int n);
    return int'($urandom_range(n - 1, 0));
  endfunction

  // アドレスは少なくして load と store をぶつける。上位ビットだけ違うものも混ぜる
  function automatic addr_t addr_of(int ai);
    case (ai)
      4: return 32'h8000_0001;
      5: return 32'h0001_0000;
      TX_AI: return MMIO_TX_ADDR;
      default: return addr_t'(ai);
    endcase
  endfunction

  function automatic int ai_of(addr_t a);
    for (int i = 0; i <= TX_AI; i++) begin
      if (addr_of(i) == a) return i;
    end
    return -1;
  endfunction

  // load の pc。load wait table の同じエントリを何度も引くように少なくし、上位ビットだけ違うものも混ぜる
  function automatic pc_t pick_pc();
    return pc_t'((rnd(4) << LWT_W) | rnd(12));
  endfunction

  // ---------------- 命令（番号は rob_idx の値） ----------------

  int rob_q[$];  // 生きている命令。古い順
  bit in_use[NID];
  int i_kind[NID];
  int i_ldq[NID];
  int i_stq[NID];
  int i_tag[NID];
  int i_ai[NID];
  pc_t i_pc[NID];
  word_t i_data[NID];
  preg_t i_rd[NID];
  bit i_addr_sent[NID];
  bit i_data_sent[NID];
  bit i_resolved[NID];
  int i_done[NID];  // complete したサイクル。まだなら -1
  word_t i_value[NID];
  bit i_fwd[NID];
  bit i_hit_woken[NID];
  int i_disp_cyc[NID];
  int next_id;

  int ldq_owner[LN];  // LDQ のエントリを使っている命令。空なら -1
  // 空いたエントリの前の持ち主が commit した load か（forward で WB して commit した load の要求は D$ に残りうる）と、そのアドレス
  bit ldq_freed_by_commit[LN];
  int ldq_last_ai[LN];
  bit s_busy[SN];  // STQ のエントリが使用中（commit 後は D$ に受け付けられるまで）

  bit tag_used[MAX_BR];
  bit flush_next;

  word_t arch_mem[MEM_N];  // commit 順に書いたメモリ
  word_t dc_mem[MEM_N];  // D$ のモデル

  // commit したがまだ D$ に受け付けられていない store（commit 順）
  int cs_ai[$];
  word_t cs_data[$];
  int cs_stq[$];

  // D$ が accept してまだヒットしていない要求
  int q_sn[$];  // 通し番号
  int q_port[$];
  bit q_we[$];
  bit q_nohit[$];  // ヒット無しで返事だけ（TX）
  int q_ai[$];
  int q_ldq[$];
  int q_id[$];  // 要求した load の命令。commit 済みの load なら -2
  int q_cyc[$];
  int q_rdy[$];  // このサイクルからヒットを出せる
  word_t q_data[$];  // load は accept のときに読んだ値
  lsu_tag_t q_tag[$];
  brmask_t q_brmask[$];
  int next_sn;

  // ヒットした要求の返事（次のサイクルに出す）
  bit rn_v[PW];
  bit rn_st[PW];
  lsu_tag_t rn_tag[PW];
  word_t rn_data[PW];
  int rn_id[PW];
  int rn_ldq[PW];

  // 1 つ前のサイクルにヒットで wakeup した load。無ければ -1
  int hw_id[PW];

  // ---------------- 入力の出し方（一定サイクルごとに変える） ----------------

  int ld_rate, st_rate, br_rate_d, res_rate, mis_rate, commit_rate, agu_rate, agu_st_rate, acc_rate, hit_rate;
  int tx_rate, miss_rate, st_hit_rate;
  bit draining;

  task automatic pick_rates();
    case (rnd(3))
      0: begin
        ld_rate = 45;
        st_rate = 15;
      end
      1: begin
        ld_rate = 15;
        st_rate = 45;
      end
      default: begin
        ld_rate = 30;
        st_rate = 30;
      end
    endcase
    br_rate_d = rnd(2) == 0 ? 5 : 20;
    res_rate = rnd(2) == 0 ? 15 : 60;
    mis_rate = rnd(3) == 0 ? 50 : 10;
    commit_rate = rnd(3) == 0 ? 30 : 90;
    agu_rate = rnd(3) == 0 ? 40 : 95;
    // store のアドレスを遅らせがちにすると順序違反が増える
    agu_st_rate = rnd(3) == 0 ? 15 : agu_rate;
    acc_rate = rnd(3) == 0 ? 25 : 85;
    hit_rate = rnd(3) == 0 ? 25 : 85;
    tx_rate = rnd(2) == 0 ? 0 : 8;
    miss_rate = rnd(3) == 0 ? 30 : 3;
    st_hit_rate = rnd(2) == 0 ? 0 : 70;
  endtask

  // accept からヒットまでのサイクル数
  function automatic int dc_lat();
    if (rnd(100) < miss_rate) return 3 + rnd(40);
    return 1 + rnd(2);
  endfunction

  // ---------------- 集計 ----------------

  int unsigned cycles;
  int trace_from, trace_to, st_commit_delay;
  int cst_id;  // 前のサイクルに STA と STD が揃った store
  int unsigned seed;
  int cyc;
  int errors;
  int last_progress;

  int n_disp_ld, n_disp_st, n_disp_br, n_full_ld, n_full_st;
  int n_commit_ld, n_commit_st, n_commit_br, n_mispredict, n_kill_ins, n_flush;
  int n_wb_dc, n_wb_fwd, n_wb_killed, n_tx, n_tx_out, n_hit_wake, n_wb_after_hit;
  int n_dc_ld, n_dc_st, n_dc_drop, n_dc_kill, n_resp_killed, n_dc_late, n_resp_ld, n_resp_drop;
  int n_empty_check, n_ld_wait_max, n_both, n_req_after_wb, n_both_ex, n_req_committed;

  function automatic bit tr();
    return cyc >= trace_from && cyc <= trace_to;
  endfunction

  task automatic err(string msg);
    errors++;
    $display("[cycle %0d] %s", cyc, msg);
    if (errors >= MAX_ERRORS) begin
      $display("FAIL（%0d 件で打ち切り）", errors);
      $finish;
    end
  endtask

  function automatic int pos_of(int id);
    for (int p = 0; p < rob_q.size(); p++) begin
      if (rob_q[p] == id) return p;
    end
    return -1;
  endfunction

  function automatic int q_find(int sn);
    for (int j = 0; j < q_sn.size(); j++) begin
      if (q_sn[j] == sn) return j;
    end
    return -1;
  endfunction

  task automatic q_del(int j);
    q_sn.delete(j);
    q_port.delete(j);
    q_we.delete(j);
    q_nohit.delete(j);
    q_ai.delete(j);
    q_ldq.delete(j);
    q_id.delete(j);
    q_cyc.delete(j);
    q_rdy.delete(j);
    q_data.delete(j);
    q_tag.delete(j);
    q_brmask.delete(j);
  endtask

  task automatic q_push(int port, bit we, bit nohit, int ai, int ldq, int id, word_t data, lsu_tag_t tag, brmask_t brmask);
    q_sn.push_back(next_sn);
    next_sn++;
    q_port.push_back(port);
    q_we.push_back(we);
    q_nohit.push_back(nohit);
    q_ai.push_back(ai);
    q_ldq.push_back(ldq);
    q_id.push_back(id);
    q_cyc.push_back(cyc);
    q_rdy.push_back(nohit ? cyc + 1 : cyc + dc_lat());
    q_data.push_back(data);
    q_tag.push_back(tag);
    q_brmask.push_back(brmask);
  endtask

  function automatic string ins_str(int id);
    case (i_kind[id])
      K_LD:
      return $sformatf(
          "load（rob %0d、LDQ %0d、addr %h、pc %h、アドレス送った %0b、complete %0d、dispatch %0d）",
          id,
          i_ldq[id],
          addr_of(
              i_ai[id]
          ),
          i_pc[id],
          i_addr_sent[id],
          i_done[id],
          i_disp_cyc[id]
      );
      K_ST:
      return $sformatf(
          "store（rob %0d、STQ %0d、addr %h、STA %0b STD %0b、complete %0d）",
          id,
          i_stq[id],
          addr_of(
              i_ai[id]
          ),
          i_addr_sent[id],
          i_data_sent[id],
          i_done[id]
      );
      default: return $sformatf("分岐（rob %0d、tag %0d、解決 %0b）", id, i_tag[id], i_resolved[id]);
    endcase
  endfunction

  // ---------------- このサイクルの入力（decide で決めて advance で使う） ----------------

  bit c_flush;
  br_update_t c_u;
  int c_mis_pos, c_kill_from, c_n_commit;
  bit c_res_tag[MAX_BR];
  bit c_viol;
  ex_ld_t c_exl;
  int c_exl_id;
  ex_st_t c_exs;
  int c_exs_id;
  int c_d_kind[DISP_W];
  int c_d_id[DISP_W];
  bit c_acc[PW];
  bit c_st_first;
  // このサイクルの返事
  bit c_rv[PW];
  bit c_rst[PW];
  lsu_tag_t c_rtag[PW];
  word_t c_rdata[PW];
  int c_rid[PW];
  int c_rldq[PW];
  // このサイクルのヒット（返事だけのものも含む）。無ければ -1
  int c_hit_sn[PW];
  bit c_hit_on[PW];

  function automatic int alloc_id();
    for (int k = 0; k < NID; k++) begin
      next_id = (next_id + 1) % NID;
      if (!in_use[next_id]) begin
        in_use[next_id] = 1'b1;
        return next_id;
      end
    end
    return -1;
  endfunction

  function automatic bit q_killed(int j, br_update_t u, bit fl);
    return !q_we[j] && ((q_brmask[j] & u.kill_mask) != '0 || fl);
  endfunction

  task automatic decide();
    int cand[$];
    int j, p, id, t, ld_cnt, n_new, r;
    int plan[DISP_W];
    bit has_ld, has_st;
    brmask_t cur_mask;
    bit tag_tmp[MAX_BR];
    int plan_tag[DISP_W];
    bit stop;
    lsu_tag_t tg;
    disp_ldq_t d_ld[DISP_W];
    pc_t d_pc[DISP_W];
    disp_stq_t d_st[DISP_W];
    logic d_br_valid[DISP_W];
    br_tag_t d_br_tag[DISP_W];
    logic d_c_ld[COMMIT_W];
    logic d_c_st[COMMIT_W];
    logic d_acc[PW];
    logic d_rv[PW];
    logic [31:0] d_rdata[PW];
    logic [DC_TAG_W-1:0] d_rtag[PW];
    logic d_hit[PW];
    logic [DC_TAG_W-1:0] d_hit_tag[PW];

    cand.delete();

    // ---- commit 済みの store を全部書き終えたら D$ の中身を確かめる ----
    if (stq_store_done) begin
      n_empty_check++;
      if (cs_ai.size() != 0)
        err($sformatf("stq_store_done なのに commit した store が %0d 個 D$ に受け付けられていない", cs_ai.size()));
      for (int i = 0; i < MEM_N; i++) begin
        if (dc_mem[i] != arch_mem[i])
          err($sformatf("stq_store_done なのに D$ の中身が違う：mem[%h] = %h、commit 順に書いた値 %h", addr_of(i), dc_mem[i],
                        arch_mem[i]));
      end
    end

    // ---- flush と分岐の解決 ----
    c_flush = flush_next;
    c_u = '0;
    c_u.pc = pc_t'($urandom());
    c_u.target = pc_t'($urandom());
    c_u.taken = rnd(2) == 1;
    c_u.rob_idx = rob_idx_t'($urandom());
    c_u.tag = br_tag_t'($urandom());
    c_mis_pos = -1;
    for (int i = 0; i < MAX_BR; i++) c_res_tag[i] = 1'b0;
    if (!c_flush) begin
      foreach (rob_q[k]) begin
        if (i_kind[rob_q[k]] == K_BR && !i_resolved[rob_q[k]]) cand.push_back(k);
      end
      for (int k = 0; k < 2; k++) begin
        if (cand.size() > 0 && rnd(100) < res_rate) begin
          p = cand[rnd(cand.size())];
          t = i_tag[rob_q[p]];
          if (!c_u.kill_mask[t] && !c_u.resolve_mask[t]) begin
            if (rnd(100) < mis_rate) begin
              c_u.kill_mask[t] = 1'b1;
              if (c_mis_pos < 0 || p < c_mis_pos) c_mis_pos = p;
            end else begin
              c_u.resolve_mask[t] = 1'b1;
            end
            c_res_tag[t] = 1'b1;
          end
        end
      end
      cand.delete();
      if (c_mis_pos >= 0) begin
        c_u.mispredict = 1'b1;
        c_u.tag = br_tag_t'(i_tag[rob_q[c_mis_pos]]);
      end
    end
    if (c_flush) c_kill_from = 0;
    else if (c_mis_pos >= 0) c_kill_from = c_mis_pos + 1;
    else c_kill_from = rob_q.size();

    // ---- commit ----
    c_n_commit = 0;
    c_viol = 1'b0;
    stop = c_flush;
    for (int i = 0; i < COMMIT_W; i++) begin
      d_c_ld[i] = 1'b0;
      d_c_st[i] = 1'b0;
      if (stop || c_n_commit >= c_kill_from) continue;
      id = rob_q[c_n_commit];
      if (i_done[id] < 0 || i_done[id] >= cyc || rnd(100) >= commit_rate) begin
        stop = 1'b1;
        continue;
      end
      if (i_kind[id] == K_LD) begin
        for (int k = 0; k < COMMIT_W; k++) begin
          if (load_violation[k].valid && load_violation[k].rob_idx == rob_idx_t'(id)) c_viol = 1'b1;
        end
        if (c_viol) begin
          stop = 1'b1;
          continue;
        end
        d_c_ld[i] = 1'b1;
      end else if (i_kind[id] == K_ST) begin
        d_c_st[i] = 1'b1;
      end
      c_n_commit++;
    end

    // ---- AGU（load） ----
    c_exl = '0;
    c_exl.addr = $urandom();
    c_exl.ldq_idx = ldq_idx_t'($urandom());
    c_exl_id = -1;
    if (!c_flush && rnd(100) < agu_rate) begin
      for (p = 0; p < c_kill_from; p++) begin
        id = rob_q[p];
        if (i_kind[id] == K_LD && !i_addr_sent[id] && i_disp_cyc[id] < cyc) cand.push_back(id);
      end
      if (cand.size() > 0) begin
        id = cand[rnd(cand.size())];
        c_exl_id = id;
        c_exl.valid = 1'b1;
        c_exl.addr = addr_of(i_ai[id]);
        c_exl.ldq_idx = ldq_idx_t'(i_ldq[id]);
      end
      cand.delete();
    end

    // ---- AGU（store） ----
    c_exs = '0;
    c_exs.addr = $urandom();
    c_exs.data = $urandom();
    c_exs.stq_idx = stq_idx_t'($urandom());
    c_exs_id = -1;
    if (!c_flush && rnd(100) < agu_st_rate) begin
      for (p = 0; p < c_kill_from; p++) begin
        id = rob_q[p];
        if (i_kind[id] == K_ST && (!i_addr_sent[id] || !i_data_sent[id]) && i_disp_cyc[id] < cyc) cand.push_back(id);
      end
      if (cand.size() > 0) begin
        id = cand[rnd(cand.size())];
        c_exs_id = id;
        c_exs.stq_idx = stq_idx_t'(i_stq[id]);
        // まだ出していない方を出す。両方まだなら STA だけ / STD だけ / 同時
        if (i_addr_sent[id]) c_exs.data_valid = 1'b1;
        else if (i_data_sent[id]) c_exs.addr_valid = 1'b1;
        else begin
          case (rnd(3))
            0: c_exs.addr_valid = 1'b1;
            1: c_exs.data_valid = 1'b1;
            default: begin
              c_exs.addr_valid = 1'b1;
              c_exs.data_valid = 1'b1;
            end
          endcase
        end
        if (c_exs.addr_valid) c_exs.addr = addr_of(i_ai[id]);
        if (c_exs.data_valid) c_exs.data = i_data[id];
      end
      cand.delete();
    end
    if (c_exl_id >= 0 && c_exs_id >= 0) n_both_ex++;

    // ---- dispatch ----
    cur_mask = '0;
    ld_cnt = 0;
    foreach (rob_q[k]) begin
      id = rob_q[k];
      if (i_kind[id] == K_BR && !i_resolved[id]) cur_mask[i_tag[id]] = 1'b1;
      if (i_kind[id] == K_LD) ld_cnt++;
    end
    // disp_ld_full_all が 0 なら LDQ に DISP_W 個以上の空きがあるはず
    if (!disp_ld_full_all && LN - ld_cnt < DISP_W)
      err($sformatf("disp_ld_full_all = 0 だが LDQ の空きは %0d", LN - ld_cnt));
    for (int i = 0; i < MAX_BR; i++) tag_tmp[i] = tag_used[i];
    // 先に出す種類を決める
    has_ld = 1'b0;
    has_st = 1'b0;
    n_new = 0;
    stop = c_flush || c_mis_pos >= 0 || draining;
    for (int i = 0; i < DISP_W; i++) begin
      plan[i] = -1;
      plan_tag[i] = -1;
      if (stop || rob_q.size() + n_new >= ROB_CAP) continue;
      r = rnd(100);
      if (r < ld_rate) begin
        plan[i] = K_LD;
        has_ld = 1'b1;
      end else if (r < ld_rate + st_rate) begin
        plan[i] = K_ST;
        has_st = 1'b1;
      end else if (r < ld_rate + st_rate + br_rate_d) begin
        t = -1;
        for (int k = 0; k < MAX_BR; k++) begin
          if (t < 0 && !tag_tmp[k]) t = k;
        end
        if (t < 0) continue;
        plan[i] = K_BR;
        plan_tag[i] = t;
        tag_tmp[t] = 1'b1;
      end else begin
        continue;
      end
      n_new++;
    end
    // rename と同じく、LDQ / STQ が詰まっていたら全部止める
    if ((has_ld && disp_ld_full_all) || (has_st && disp_st_full_all)) begin
      if (has_ld && disp_ld_full_all) n_full_ld++;
      if (has_st && disp_st_full_all) n_full_st++;
      for (int i = 0; i < DISP_W; i++) plan[i] = -1;
    end
    for (int i = 0; i < DISP_W; i++) begin
      d_ld[i] = '0;
      d_ld[i].rd.typ = preg_type_t'(rnd(2));
      d_ld[i].rd.idx = preg_idx_t'($urandom());
      d_ld[i].rob_idx = rob_idx_t'($urandom());
      d_ld[i].brmask = brmask_t'($urandom());
      d_pc[i] = pc_t'($urandom());
      d_st[i] = '0;
      d_st[i].rob_idx = rob_idx_t'($urandom());
      d_br_valid[i] = 1'b0;
      d_br_tag[i] = br_tag_t'($urandom());
      c_d_kind[i] = -1;
      c_d_id[i] = -1;
      if (plan[i] < 0) continue;
      id = alloc_id();
      i_kind[id] = plan[i];
      case (plan[i])
        K_LD: begin
          i_ai[id] = rnd(MEM_N);
          i_rd[id] = d_ld[i].rd;
          i_pc[id] = pick_pc();
          d_ld[i].valid = 1'b1;
          d_ld[i].rob_idx = rob_idx_t'(id);
          d_ld[i].brmask = cur_mask;
          d_pc[i] = i_pc[id];
        end
        K_ST: begin
          i_ai[id] = rnd(100) < tx_rate ? TX_AI : rnd(MEM_N);
          i_data[id] = $urandom();
          d_st[i].valid = 1'b1;
          d_st[i].rob_idx = rob_idx_t'(id);
        end
        default: begin
          t = plan_tag[i];
          i_tag[id] = t;
          cur_mask[t] = 1'b1;
          d_br_valid[i] = 1'b1;
          d_br_tag[i] = br_tag_t'(t);
        end
      endcase
      i_addr_sent[id] = 1'b0;
      i_data_sent[id] = 1'b0;
      i_resolved[id] = 1'b0;
      i_done[id] = -1;
      i_fwd[id] = 1'b0;
      i_hit_woken[id] = 1'b0;
      i_disp_cyc[id] = cyc;
      c_d_kind[i] = i_kind[id];
      c_d_id[i] = id;
    end

    // ---- D$ ----
    c_st_first = rnd(2) == 1;
    for (p = 0; p < PW; p++) begin
      // このサイクルに kill / flush される load は accept しない
      c_acc[p] = dc_req_valid_ff[p] && rnd(100) < acc_rate;
      if (c_acc[p] && !dc_req_we_ff[p] && ((dc_req_brmask_ff[p] & c_u.kill_mask) != '0 || c_flush)) begin
        c_acc[p] = 1'b0;
        n_dc_drop++;
      end
      d_acc[p] = c_acc[p];

      // 前のサイクルにヒットした要求の返事
      c_rv[p] = rn_v[p];
      c_rst[p] = rn_st[p];
      c_rtag[p] = rn_tag[p];
      c_rdata[p] = rn_data[p];
      c_rid[p] = rn_id[p];
      c_rldq[p] = rn_ldq[p];
      d_rv[p] = c_rv[p];
      d_rdata[p] = c_rv[p] ? c_rdata[p] : $urandom();
      d_rtag[p] = c_rv[p] ? c_rtag[p] : lsu_tag_t'($urandom());

      // ヒット。そのサイクルに kill される load には出さない
      c_hit_sn[p] = -1;
      c_hit_on[p] = 1'b0;
      if (rnd(100) < hit_rate) begin
        for (j = 0; j < q_sn.size(); j++) begin
          if (q_port[j] != p || q_rdy[j] > cyc || q_killed(j, c_u, c_flush)) continue;
          cand.push_back(j);
        end
        if (cand.size() > 0) begin
          j = cand[rnd(cand.size())];
          c_hit_sn[p] = q_sn[j];
          c_hit_on[p] = !q_nohit[j];
          if (q_cyc[j] < cyc - 2) n_dc_late++;
        end
        cand.delete();
      end
      d_hit[p] = c_hit_on[p];
      d_hit_tag[p] = c_hit_on[p] ? q_tag[q_find(c_hit_sn[p])] : lsu_tag_t'($urandom());
    end

    t_flush = c_flush;
    t_br_update_ff = c_u;
    t_commit_ld = d_c_ld;
    t_commit_st = d_c_st;
    t_ex_ld = c_exl;
    t_ex_st = c_exs;
    t_disp_ld = d_ld;
    t_disp_ld_pc = d_pc;
    t_disp_st = d_st;
    t_disp_br_valid = d_br_valid;
    t_disp_br_tag = d_br_tag;
    t_dc_req_accepted = d_acc;
    t_dc_resp_valid = d_rv;
    t_dc_resp_rdata = d_rdata;
    t_dc_resp_tag = d_rtag;
    t_dc_hit = d_hit;
    t_dc_hit_tag = d_hit_tag;
  endtask

  // ---------------- 出力の確認とモデルの更新 ----------------

  task automatic kill_ins(int id);
    case (i_kind[id])
      K_LD: begin
        ldq_owner[i_ldq[id]] = -1;
        ldq_freed_by_commit[i_ldq[id]] = 1'b0;
      end
      K_ST: s_busy[i_stq[id]] = 1'b0;
      default: tag_used[i_tag[id]] = 1'b0;
    endcase
    in_use[id] = 1'b0;
    n_kill_ins++;
  endtask

  task automatic accept_load(int p);
    lsu_tag_t tg;
    int idx, id;
    tg = lsu_tag_t'(dc_req_tag_ff[p]);
    idx = int'(tg.ldq_idx);
    id = ldq_owner[idx];
    if (id < 0 && !ldq_freed_by_commit[idx]) return;  // エラーは advance で出している
    for (int j = 0; j < q_sn.size(); j++) begin
      if (!q_we[j] && q_ldq[j] == idx) err($sformatf("返事がまだの load（LDQ %0d）をもう一度 D$ に出した（ポート %0d）", idx, p));
    end
    for (int k = 0; k < PW; k++) begin
      if (rn_v[k] && !rn_st[k] && rn_ldq[k] == idx)
        err($sformatf("返事がまだの load（LDQ %0d）をもう一度 D$ に出した（ポート %0d）", idx, p));
    end
    if (id < 0) begin
      q_push(p, 1'b0, 1'b0, ldq_last_ai[idx], idx, -2, dc_mem[ldq_last_ai[idx]], tg, dc_req_brmask_ff[p] & ~c_u.resolve_mask);
    end else begin
      q_push(p, 1'b0, 1'b0, i_ai[id], idx, id, dc_mem[i_ai[id]], tg, dc_req_brmask_ff[p] & ~c_u.resolve_mask);
    end
    n_dc_ld++;
  endtask

  task automatic accept_store(int p);
    int ai;
    ai = ai_of(dc_req_addr_ff[p]);
    if (cs_ai.size() == 0) return;  // エラーは advance で出している
    if (ai != cs_ai[0] || dc_req_wdata_ff[p] != cs_data[0]) return;
    s_busy[cs_stq[0]] = 1'b0;
    void'(cs_ai.pop_front());
    void'(cs_data.pop_front());
    void'(cs_stq.pop_front());
    n_dc_st++;
    if (ai == TX_AI) begin
      n_tx_out++;
      q_push(p, 1'b1, 1'b1, ai, 0, -1, '0, lsu_tag_t'(dc_req_tag_ff[p]), '0);
    end else begin
      dc_mem[ai] = dc_req_wdata_ff[p];
      if (rnd(100) < st_hit_rate) q_push(p, 1'b1, 1'b0, ai, 0, -1, '0, lsu_tag_t'(dc_req_tag_ff[p]), '0);
    end
  endtask

  task automatic advance();
    lsu_tag_t tg;
    int id, idx, ai, p, j, n_st_req, n_fwd, hid;
    bit dkill, tkill, exp_complete, from_dc, wake_used;
    int hw_next[PW];
    word_t exp_value;

    // ---- D$ に出ている要求 ----
    n_st_req = 0;
    for (p = 0; p < PW; p++) begin
      if (!dc_req_valid_ff[p]) continue;
      tg = lsu_tag_t'(dc_req_tag_ff[p]);
      if (!dc_req_we_ff[p]) begin
        idx = int'(tg.ldq_idx);
        id = ldq_owner[idx];
        if (tg.is_store) err($sformatf("load の要求なのに tag.is_store = 1（ポート %0d）", p));
        for (int k = 0; k < p; k++) begin
          if (dc_req_valid_ff[k] && !dc_req_we_ff[k] && lsu_tag_t'(dc_req_tag_ff[k]) == tg)
            err($sformatf("同じ load（LDQ %0d）がポート %0d と %0d に出ている", idx, k, p));
        end
        if (id < 0 && !ldq_freed_by_commit[idx]) err($sformatf("生きていない load の要求が D$ に出ている（ポート %0d、LDQ %0d）", p, idx));
        else if (id < 0) begin
          n_req_committed++;
          if (dc_req_addr_ff[p] != addr_of(ldq_last_ai[idx]))
            err($sformatf("commit した load（LDQ %0d）の要求のアドレスが違う：dc_req_addr_ff = %h、期待値 %h", idx, dc_req_addr_ff[p],
                          addr_of(ldq_last_ai[idx])));
          if ((dc_req_brmask_ff[p] & c_u.kill_mask) != '0)
            err($sformatf("commit した load（LDQ %0d）の要求の brmask が %b", idx, dc_req_brmask_ff[p]));
        end else begin
          if (!i_addr_sent[id]) err($sformatf("アドレスが来ていない load の要求が出ている：%s", ins_str(id)));
          else if (dc_req_addr_ff[p] != addr_of(i_ai[id]))
            err($sformatf("load の要求のアドレスが違う：dc_req_addr_ff = %h、%s", dc_req_addr_ff[p], ins_str(id)));
          if (i_done[id] >= 0) n_req_after_wb++;
          tkill = pos_of(id) >= c_kill_from;
          dkill = (dc_req_brmask_ff[p] & c_u.kill_mask) != '0 || c_flush;
          if (tkill != dkill)
            err($sformatf("load の要求の brmask が合わない：brmask %b、kill_mask %b、kill されるか %0b：%s",
                          dc_req_brmask_ff[p], c_u.kill_mask, tkill, ins_str(id)));
        end
      end else begin
        n_st_req++;
        ai = ai_of(dc_req_addr_ff[p]);
        if (!tg.is_store) err($sformatf("store の要求なのに tag.is_store = 0（ポート %0d）", p));
        if (dc_req_brmask_ff[p] != '0) err($sformatf("store の要求の brmask = %b、期待値 0", dc_req_brmask_ff[p]));
        if (cs_ai.size() == 0)
          err($sformatf("commit していない store の要求が D$ に出た：addr %h data %h", dc_req_addr_ff[p], dc_req_wdata_ff[p]));
        else if (ai != cs_ai[0] || dc_req_wdata_ff[p] != cs_data[0])
          err($sformatf("store の要求が commit 順でない：addr %h data %h、期待値 addr %h data %h（STQ %0d）",
                        dc_req_addr_ff[p], dc_req_wdata_ff[p], addr_of(cs_ai[0]), cs_data[0], cs_stq[0]));
      end
    end
    if (n_st_req > 1) err($sformatf("store の要求が %0d 本のポートに同時に出ている", n_st_req));

    // ---- WB と wakeup（ポートごと） ----
    n_fwd = 0;
    for (p = 0; p < PW; p++) begin
      wake_used = 1'b0;
      hw_next[p] = -1;
      if (c_rv[p] && !c_rst[p]) begin
        n_resp_ld++;
        if (c_rid[p] >= 0 && in_use[c_rid[p]] && pos_of(c_rid[p]) >= c_kill_from) n_resp_killed++;
      end
      // 前のサイクルにヒットで wakeup した load は、このサイクルにこのポートの返事で WB する
      if (hw_id[p] >= 0) begin
        if (!wb_mem[p].valid || int'(wb_mem[p].rob_idx) != hw_id[p] || !c_rv[p] || c_rst[p] || c_rid[p] != hw_id[p])
          err($sformatf("ヒットで wakeup した load がポート %0d の返事で WB しない（wb_mem.valid %0b rob %0d）：%s", p,
                        wb_mem[p].valid, wb_mem[p].rob_idx, ins_str(hw_id[p])));
      end
      if (wb_mem[p].valid) begin
        id = int'(wb_mem[p].rob_idx);
        if (!in_use[id] || i_kind[id] != K_LD)
          err($sformatf("生きている load でない rob_idx %0d がポート %0d の WB に出た", id, p));
        else begin
          if (!i_addr_sent[id]) err($sformatf("アドレスが来ていない load が WB に出た：%s", ins_str(id)));
          if (i_done[id] >= 0) err($sformatf("同じ load が 2 回 WB に出た：%s", ins_str(id)));
          if (wb_mem[p].rd != i_rd[id])
            err($sformatf("wb_mem[%0d].rd = %h、期待値 %h：%s", p, wb_mem[p].rd, i_rd[id], ins_str(id)));
          i_done[id] = cyc;
          i_value[id] = wb_mem[p].value;
          if (tr()) $display("  %0d WB[%0d] %s value %h", cyc, p, dut.u_lsu_controller.forwarded[p] ? "fwd" : "D$", wb_mem[p].value);
          // 同じ load の捨てる返事と forward が同じサイクルに来ることがあるので、どちらかは DUT の中を見る
          from_dc = !dut.u_lsu_controller.forwarded[p];
          if (from_dc && !(c_rv[p] && !c_rst[p] && c_rldq[p] == i_ldq[id]))
            err($sformatf("forward でないのにポート %0d にこの load の返事が来ていない：%s", p, ins_str(id)));
          if (from_dc) begin
            n_wb_dc++;
            if (c_rid[p] != id)
              err($sformatf("前にこの LDQ のエントリを使っていた命令（rob %0d）の D$ の返事で WB した：%s", c_rid[p],
                            ins_str(id)));
            if (wb_mem[p].value != c_rdata[p])
              err($sformatf("D$ の返事の WB の値 %h が rdata %h と違う：%s", wb_mem[p].value, c_rdata[p], ins_str(id)));
          end else begin
            i_fwd[id] = 1'b1;
            n_wb_fwd++;
            n_fwd++;
            for (int k = 0; k < PW; k++) begin
              if (dc_req_valid_ff[k] && !dc_req_we_ff[k]) n_both++;
            end
          end
          if (hw_id[p] == id) begin
            n_wb_after_hit++;
          end else begin
            if (i_hit_woken[id]) err($sformatf("ヒットで wakeup した load の WB が遅れた：%s", ins_str(id)));
            if (!slow_wakeup_mem[p].valid || slow_wakeup_mem[p].preg != wb_mem[p].rd)
              err($sformatf("slow_wakeup_mem[%0d] = {%0b, %h}、期待値 {1, %h}：%s", p, slow_wakeup_mem[p].valid,
                            slow_wakeup_mem[p].preg, wb_mem[p].rd, ins_str(id)));
            wake_used = 1'b1;
          end
          if (pos_of(id) >= c_kill_from) n_wb_killed++;
          if (cyc - i_disp_cyc[id] > n_ld_wait_max) n_ld_wait_max = cyc - i_disp_cyc[id];
        end
      end
      // WB で使っていない wakeup はこのサイクルのヒットのもの
      if (slow_wakeup_mem[p].valid && !wake_used) begin
        hid = -1;
        if (c_hit_sn[p] >= 0 && c_hit_on[p]) begin
          j = q_find(c_hit_sn[p]);
          if (!q_we[j]) hid = q_id[j];
        end
        if (hid < 0) err($sformatf("WB も load のヒットも無いのにポート %0d に wakeup が出た（preg %h）", p, slow_wakeup_mem[p].preg));
        else if (!in_use[hid] || i_kind[hid] != K_LD || ldq_owner[i_ldq[hid]] != hid)
          err($sformatf("生きていない load（rob %0d）のヒットで wakeup した", hid));
        else begin
          if (pos_of(hid) >= c_kill_from) err($sformatf("kill / flush されるサイクルにヒットで wakeup した：%s", ins_str(hid)));
          if (i_done[hid] >= 0) err($sformatf("WB 済みの load がヒットで wakeup した：%s", ins_str(hid)));
          if (i_hit_woken[hid]) err($sformatf("ヒットで 2 回 wakeup した：%s", ins_str(hid)));
          if (slow_wakeup_mem[p].preg != i_rd[hid])
            err($sformatf("ヒットの wakeup の preg %h、期待値 %h：%s", slow_wakeup_mem[p].preg, i_rd[hid], ins_str(hid)));
          i_hit_woken[hid] = 1'b1;
          hw_next[p] = hid;
          n_hit_wake++;
        end
      end
      // 捨てた load の返事
      if (c_rv[p] && !c_rst[p] && !(wb_mem[p].valid && c_rid[p] == int'(wb_mem[p].rob_idx))) n_resp_drop++;
    end
    if (n_fwd > 1) err($sformatf("forward の WB が 1 サイクルに %0d 個", n_fwd));
    for (p = 0; p < PW; p++) hw_id[p] = hw_next[p];

    // ---- AGU と complete_st_ff ----
    if (c_exl_id >= 0) i_addr_sent[c_exl_id] = 1'b1;
    if (tr()) begin
      if (c_exl_id >= 0) $display("  %0d ex_ld %s", cyc, ins_str(c_exl_id));
      if (c_exs_id >= 0) $display("  %0d ex_st addr_valid %0b data_valid %0b %s data %h", cyc, c_exs.addr_valid, c_exs.data_valid, ins_str(c_exs_id), i_data[c_exs_id]);
      for (int k = 0; k < PW; k++) begin
        if (dc_req_valid_ff[k]) $display("  %0d dc_req[%0d] we %0b addr %h wdata %h tag %h acc %0b", cyc, k, dc_req_we_ff[k], dc_req_addr_ff[k], dc_req_wdata_ff[k], dc_req_tag_ff[k], c_acc[k]);
        if (c_hit_sn[k] >= 0) $display("  %0d hit[%0d] on %0b tag %h", cyc, k, c_hit_on[k], q_tag[q_find(c_hit_sn[k])]);
        if (c_rv[k]) $display("  %0d resp[%0d] tag %h rdata %h rid %0d", cyc, k, c_rtag[k], c_rdata[k], c_rid[k]);
        if (slow_wakeup_mem[k].valid) $display("  %0d wakeup[%0d] %h", cyc, k, slow_wakeup_mem[k].preg);
      end
      if (c_flush) $display("  %0d flush", cyc);
      if (c_mis_pos >= 0) $display("  %0d mispredict kill_from %0d (%s)", cyc, c_kill_from, ins_str(rob_q[c_mis_pos]));
    end
    // complete_st_ff は揃った AGU の次のサイクルに出る
    exp_complete = cst_id >= 0;
    if (complete_st_ff.valid != exp_complete)
      err($sformatf("complete_st_ff.valid = %0b、期待値 %0b", complete_st_ff.valid, exp_complete));
    if (exp_complete) begin
      if (complete_st_ff.rob_idx != rob_idx_t'(cst_id))
        err($sformatf("complete_st_ff.rob_idx = %0d、期待値 %0d", complete_st_ff.rob_idx, cst_id));
      i_done[cst_id] = cyc + st_commit_delay;
    end
    cst_id = -1;
    if (c_exs_id >= 0) begin
      id = c_exs_id;
      if (c_exs.addr_valid) i_addr_sent[id] = 1'b1;
      if (c_exs.data_valid) i_data_sent[id] = 1'b1;
      if (i_addr_sent[id] && i_data_sent[id]) cst_id = id;
    end

    // ---- D$ のモデル：ヒットしたものを返事に回し、kill されたものを消す ----
    for (p = 0; p < PW; p++) begin
      rn_v[p] = 1'b0;
      rn_st[p] = 1'b0;
      rn_tag[p] = '0;
      rn_data[p] = $urandom();
      rn_id[p] = -1;
      rn_ldq[p] = -1;
      if (c_hit_sn[p] < 0) continue;
      j = q_find(c_hit_sn[p]);
      rn_v[p] = 1'b1;
      rn_st[p] = q_we[j];
      rn_tag[p] = q_tag[j];
      if (!q_we[j]) rn_data[p] = q_data[j];
      rn_id[p] = q_id[j];
      rn_ldq[p] = q_we[j] ? -1 : q_ldq[j];
      q_del(j);
    end
    for (j = q_sn.size() - 1; j >= 0; j--) begin
      if (q_killed(j, c_u, c_flush)) begin
        q_del(j);
        n_dc_kill++;
      end else begin
        q_brmask[j] = q_brmask[j] & ~c_u.resolve_mask;
      end
    end

    // ---- D$ の accept ----
    for (int pass = 0; pass < 2; pass++) begin
      for (p = 0; p < PW; p++) begin
        if (!c_acc[p] || !dc_req_valid_ff[p]) continue;
        if (dc_req_we_ff[p] == ((pass == 0) == c_st_first)) begin
          if (dc_req_we_ff[p]) accept_store(p);
          else accept_load(p);
        end
      end
    end

    // ---- mispredict / flush で消す ----
    if (c_flush) n_flush++;
    if (c_mis_pos >= 0) n_mispredict++;
    for (int i = 0; i < MAX_BR; i++) begin
      if (c_res_tag[i]) tag_used[i] = 1'b0;
    end
    foreach (rob_q[k]) begin
      id = rob_q[k];
      if (i_kind[id] == K_BR && !i_resolved[id] && c_res_tag[i_tag[id]] && k < c_kill_from) begin
        i_resolved[id] = 1'b1;
        i_done[id] = cyc;
      end
    end
    while (rob_q.size() > c_kill_from) begin
      kill_ins(rob_q[rob_q.size()-1]);
      rob_q.pop_back();
    end
    if (c_flush || c_mis_pos >= 0) last_progress = cyc;
    flush_next = c_viol;

    // ---- commit ----
    for (int i = 0; i < c_n_commit; i++) begin
      id = rob_q.pop_front();
      if (tr()) $display("  %0d commit %s%s", cyc, ins_str(id), i_kind[id] == K_ST ? $sformatf(" data %h", i_data[id]) : "");
      in_use[id] = 1'b0;
      last_progress = cyc;
      case (i_kind[id])
        K_LD: begin
          ldq_owner[i_ldq[id]] = -1;
          ldq_freed_by_commit[i_ldq[id]] = 1'b1;
          ldq_last_ai[i_ldq[id]] = i_ai[id];
          exp_value = arch_mem[i_ai[id]];
          if (i_value[id] != exp_value)
            err($sformatf("commit した load の値が違う：WB の値 %h、期待値 %h（forward %0b、WB は cycle %0d）：%s", i_value[id],
                          exp_value, i_fwd[id], i_done[id], ins_str(id)));
          n_commit_ld++;
        end
        K_ST: begin
          if (i_ai[id] == TX_AI) n_tx++;
          else arch_mem[i_ai[id]] = i_data[id];
          cs_ai.push_back(i_ai[id]);
          cs_data.push_back(i_data[id]);
          cs_stq.push_back(i_stq[id]);
          n_commit_st++;
        end
        default: n_commit_br++;
      endcase
    end

    // ---- dispatch ----
    for (int i = 0; i < DISP_W; i++) begin
      id = c_d_id[i];
      if (id < 0) continue;
      case (c_d_kind[i])
        K_LD: begin
          idx = int'(disp_ldq_idx[i]);
          if (disp_ld_full[i]) err($sformatf("disp_ld_full[%0d] = 1、disp_ld_full_all は 0 だった", i));
          if (ldq_owner[idx] >= 0)
            err($sformatf("disp_ldq_idx[%0d] = %0d は使用中：%s", i, idx, ins_str(ldq_owner[idx])));
          ldq_freed_by_commit[idx] = 1'b0;
          // 前の持ち主の D$ の要求が残っているスロットには入れない
          for (j = 0; j < q_sn.size(); j++) begin
            if (!q_we[j] && q_ldq[j] == idx)
              err($sformatf("D$ の返事待ちが残っている LDQ %0d に dispatch した（前の持ち主 rob %0d）", idx, q_id[j]));
          end
          for (int k = 0; k < PW; k++) begin
            if (rn_v[k] && !rn_st[k] && rn_ldq[k] == idx)
              err($sformatf("次のサイクルに返事が来る LDQ %0d に dispatch した（前の持ち主 rob %0d）", idx, rn_id[k]));
            tg = lsu_tag_t'(dc_req_tag_ff[k]);
            if (dc_req_valid_ff[k] && !dc_req_we_ff[k] && !c_acc[k] && int'(tg.ldq_idx) == idx &&
                !((dc_req_brmask_ff[k] & c_u.kill_mask) != '0 || c_flush))
              err($sformatf("D$ に出したままの要求がある LDQ %0d に dispatch した", idx));
          end
          i_ldq[id] = idx;
          ldq_owner[idx] = id;
          n_disp_ld++;
        end
        K_ST: begin
          idx = int'(disp_stq_idx[i]);
          if (disp_st_full[i]) err($sformatf("disp_st_full[%0d] = 1、disp_st_full_all は 0 だった", i));
          if (s_busy[idx]) err($sformatf("disp_stq_idx[%0d] = %0d は使用中", i, idx));
          i_stq[id] = idx;
          s_busy[idx] = 1'b1;
          n_disp_st++;
        end
        default: begin
          tag_used[i_tag[id]] = 1'b1;
          n_disp_br++;
        end
      endcase
      rob_q.push_back(id);
      if (tr()) $display("  %0d dispatch %s", cyc, ins_str(id));
    end

    // ---- 詰まっていないか ----
    if (rob_q.size() == 0) last_progress = cyc;
    if (cyc - last_progress > STALL_LIMIT) begin
      err($sformatf("%0d サイクル commit が進まない。先頭：%s", STALL_LIMIT, ins_str(rob_q[0])));
      foreach (rob_q[k]) $display("    %0d: %s", k, ins_str(rob_q[k]));
      $display("    D$ に残っている要求 %0d、commit して D$ に出していない store %0d", q_sn.size(), cs_ai.size());
      for (int k = 0; k < PW; k++)
        $display("    ポート %0d：dc_req_valid_ff %0b（we %0b）", k, dc_req_valid_ff[k], dc_req_we_ff[k]);
      $display("FAIL（詰まったので打ち切り）");
      $finish;
    end
  endtask

  function automatic bit dc_busy();
    if (q_sn.size() > 0 || cs_ai.size() > 0) return 1'b1;
    for (int p = 0; p < PW; p++) begin
      if (rn_v[p] || hw_id[p] >= 0) return 1'b1;
    end
    return 1'b0;
  endfunction

  // ---------------- 本体 ----------------

  initial begin
    if (!$value$plusargs("cycles=%d", cycles)) cycles = 300000;
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$value$plusargs("trace_from=%d", trace_from)) trace_from = -1;
    if (!$value$plusargs("trace_to=%d", trace_to)) trace_to = -1;
    if (!$value$plusargs("st_commit_delay=%d", st_commit_delay)) st_commit_delay = 0;
    void'($urandom(seed));
    cst_id = -1;
    $display("lsu_top: seed=%0d cycles=%0d LDQ %0d STQ %0d DC_PORT_W %0d", seed, cycles, LN, SN, PW);

    rst = 1'b1;
    t_flush = 1'b0;
    t_br_update_ff = '0;
    t_ex_ld = '0;
    t_ex_st = '0;
    for (int p = 0; p < PW; p++) begin
      t_dc_req_accepted[p] = 1'b0;
      t_dc_resp_valid[p] = 1'b0;
      t_dc_resp_rdata[p] = '0;
      t_dc_resp_tag[p] = '0;
      t_dc_hit[p] = 1'b0;
      t_dc_hit_tag[p] = '0;
      rn_v[p] = 1'b0;
      rn_st[p] = 1'b0;
      rn_id[p] = -1;
      rn_ldq[p] = -1;
      hw_id[p] = -1;
    end
    for (int i = 0; i < DISP_W; i++) begin
      t_disp_ld[i] = '0;
      t_disp_ld_pc[i] = '0;
      t_disp_st[i] = '0;
      t_disp_br_valid[i] = 1'b0;
      t_disp_br_tag[i] = '0;
    end
    for (int i = 0; i < COMMIT_W; i++) begin
      t_commit_ld[i] = 1'b0;
      t_commit_st[i] = 1'b0;
    end
    for (int i = 0; i < NID; i++) begin
      in_use[i] = 1'b0;
      i_done[i] = -1;
    end
    for (int i = 0; i < LN; i++) begin
      ldq_owner[i] = -1;
      ldq_freed_by_commit[i] = 1'b0;
      ldq_last_ai[i] = 0;
    end
    for (int i = 0; i < SN; i++) s_busy[i] = 1'b0;
    for (int i = 0; i < MAX_BR; i++) tag_used[i] = 1'b0;
    for (int i = 0; i < MEM_N; i++) begin
      arch_mem[i] = 32'h1000_0000 + word_t'(i);
      dc_mem[i] = arch_mem[i];
    end
    flush_next = 1'b0;
    draining = 1'b0;
    next_id = 0;
    next_sn = 0;
    cyc = 0;
    last_progress = 0;
    repeat (3) @(negedge clk);
    rst = 1'b0;

    while (cyc < int'(cycles) || rob_q.size() > 0 || dc_busy() || !stq_store_done || flush_next) begin
      @(posedge clk);
      #1;
      if (cyc >= int'(cycles)) draining = 1'b1;
      if (cyc % 1024 == 0) pick_rates();
      decide();
      @(negedge clk);
      #1;
      advance();
      cyc++;
      if (cyc > int'(cycles) + 20000) begin
        err("終わりの掃き出しが終わらない");
        break;
      end
    end

    // 最後に D$ の中身を確かめる
    @(posedge clk);
    #1;
    for (int i = 0; i < MEM_N; i++) begin
      if (dc_mem[i] != arch_mem[i])
        err($sformatf("最後の D$ の中身が違う：mem[%h] = %h、commit 順に書いた値 %h", addr_of(i), dc_mem[i], arch_mem[i]));
    end
    if (n_tx != n_tx_out) err($sformatf("commit した TX の store %0d 個のうち UART に出たのは %0d 個", n_tx, n_tx_out));

    $display("dispatch：load %0d、store %0d、分岐 %0d（LDQ が詰まって止めた %0d、STQ が詰まって止めた %0d）", n_disp_ld,
             n_disp_st, n_disp_br, n_full_ld, n_full_st);
    $display("commit：load %0d、store %0d（TX %0d、UART に出た %0d）、分岐 %0d。mispredict %0d、順序違反の flush %0d、消えた命令 %0d",
             n_commit_ld, n_commit_st, n_tx, n_tx_out, n_commit_br, n_mispredict, n_flush, n_kill_ins);
    $display("AGU：load と store が同じサイクル %0d", n_both_ex);
    $display("WB：D$ の返事 %0d、forward %0d（同じサイクルに D$ にも load の要求が出ていた %0d）、kill と同じサイクル %0d、dispatch から最長 %0d サイクル",
             n_wb_dc, n_wb_fwd, n_both, n_wb_killed, n_ld_wait_max);
    $display("wakeup：ヒットで %0d（次のサイクルに WB %0d）", n_hit_wake, n_wb_after_hit);
    $display("D$：load の accept %0d（kill されるので accept しなかった %0d、後から kill %0d）、load の返事 %0d（捨てた %0d、kill のサイクル %0d）",
             n_dc_ld, n_dc_drop, n_dc_kill, n_resp_ld, n_resp_drop, n_resp_killed);
    $display("D$：store の accept %0d、ヒットが accept から 3 サイクル以上後 %0d、書き終わりでの確認 %0d 回", n_dc_st, n_dc_late,
             n_empty_check);
    $display("D$ に出ていた load の要求：WB 済み %0d サイクル、commit 済み %0d サイクル", n_req_after_wb, n_req_committed);
    if (errors == 0) $display("PASS");
    else $display("FAIL（%0d 件）", errors);
    $finish;
  end

endmodule

`default_nettype wire
