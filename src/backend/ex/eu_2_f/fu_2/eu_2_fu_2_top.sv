`timescale 1ns / 1ps
`default_nettype none

module eu_2_fu_2_top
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

  fu_op_t fu_op_ff[STAGES];

  always_ff @(posedge clk) begin
    fu_op_ff[0] <= fu_op;
    for (int i = 1; i < STAGES; i++) fu_op_ff[i] <= fu_op_ff[i-1];
  end

  word_t fadd_result;
  word_t fdiv_result;
  word_t fsqrt_result;
  word_t fdsqrt_result;
  word_t itof_result;
  word_t ftoi_result;

  fadd u_fadd (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .aux(1'b0),
    .result(fadd_result)
  );

  fdiv u_fdiv (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .result(fdiv_result)
  );

  fsqrt u_fsqrt (
    .clk(clk),
    .rs1_val(rs1_val),
    .result(fsqrt_result)
  );

  // rs1 / sqrt(rs2)
  fdsqrt u_fdsqrt (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .result(fdsqrt_result)
  );

  itof u_itof (
    .clk(clk),
    .rs1_val(rs1_val),
    .result(itof_result)
  );

  ftoi u_ftoi (
    .clk(clk),
    .rs1_val(rs1_val),
    .result(ftoi_result)
  );

  always_comb begin
    case (fu_op_ff[STAGES-1])
      FU_OP_FDIV:   result = fdiv_result;
      FU_OP_FSQRT:  result = fsqrt_result;
      FU_OP_FDSQRT: result = fdsqrt_result;
      FU_OP_ITOF:   result = itof_result;
      FU_OP_FTOI:   result = ftoi_result;
      default:      result = fadd_result;
    endcase
  end

endmodule

`default_nettype wire
