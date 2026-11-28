`timescale 1ns / 1ps
`default_nettype none

module eu_2_fu_1_top
  import types::*;
  import uop_types::*;
(
  input wire logic clk,
  input wire word_t rs1_val,
  input wire word_t rs2_val,
  input wire fu_op_t fu_op,
  input wire word_t imm,  // ex_topで符号拡張したもの

  output word_t result
);

  fu_op_t fu_op_ff;

  always_ff @(posedge clk) begin
    fu_op_ff <= fu_op;
  end

  word_t fli_result;
  word_t flhi_result;
  word_t fcsign_result;
  word_t fmul_result;

  fli u_fli (
    .clk(clk),
    .imm(imm),
    .result(fli_result)
  );

  flhi u_flhi (
    .clk(clk),
    .aux(imm[4:0]),
    .result(flhi_result)
  );

  fcsign u_fcsign (
    .clk(clk),
    .rs1_val(rs1_val),
    .aux(imm[1:0]),
    .result(fcsign_result)
  );

  fmul u_fmul (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .result(fmul_result)
  );

  // [3:2]は即値形式
  always_comb begin
    case (fu_op_ff[3:2])
      2'b00:   result = fli_result;
      2'b01:   result = flhi_result;
      2'b10:   result = fcsign_result;
      default: result = fmul_result;
    endcase
  end

endmodule

`default_nettype wire
