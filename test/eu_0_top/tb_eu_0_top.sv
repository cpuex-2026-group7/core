`timescale 1ns / 1ps
`default_nettype none

// eu_0_top（ALU の EU）のテストベンチ（Verilator の --binary --timing で動かす）
//
// 実行時オプション
//   +cycles=N  ランダムテストのサイクル数（既定 200000）
//   +seed=N    乱数の種（既定 1）
//
// negedge で次のサイクルの入力（rr_ex / imm / br_update_ff / flush / rst）を入れ、1ns 待ってから出力を見る。
// このとき出力は「1 サイクル前の入力」の結果に「今の br_update_ff / flush」を当てたものになっているはず。
//
// テストの前提にしている仕様
//   - レイテンシは 1。入力の次のサイクルに to_wb_int / br_result が組み合わせで出る
//   - valid = 前のサイクルの rr_ex.valid && !前の rst && !今の flush
//             && 前の brmask が今の kill_mask に当たらない
//   - rr_ex は RR で今の br_update と flush を当てた後のものなので、brmask は今の kill_mask / resolve_mask と
//     重ねず、flush のサイクルの rr_ex.valid は 0
//   - fu_op は命令の [28:25]。dest_fu は分岐・JAL・JALR が FU_IBR、ADD / ADDI / SUB / SRA が FU_IARITH
//     （BEQ と ADD、BNE と SUB は fu_op が同じで dest_fu で分かれる）
//   - to_wb_int.rd / rob_idx は前の rr_ex のもの。value は uop ごと（条件分岐は rd が NONE なので見ない）
//       ADD: rs1+rs2、ADDI: rs1+imm、SUB: rs1-rs2、JAL / JALR: pc+1（16bit で計算してゼロ拡張）
//       SRA: imm[5:0] を符号付きで見て、0 以上なら算術右シフト、負なら左シフト（-32 は 0）
//   - br_result.valid = valid && (条件分岐か JALR)。JAL は出さない
//       taken：BEQ / BNE / BLT / BGE は符号付き比較、JALR は 1
//       target：飛ぶなら JALR は rs1+imm、条件分岐は pc+imm（下位 16bit）、飛ばないなら pc+1
//       mispredict = target != 前の predict_pc
//       brmask = 前の brmask から今の resolve_mask のビットを落としたもの
//       tag / pc / rob_idx / ftq_idx は前の rr_ex のもの

module tb_eu_0_top
  import types::*;
  import isa::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import iq_types::*;
  import rr_types::*;
  import ex_types::*;
