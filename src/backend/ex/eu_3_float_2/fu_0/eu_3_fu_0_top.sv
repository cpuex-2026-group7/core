`timescale 1ns / 1ps
`default_nettype none

module eu_3_fu_0_top
  import types::*;
(
  input wire logic  clk,
  input wire word_t rs1_val,

  output word_t result
);

  itof u_itof (
    .clk(clk),
    .rs1_val(rs1_val),
    .result(result)
  );

endmodule

`default_nettype wire
