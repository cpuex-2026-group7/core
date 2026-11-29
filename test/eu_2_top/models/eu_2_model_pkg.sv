`timescale 1ns / 1ps
`default_nettype none

// eu_2_top のテストで使う演算器（fmul / ftoi）の代わりの中身
// EU の配線と段数を確かめるためだけに使う。命令ごとに結果が違うように整数の演算で適当に作っている（float の計算ではない）。
// 段数は FPU リポジトリの実装と同じ（入口の FF から結果まで 1 段）にする。
package eu_2_model_pkg;
  import types::*;

  localparam int FMUL_STAGES = 1;
  localparam int FTOI_STAGES = 1;

  function automatic word_t m_fmul(word_t a, word_t b);
    return a * b + 32'h1357_9bdf;
  endfunction

  function automatic word_t m_ftoi(word_t a);
    return ~a + 32'd3;
  endfunction
endpackage

`default_nettype wire
