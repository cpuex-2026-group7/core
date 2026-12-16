`timescale 1ns / 1ps
`default_nettype none

// Iの2本目(算術だけ)
module eu_1_top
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
  input wire rr_ex_i_t rr_ex,
  input wire word_t    imm,    // ex_topで符号拡張したもの

  // EXから
  input wire br_update_t br_update_ff,

  // RFへ
  output ex_wb_t to_wb_int
);

  typedef struct packed {
    logic     valid;
    preg_t    rd;
    brmask_t  brmask;
    rob_idx_t rob_idx;
  } meta_t;

  // FUの段数(1段)分のmeta
  meta_t meta_ff;

  word_t fu_1_result;

  eu_1_fu_1_top u_fu_1 (
    .clk(clk),
    .rs1_val(rr_ex.common.rs1_val),
    .rs2_val(rr_ex.common.rs2_val),
    .fu_op(rr_ex.payload.fu_op),
    .imm(imm),
    .result(fu_1_result)
  );

  // 今FFにあるbr_updateとflushを当てたmeta
  meta_t n_meta;

  always_comb begin
    n_meta        = meta_ff;
    n_meta.valid  = meta_ff.valid & !flush & !br_kill_check(meta_ff.brmask, br_update_ff);
    n_meta.brmask = apply_br_resolve(meta_ff.brmask, br_update_ff);
  end

  assign to_wb_int.valid   = n_meta.valid;
  assign to_wb_int.rd      = n_meta.rd;
  assign to_wb_int.value   = fu_1_result;
  assign to_wb_int.rob_idx = n_meta.rob_idx;

  always_ff @(posedge clk) begin
    meta_ff.valid   <= rr_ex.common.valid;
    meta_ff.rd      <= rr_ex.common.rd;
    meta_ff.brmask  <= rr_ex.common.brmask;
    meta_ff.rob_idx <= rr_ex.payload.rob_idx;
    if (rst) meta_ff.valid <= 1'b0;
  end

endmodule

`default_nettype wire
