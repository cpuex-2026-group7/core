`timescale 1ns / 1ps
`default_nettype none

// ex_top（EX 全体）のテストベンチ（Verilator の --binary --timing で動かす）
//
// 実行時オプション
//   +cycles=N  ランダムテストのサイクル数（既定 200000）
//   +seed=N    乱数の種（既定 1）
//
// 各 EU の中身は EU ごとのテストで見ているので、ここで確かめるのは ex_top で足したものと配線。
//   - 即値の符号拡張（extend_imm）が imm_type どおりに各 EU に渡っていること
//   - I と F1 の分岐の結果を 1 本の br_update_ff にまとめること（同じサイクルに 2 本来る場合も）
//   - その br_update_ff が全部の EU に戻って kill / ビット落としに使われること
//   - 各ポートが正しい EU に繋がっていること（wb_i_int / wb_f_float / wb_f_int / ex_lsu）
//
// FPU 担当の演算器（fmul / ftoi / itof / fadd / fsqrt / fdiv）は test/eu_2_top/models/、test/eu_3_top/models/
// の代わりを使う。値は eu_*_model_pkg の m_* で、float の計算ではない（段数は本物と同じ）。
//
// テストベンチは dispatch と IQ と RR の代わりをする
//   - 命令ごとに年齢（プログラム順の番号）を持つ。分岐（条件分岐・JALR・fb*）は issue するときに
//     空いている tag を取り、その時点で一番若い年齢を付ける
//   - brmask は「自分より古い、割り当て中の分岐の tag」。だから同じサイクルに 2 本の分岐が来たら、
//     若い方の brmask に古い方の tag が入る
//   - br_update_ff で resolve された tag は空ける。mispredict のときは、その分岐と、それより若い分岐を
//     全部空け、それより若い年齢の命令はもう出さない。flush のときは全部空けて、それまでの年齢は全部捨てる
//   - rr_ex は RR で今の br_update と flush を当てた後のもの。brmask は今の kill_mask / resolve_mask と重ねず、
//     rst と flush のサイクルには何も出さない
//   - rst は最初の 3 サイクルだけ（途中の rst は EU ごとのテストで見ている）
//   - F2 に valid な fdiv を出した次のサイクルは、F2 に fdiv 以外を出さない（IQ が止める）
//
// negedge で次のサイクルの入力を入れ、1ns 待ってから出力を見る。
//
// テストの前提にしている仕様（rr_ex がサイクル t に来たとする）
//   - imm = imm_type で拡張した imm。A は {imm[19:0], 12'b0}、B は imm[19:0] の符号拡張、
//     C / D は imm[14:0] の符号拡張
//   - 書き込みのサイクル：I / MEM / F1 は t+1、F2 は t+2（fdiv は t+3）
//   - その後の各サイクル k で、k の flush か「その時点の brmask & k の kill_mask」で消える。
//     brmask は各サイクルの resolve_mask でビットを落とす
//   - F1 は wb_f_float[0] と wb_f_int の両方に同じ valid / rd / rob_idx を出す（どちらの PRF に書くかは rf_top が
//     rd の種類で決める）。値は rd が I なら wb_f_int、そうでなければ wb_f_float[0] を見る。F2 は wb_f_float[1]
//   - 値：I は eu_0_top のテストと同じ。MEM は addr = rs1+imm、data = rs2。
//     F1 は FLI が imm、FLHI が imm[4:0] で引いた定数、FCSIGN が imm[1:0] で符号を変えたもの、
//     fb* は IEEE の比較で taken を決める。fmul / ftoi / F2 は eu_*_model_pkg の m_*
//   - br_update_ff（サイクル k+1）= k の rst か flush なら mask と mispredict は 0。そうでなければ、k に出た分岐の
//     結果（I と F1）について、mispredict なら kill_mask、当たりなら resolve_mask にその tag を立てる。
//     mispredict のうち一番古いもの（年齢で決める）の tag / taken / pc / target / rob_idx / ftq_idx を復帰用に入れる

module tb_ex_top
  import types::*;
  import isa::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import iq_types::*;
  import rr_types::*;
  import ex_types::*;
  import eu_2_model_pkg::*;
  import eu_3_model_pkg::*;