();

  localparam int MAX_ERRORS = 30;

  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic       rst;
  logic       flush;
  rr_ex_i_t   rr_ex;
  word_t      imm;
  br_update_t br_update_ff;
  ex_wb_t     to_wb_int;
  br_result_t br_result;

  eu_0_top dut (
    .clk(clk),
    .rst(rst),
    .flush(flush),
    .rr_ex(rr_ex),
    .imm(imm),
    .br_update_ff(br_update_ff),
    .to_wb_int(to_wb_int),
    .br_result(br_result)
  );

  // ---------------- 乱数 ----------------

  function automatic int unsigned rnd(int unsigned n);
    return $urandom_range(n - 1, 0);
  endfunction

  // 境界の値を多めに出す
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

  function automatic pc_t rnd_pc();
    case (rnd(6))
      0: return 16'h0000;
      1: return 16'hffff;
      2: return 16'h7fff;
      default: return pc_t'($urandom());
    endcase
  endfunction

  // シフト量の下位 6bit（-32, -1, 0, 31 などを多めに）
  function automatic logic [5:0] rnd_shift();
    case (rnd(8))
      0: return 6'b100000;  // -32
      1: return 6'b111111;  // -1
      2: return 6'b000000;
      3: return 6'b011111;  // 31
      4: return 6'b000001;
      default: return 6'(rnd(64));
    endcase
  endfunction

  // テストの中だけで使う命令の番号（fu_op とは別）
  typedef enum int {
    OP_BEQ, OP_BNE, OP_BLT, OP_BGE, OP_JAL, OP_JALR, OP_ADD, OP_ADDI, OP_SUB, OP_SRA
  } op_t;
  localparam int NOPS = 10;

  // 命令の [28:25]（ISA の命令表から）
  function automatic fu_op_t op_fu_op(op_t op);
    case (op)
      OP_BEQ:  return 4'b1100;
      OP_BNE:  return 4'b1101;
      OP_BLT:  return 4'b1110;
      OP_BGE:  return 4'b1111;
      OP_JAL:  return 4'b0100;
      OP_JALR: return 4'b1000;
      OP_ADDI: return 4'b1001;
      OP_SRA:  return 4'b1011;
      OP_ADD:  return 4'b1100;
      default: return 4'b1101;  // SUB
    endcase
  endfunction

  function automatic dest_fu_t op_dest_fu(op_t op);
    return (op inside {OP_ADD, OP_ADDI, OP_SUB, OP_SRA}) ? FU_IARITH : FU_IBR;
  endfunction

  function automatic imm_t op_imm_type(op_t op);
    case (op)
      OP_JAL: return IMM_B;
      OP_JALR, OP_ADDI, OP_SRA: return IMM_C;
      default: return IMM_D;
    endcase
  endfunction

  function automatic string op_name(op_t op);
    case (op)
      OP_BEQ:  return "BEQ";
      OP_BNE:  return "BNE";
      OP_BLT:  return "BLT";
      OP_BGE:  return "BGE";
      OP_JAL:  return "JAL";
      OP_JALR: return "JALR";
      OP_ADD:  return "ADD";
      OP_ADDI: return "ADDI";
      OP_SUB:  return "SUB";
      default: return "SRA";
    endcase
  endfunction

  function automatic logic is_cond_br(op_t op);
    return op inside {OP_BEQ, OP_BNE, OP_BLT, OP_BGE};
  endfunction

  // ---------------- 参照モデル（DUT とは別の書き方で計算する） ----------------

  // 1bit ずつ組み立てる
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

  function automatic word_t ref_value(op_t op, rr_ex_i_t r, word_t im);
    case (op)
      OP_ADD:  return r.common.rs1_val + r.common.rs2_val;
      OP_ADDI: return r.common.rs1_val + im;
      OP_SUB:  return r.common.rs1_val - r.common.rs2_val;
      OP_SRA:  return ref_sra(r.common.rs1_val, im[5:0]);
      default: return 32'(pc_t'(r.payload.pc + 16'd1));  // JAL / JALR
    endcase
  endfunction

  function automatic logic ref_taken(op_t op, rr_ex_i_t r);
    longint a, b;
    a = longint'($signed(r.common.rs1_val));
    b = longint'($signed(r.common.rs2_val));
    case (op)
      OP_BEQ:  return a == b;
      OP_BNE:  return a != b;
      OP_BLT:  return a < b;
      OP_BGE:  return a >= b;
      OP_JAL,
      OP_JALR: return 1'b1;
      default: return 1'b0;
    endcase
  endfunction

  function automatic pc_t ref_target(op_t op, rr_ex_i_t r, word_t im);
    if (!ref_taken(op, r)) return r.payload.pc + 16'd1;
    if (op == OP_JALR) return pc_t'(r.common.rs1_val + im);
    return pc_t'(32'(r.payload.pc) + im);
  endfunction

  // ---------------- 入力を作る ----------------

  function automatic br_update_t gen_br_update();
    br_update_t u;
    u = '0;
    if (rnd(6) == 0) u.kill_mask[rnd(MAX_BR)] = 1'b1;
    if (rnd(3) == 0) u.resolve_mask = brmask_t'($urandom() & $urandom());
    u.resolve_mask &= ~u.kill_mask;
    u.mispredict = |u.kill_mask;
    u.tag = br_tag_t'(rnd(MAX_BR));
    u.pc = rnd_pc();
    u.target = rnd_pc();
    u.rob_idx = rob_idx_t'($urandom());
    u.ftq_idx = ftq_idx_t'($urandom());
    return u;
  endfunction

  typedef struct {
    logic       rst;
    logic       flush;
    op_t        op;
    rr_ex_i_t   rr;
    word_t      imm;
    br_update_t upd;
  } in_t;

  function automatic in_t gen_input(int cyc);
    in_t        x;
    logic [5:0] sh;
    x.rst = cyc < 3 || rnd(2000) == 0;
    x.flush = rnd(50) == 0;
    x.upd = gen_br_update();
    x.rr = '0;
    x.op = op_t'(rnd(NOPS));
    x.rr.common.valid = rnd(8) != 0 && !x.flush;
    x.rr.common.rs1_val = rnd_word();
    x.rr.common.rs2_val = (rnd(4) == 0) ? x.rr.common.rs1_val : rnd_word();
    x.rr.common.rs1 = preg_t'{typ: PREG_TYPE_INT, idx: preg_idx_t'(rnd(PREG_NUM_INT))};
    x.rr.common.rs2 = preg_t'{typ: PREG_TYPE_INT, idx: preg_idx_t'(rnd(PREG_NUM_INT))};
    x.rr.common.dest_fu = op_dest_fu(x.op);
    x.rr.common.brmask = brmask_t'($urandom() & $urandom()) & ~x.upd.kill_mask & ~x.upd.resolve_mask;
    // JAL / JALR は rd が x0 のこともある
    if (is_cond_br(x.op) || (x.op inside {OP_JAL, OP_JALR} && rnd(4) == 0))
      x.rr.common.rd = preg_t'{typ: PREG_TYPE_NONE, idx: '0};
    else x.rr.common.rd = preg_t'{typ: PREG_TYPE_INT, idx: preg_idx_t'(rnd(PREG_NUM_INT))};
    x.rr.payload.fu_op = op_fu_op(x.op);
    x.rr.payload.imm_type = op_imm_type(x.op);
    x.rr.payload.imm = imm_raw_t'($urandom());
    x.rr.payload.pc = rnd_pc();
    x.rr.payload.ftq_idx = ftq_idx_t'($urandom());
    x.rr.payload.rob_idx = rob_idx_t'($urandom());
    x.rr.payload.br_tag = br_tag_t'(rnd(MAX_BR));
    if (x.op == OP_SRA) begin
      sh = rnd_shift();
      x.imm = {{26{sh[5]}}, sh};
    end else begin
      x.imm = (rnd(2) == 0) ? word_t'(rnd(64)) - 32'd32 : rnd_word();
    end
    // 半分は正しい予測にする
    x.rr.payload.predict_pc = (rnd(2) == 0) ? ref_target(x.op, x.rr, x.imm) : rnd_pc();
    return x;
  endfunction

  // ---------------- 実行と照合 ----------------

  int unsigned cycles;
  int unsigned seed;
  int          cyc;
  int          errors;
  logic        have_prev;
  in_t         prev;
  in_t         cur;

  // 何を確かめたかの数
  int n_check;
  int n_op[NOPS];
  int n_mispredict[2];
  int n_taken[2];
  int n_exit_kill;
  int n_exit_flush;

  task automatic fail(string msg);
    errors++;
    if (errors <= MAX_ERRORS) $display("[cycle %0d] NG: %s", cyc, msg);
  endtask

  task automatic check();
    logic     exp_valid;
    logic     exp_br;
    word_t    exp_value;
    logic     exp_taken;
    pc_t      exp_target;
    logic     exp_mispredict;
    brmask_t  exp_brmask;
    rr_ex_i_t p;
    op_t      op;
    string    tag;

    p = prev.rr;
    op = prev.op;
    tag = $sformatf("%s rs1=%h rs2=%h imm=%h pc=%h", op_name(op), p.common.rs1_val, p.common.rs2_val, prev.imm,
                    p.payload.pc);

    exp_valid = p.common.valid && !prev.rst && !cur.flush && !(|(p.common.brmask & cur.upd.kill_mask));
    exp_br = exp_valid && (is_cond_br(op) || op == OP_JALR);

    if (p.common.valid && !prev.rst) begin
      if (cur.flush) n_exit_flush++;
      else if (|(p.common.brmask & cur.upd.kill_mask)) n_exit_kill++;
    end

    if (to_wb_int.valid !== exp_valid) fail($sformatf("to_wb_int.valid=%b 期待 %b（%s）", to_wb_int.valid, exp_valid, tag));
    if (br_result.valid !== exp_br) fail($sformatf("br_result.valid=%b 期待 %b（%s）", br_result.valid, exp_br, tag));
    if (!exp_valid) return;

    n_check++;
    n_op[op]++;

    if (to_wb_int.rd !== p.common.rd) fail($sformatf("to_wb_int.rd=%h 期待 %h（%s）", to_wb_int.rd, p.common.rd, tag));
    if (to_wb_int.rob_idx !== p.payload.rob_idx)
      fail($sformatf("to_wb_int.rob_idx=%h 期待 %h（%s）", to_wb_int.rob_idx, p.payload.rob_idx, tag));
    if (!is_cond_br(op)) begin
      exp_value = ref_value(op, p, prev.imm);
      if (to_wb_int.value !== exp_value)
        fail($sformatf("to_wb_int.value=%h 期待 %h（%s）", to_wb_int.value, exp_value, tag));
    end

    if (!exp_br) return;

    exp_taken = ref_taken(op, p);
    exp_target = ref_target(op, p, prev.imm);
    exp_mispredict = exp_target != p.payload.predict_pc;
    exp_brmask = p.common.brmask & ~cur.upd.resolve_mask;
    n_mispredict[exp_mispredict]++;
    n_taken[exp_taken]++;

    if (br_result.taken !== exp_taken) fail($sformatf("br_result.taken=%b 期待 %b（%s）", br_result.taken, exp_taken, tag));
    if (br_result.target !== exp_target)
      fail($sformatf("br_result.target=%h 期待 %h（%s）", br_result.target, exp_target, tag));
    if (br_result.mispredict !== exp_mispredict)
      fail($sformatf("br_result.mispredict=%b 期待 %b（predict_pc=%h、%s）", br_result.mispredict, exp_mispredict,
                     p.payload.predict_pc, tag));
    if (br_result.tag !== p.payload.br_tag)
      fail($sformatf("br_result.tag=%0d 期待 %0d（%s）", br_result.tag, p.payload.br_tag, tag));
    if (br_result.brmask !== exp_brmask)
      fail($sformatf("br_result.brmask=%b 期待 %b（resolve_mask=%b、%s）", br_result.brmask, exp_brmask,
                     cur.upd.resolve_mask, tag));
    if (br_result.pc !== p.payload.pc) fail($sformatf("br_result.pc=%h 期待 %h（%s）", br_result.pc, p.payload.pc, tag));
    if (br_result.rob_idx !== p.payload.rob_idx)
      fail($sformatf("br_result.rob_idx=%h 期待 %h（%s）", br_result.rob_idx, p.payload.rob_idx, tag));
    if (br_result.ftq_idx !== p.payload.ftq_idx)
      fail($sformatf("br_result.ftq_idx=%0d 期待 %0d（%s）", br_result.ftq_idx, p.payload.ftq_idx, tag));
  endtask

  initial begin
    if (!$value$plusargs("cycles=%d", cycles)) cycles = 200000;
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    void'($urandom(seed));
    $display("eu_0_top: seed=%0d cycles=%0d", seed, cycles);
    rst = 1'b1;
    flush = 1'b0;
    rr_ex = '0;
    imm = '0;
    br_update_ff = '0;
    cyc = 0;
    errors = 0;
    have_prev = 1'b0;
  end

  // initial から直接 DUT の入力を書くと Verilator 5.020 の --timing で組み合わせ回路が
  // 評価し直されないことがあるので、always の中で入れる
  always @(negedge clk) begin
    cur = gen_input(cyc);
    rst = cur.rst;
    flush = cur.flush;
    rr_ex = cur.rr;
    imm = cur.imm;
    br_update_ff = cur.upd;
    #1;
    if (have_prev) check();
    prev = cur;
    have_prev = 1'b1;
    cyc++;
    if (cyc >= cycles) begin
      $display("確かめた命令 %0d", n_check);
      for (int i = 0; i < NOPS; i++) $display("  %-5s %0d", op_name(op_t'(i)), n_op[i]);
      $display("  分岐 taken %0d / not taken %0d", n_taken[1], n_taken[0]);
      $display("  mispredict あり %0d / なし %0d", n_mispredict[1], n_mispredict[0]);
      $display("  出口で kill %0d / flush %0d", n_exit_kill, n_exit_flush);
      if (errors == 0) $display("PASS");
      else $display("FAIL（%0d 件）", errors);
      $finish;
    end
  end

endmodule

`default_nettype wire
