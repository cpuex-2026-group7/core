`timescale 1ns / 1ps
`default_nettype none

// ISA v2.3 命令エンコーダ・逆アセンブラ・Golden リファレンスモデル
package isa_ref_pkg;
  import types::*;
  import isa::*;

  // =========================================================================
  // ISA v2.3 命令エンコーダ（全 30 命令）
  // =========================================================================

  function automatic logic [31:0] enc_type_a(
    input logic [6:0] op,
    input int rd,
    input logic [19:0] imm20
  );
    return {op, 5'(rd), imm20};
  endfunction

  function automatic logic [31:0] enc_type_b(
    input logic [6:0] op,
    input int rd,
    input int imm20
  );
    return {op, 5'(rd), 20'(imm20)};
  endfunction

  function automatic logic [31:0] enc_type_c(
    input logic [6:0] op,
    input int rd,
    input int rs1,
    input int imm15
  );
    return {op, 5'(rd), 5'(rs1), 15'(imm15)};
  endfunction

  function automatic logic [31:0] enc_type_r(
    input logic [6:0] op,
    input int rd,
    input int rs1,
    input int rs2
  );
    return {op, 5'(rd), 5'(rs1), 5'(rs2), 10'd0};
  endfunction

  function automatic logic [31:0] enc_type_d(
    input logic [6:0] op,
    input int rs1,
    input int rs2,
    input int imm15
  );
    logic [14:0] u;
    u = 15'(imm15);
    return {op, u[14:10], 5'(rs1), 5'(rs2), u[9:0]};
  endfunction

  // --- 制御・NOP/HALT ---
  function automatic logic [31:0] enc_nop();
    return 32'h0000_0000;
  endfunction

  function automatic logic [31:0] enc_halt();
    return {7'b1_11_11_11, 25'd0};
  endfunction

  // --- 整数分岐 (D) ---
  function automatic logic [31:0] enc_beq(input int rs1, input int rs2, input int ofs);
    return enc_type_d(7'b0_00_11_00, rs1, rs2, ofs);
  endfunction

  function automatic logic [31:0] enc_bne(input int rs1, input int rs2, input int ofs);
    return enc_type_d(7'b0_00_11_01, rs1, rs2, ofs);
  endfunction

  function automatic logic [31:0] enc_blt(input int rs1, input int rs2, input int ofs);
    return enc_type_d(7'b0_00_11_10, rs1, rs2, ofs);
  endfunction

  function automatic logic [31:0] enc_bge(input int rs1, input int rs2, input int ofs);
    return enc_type_d(7'b0_00_11_11, rs1, rs2, ofs);
  endfunction

  // --- ジャンプ ---
  function automatic logic [31:0] enc_jal(input int rd, input int ofs);
    return enc_type_b(7'b0_01_01_00, rd, ofs);
  endfunction

  function automatic logic [31:0] enc_jalr(input int rd, input int rs1, input int ofs);
    return enc_type_c(7'b0_01_10_00, rd, rs1, ofs);
  endfunction

  // --- 整数 ALU ---
  function automatic logic [31:0] enc_addi(input int rd, input int rs1, input int imm);
    return enc_type_c(7'b0_01_10_01, rd, rs1, imm);
  endfunction

  function automatic logic [31:0] enc_sra(input int rd, input int rs1, input int shift);
    return enc_type_c(7'b0_01_10_11, rd, rs1, shift);
  endfunction

  function automatic logic [31:0] enc_add(input int rd, input int rs1, input int rs2);
    return enc_type_r(7'b0_01_11_00, rd, rs1, rs2);
  endfunction

  function automatic logic [31:0] enc_sub(input int rd, input int rs1, input int rs2);
    return enc_type_r(7'b0_01_11_01, rd, rs1, rs2);
  endfunction

  // --- Load / Store ---
  function automatic logic [31:0] enc_lw(input int rd, input int rs1, input int ofs);
    return enc_type_c(7'b0_01_10_10, rd, rs1, ofs);
  endfunction

  function automatic logic [31:0] enc_flw(input int rd, input int rs1, input int ofs);
    return enc_type_c(7'b0_10_10_00, rd, rs1, ofs);
  endfunction

  function automatic logic [31:0] enc_sw(input int rs2, input int rs1, input int ofs);
    return enc_type_d(7'b0_11_11_00, rs1, rs2, ofs);
  endfunction

  function automatic logic [31:0] enc_fsw(input int rs2, input int rs1, input int ofs);
    return enc_type_d(7'b0_11_11_01, rs1, rs2, ofs);
  endfunction

  // --- 浮動小数点分岐 (D) ---
  function automatic logic [31:0] enc_fbeq(input int rs1, input int rs2, input int ofs);
    return enc_type_d(7'b1_00_11_00, rs1, rs2, ofs);
  endfunction

  function automatic logic [31:0] enc_fbne(input int rs1, input int rs2, input int ofs);
    return enc_type_d(7'b1_00_11_01, rs1, rs2, ofs);
  endfunction

  function automatic logic [31:0] enc_fblt(input int rs1, input int rs2, input int ofs);
    return enc_type_d(7'b1_00_11_10, rs1, rs2, ofs);
  endfunction

  function automatic logic [31:0] enc_fbge(input int rs1, input int rs2, input int ofs);
    return enc_type_d(7'b1_00_11_11, rs1, rs2, ofs);
  endfunction

  // --- 浮動小数点演算 ---
  function automatic logic [31:0] enc_ftoi(input int rd, input int rs1);
    return enc_type_c(7'b1_01_10_00, rd, rs1, 0);
  endfunction

  function automatic logic [31:0] enc_fli(input int rd, input logic [19:0] imm_hi20);
    return enc_type_a(7'b1_10_00_00, rd, imm_hi20);
  endfunction

  // IEEE754 単精度 float の上位 20bit を渡す便利ラッパ
  function automatic logic [31:0] enc_fli_bits(input int rd, input logic [31:0] fp32_bits);
    return enc_type_a(7'b1_10_00_00, rd, fp32_bits[31:12]);
  endfunction

  function automatic logic [31:0] enc_flhi(input int rd, input int idx);
    return enc_type_b(7'b1_10_01_00, rd, idx);
  endfunction

  function automatic logic [31:0] enc_itof(input int rd, input int rs1);
    return enc_type_c(7'b1_10_10_00, rd, rs1, 0);
  endfunction

  function automatic logic [31:0] enc_fcsign(input int rd, input int rs1, input int flag);
    return enc_type_c(7'b1_10_10_01, rd, rs1, flag);
  endfunction

  function automatic logic [31:0] enc_fsqrt(input int rd, input int rs1);
    return enc_type_c(7'b1_10_10_10, rd, rs1, 0);
  endfunction

  function automatic logic [31:0] enc_fadd(input int rd, input int rs1, input int rs2);
    return enc_type_r(7'b1_10_11_00, rd, rs1, rs2);
  endfunction

  function automatic logic [31:0] enc_fsub(input int rd, input int rs1, input int rs2);
    return enc_type_r(7'b1_10_11_01, rd, rs1, rs2);
  endfunction

  function automatic logic [31:0] enc_fmul(input int rd, input int rs1, input int rs2);
    return enc_type_r(7'b1_10_11_10, rd, rs1, rs2);
  endfunction

  function automatic logic [31:0] enc_fdiv(input int rd, input int rs1, input int rs2);
    return enc_type_r(7'b1_10_11_11, rd, rs1, rs2);
  endfunction

  // =========================================================================
  // 逆アセンブラ（ログ・エラー報告用）
  // =========================================================================
  function automatic string disasm(input logic [31:0] insn);
    logic [6:0] op;
    int rd, rs1, rs2;
    int imm_b, imm_c, imm_d;
    op    = insn[31:25];
    rd    = int'(insn[24:20]);
    rs1   = int'(insn[19:15]);
    rs2   = int'(insn[14:10]);
    imm_b = int'($signed({{12{insn[19]}}, insn[19:0]}));
    imm_c = int'($signed({{17{insn[14]}}, insn[14:0]}));
    imm_d = int'($signed({{17{insn[24]}}, insn[24:20], insn[9:0]}));

    case (op)
      7'b0_00_00_00: return "nop";
      7'b0_00_11_00: return $sformatf("beq x%0d, x%0d, %0d", rs1, rs2, imm_d);
      7'b0_00_11_01: return $sformatf("bne x%0d, x%0d, %0d", rs1, rs2, imm_d);
      7'b0_00_11_10: return $sformatf("blt x%0d, x%0d, %0d", rs1, rs2, imm_d);
      7'b0_00_11_11: return $sformatf("bge x%0d, x%0d, %0d", rs1, rs2, imm_d);
      7'b0_01_01_00: return $sformatf("jal x%0d, %0d", rd, imm_b);
      7'b0_01_10_00: return $sformatf("jalr x%0d, x%0d, %0d", rd, rs1, imm_c);
      7'b0_01_10_01: return $sformatf("addi x%0d, x%0d, %0d", rd, rs1, imm_c);
      7'b0_01_10_10: return $sformatf("lw x%0d, %0d(x%0d)", rd, imm_c, rs1);
      7'b0_01_10_11: return $sformatf("sra x%0d, x%0d, %0d", rd, rs1, int'($signed(insn[5:0])));
      7'b0_01_11_00: return $sformatf("add x%0d, x%0d, x%0d", rd, rs1, rs2);
      7'b0_01_11_01: return $sformatf("sub x%0d, x%0d, x%0d", rd, rs1, rs2);
      7'b0_10_10_00: return $sformatf("flw f%0d, %0d(x%0d)", rd, imm_c, rs1);
      7'b0_11_11_00: return $sformatf("sw x%0d, %0d(x%0d)", rs2, imm_d, rs1);
      7'b0_11_11_01: return $sformatf("fsw f%0d, %0d(x%0d)", rs2, imm_d, rs1);
      7'b1_00_11_00: return $sformatf("fbeq f%0d, f%0d, %0d", rs1, rs2, imm_d);
      7'b1_00_11_01: return $sformatf("fbne f%0d, f%0d, %0d", rs1, rs2, imm_d);
      7'b1_00_11_10: return $sformatf("fblt f%0d, f%0d, %0d", rs1, rs2, imm_d);
      7'b1_00_11_11: return $sformatf("fbge f%0d, f%0d, %0d", rs1, rs2, imm_d);
      7'b1_01_10_00: return $sformatf("ftoi x%0d, f%0d", rd, rs1);
      7'b1_10_00_00: return $sformatf("fli f%0d, 0x%05h", rd, insn[19:0]);
      7'b1_10_01_00: return $sformatf("flhi f%0d, %0d", rd, int'(insn[4:0]));
      7'b1_10_10_00: return $sformatf("itof f%0d, x%0d", rd, rs1);
      7'b1_10_10_01: return $sformatf("fcsign f%0d, f%0d, %0d", rd, rs1, int'(insn[1:0]));
      7'b1_10_10_10: return $sformatf("fsqrt f%0d, f%0d", rd, rs1);
      7'b1_10_11_00: return $sformatf("fadd f%0d, f%0d, f%0d", rd, rs1, rs2);
      7'b1_10_11_01: return $sformatf("fsub f%0d, f%0d, f%0d", rd, rs1, rs2);
      7'b1_10_11_10: return $sformatf("fmul f%0d, f%0d, f%0d", rd, rs1, rs2);
      7'b1_10_11_11: return $sformatf("fdiv f%0d, f%0d, f%0d", rd, rs1, rs2);
      7'b1_11_11_11: return "halt";
      default:       return $sformatf("unknown(0x%08h)", insn);
    endcase
  endfunction

  // =========================================================================
  // リファレンス演算ヘルパ（RTL 仕様準拠）
  // =========================================================================

  function automatic logic [31:0] ref_flhi(input logic [4:0] idx);
    case (idx)
      5'd0:    return 32'hbe4ccccd;  // -0.2
      5'd1:    return 32'hbdcccccd;  // -0.1
      5'd2:    return 32'h38d1b717;  // 1.0e-4
      5'd3:    return 32'h3c23d70a;  // 0.01
      5'd4:    return 32'h3c8efa35;  // 0.017453293
      5'd5:    return 32'h3d4ccccd;  // 0.05
      5'd6:    return 32'h3dcccccd;  // 0.1
      5'd7:    return 32'h3e19999a;  // 0.15
      5'd8:    return 32'h3e4ccccd;  // 0.2
      5'd9:    return 32'h3e99999a;  // 0.3
      5'd10:   return 32'h3f666666;  // 0.9
      5'd11:   return 32'h40490fdb;  // 3.1415927
      5'd12:   return 32'h4cbebc20;  // 1.0e8
      5'd13:   return 32'h4e6e6b28;  // 1.0e9
      default: return 32'h0000_0000;
    endcase
  endfunction

  function automatic logic [31:0] ref_fcsign(input logic [31:0] rs1, input logic [1:0] flag);
    case (flag)
      2'b00:   return rs1;
      2'b01:   return {~rs1[31], rs1[30:0]};
      2'b10:   return {1'b0, rs1[30:0]};
      default: return {1'b1, rs1[30:0]};
    endcase
  endfunction

  function automatic logic ref_feq(input logic [31:0] a, input logic [31:0] b);
    logic a_zero, b_zero;
    a_zero = (a[30:0] == 31'd0);
    b_zero = (b[30:0] == 31'd0);
    return (a == b) || (a_zero && b_zero);
  endfunction

  function automatic logic ref_flt(input logic [31:0] a, input logic [31:0] b);
    logic a_zero, b_zero;
    a_zero = (a[30:0] == 31'd0);
    b_zero = (b[30:0] == 31'd0);
    if (a_zero && b_zero) return 1'b0;
    if (a[31] != b[31]) return a[31];
    return a[31] ? (a[30:0] > b[30:0]) : (a[30:0] < b[30:0]);
  endfunction

  // ftoi: 四捨五入（0.5 は 0 から遠い方へ、RTL ftoi.sv 仕様準拠）
  function automatic logic [31:0] ref_ftoi(input logic [31:0] a);
    logic s;
    logic [7:0] exp;
    logic [22:0] frac;
    logic [31:0] m_ext, shifted, abs_int, base;
    logic [7:0] exp_diff;
    logic [4:0] rshift;
    logic r, is_small, cin;
    {s, exp, frac} = a;
    m_ext    = {1'b1, frac, 8'b0};
    exp_diff = 8'd157 - exp;
    rshift   = exp_diff[4:0];
    shifted  = m_ext >> rshift;
    abs_int  = {1'b0, shifted[31:1]};
    r        = shifted[0];
    is_small = (exp < 8'd126);
    base     = is_small ? 32'd0 : (abs_int ^ {32{s}});
    cin      = is_small ? 1'b0 : (s ^ r);
    return base + {31'd0, cin};
  endfunction

  // IEEE754 単精度ビット <-> real (binary64) 変換（Verilator SHORTREAL 警告回避・厳密 RNE）
  function automatic real fp32_to_real(input logic [31:0] bits);
    logic s;
    logic [7:0] e32;
    logic [22:0] f32;
    logic [10:0] e64;
    logic [63:0] b64;
    {s, e32, f32} = bits;
    if (e32 == 8'd0) begin
      b64 = {s, 63'd0};
    end else if (e32 == 8'hff) begin
      b64 = {s, 11'h7ff, f32, 29'd0};
    end else begin
      e64 = {3'd0, e32} + 11'd896;
      b64 = {s, e64, f32, 29'd0};
    end
    return $bitstoreal(b64);
  endfunction

  function automatic logic [31:0] real_to_fp32(input real v);
    logic [63:0] b64;
    logic s, guard, sticky, round_up;
    logic [10:0] e64;
    logic [51:0] f64;
    int e32;
    logic [22:0] frac23;
    logic [30:0] ef_out;
    b64 = $realtobits(v);
    {s, e64, f64} = b64;
    if (e64 == 11'd0) begin
      return {s, 31'd0};
    end else if (e64 == 11'h7ff) begin
      return {s, 8'hff, (f64 != 52'd0) ? 23'h40_0000 : 23'd0};
    end
    e32 = int'(e64) - 896;
    if (e32 <= 0) begin
      return {s, 31'd0};
    end else if (e32 >= 255) begin
      return {s, 8'hff, 23'd0};
    end
    frac23   = f64[51:29];
    guard    = f64[28];
    sticky   = |f64[27:0];
    round_up = guard && (sticky || frac23[0]);
    ef_out   = {8'(e32), frac23} + {30'd0, round_up};
    return {s, ef_out};
  endfunction

  // FPU 結果が許容誤差内か確認する
  // ulp_tol > 0: IEEE754 ULP 差の許容（fadd/fsub/fmul の切り捨て・丸め差）
  // approx=1: fdiv/fsqrt の線形近似誤差許容（float_spec: 2^-20 相対誤差 / 2^-126 絶対誤差）
  function automatic bit fp32_check(
    input logic [31:0] got,
    input logic [31:0] exp,
    input int ulp_tol,
    input bit approx,
    input bit allow_zero_sign
  );
    real rg, re, diff, bound, abs_e;
    longint sg, se, ulp;
    if (got === exp) return 1'b1;
    if (allow_zero_sign && got[30:0] == 31'd0 && exp[30:0] == 31'd0) return 1'b1;
    if (ulp_tol > 0 && got[31] == exp[31]) begin
      sg  = longint'({1'b0, got[30:0]});
      se  = longint'({1'b0, exp[30:0]});
      ulp = (sg >= se) ? (sg - se) : (se - sg);
      if (ulp <= longint'(ulp_tol)) return 1'b1;
    end
    if (!approx) return 1'b0;
    rg    = fp32_to_real(got);
    re    = fp32_to_real(exp);
    diff  = (rg >= re) ? (rg - re) : (re - rg);
    abs_e = (re >= 0.0) ? re : -re;
    bound = abs_e * (1.0 / 524288.0);  // 2^-19（float_spec 2^-20 に対してマージン）
    if (bound < 1.0e-37) bound = 1.0e-37;
    return (diff <= bound);
  endfunction

  // =========================================================================
  // 1 命令分の Golden 実行結果構造体
  // =========================================================================
  typedef struct {
    pc_t         pc;
    logic [31:0] insn;
    pc_t         next_pc;
    bit          has_wb;
    rf_idx_t     ldst;        // 0..31: x0..x31, 32..63: f0..f31
    logic [31:0] wb_val;
    int          fp_ulp_tol;  // ULP 許容（fadd/fsub/fmul）
    bit          fp_approx;   // fdiv / fsqrt など線形近似の許容誤差チェック対象
    bit          fp_zero_sign; // +0/-0 許容
    bit          is_store;
    logic [31:0] st_addr;
    logic [31:0] st_data;
    bit          is_tx;
    logic [7:0]  tx_byte;
    bit          is_halt;
  } ref_step_t;

  // 1 命令実行して状態を更新する（regs[0..31]=x, regs[32..63]=f）
  function automatic ref_step_t ref_exec_one(
    ref pc_t         pc,
    ref logic [31:0] regs[64],
    ref logic [31:0] mem[1024],
    input logic [31:0] insn
  );
    ref_step_t st;
    logic [6:0] op;
    int rd, rs1, rs2;
    int imm_b, imm_c, imm_d;
    logic signed [5:0] sh;
    logic [31:0] v1, v2, res, addr;
    real r1, r2;

    st = '{default: '0};
    st.pc      = pc;
    st.insn    = insn;
    st.next_pc = pc + pc_t'(1);

    op    = insn[31:25];
    rd    = int'(insn[24:20]);
    rs1   = int'(insn[19:15]);
    rs2   = int'(insn[14:10]);
    imm_b = int'($signed({{12{insn[19]}}, insn[19:0]}));
    imm_c = int'($signed({{17{insn[14]}}, insn[14:0]}));
    imm_d = int'($signed({{17{insn[24]}}, insn[24:20], insn[9:0]}));

    case (op)
      7'b0_00_00_00: begin  // nop
      end

      7'b0_00_11_00: begin  // beq
        if (regs[rs1] == regs[rs2]) st.next_pc = pc + pc_t'(imm_d);
      end
      7'b0_00_11_01: begin  // bne
        if (regs[rs1] != regs[rs2]) st.next_pc = pc + pc_t'(imm_d);
      end
      7'b0_00_11_10: begin  // blt
        if ($signed(regs[rs1]) < $signed(regs[rs2])) st.next_pc = pc + pc_t'(imm_d);
      end
      7'b0_00_11_11: begin  // bge
        if ($signed(regs[rs1]) >= $signed(regs[rs2])) st.next_pc = pc + pc_t'(imm_d);
      end

      7'b0_01_01_00: begin  // jal
        st.next_pc = pc + pc_t'(imm_b);
        if (rd != 0) begin
          st.has_wb = 1'b1;
          st.ldst   = rf_idx_t'(rd);
          st.wb_val = {16'd0, pc + pc_t'(1)};
        end
      end
      7'b0_01_10_00: begin  // jalr
        st.next_pc = pc_t'(regs[rs1] + 32'(imm_c));
        if (rd != 0) begin
          st.has_wb = 1'b1;
          st.ldst   = rf_idx_t'(rd);
          st.wb_val = {16'd0, pc + pc_t'(1)};
        end
      end

      7'b0_01_10_01: begin  // addi
        res = regs[rs1] + 32'(imm_c);
        if (rd != 0) begin
          st.has_wb = 1'b1;
          st.ldst   = rf_idx_t'(rd);
          st.wb_val = res;
        end
      end
      7'b0_01_10_10: begin  // lw
        addr = regs[rs1] + 32'(imm_c);
        res  = (addr == 32'hFFFF_FFFF) ? 32'd0 : mem[addr[9:0]];
        if (rd != 0) begin
          st.has_wb = 1'b1;
          st.ldst   = rf_idx_t'(rd);
          st.wb_val = res;
        end
      end
      7'b0_01_10_11: begin  // sra
        sh = $signed(insn[5:0]);
        if (sh[5]) res = regs[rs1] << (-sh);
        else       res = $signed(regs[rs1]) >>> sh;
        if (rd != 0) begin
          st.has_wb = 1'b1;
          st.ldst   = rf_idx_t'(rd);
          st.wb_val = res;
        end
      end
      7'b0_01_11_00: begin  // add
        res = regs[rs1] + regs[rs2];
        if (rd != 0) begin
          st.has_wb = 1'b1;
          st.ldst   = rf_idx_t'(rd);
          st.wb_val = res;
        end
      end
      7'b0_01_11_01: begin  // sub
        res = regs[rs1] - regs[rs2];
        if (rd != 0) begin
          st.has_wb = 1'b1;
          st.ldst   = rf_idx_t'(rd);
          st.wb_val = res;
        end
      end

      7'b0_10_10_00: begin  // flw
        addr = regs[rs1] + 32'(imm_c);
        res  = (addr == 32'hFFFF_FFFF) ? 32'd0 : mem[addr[9:0]];
        if (rd != 0) begin
          st.has_wb = 1'b1;
          st.ldst   = rf_idx_t'(32 + rd);
          st.wb_val = res;
        end
      end

      7'b0_11_11_00: begin  // sw
        addr        = regs[rs1] + 32'(imm_d);
        st.is_store = 1'b1;
        st.st_addr  = addr;
        st.st_data  = regs[rs2];
        if (addr == 32'hFFFF_FFFF) begin
          st.is_tx   = 1'b1;
          st.tx_byte = regs[rs2][7:0];
        end else begin
          mem[addr[9:0]] = regs[rs2];
        end
      end
      7'b0_11_11_01: begin  // fsw
        addr        = regs[rs1] + 32'(imm_d);
        st.is_store = 1'b1;
        st.st_addr  = addr;
        st.st_data  = regs[32 + rs2];
        if (addr == 32'hFFFF_FFFF) begin
          st.is_tx   = 1'b1;
          st.tx_byte = regs[32 + rs2][7:0];
        end else begin
          mem[addr[9:0]] = regs[32 + rs2];
        end
      end

      7'b1_00_11_00: begin  // fbeq
        if (ref_feq(regs[32 + rs1], regs[32 + rs2])) st.next_pc = pc + pc_t'(imm_d);
      end
      7'b1_00_11_01: begin  // fbne
        if (!ref_feq(regs[32 + rs1], regs[32 + rs2])) st.next_pc = pc + pc_t'(imm_d);
      end
      7'b1_00_11_10: begin  // fblt
        if (ref_flt(regs[32 + rs1], regs[32 + rs2])) st.next_pc = pc + pc_t'(imm_d);
      end
      7'b1_00_11_11: begin  // fbge
        if (!ref_flt(regs[32 + rs1], regs[32 + rs2])) st.next_pc = pc + pc_t'(imm_d);
      end

      7'b1_01_10_00: begin  // ftoi
        res = ref_ftoi(regs[32 + rs1]);
        if (rd != 0) begin
          st.has_wb = 1'b1;
          st.ldst   = rf_idx_t'(rd);
          st.wb_val = res;
        end
      end

      7'b1_10_00_00: begin  // fli
        res = {insn[19:0], 12'd0};
        if (rd != 0) begin
          st.has_wb = 1'b1;
          st.ldst   = rf_idx_t'(32 + rd);
          st.wb_val = res;
        end
      end
      7'b1_10_01_00: begin  // flhi
        res = ref_flhi(insn[4:0]);
        if (rd != 0) begin
          st.has_wb = 1'b1;
          st.ldst   = rf_idx_t'(32 + rd);
          st.wb_val = res;
        end
      end
      7'b1_10_10_00: begin  // itof
        res = real_to_fp32(real'($signed(regs[rs1])));
        if (rd != 0) begin
          st.has_wb       = 1'b1;
          st.ldst         = rf_idx_t'(32 + rd);
          st.wb_val       = res;
          st.fp_zero_sign = 1'b1;
        end
      end
      7'b1_10_10_01: begin  // fcsign
        res = ref_fcsign(regs[32 + rs1], insn[1:0]);
        if (rd != 0) begin
          st.has_wb = 1'b1;
          st.ldst   = rf_idx_t'(32 + rd);
          st.wb_val = res;
        end
      end
      7'b1_10_10_10: begin  // fsqrt
        v1  = regs[32 + rs1];
        r1  = fp32_to_real(v1);
        res = (v1[30:0] == 31'd0) ? 32'd0 : real_to_fp32($sqrt(r1));
        if (rd != 0) begin
          st.has_wb       = 1'b1;
          st.ldst         = rf_idx_t'(32 + rd);
          st.wb_val       = res;
          st.fp_approx    = 1'b1;
          st.fp_zero_sign = 1'b1;
        end
      end
      7'b1_10_11_00: begin  // fadd
        v1  = regs[32 + rs1];
        v2  = regs[32 + rs2];
        r1  = fp32_to_real(v1);
        r2  = fp32_to_real(v2);
        res = real_to_fp32(r1 + r2);
        if (rd != 0) begin
          st.has_wb       = 1'b1;
          st.ldst         = rf_idx_t'(32 + rd);
          st.wb_val       = res;
          st.fp_ulp_tol   = 2;
          st.fp_approx    = 1'b0;
          st.fp_zero_sign = 1'b1;
        end
      end
      7'b1_10_11_01: begin  // fsub
        v1  = regs[32 + rs1];
        v2  = regs[32 + rs2];
        r1  = fp32_to_real(v1);
        r2  = fp32_to_real(v2);
        res = real_to_fp32(r1 - r2);
        if (rd != 0) begin
          st.has_wb       = 1'b1;
          st.ldst         = rf_idx_t'(32 + rd);
          st.wb_val       = res;
          st.fp_ulp_tol   = 2;
          st.fp_approx    = 1'b0;
          st.fp_zero_sign = 1'b1;
        end
      end
      7'b1_10_11_10: begin  // fmul
        v1  = regs[32 + rs1];
        v2  = regs[32 + rs2];
        r1  = fp32_to_real(v1);
        r2  = fp32_to_real(v2);
        res = real_to_fp32(r1 * r2);
        if (rd != 0) begin
          st.has_wb       = 1'b1;
          st.ldst         = rf_idx_t'(32 + rd);
          st.wb_val       = res;
          st.fp_ulp_tol   = 2;
          st.fp_approx    = 1'b0;
          st.fp_zero_sign = 1'b1;
        end
      end
      7'b1_10_11_11: begin  // fdiv
        v1  = regs[32 + rs1];
        v2  = regs[32 + rs2];
        r1  = fp32_to_real(v1);
        r2  = fp32_to_real(v2);
        res = (v1[30:0] == 31'd0) ? {v1[31] ^ v2[31], 31'd0} : real_to_fp32(r1 / r2);
        if (rd != 0) begin
          st.has_wb       = 1'b1;
          st.ldst         = rf_idx_t'(32 + rd);
          st.wb_val       = res;
          st.fp_approx    = 1'b1;
          st.fp_zero_sign = 1'b1;
        end
      end

      7'b1_11_11_11: begin  // halt
        st.is_halt = 1'b1;
        st.next_pc = pc;
      end

      default: begin
      end
    endcase

    if (st.has_wb) begin
      regs[st.ldst] = st.wb_val;
    end
    regs[0]  = 32'd0;
    regs[32] = 32'd0;
    pc       = st.next_pc;
    return st;
  endfunction

endpackage

`default_nettype wire
