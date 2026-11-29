`timescale 1ns / 1ps
`default_nettype none

// テスト用の ftoi の代わり
// 入口の FF から結果が出るまで FTOI_STAGES 段。中身は eu_2_model_pkg の m_ftoi
module ftoi
  import types::*;
  import eu_2_model_pkg::*;
(
  input wire logic  clk,
  input wire word_t rs1_val,

  output word_t result
);

  word_t pipe_ff[FTOI_STAGES];

  always_ff @(posedge clk) begin
    pipe_ff[0] <= m_ftoi(rs1_val);
    for (int i = 1; i < FTOI_STAGES; i++) pipe_ff[i] <= pipe_ff[i-1];
  end

  assign result = pipe_ff[FTOI_STAGES-1];

endmodule

`default_nettype wire
