`timescale 1ns / 1ps
`default_nettype none

module eu_0_fu_1_top
  import types::*;
  import uop_types::*;
(
  input wire logic   clk,
  input wire word_t  rs1_val,
  input wire word_t  rs2_val,
  input wire fu_op_t fu_op,
  input wire word_t  imm,  // EUで符号拡張したもの

  output word_t result
);

  fu_op_t fu_op_ff;

  always_ff @(posedge clk) begin
    fu_op_ff <= fu_op;
  end

  word_t add_result;
  word_t sub_result;
  word_t sra_result;

  add u_add (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .imm(imm),
    .aux(!fu_op[2]),
    .result(add_result)
  );

  sub u_sub (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .result(sub_result)
  );

  sra u_sra (
    .clk(clk),
    .rs1_val(rs1_val),
    .shift(imm[5:0]),
    .result(sra_result)
  );

  // addi 1001, sra 1011, add 1100, sub 1101
  always_comb begin
    if (fu_op_ff[1]) result = sra_result;
    else if (fu_op_ff[2] & fu_op_ff[0]) result = sub_result;
    else result = add_result;
  end

endmodule

`default_nettype wire
