`timescale 1ns / 1ps
`default_nettype none

module eu_3_fu_1_top
  import types::*;
  import uop_types::*;
(
  input wire logic   clk,
  input wire word_t  rs1_val,
  input wire word_t  rs2_val,
  input wire fu_op_t fu_op,

  output word_t result
);

  // 入口のFFから結果が出るまでのFFの段数
  localparam int STAGES = int'(LAT_FADD) + 1;

  // 最後のmuxの選択用。unitの段数に合わせて流す
  logic [STAGES-1:0] is_fsqrt_ff;

  always_ff @(posedge clk) begin
    is_fsqrt_ff <= {is_fsqrt_ff[STAGES-2:0], !fu_op[2]};  // fsqrt 1010, fadd 1100, fsub 1101
  end

  word_t fadd_result;
  word_t fsqrt_result;

  fadd u_fadd (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .aux(fu_op[0]),
    .result(fadd_result)
  );

  fsqrt u_fsqrt (
    .clk(clk),
    .rs1_val(rs1_val),
    .result(fsqrt_result)
  );

  assign result = is_fsqrt_ff[STAGES-1] ? fsqrt_result : fadd_result;

endmodule

`default_nettype wire
