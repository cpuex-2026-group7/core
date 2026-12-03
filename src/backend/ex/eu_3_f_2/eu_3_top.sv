`timescale 1ns / 1ps
`default_nettype none

module eu_3_top
  import types::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import rr_types::*;
  import ex_types::*;
(
  input wire logic clk,
  input wire logic rst,
  input wire logic flush, // loadの順序違反でflush

  // RRから
  input wire rr_ex_f_t rr_ex,

  // EXから
  input wire br_update_t br_update_ff,

  // RFへ
  output ex_wb_t to_wb_float
);

  localparam int STAGES = 2;
  localparam int STAGES_FDIV = 3;

  typedef struct packed {
    logic     valid;
    dest_fu_t dest_fu;
    preg_t    rd;
    brmask_t  brmask;
    rob_idx_t rob_idx;
  } meta_t;

  // STAGES_FDIV段分のmeta
  meta_t meta_ff[STAGES_FDIV];

  word_t fu_0_result;
  word_t fu_1_result;
  word_t fu_2_result;

  eu_3_fu_0_top u_fu_0 (
    .clk(clk),
    .rs1_val(rr_ex.common.rs1_val),
    .result(fu_0_result)
  );

  eu_3_fu_1_top u_fu_1 (
    .clk(clk),
    .rs1_val(rr_ex.common.rs1_val),
    .rs2_val(rr_ex.common.rs2_val),
    .fu_op(rr_ex.payload.fu_op),
    .result(fu_1_result)
  );

  eu_3_fu_2_top u_fu_2 (
    .clk(clk),
    .rs1_val(rr_ex.common.rs1_val),
    .rs2_val(rr_ex.common.rs2_val),
    .result(fu_2_result)
  );

  // 今FFにあるbr_updateとflushを当てたmeta
  meta_t n_meta[STAGES_FDIV];

  always_comb begin
    for (int i = 0; i < STAGES_FDIV; i++) begin
      n_meta[i]        = meta_ff[i];
      n_meta[i].valid  = meta_ff[i].valid & !flush & !br_kill_check(meta_ff[i].brmask, br_update_ff);
      n_meta[i].brmask = apply_br_resolve(meta_ff[i].brmask, br_update_ff);
    end
  end

  always_comb begin
    case (meta_ff[STAGES_FDIV-1].dest_fu)
      FU_ITOF: to_wb_float.value = fu_0_result;
      FU_FADD: to_wb_float.value = fu_1_result;
      default: to_wb_float.value = fu_2_result;
    endcase
  end

  assign to_wb_float.valid = n_meta[STAGES_FDIV-1].valid;
  assign to_wb_float.rd = n_meta[STAGES_FDIV-1].rd;
  assign to_wb_float.rob_idx = n_meta[STAGES_FDIV-1].rob_idx;

  // fdiv以外はSTAGES_FDIV-STAGES段目から入れる(fdivの次のサイクルはIQが止める)
  always_ff @(posedge clk) begin
    meta_ff[0].valid   <= rr_ex.common.valid && rr_ex.common.dest_fu == FU_FDIV;
    meta_ff[0].dest_fu <= rr_ex.common.dest_fu;
    meta_ff[0].rd      <= rr_ex.common.rd;
    meta_ff[0].brmask  <= rr_ex.common.brmask;
    meta_ff[0].rob_idx <= rr_ex.payload.rob_idx;
    for (int i = 1; i < STAGES_FDIV; i++) meta_ff[i] <= n_meta[i-1];
    if (rr_ex.common.valid && rr_ex.common.dest_fu != FU_FDIV) begin
      meta_ff[STAGES_FDIV-STAGES].valid   <= 1'b1;
      meta_ff[STAGES_FDIV-STAGES].dest_fu <= rr_ex.common.dest_fu;
      meta_ff[STAGES_FDIV-STAGES].rd      <= rr_ex.common.rd;
      meta_ff[STAGES_FDIV-STAGES].brmask  <= rr_ex.common.brmask;
      meta_ff[STAGES_FDIV-STAGES].rob_idx <= rr_ex.payload.rob_idx;
    end
    if (rst) begin
      for (int i = 0; i < STAGES_FDIV; i++) meta_ff[i].valid <= 1'b0;
    end
  end

endmodule

`default_nettype wire
