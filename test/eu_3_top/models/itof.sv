`timescale 1ns / 1ps
`default_nettype none

// テスト用の itof の代わり
// 入口の FF から結果が出るまで ITOF_STAGES 段。中身は eu_3_model_pkg の m_itof
module itof
  import types::*;
  import eu_3_model_pkg::*;
(
  input wire logic  clk,
  input wire word_t rs1_val,

  output word_t result
);

  word_t pipe_ff[ITOF_STAGES];

  always_ff @(posedge clk) begin
    pipe_ff[0] <= m_itof(rs1_val);
    for (int i = 1; i < ITOF_STAGES; i++) pipe_ff[i] <= pipe_ff[i-1];
  end

  assign result = pipe_ff[ITOF_STAGES-1];

endmodule

`default_nettype wire
