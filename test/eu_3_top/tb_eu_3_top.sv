`timescale 1ns / 1ps
`default_nettype none

// eu_3_top（F2 の EU）のテストベンチ（Verilator の --binary --timing で動かす）
//
// 実行時オプション
//   +cycles=N  ランダムテストのサイクル数（既定 200000）
//   +seed=N    乱数の種（既定 1）
//
// 演算器（itof / fadd / fsqrt / fdiv）は models/ の代わりを使う。値は eu_3_model_pkg の m_* で、
// float の計算ではない。ここで確かめるのは EU の段数・mux・kill だけ。
//
// negedge で次のサイクルの入力（rr_ex / br_update_ff / flush / rst）を入れ、1ns 待ってから出力を見る。
//
// テストの前提にしている仕様（rr_ex がサイクル t に来たとする）
//   - 入口の FF から結果が出るまで fdiv は STAGES_FDIV（= 3）段、ほかは STAGES（= 2）段で、
//     サイクル t+段数 に to_wb_float に出る
//   - valid な fdiv がサイクル t に来たら、t+1 には fdiv 以外の valid な命令は来ない（IQ が止める）。
//     t に rst が立っていれば止めなくてよい
//   - サイクル t+1 で生きている条件：rr_ex.valid && !t の rst
//     その後の各サイクル k で、k の flush か「その時点の brmask & k の kill_mask」で消える。
//     k の rst で次のサイクルから全部消える。brmask は各サイクルの resolve_mask でビットを落とす
//   - to_wb_float は書き込みのサイクルの kill / flush まで当てたもの。rd / rob_idx は t の rr_ex のもの
//   - fu_op は命令の [28:25]（ITOF 1000、FSQRT 1010、FADD 1100、FSUB 1101、FDIV 1111）。
//     dest_fu は ITOF が FU_ITOF、FADD / FSUB / FSQRT が FU_FADD、FDIV が FU_FDIV
//   - rr_ex は RR で今の br_update と flush を当てた後のものなので、brmask は今の kill_mask / resolve_mask と
//     重ねず、flush のサイクルの rr_ex.valid は 0

module tb_eu_3_top
  import types::*;
  import isa::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import iq_types::*;
  import rr_types::*;
  import ex_types::*;
  import eu_3_model_pkg::*;
