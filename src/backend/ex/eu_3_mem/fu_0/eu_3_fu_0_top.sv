`timescale 1ns / 1ps
`default_nettype none

module eu_3_fu_0_top
  import types::*;
  import uop_types::*;
(
  input wire logic   clk,
  input wire word_t  rs1_val,
  input wire word_t  rs2_val,
  input wire fu_op_t fu_op,
  input wire word_t  imm,  // ex_topで符号拡張したもの

  output addr_t addr,
  output word_t data
);

  agu u_agu (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .imm(imm),
    .aux(fu_op[0]),
    .addr(addr),
    .data(data)
  );

endmodule

`default_nettype wire
