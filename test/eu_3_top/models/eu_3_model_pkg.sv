`timescale 1ns / 1ps
`default_nettype none

// eu_3_top のテストで使う演算器（itof / fadd / fsqrt / fdiv）の代わりの中身
// EU の配線と段数を確かめるためだけに使う。命令ごとに結果が違うように整数の演算で適当に作っている（float の計算ではない）。
// 段数は FPU リポジトリの実装と同じ（入口の FF から結果まで fdiv は 3 段、ほかは 2 段）にする。
package eu_3_model_pkg;
  import types::*;

  localparam int ITOF_STAGES = 2;
  localparam int FADD_STAGES = 2;
  localparam int FSQRT_STAGES = 2;
  localparam int FDIV_STAGES = 3;

  function automatic word_t m_itof(word_t a);
    return {a[7:0], a[31:8]} ^ 32'h5a5a_5a5a;
  endfunction

  function automatic word_t m_fadd(word_t a, word_t b, logic sub);
    return sub ? a - b : a + b;
  endfunction

  function automatic word_t m_fsqrt(word_t a);
    return {a[15:0], a[31:16]} + 32'h0000_0777;
  endfunction

  function automatic word_t m_fdiv(word_t a, word_t b);
    return a ^ (b << 3) ^ 32'hc3c3_0000;
  endfunction
endpackage

`default_nettype wire