();

  localparam int MAX_ERRORS = 30;
  localparam int STAGES = 2;  // 入口の FF から結果が出るまで
  localparam int STAGES_FDIV = 3;
  localparam int MAX_AGE = STAGES_FDIV - 1;  // pipe の添字は入ってからのサイクル数 - 1

  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic       rst;
  logic       flush;
  rr_ex_f_t   rr_ex;
  br_update_t br_update_ff;
  ex_wb_t     to_wb_float;

  eu_3_top dut (
    .clk(clk),
    .rst(rst),
    .flush(flush),
    .rr_ex(rr_ex),
    .br_update_ff(br_update_ff),
    .to_wb_float(to_wb_float)
  );

  // ---------------- 乱数 ----------------

  function automatic int unsigned rnd(int unsigned n);
    return $urandom_range(n - 1, 0);
  endfunction

  function automatic word_t rnd_word();
    case (rnd(6))
      0: return 32'h0000_0000;
      1: return 32'hffff_ffff;
      2: return 32'h8000_0000;
      default: return $urandom();
    endcase
  endfunction

  localparam int NOPS = 5;
  typedef enum int {OP_ITOF, OP_FADD, OP_FSUB, OP_FSQRT, OP_FDIV} op_t;

  function automatic string op_name(op_t op);
    case (op)
      OP_ITOF: return "ITOF";
      OP_FADD: return "FADD";
      OP_FSUB: return "FSUB";
      OP_FSQRT: return "FSQRT";
      default: return "FDIV";
    endcase
  endfunction

  function automatic int op_stages(op_t op);
    return (op == OP_FDIV) ? STAGES_FDIV : STAGES;
  endfunction

  // 書き込みが続いたかを数えるときの種類
  function automatic int op_class(op_t op);
    case (op)
      OP_ITOF: return 0;
      OP_FDIV: return 2;
      default: return 1;
    endcase
  endfunction

  // 命令の [28:25]
  function automatic fu_op_t op_fu_op(op_t op);
    case (op)
      OP_ITOF: return 4'b1000;
      OP_FADD: return 4'b1100;
      OP_FSUB: return 4'b1101;
      OP_FSQRT: return 4'b1010;
      default: return 4'b1111;  // FDIV
    endcase
  endfunction

  // ---------------- 命令の記録と参照モデル ----------------

  typedef struct {
    logic     valid;
    op_t      op;
    preg_t    rd;
    brmask_t  brmask;
    rob_idx_t rob_idx;
    word_t    rs1;
    word_t    rs2;
  } ent_t;

  function automatic word_t ref_value(ent_t e);
    case (e.op)
      OP_ITOF: return m_itof(e.rs1);
      OP_FADD: return m_fadd(e.rs1, e.rs2, 1'b0);
      OP_FSUB: return m_fadd(e.rs1, e.rs2, 1'b1);
      OP_FSQRT: return m_fsqrt(e.rs1);
      default: return m_fdiv(e.rs1, e.rs2);
    endcase
  endfunction

  // ---------------- 入力を作る ----------------

  typedef struct {
    logic       rst;
    logic       flush;
    rr_ex_f_t   rr;
    op_t        op;
    br_update_t upd;
  } in_t;

  function automatic br_update_t gen_br_update();
    br_update_t u;
    u = '0;
    if (rnd(6) == 0) u.kill_mask[rnd(MAX_BR)] = 1'b1;
    if (rnd(3) == 0) u.resolve_mask = brmask_t'($urandom() & $urandom());
    u.resolve_mask &= ~u.kill_mask;
    u.mispredict = |u.kill_mask;
    u.tag = br_tag_t'(rnd(MAX_BR));
    u.pc = pc_t'($urandom());
    u.target = pc_t'($urandom());
    u.rob_idx = rob_idx_t'($urandom());
    u.ftq_idx = ftq_idx_t'($urandom());
    return u;
  endfunction

  // 前のサイクルに valid な fdiv が来たか（rst のサイクルは除く）
  logic prev_fdiv;

  function automatic in_t gen_input(int cyc);
    in_t x;
    x.rst = cyc < 3 || rnd(2000) == 0;
    x.flush = rnd(50) == 0;
    x.upd = gen_br_update();
    x.rr = '0;
    // fdiv が続くものと、fdiv の次のサイクルに空くものを多めに出す
    x.op = (rnd(3) == 0) ? OP_FDIV : op_t'(rnd(NOPS));
    x.rr.common.valid = rnd(8) != 0 && !x.flush;
    if (prev_fdiv && x.op != OP_FDIV) x.rr.common.valid = 1'b0;
    x.rr.common.rs1_val = rnd_word();
    x.rr.common.rs2_val = rnd_word();
    x.rr.common.rs1 = preg_t'{typ: (x.op == OP_ITOF) ? PREG_TYPE_INT : PREG_TYPE_FLOAT, idx: preg_idx_t'(rnd(64))};
    x.rr.common.rs2 = preg_t'{typ: (x.op inside {OP_FADD, OP_FSUB, OP_FDIV}) ? PREG_TYPE_FLOAT : PREG_TYPE_NONE,
                              idx: preg_idx_t'(rnd(64))};
    x.rr.common.brmask = brmask_t'($urandom() & $urandom()) & ~x.upd.kill_mask & ~x.upd.resolve_mask;
    // f0 に書くもの（rd が NONE）も少し混ぜる
    x.rr.common.rd = preg_t'{typ: (rnd(8) == 0) ? PREG_TYPE_NONE : PREG_TYPE_FLOAT, idx: preg_idx_t'(rnd(64))};
    case (x.op)
      OP_ITOF: x.rr.common.dest_fu = FU_ITOF;
      OP_FDIV: x.rr.common.dest_fu = FU_FDIV;
      default: x.rr.common.dest_fu = FU_FADD;
    endcase
    x.rr.payload.fu_op = op_fu_op(x.op);
    x.rr.payload.imm_type = (x.op inside {OP_FADD, OP_FSUB, OP_FDIV}) ? IMM_D : IMM_C;
    x.rr.payload.imm = imm_raw_t'($urandom());
    x.rr.payload.pc = pc_t'($urandom());
    x.rr.payload.predict_pc = pc_t'($urandom());
    x.rr.payload.ftq_idx = ftq_idx_t'($urandom());
    x.rr.payload.br_tag = br_tag_t'($urandom());
    x.rr.payload.rob_idx = rob_idx_t'($urandom());
    return x;
  endfunction

  // ---------------- 実行と照合 ----------------

  int unsigned cycles;
  int unsigned seed;
  int          cyc;
  int          errors;
  in_t         cur;

  // pipe[a] は a+1 サイクル前に rr_ex に来た命令（そのサイクルの kill はまだ当てていない）
  // 書き込むのは a = 段数 - 1 のとき
  ent_t pipe[MAX_AGE+1];

  // 何を確かめたかの数
  int n_wb;
  int n_op[NOPS];
  int n_back_to_back;  // 違う種類（ITOF / FADD 系 / FDIV）が続けて書いたもの
  int n_fdiv_then_bubble;  // fdiv の次のサイクルに止めたもの
  int n_inflight_kill;
  int n_inflight_flush;
  op_t last_wb_op;
  int  last_wb_cyc;

  task automatic fail(string msg);
    errors++;
    if (errors <= MAX_ERRORS) $display("[cycle %0d] NG: %s", cyc, msg);
  endtask

  function automatic string ent_str(ent_t e);
    return $sformatf("%s rd=%h rob=%h rs1=%h rs2=%h", op_name(e.op), e.rd, e.rob_idx, e.rs1, e.rs2);
  endfunction

  // このサイクルの kill / flush を当てたもの
  function automatic ent_t apply_now(ent_t e);
    ent_t r;
    r = e;
    r.valid = e.valid && !cur.flush && !(|(e.brmask & cur.upd.kill_mask));
    r.brmask = e.brmask & ~cur.upd.resolve_mask;
    return r;
  endfunction

  task automatic check();
    ent_t  w;
    word_t v;
    int    nw;

    // このサイクルに書き込むはずの命令（同時に 2 つあればテストの入力の誤り）
    w = pipe[0];
    w.valid = 1'b0;
    nw = 0;
    for (int a = 0; a <= MAX_AGE; a++) begin
      if (pipe[a].valid && a == op_stages(pipe[a].op) - 1) begin
        w = pipe[a];
        nw++;
      end
    end
    if (nw > 1) fail("テストの入力で書き込みが 2 つ重なった");
    w = apply_now(w);
    if (to_wb_float.valid !== w.valid)
      fail($sformatf("to_wb_float.valid=%b 期待 %b（%s）", to_wb_float.valid, w.valid, ent_str(w)));
    if (w.valid) begin
      n_wb++;
      n_op[w.op]++;
      if (last_wb_cyc == cyc - 1 && op_class(last_wb_op) != op_class(w.op)) n_back_to_back++;
      last_wb_cyc = cyc;
      last_wb_op = w.op;
      v = ref_value(w);
      if (to_wb_float.rd !== w.rd) fail($sformatf("to_wb_float.rd=%h 期待 %h（%s）", to_wb_float.rd, w.rd, ent_str(w)));
      if (to_wb_float.rob_idx !== w.rob_idx)
        fail($sformatf("to_wb_float.rob_idx=%h 期待 %h（%s）", to_wb_float.rob_idx, w.rob_idx, ent_str(w)));
      if (w.rd.typ != PREG_TYPE_NONE && to_wb_float.value !== v)
        fail($sformatf("to_wb_float.value=%h 期待 %h（%s）", to_wb_float.value, v, ent_str(w)));
    end

    // 途中で消えた数
    for (int a = 0; a <= MAX_AGE; a++) begin
      if (pipe[a].valid && a < op_stages(pipe[a].op)) begin
        if (cur.flush) n_inflight_flush++;
        else if (|(pipe[a].brmask & cur.upd.kill_mask)) n_inflight_kill++;
      end
    end
  endtask

  // 次のサイクルに進める
  task automatic advance();
    if (prev_fdiv && !cur.rr.common.valid) n_fdiv_then_bubble++;
    prev_fdiv = !cur.rst && cur.rr.common.valid && cur.op == OP_FDIV;
    if (cur.rst) begin
      for (int a = 0; a <= MAX_AGE; a++) pipe[a].valid = 1'b0;
      return;
    end
    for (int a = MAX_AGE; a >= 1; a--) pipe[a] = apply_now(pipe[a-1]);
    pipe[0].valid = cur.rr.common.valid;
    pipe[0].op = cur.op;
    pipe[0].rd = cur.rr.common.rd;
    pipe[0].brmask = cur.rr.common.brmask;
    pipe[0].rob_idx = cur.rr.payload.rob_idx;
    pipe[0].rs1 = cur.rr.common.rs1_val;
    pipe[0].rs2 = cur.rr.common.rs2_val;
  endtask

  initial begin
    if (!$value$plusargs("cycles=%d", cycles)) cycles = 200000;
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    void'($urandom(seed));
    $display("eu_3_top: seed=%0d cycles=%0d", seed, cycles);
    rst = 1'b1;
    flush = 1'b0;
    rr_ex = '0;
    br_update_ff = '0;
    cyc = 0;
    errors = 0;
    last_wb_cyc = -10;
    prev_fdiv = 1'b0;
    for (int a = 0; a <= MAX_AGE; a++) pipe[a].valid = 1'b0;
  end

  // initial から直接 DUT の入力を書くと Verilator 5.020 の --timing で組み合わせ回路が
  // 評価し直されないことがあるので、always の中で入れる
  always @(negedge clk) begin
    cur = gen_input(cyc);
    rst = cur.rst;
    flush = cur.flush;
    rr_ex = cur.rr;
    br_update_ff = cur.upd;
    #1;
    // 最初の数サイクルは DUT の FF が rst で揃うまで見ない
    if (cyc >= 3) check();
    advance();
    cyc++;
    if (cyc >= cycles) begin
      $display("書き込みを確かめた命令 %0d", n_wb);
      for (int i = 0; i < NOPS; i++) $display("  %-5s %0d", op_name(op_t'(i)), n_op[i]);
      $display("  違う種類（ITOF / FADD 系 / FDIV）が続けて書いたもの %0d", n_back_to_back);
      $display("  fdiv の次のサイクルに空けたもの %0d", n_fdiv_then_bubble);
      $display("  途中で kill %0d / flush %0d（段ごとに数えたもの）", n_inflight_kill, n_inflight_flush);
      if (errors == 0) $display("PASS");
      else $display("FAIL（%0d 件）", errors);
      $finish;
    end
  end

endmodule

`default_nettype wire
