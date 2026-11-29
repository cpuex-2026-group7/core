`timescale 1ns / 1ps
`default_nettype none

// eu_4_top のテストで使う演算器（fdiv）の代わりの中身
// EU の配線と段数を確かめるためだけに使う。結果は整数の演算で適当に作っている（float の計算ではない）。
// 段数は FPU リポジトリの実装と同じ（入口の FF から結果まで 3 段）にする。
package eu_4_model_pkg;
  import types::*;

  localparam int FDIV_STAGES = 3;

  function automatic word_t m_fdiv(word_t a, word_t b);
    return a ^ (b << 3) ^ 32'hc3c3_0000;
  endfunction
endpackage

`default_nettype wire
