`timescale 1ns / 1ps
`default_nettype none

module eu_0_fu_0_top
  import types::*;
  import uop_types::*;
(
  input wire logic   clk,
  input wire word_t  rs1_val,
  input wire word_t  rs2_val,
  input wire fu_op_t fu_op,
  input wire word_t  imm,  // EUで符号拡張したもの
  input wire pc_t    pc,
  input wire pc_t    predict_pc,

  output word_t result,
  output logic  taken,
  output pc_t   target,
  output logic  mispredict
);

  fu_op_t fu_op_ff;
  pc_t    predict_pc_ff;

  always_ff @(posedge clk) begin
    fu_op_ff      <= fu_op;
    predict_pc_ff <= predict_pc;
  end

  pc_t  pc_plus_1;
  logic eq_taken;
  logic lt_taken;
  pc_t  br_target_pc;

  beq u_beq (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .aux(fu_op[0]),
    .taken(eq_taken)
  );

  blt u_blt (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .aux(fu_op[0]),
    .taken(lt_taken)
  );

  pc_plus_1_eu_0 u_pc_plus_1 (
    .clk(clk),
    .pc(pc),
    .result(pc_plus_1)
  );

  br_target u_br_target (
    .clk(clk),
    .rs1_val(rs1_val),
    .pc(pc),
    .ofs(pc_t'(imm)),
    .aux(fu_op[3:2] == 2'b10),
    .target(br_target_pc)
  );

  assign result = word_t'(pc_plus_1);

  assign taken = (fu_op_ff[3:2] != 2'b11) | (fu_op_ff[1] ? lt_taken : eq_taken);  // jal, jalrは必ずtaken
  assign target = taken ? br_target_pc : pc_plus_1;
  assign mispredict = taken ? (target != predict_pc_ff) : (pc_plus_1 != predict_pc_ff);

endmodule

`default_nettype wire