();

  localparam int MAX_ERRORS = 30;
  localparam int AGE_WINDOW = 16;  // 分岐でない命令の年齢は、一番若い年齢からこの範囲で選ぶ

  // レーン（= EU）
  localparam int L_I   = 0;
  localparam int L_MEM = 1;
  localparam int L_F1  = 2;
  localparam int L_F2  = 3;
  localparam int NLANE = 4;

  // rr_ex から書き込みまでのサイクル数
  function automatic int lane_lat(int l, logic is_fdiv);
    if (is_fdiv) return 3;
    return (l == L_F2) ? 2 : 1;
  endfunction

  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic       rst;
  logic       flush;
  rr_ex_i_t   rr_ex_i[1];
  rr_ex_mem_t rr_ex_mem[1];
  rr_ex_f_t   rr_ex_f[2];

  // always の中から unpacked 配列の要素に直接書くと、Verilator 5.020 の --timing で DUT の中の
  // それを読む組合せ回路（ex_top の extend_imm）が評価し直されないので、packed の信号から assign で入れる
  rr_ex_i_t   in_i;
  rr_ex_mem_t in_mem;
  rr_ex_f_t   in_f0;
  rr_ex_f_t   in_f1;
  assign rr_ex_i[0] = in_i;
  assign rr_ex_mem[0] = in_mem;
  assign rr_ex_f[0] = in_f0;
  assign rr_ex_f[1] = in_f1;

  ex_wb_t     wb_i_int[1];
  ex_wb_t     wb_f_float[2];
  ex_wb_t     wb_f_int;
  ex_lsu_t    ex_lsu[1];
  br_update_t br_update_ff;

  ex_top dut (
    .clk(clk),
    .rst(rst),
    .flush(flush),
    .rr_ex_i(rr_ex_i),
    .rr_ex_mem(rr_ex_mem),
    .rr_ex_f(rr_ex_f),
    .wb_i_int(wb_i_int),
    .wb_f_float(wb_f_float),
    .wb_f_int(wb_f_int),
    .ex_lsu(ex_lsu),
    .br_update_ff(br_update_ff)
  );

  // ---------------- 乱数 ----------------

  function automatic int unsigned rnd(int unsigned n);
    return $urandom_range(n - 1, 0);
  endfunction

  function automatic word_t rnd_word();
    case (rnd(8))
      0: return 32'h0000_0000;
      1: return 32'hffff_ffff;
      2: return 32'h8000_0000;
      3: return 32'h7fff_ffff;
      4: return word_t'(rnd(16));
      5: return -word_t'(rnd(16) + 1);
      default: return $urandom();
    endcase
  endfunction

  // NaN 以外の float。±0、±inf、±1 を多めに出す
  function automatic word_t rnd_float();
    word_t f;
    case (rnd(8))
      0: return 32'h0000_0000;
      1: return 32'h8000_0000;
      2: return 32'h7f80_0000;
      3: return 32'h3f80_0000;
      4: return 32'hbf80_0000;
      default: begin
        f = $urandom();
        if (f[30:23] == 8'hff) f[30:23] = 8'hfe;
        return f;
      end
    endcase
  endfunction

  function automatic word_t rnd_float_near(word_t a);
    case (rnd(4))
      0: return a;
      1: return {~a[31], a[30:0]};
      default: return rnd_float();
    endcase
  endfunction

  function automatic pc_t rnd_pc();
    case (rnd(6))
      0: return 16'h0000;
      1: return 16'hffff;
      default: return pc_t'($urandom());
    endcase
  endfunction

  // imm の生の値。上の方のビットは使われない形式でもでたらめに入れておく
  function automatic imm_raw_t rnd_imm_raw();
    imm_raw_t r;
    r = imm_raw_t'($urandom());
    case (rnd(6))
      0: r[14:0] = 15'h0000;
      1: r[14:0] = 15'h7fff;
      2: r[14:0] = 15'h4000;
      3: r[14:0] = 15'(rnd(64)) - 15'd32;
      default: ;
    endcase
    return r;
  endfunction

  function automatic preg_t rnd_preg(preg_type_t typ);
    return preg_t'{typ: typ, idx: preg_idx_t'(rnd(64))};
  endfunction

  // ---------------- 命令の種類 ----------------

  // テストの中だけで使う番号
  typedef enum int {
    OP_BEQ, OP_BNE, OP_BLT, OP_BGE, OP_JAL, OP_JALR, OP_ADD, OP_ADDI, OP_SUB, OP_SRA,
    OP_FBEQ, OP_FBNE, OP_FBLT, OP_FBGE, OP_FLI, OP_FLHI, OP_FCSIGN, OP_FMUL, OP_FTOI,
    OP_ITOF, OP_FADD, OP_FSUB, OP_FSQRT,
    OP_FDIV,
    OP_LOAD, OP_STORE
  } op_t;

  // 命令の [28:25]（ISA の命令表から）
  function automatic fu_op_t op_fu_op(op_t op);
    case (op)
      OP_BEQ:    return 4'b1100;
      OP_BNE:    return 4'b1101;
      OP_BLT:    return 4'b1110;
      OP_BGE:    return 4'b1111;
      OP_JAL:    return 4'b0100;
      OP_JALR:   return 4'b1000;
      OP_ADDI:   return 4'b1001;
      OP_SRA:    return 4'b1011;
      OP_ADD:    return 4'b1100;
      OP_SUB:    return 4'b1101;
      OP_FBEQ:   return 4'b1100;
      OP_FBNE:   return 4'b1101;
      OP_FBLT:   return 4'b1110;
      OP_FBGE:   return 4'b1111;
      OP_FLI:    return 4'b0000;
      OP_FLHI:   return 4'b0100;
      OP_FCSIGN: return 4'b1001;
      OP_FMUL:   return 4'b1110;
      OP_FTOI:   return 4'b1000;
      OP_ITOF:   return 4'b1000;
      OP_FSQRT:  return 4'b1010;
      OP_FADD:   return 4'b1100;
      OP_FSUB:   return 4'b1101;
      OP_FDIV:   return 4'b1111;
      OP_LOAD:   return 4'b1010;
      default:   return 4'b1100;  // STORE
    endcase
  endfunction

  function automatic dest_fu_t op_dest_fu(op_t op);
    case (op)
      OP_ADD, OP_ADDI, OP_SUB, OP_SRA: return FU_IARITH;
      OP_FBEQ, OP_FBNE, OP_FBLT, OP_FBGE: return FU_FBR;
      OP_FLI, OP_FLHI, OP_FCSIGN, OP_FMUL: return FU_FSHORT;
      OP_FTOI: return FU_FTOI;
      OP_ITOF: return FU_ITOF;
      OP_FADD, OP_FSUB, OP_FSQRT: return FU_FADD;
      OP_FDIV: return FU_FDIV;
      OP_LOAD, OP_STORE: return FU_MEM;
      default: return FU_IBR;
    endcase
  endfunction

  function automatic logic op_is_br(op_t op);
    return op inside {OP_BEQ, OP_BNE, OP_BLT, OP_BGE, OP_JALR, OP_FBEQ, OP_FBNE, OP_FBLT, OP_FBGE};
  endfunction

  // ---------------- 参照モデル（DUT とは別の書き方で計算する） ----------------

  function automatic word_t ref_ext(imm_t typ, imm_raw_t raw);
    int v;
    case (typ)
      IMM_A: return word_t'(raw) * 32'd4096;
      IMM_B: begin
        v = int'(raw);
        if (raw[19]) v -= (1 << 20);
        return word_t'(v);
      end
      default: begin
        v = int'(raw[14:0]);
        if (raw[14]) v -= (1 << 15);
        return word_t'(v);
      end
    endcase
  endfunction

  function automatic word_t ref_sra(word_t x, logic [5:0] sh);
    word_t r;
    int    s;
    s = sh[5] ? int'(sh) - 64 : int'(sh);
    for (int i = 0; i < 32; i++) begin
      if (s >= 0) r[i] = (i + s > 31) ? x[31] : x[i+s];
      else r[i] = (i + s < 0) ? 1'b0 : x[i+s];
    end
    return r;
  endfunction

  function automatic logic is_zero(word_t a);
    return a[30:0] == 31'd0;
  endfunction

  function automatic logic ref_feq(word_t a, word_t b);
    if (is_zero(a) && is_zero(b)) return 1'b1;
    return a == b;
  endfunction

  function automatic logic ref_flt(word_t a, word_t b);
    if (is_zero(a) && is_zero(b)) return 1'b0;
    if (a[31] != b[31]) return a[31];
    if (!a[31]) return a[30:0] < b[30:0];
    return a[30:0] > b[30:0];
  endfunction

  function automatic logic ref_taken(op_t op, word_t a, word_t b);
    case (op)
      OP_BEQ:  return a == b;
      OP_BNE:  return a != b;
      OP_BLT:  return $signed(a) < $signed(b);
      OP_BGE:  return $signed(a) >= $signed(b);
      OP_FBEQ: return ref_feq(a, b);
      OP_FBNE: return !ref_feq(a, b);
      OP_FBLT: return ref_flt(a, b);
      OP_FBGE: return !ref_flt(a, b);
      default: return 1'b1;  // JAL / JALR
    endcase
  endfunction

  // real（倍精度）を binary32 に最近接偶数丸めで直す。正規化数の範囲だけ考える
  function automatic word_t to_f32(real v);
    logic [63:0] d;
    logic [7:0]  e;
    logic [28:0] rest;
    logic        up;
    d = $realtobits(v);
    e = 8'(int'(d[62:52]) - 1023 + 127);
    rest = d[28:0];
    up = rest > 29'h1000_0000 || (rest == 29'h1000_0000 && d[29]);
    return {d[63], e, d[51:29]} + 32'(up);
  endfunction

  function automatic word_t ref_flhi(logic [4:0] ind);
    case (ind)
      5'd0: return to_f32(-0.2);
      5'd1: return to_f32(-0.1);
      5'd2: return to_f32(1.0e-4);
      5'd3: return to_f32(0.01);
      5'd4: return to_f32(0.017453293);
      5'd5: return to_f32(0.05);
      5'd6: return to_f32(0.1);
      5'd7: return to_f32(0.15);
      5'd8: return to_f32(0.2);
      5'd9: return to_f32(0.3);
      5'd10: return to_f32(0.9);
      5'd11: return to_f32(3.1415927);
      5'd12: return to_f32(1.0e8);
      5'd13: return to_f32(1.0e9);
      default: return 32'h0;
    endcase
  endfunction

  function automatic word_t ref_value(op_t op, word_t a, word_t b, word_t im, pc_t pc);
    case (op)
      OP_ADD:    return a + b;
      OP_ADDI:   return a + im;
      OP_SUB:    return a - b;
      OP_SRA:    return ref_sra(a, im[5:0]);
      OP_JAL,
      OP_JALR:   return 32'(pc_t'(pc + 16'd1));
      OP_FLI:    return im;
      OP_FLHI:   return ref_flhi(im[4:0]);
      OP_FCSIGN: begin
        case (im[1:0])
          2'b00:   return a;
          2'b01:   return {~a[31], a[30:0]};
          2'b10:   return {1'b0, a[30:0]};
          default: return {1'b1, a[30:0]};
        endcase
      end
      OP_FMUL:   return m_fmul(a, b);
      OP_FTOI:   return m_ftoi(a);
      OP_ITOF:   return m_itof(a);
      OP_FADD:   return m_fadd(a, b, 1'b0);
      OP_FSUB:   return m_fadd(a, b, 1'b1);
      OP_FSQRT:  return m_fsqrt(a);
      OP_FDIV:   return m_fdiv(a, b);
      default:   return '0;
    endcase
  endfunction

  // ---------------- 命令のモデル ----------------

  typedef struct packed {
    int         lane;
    int         t_in;      // rr_ex に出したサイクル
    int         t_wb;      // 書き込むサイクル
    int         age;
    op_t        op;
    brmask_t    brmask;
    preg_t      rd;
    rob_idx_t   rob_idx;
    word_t      value;
    // 分岐
    logic       is_br;
    br_tag_t    tag;
    logic       taken;
    pc_t        pc;
    pc_t        target;
    logic       mispredict;
    ftq_idx_t   ftq_idx;
    // MEM
    logic [1:0] part;
    logic       is_store;
    addr_t      addr;
    word_t      data;
    ldq_idx_t   ldq_idx;
    stq_idx_t   stq_idx;
  } ent_t;

  ent_t q[$];

  // 分岐の tag の割り当て
  logic alloc[MAX_BR];
  int   tag_age[MAX_BR];
  int   newest_age;
  // もう出さない年齢の範囲 (dead_lo, dead_hi]
  int   dead_lo[$];
  int   dead_hi[$];

  function automatic logic is_dead_age(int a);
    foreach (dead_lo[i]) if (a > dead_lo[i] && a <= dead_hi[i]) return 1'b1;
    return 1'b0;
  endfunction

  function automatic brmask_t mask_older(int a);
    brmask_t m;
    m = '0;
    for (int i = 0; i < MAX_BR; i++) if (alloc[i] && tag_age[i] < a) m[i] = 1'b1;
    return m;
  endfunction

  // 分岐でない命令の年齢
  function automatic int pick_age();
    int a;
    for (int n = 0; n < 8; n++) begin
      a = newest_age - int'(rnd(AGE_WINDOW + 1));
      if (a >= 0 && !is_dead_age(a)) return a;
    end
    newest_age++;
    return newest_age;
  endfunction

  // 空いている tag を取る。無ければ -1
  function automatic int alloc_tag();
    int free[$];
    free.delete();
    for (int i = 0; i < MAX_BR; i++) if (!alloc[i]) free.push_back(i);
    if (free.size() == 0) return -1;
    return free[rnd(free.size())];
  endfunction

  // ---------------- 実行と照合 ----------------

  int unsigned cycles;
  int unsigned seed;
  int          cyc;
  int          errors;

  br_update_t  exp_upd;        // 今のサイクルの br_update_ff の期待値

  // 何を確かめたかの数
  int n_wb[NLANE];
  int n_f1_int;              // F1 の I 側の書き込み
  int n_killed[NLANE];
  int n_op[OP_STORE+1];
  int n_imm[4];
  int n_br[2];               // I / F1 の分岐の結果
  int n_mis[2];
  int n_two_br;              // 同じサイクルに 2 本
  int n_two_mis;             // 同じサイクルに 2 本とも mispredict
  int n_oldest_f1;           // 2 本の mispredict で F1 の方が古かった
  int n_flush;
  int n_fdiv_bubble;         // fdiv の次のサイクルに F2 を空けた
  logic prev_f2_fdiv;        // 前のサイクルに F2 に valid な fdiv を出した

  task automatic fail(string msg);
    errors++;
    if (errors <= MAX_ERRORS) $display("[cycle %0d] NG: %s", cyc, msg);
  endtask

  function automatic string ent_str(ent_t e);
    return $sformatf("lane %0d t_in=%0d age=%0d %s rd=%h rob=%h", e.lane, e.t_in, e.age, e.op.name(), e.rd,
                     e.rob_idx);
  endfunction

  // br_update_ff で tag の割り当てを直す
  task automatic apply_upd_to_table(br_update_t u);
    int a;
    if (u.mispredict) begin
      if (!alloc[u.tag]) begin
        fail($sformatf("br_update の mispredict の tag %0d が割り当てられていない", u.tag));
      end else begin
        a = tag_age[u.tag];
        for (int i = 0; i < MAX_BR; i++) if (alloc[i] && tag_age[i] >= a) alloc[i] = 1'b0;
        dead_lo.push_back(a);
        dead_hi.push_back(newest_age);
      end
    end
    for (int i = 0; i < MAX_BR; i++) if (u.resolve_mask[i] || u.kill_mask[i]) alloc[i] = 1'b0;
  endtask

  task automatic check_upd();
    if (br_update_ff.resolve_mask !== exp_upd.resolve_mask || br_update_ff.kill_mask !== exp_upd.kill_mask
        || br_update_ff.mispredict !== exp_upd.mispredict) begin
      fail($sformatf("br_update_ff resolve=%b kill=%b mispredict=%b 期待 resolve=%b kill=%b mispredict=%b",
                     br_update_ff.resolve_mask, br_update_ff.kill_mask, br_update_ff.mispredict,
                     exp_upd.resolve_mask, exp_upd.kill_mask, exp_upd.mispredict));
      return;
    end
    if (!exp_upd.mispredict) return;
    if (br_update_ff.tag !== exp_upd.tag || br_update_ff.taken !== exp_upd.taken || br_update_ff.pc !== exp_upd.pc
        || br_update_ff.target !== exp_upd.target || br_update_ff.rob_idx !== exp_upd.rob_idx
        || br_update_ff.ftq_idx !== exp_upd.ftq_idx)
      fail($sformatf("br_update_ff 復帰用 tag=%0d taken=%b pc=%h target=%h rob=%h ftq=%0d 期待 %0d %b %h %h %h %0d",
                     br_update_ff.tag, br_update_ff.taken, br_update_ff.pc, br_update_ff.target, br_update_ff.rob_idx,
                     br_update_ff.ftq_idx, exp_upd.tag, exp_upd.taken, exp_upd.pc, exp_upd.target, exp_upd.rob_idx,
                     exp_upd.ftq_idx));
  endtask

  // 年齢を付けて、brmask を割り当ての表から作る。分岐の tag が取れなければ 0
  function automatic logic set_age(ref ent_t e, input logic want_br);
    int tg;
    if (want_br) begin
      tg = alloc_tag();
      if (tg < 0) return 1'b0;
      newest_age++;
      e.age = newest_age;
      e.brmask = mask_older(e.age);
      e.tag = br_tag_t'(tg);
      alloc[tg] = 1'b1;
      tag_age[tg] = e.age;
      e.is_br = 1'b1;
    end else begin
      e.age = pick_age();
      e.brmask = mask_older(e.age);
      e.tag = br_tag_t'(rnd(MAX_BR));
      e.is_br = 1'b0;
    end
    return 1'b1;
  endfunction

  localparam int NI = 10;
  op_t i_ops[NI] = '{OP_BEQ, OP_BNE, OP_BLT, OP_BGE, OP_JAL, OP_JALR, OP_ADD, OP_ADDI, OP_SUB, OP_SRA};
  localparam int NF1 = 9;
  op_t f1_ops[NF1] = '{OP_FBEQ, OP_FBNE, OP_FBLT, OP_FBGE, OP_FLI, OP_FLHI, OP_FCSIGN, OP_FMUL, OP_FTOI};
  localparam int NF2 = 4;
  op_t f2_ops[NF2] = '{OP_ITOF, OP_FADD, OP_FSUB, OP_FSQRT};

  // 分岐の結果の部分を埋める
  task automatic fill_br(ref ent_t e, input word_t a, input word_t b, input word_t im, input pc_t pc,
                         output pc_t predict_pc);
    e.taken = ref_taken(e.op, a, b);
    if (!e.taken) e.target = pc + 16'd1;
    else if (e.op == OP_JALR) e.target = pc_t'(a + im);
    else e.target = pc_t'(32'(pc) + im);
    predict_pc = (rnd(2) == 0) ? e.target : rnd_pc();
    e.mispredict = e.target != predict_pc;
  endtask

  // I の命令を作る。valid でなければ 0
  task automatic gen_i(output rr_ex_i_t r, output ent_t e, output logic v);
    op_t   op;
    word_t im;
    r = '0;
    e = '0;
    v = rnd(4) != 0;
    if (!v) return;
    op = i_ops[rnd(NI)];
    if (!set_age(e, op_is_br(op))) begin
      op = OP_ADD;
      void'(set_age(e, 1'b0));
    end
    r.common.valid = 1'b1;
    r.common.rs1_val = rnd_word();
    r.common.rs2_val = (rnd(4) == 0) ? r.common.rs1_val : rnd_word();
    r.common.rs1 = rnd_preg(PREG_TYPE_INT);
    r.common.rs2 = rnd_preg(PREG_TYPE_INT);
    r.common.dest_fu = op_dest_fu(op);
    r.common.brmask = e.brmask;
    if (op inside {OP_BEQ, OP_BNE, OP_BLT, OP_BGE} || (op inside {OP_JAL, OP_JALR} && rnd(4) == 0))
      r.common.rd = preg_t'{typ: PREG_TYPE_NONE, idx: '0};
    else r.common.rd = rnd_preg(PREG_TYPE_INT);
    r.payload.fu_op = op_fu_op(op);
    case (op)
      OP_JAL: r.payload.imm_type = IMM_B;
      OP_JALR, OP_SRA: r.payload.imm_type = IMM_C;
      OP_ADDI: r.payload.imm_type = imm_t'(rnd(4));  // 拡張を全部の形式で見る
      default: r.payload.imm_type = IMM_D;
    endcase
    r.payload.imm = rnd_imm_raw();
    r.payload.pc = rnd_pc();
    r.payload.ftq_idx = ftq_idx_t'($urandom());
    r.payload.rob_idx = rob_idx_t'($urandom());
    r.payload.br_tag = e.tag;
    im = ref_ext(r.payload.imm_type, r.payload.imm);

    e.lane = L_I;
    e.op = op;
    e.rd = r.common.rd;
    e.rob_idx = r.payload.rob_idx;
    e.pc = r.payload.pc;
    e.ftq_idx = r.payload.ftq_idx;
    e.value = ref_value(op, r.common.rs1_val, r.common.rs2_val, im, r.payload.pc);
    fill_br(e, r.common.rs1_val, r.common.rs2_val, im, r.payload.pc, r.payload.predict_pc);
    if (op == OP_ADDI) n_imm[r.payload.imm_type]++;
  endtask

  task automatic gen_mem(output rr_ex_mem_t r, output ent_t e, output logic v);
    word_t im;
    r = '0;
    e = '0;
    v = rnd(3) != 0;
    if (!v) return;
    void'(set_age(e, 1'b0));
    r.common.valid = 1'b1;
    r.common.rs1_val = rnd_word();
    r.common.rs2_val = rnd_word();
    r.common.dest_fu = FU_MEM;
    r.common.brmask = e.brmask;
    r.payload.is_store = rnd(2) == 0;
    r.common.rd = r.payload.is_store ? preg_t'{typ: PREG_TYPE_NONE, idx: '0} : rnd_preg(preg_type_t'(rnd(2)));
    r.payload.imm_type = imm_t'(rnd(4));
    r.payload.imm = rnd_imm_raw();
    r.payload.rob_idx = rob_idx_t'($urandom());
    r.payload.ldq_idx = ldq_idx_t'(rnd(LDQ_SIZE));
    r.payload.stq_idx = stq_idx_t'(rnd(STQ_SIZE));
    r.issue_part = r.payload.is_store ? 2'(rnd(3) + 1) : 2'b01;
    im = ref_ext(r.payload.imm_type, r.payload.imm);

    e.lane = L_MEM;
    e.op = r.payload.is_store ? OP_STORE : OP_LOAD;
    e.part = r.issue_part;
    e.is_store = r.payload.is_store;
    e.addr = r.common.rs1_val + im;
    e.data = r.common.rs2_val;
    e.ldq_idx = r.payload.ldq_idx;
    e.stq_idx = r.payload.stq_idx;
    n_imm[r.payload.imm_type]++;
  endtask

  task automatic gen_f1(output rr_ex_f_t r, output ent_t e, output logic v);
    op_t   op;
    word_t im;
    r = '0;
    e = '0;
    v = rnd(4) != 0;
    if (!v) return;
    op = f1_ops[rnd(NF1)];
    if (!set_age(e, op_is_br(op))) begin
      op = OP_FLI;
      void'(set_age(e, 1'b0));
    end
    r.common.valid = 1'b1;
    r.common.rs1_val = rnd_float();
    r.common.rs2_val = rnd_float_near(r.common.rs1_val);
    r.common.rs1 = rnd_preg(PREG_TYPE_FLOAT);
    r.common.rs2 = rnd_preg(PREG_TYPE_FLOAT);
    r.common.dest_fu = op_dest_fu(op);
    r.common.brmask = e.brmask;
    if (op_is_br(op) || rnd(8) == 0) r.common.rd = preg_t'{typ: PREG_TYPE_NONE, idx: '0};
    else r.common.rd = rnd_preg((op == OP_FTOI) ? PREG_TYPE_INT : PREG_TYPE_FLOAT);
    r.payload.fu_op = op_fu_op(op);
    case (op)
      OP_FLI: r.payload.imm_type = IMM_A;
      OP_FLHI: r.payload.imm_type = IMM_B;
      OP_FCSIGN, OP_FTOI: r.payload.imm_type = IMM_C;
      default: r.payload.imm_type = IMM_D;
    endcase
    r.payload.imm = rnd_imm_raw();
    if (op == OP_FLHI && rnd(4) != 0) r.payload.imm[4:0] = 5'(rnd(14));  // 表の中を多めに
    r.payload.pc = rnd_pc();
    r.payload.ftq_idx = ftq_idx_t'($urandom());
    r.payload.rob_idx = rob_idx_t'($urandom());
    r.payload.br_tag = e.tag;
    im = ref_ext(r.payload.imm_type, r.payload.imm);

    e.lane = L_F1;
    e.op = op;
    e.rd = r.common.rd;
    e.rob_idx = r.payload.rob_idx;
    e.pc = r.payload.pc;
    e.ftq_idx = r.payload.ftq_idx;
    e.value = ref_value(op, r.common.rs1_val, r.common.rs2_val, im, r.payload.pc);
    fill_br(e, r.common.rs1_val, r.common.rs2_val, im, r.payload.pc, r.payload.predict_pc);
  endtask

  // F2（fdiv も）
  task automatic gen_flong(input int lane, output rr_ex_f_t r, output ent_t e, output logic v);
    op_t op;
    r = '0;
    e = '0;
    v = rnd(3) != 0;
    if (!v) return;
    op = (rnd(3) == 0) ? OP_FDIV : f2_ops[rnd(NF2)];
    if (prev_f2_fdiv && op != OP_FDIV) begin
      n_fdiv_bubble++;
      v = 1'b0;
      return;
    end
    void'(set_age(e, 1'b0));
    r.common.valid = 1'b1;
    r.common.rs1_val = rnd_word();
    r.common.rs2_val = rnd_word();
    r.common.rs1 = rnd_preg((op == OP_ITOF) ? PREG_TYPE_INT : PREG_TYPE_FLOAT);
    r.common.rs2 = rnd_preg(PREG_TYPE_FLOAT);
    r.common.brmask = e.brmask;
    r.common.dest_fu = op_dest_fu(op);
    r.common.rd = (rnd(8) == 0) ? preg_t'{typ: PREG_TYPE_NONE, idx: '0} : rnd_preg(PREG_TYPE_FLOAT);
    r.payload.fu_op = op_fu_op(op);
    r.payload.imm_type = IMM_C;
    r.payload.imm = rnd_imm_raw();
    r.payload.pc = rnd_pc();
    r.payload.predict_pc = rnd_pc();
    r.payload.ftq_idx = ftq_idx_t'($urandom());
    r.payload.br_tag = e.tag;
    r.payload.rob_idx = rob_idx_t'($urandom());

    e.lane = lane;
    e.op = op;
    e.rd = r.common.rd;
    e.rob_idx = r.payload.rob_idx;
    e.value = ref_value(op, r.common.rs1_val, r.common.rs2_val, '0, '0);
  endtask

  // chk_val が 0 なら値は見ない（F1 の使わない方の出口）
  task automatic check_wb(string name, ex_wb_t got, logic hit, ent_t e, logic chk_val);
    if (got.valid !== hit) begin
      if (hit) fail($sformatf("%s.valid=0 期待 1（%s）", name, ent_str(e)));
      else fail($sformatf("%s.valid=1 期待 0（rd=%h rob=%h）", name, got.rd, got.rob_idx));
      return;
    end
    if (!hit) return;
    if (got.rd !== e.rd) fail($sformatf("%s.rd=%h 期待 %h（%s）", name, got.rd, e.rd, ent_str(e)));
    if (got.rob_idx !== e.rob_idx)
      fail($sformatf("%s.rob_idx=%h 期待 %h（%s）", name, got.rob_idx, e.rob_idx, ent_str(e)));
    if (chk_val && e.rd.typ != PREG_TYPE_NONE && got.value !== e.value)
      fail($sformatf("%s.value=%h 期待 %h（%s）", name, got.value, e.value, ent_str(e)));
  endtask

  // サイクル k の出力を見て、次のサイクルの br_update_ff の期待値を作る
  task automatic check_cycle(int k, logic rst_k, logic flush_k);
    ent_t       e;
    logic       hit[NLANE];
    ent_t       w[NLANE];
    logic       f1_int;
    ent_t       brs[$];
    br_update_t nu;
    int         oldest;

    // タスクのローカル変数が呼ぶたびに初期化されないことがある（Verilator 5.020）ので、全部ここで入れる
    brs.delete();
    e = '0;
    for (int l = 0; l < NLANE; l++) begin
      hit[l] = 1'b0;
      w[l] = '0;
    end

    // このサイクルの kill / flush とビット落とし
    for (int i = q.size() - 1; i >= 0; i--) begin
      if (flush_k || |(q[i].brmask & exp_upd.kill_mask)) begin
        n_killed[q[i].lane]++;
        q.delete(i);
      end else begin
        q[i].brmask &= ~exp_upd.resolve_mask;
      end
    end

    // 書き込み
    for (int i = q.size() - 1; i >= 0; i--) begin
      if (q[i].t_wb != k) begin
        if (q[i].t_wb < k) fail($sformatf("書き込まれないまま残っている（テストの誤り）：%s", ent_str(q[i])));
        continue;
      end
      if (hit[q[i].lane]) fail($sformatf("同じサイクルに 2 つ書き込む（テストの誤り）：%s", ent_str(q[i])));
      hit[q[i].lane] = 1'b1;
      w[q[i].lane] = q[i];
      q.delete(i);
    end

    for (int l = 0; l < NLANE; l++) begin
      if (hit[l]) begin
        n_wb[l]++;
        n_op[w[l].op]++;
      end
    end

    f1_int = w[L_F1].rd.typ == PREG_TYPE_INT;
    if (hit[L_F1] && f1_int) n_f1_int++;
    check_wb("wb_i_int[0]", wb_i_int[0], hit[L_I], w[L_I], 1'b1);
    check_wb("wb_f_float[0]", wb_f_float[0], hit[L_F1], w[L_F1], !f1_int);
    check_wb("wb_f_int", wb_f_int, hit[L_F1], w[L_F1], f1_int);
    check_wb("wb_f_float[1]", wb_f_float[1], hit[L_F2], w[L_F2], 1'b1);

    // MEM
    e = w[L_MEM];
    if (ex_lsu[0].addr_valid !== (hit[L_MEM] && e.part[0]) || ex_lsu[0].data_valid !== (hit[L_MEM] && e.part[1])) begin
      fail($sformatf("ex_lsu addr_valid=%b data_valid=%b 期待 %b %b", ex_lsu[0].addr_valid, ex_lsu[0].data_valid,
                     hit[L_MEM] && e.part[0], hit[L_MEM] && e.part[1]));
    end else if (hit[L_MEM]) begin
      if (e.part[0] && ex_lsu[0].addr !== e.addr) fail($sformatf("ex_lsu.addr=%h 期待 %h", ex_lsu[0].addr, e.addr));
      if (e.part[1] && ex_lsu[0].data !== e.data) fail($sformatf("ex_lsu.data=%h 期待 %h", ex_lsu[0].data, e.data));
      if (ex_lsu[0].is_store !== e.is_store || ex_lsu[0].ldq_idx !== e.ldq_idx || ex_lsu[0].stq_idx !== e.stq_idx)
        fail($sformatf("ex_lsu is_store=%b ldq=%0d stq=%0d 期待 %b %0d %0d", ex_lsu[0].is_store, ex_lsu[0].ldq_idx,
                       ex_lsu[0].stq_idx, e.is_store, e.ldq_idx, e.stq_idx));
    end

    // 次のサイクルの br_update_ff
    if (hit[L_I] && w[L_I].is_br) begin
      brs.push_back(w[L_I]);
      n_br[0]++;
    end
    if (hit[L_F1] && w[L_F1].is_br) begin
      brs.push_back(w[L_F1]);
      n_br[1]++;
    end
    if (brs.size() == 2) n_two_br++;
    nu = '0;
    oldest = -1;
    foreach (brs[i]) begin
      if (brs[i].mispredict) begin
        nu.kill_mask[brs[i].tag] = 1'b1;
        n_mis[brs[i].lane == L_F1]++;
        if (oldest < 0 || brs[i].age < brs[oldest].age) oldest = i;
      end else begin
        nu.resolve_mask[brs[i].tag] = 1'b1;
      end
    end
    if (brs.size() == 2 && brs[0].mispredict && brs[1].mispredict) begin
      n_two_mis++;
      if (brs[oldest].lane == L_F1) n_oldest_f1++;
    end
    if (oldest >= 0) begin
      nu.mispredict = 1'b1;
      nu.tag = brs[oldest].tag;
      nu.taken = brs[oldest].taken;
      nu.pc = brs[oldest].pc;
      nu.target = brs[oldest].target;
      nu.rob_idx = brs[oldest].rob_idx;
      nu.ftq_idx = brs[oldest].ftq_idx;
    end
    exp_upd = (rst_k || flush_k) ? br_update_t'('0) : nu;
  endtask

  initial begin
    if (!$value$plusargs("cycles=%d", cycles)) cycles = 200000;
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    void'($urandom(seed));
    $display("ex_top: seed=%0d cycles=%0d", seed, cycles);
    rst = 1'b1;
    flush = 1'b0;
    in_i = '0;
    in_mem = '0;
    in_f0 = '0;
    in_f1 = '0;
    cyc = 0;
    errors = 0;
    exp_upd = '0;
    newest_age = 0;
    prev_f2_fdiv = 1'b0;
    for (int i = 0; i < MAX_BR; i++) alloc[i] = 1'b0;
  end

  // initial から直接 DUT の入力を書くと Verilator 5.020 の --timing で組み合わせ回路が
  // 評価し直されないことがあるので、always の中で入れる
  always @(negedge clk) begin
    logic       r_k;
    logic       f_k;
    rr_ex_i_t   ri;
    rr_ex_mem_t rm;
    rr_ex_f_t   rf[2];
    ent_t       e[NLANE];
    logic       v[NLANE];
    logic       i_first;

    // 今のサイクルの br_update_ff
    if (cyc > 0) check_upd();
    apply_upd_to_table(exp_upd);

    // 入力を作る（rst / flush のサイクルは RR で消えるので何も出さない）
    r_k = cyc < 3;
    f_k = !r_k && rnd(60) == 0;
    for (int l = 0; l < NLANE; l++) v[l] = 1'b0;
    ri = '0;
    rm = '0;
    for (int i = 0; i < 2; i++) rf[i] = '0;
    if (!r_k && !f_k) begin
      // 同じサイクルの 2 本の分岐のどちらが古いかを入れ替える
      i_first = rnd(2) == 0;
      if (i_first) begin
        gen_i(ri, e[L_I], v[L_I]);
        gen_f1(rf[0], e[L_F1], v[L_F1]);
      end else begin
        gen_f1(rf[0], e[L_F1], v[L_F1]);
        gen_i(ri, e[L_I], v[L_I]);
      end
      gen_mem(rm, e[L_MEM], v[L_MEM]);
      gen_flong(L_F2, rf[1], e[L_F2], v[L_F2]);
    end
    prev_f2_fdiv = !r_k && !f_k && v[L_F2] && e[L_F2].op == OP_FDIV;
    rst = r_k;
    flush = f_k;
    in_i = ri;
    in_mem = rm;
    in_f0 = rf[0];
    in_f1 = rf[1];
    #1;

    check_cycle(cyc, r_k, f_k);

    // flush なら分岐の割り当てを全部空けて、それまでの年齢を捨てる
    if (r_k || f_k) begin
      for (int i = 0; i < MAX_BR; i++) alloc[i] = 1'b0;
      dead_lo.push_back(-1);
      dead_hi.push_back(newest_age);
      if (f_k) n_flush++;
    end
    // 古い dead の範囲を捨てる
    for (int i = dead_lo.size() - 1; i >= 0; i--) begin
      if (dead_hi[i] < newest_age - AGE_WINDOW - 1) begin
        dead_lo.delete(i);
        dead_hi.delete(i);
      end
    end

    // 今のサイクルに入れた命令を覚える
    for (int l = 0; l < NLANE; l++) begin
      if (!v[l]) continue;
      e[l].t_in = cyc;
      e[l].t_wb = cyc + lane_lat(l, e[l].op == OP_FDIV);
      q.push_back(e[l]);
    end

    cyc++;
    if (cyc >= cycles) begin
      $display("書き込み I %0d / MEM %0d / F1 %0d（I 側 %0d）/ F2 %0d（うち fdiv %0d）", n_wb[L_I], n_wb[L_MEM],
               n_wb[L_F1], n_f1_int, n_wb[L_F2], n_op[OP_FDIV]);
      $display("途中で kill / flush I %0d / MEM %0d / F1 %0d / F2 %0d（flush %0d 回）", n_killed[L_I],
               n_killed[L_MEM], n_killed[L_F1], n_killed[L_F2], n_flush);
      $display("fdiv の次のサイクルに F2 を空けた %0d", n_fdiv_bubble);
      for (int i = 0; i <= OP_STORE; i++) begin
        op_t o;
        o = op_t'(i);
        $write("%s %0d%s", o.name(), n_op[i], (i % 8 == 7) ? "\n" : " / ");
      end
      $display("");
      $display("即値の形式（ADDI と MEM） A %0d / B %0d / C %0d / D %0d", n_imm[IMM_A], n_imm[IMM_B], n_imm[IMM_C],
               n_imm[IMM_D]);
      $display("分岐の結果 I %0d（mispredict %0d）/ F1 %0d（mispredict %0d）", n_br[0], n_mis[0], n_br[1], n_mis[1]);
      $display("  同じサイクルに 2 本 %0d、2 本とも mispredict %0d（F1 の方が古い %0d）", n_two_br, n_two_mis,
               n_oldest_f1);
      if (errors == 0) $display("PASS");
      else $display("FAIL（%0d 件）", errors);
      $finish;
    end
  end

endmodule

`default_nettype wire
