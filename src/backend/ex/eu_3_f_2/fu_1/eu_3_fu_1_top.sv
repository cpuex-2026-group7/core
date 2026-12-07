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

  localparam int STAGES = 2;

  logic [STAGES-1:0] is_fdiv_ff;
  logic [STAGES-1:0] is_fadd_ff;

  always_ff @(posedge clk) begin
    is_fdiv_ff <= {is_fdiv_ff[STAGES-2:0], fu_op[2:1] == 2'b11};
    is_fadd_ff <= {is_fadd_ff[STAGES-2:0], fu_op[2:1] == 2'b10};  // fsqrt 1010, fadd 1100, fsub 1101, fdiv 1111
  end

  word_t fadd_result;
  word_t fsqrt_result;
  word_t fdiv_result;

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

  fdiv u_fdiv (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .result(fdiv_result)
  );

  assign result = is_fdiv_ff[STAGES-1] ? fdiv_result : is_fadd_ff[STAGES-1] ? fadd_result : fsqrt_result;

endmodule

`default_nettype wire
