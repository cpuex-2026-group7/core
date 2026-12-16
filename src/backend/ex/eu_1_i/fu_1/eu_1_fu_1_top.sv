`timescale 1ns / 1ps
`default_nettype none

module eu_1_fu_1_top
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

  // unitはEU0のFU1と同じもの
  add u_add (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .imm(imm),
    .aux(fu_op[1]),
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

  // add 000, sub 001, addi 010, sra 011
  always_comb begin
    if (fu_op_ff[0]) result = fu_op_ff[1] ? sra_result : sub_result;
    else result = add_result;
  end

endmodule

`default_nettype wire
