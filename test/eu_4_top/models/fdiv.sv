`timescale 1ns / 1ps
`default_nettype none

// テスト用の fdiv の代わり
// 入口の FF から結果が出るまで FDIV_STAGES 段。中身は eu_4_model_pkg の m_fdiv
module fdiv
  import types::*;
  import eu_4_model_pkg::*;
(
  input wire logic  clk,
  input wire word_t rs1_val,
  input wire word_t rs2_val,

  output word_t result
);

  word_t pipe_ff[FDIV_STAGES];

  always_ff @(posedge clk) begin
    pipe_ff[0] <= m_fdiv(rs1_val, rs2_val);
    for (int i = 1; i < FDIV_STAGES; i++) pipe_ff[i] <= pipe_ff[i-1];
  end

  assign result = pipe_ff[FDIV_STAGES-1];

endmodule

`default_nettype wire
