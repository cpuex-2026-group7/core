`timescale 1ns / 1ps
`default_nettype none

module eu_2_fu_1_top
  import types::*;
  import uop_types::*;
(
  input wire logic   clk,
  input wire word_t  rs1_val,
  input wire word_t  rs2_val,
  input wire fu_op_t fu_op,

  output word_t result
);

  logic is_fmul_ff;

  always_ff @(posedge clk) begin
    is_fmul_ff <= fu_op[1];
  end

  word_t fmv_result;
  word_t fmul_result;

  fmv u_fmv (
    .clk(clk),
    .rs1_val(rs1_val),
    .result(fmv_result)
  );

  fmul u_fmul (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .result(fmul_result)
  );

  assign result = is_fmul_ff ? fmul_result : fmv_result;

endmodule

`default_nettype wire
