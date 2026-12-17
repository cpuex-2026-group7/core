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
  input wire rr_ex_mem_t rr_ex,
  input wire word_t      imm,    // ex_topで符号拡張したもの

  // EXから
  input wire br_update_t br_update_ff,

  // LSUへ(loadのport)
  output ex_ld_t ex_ld
);

  typedef struct packed {
    logic     valid;
    brmask_t  brmask;
    ldq_idx_t ldq_idx;
  } meta_t;

  // FUの段数(1段)分のmeta
  meta_t meta_ff;

  addr_t fu_0_addr;

  eu_3_fu_0_top u_fu_0 (
    .clk(clk),
    .rs1_val(rr_ex.common.rs1_val),
    .rs2_val(rr_ex.common.rs2_val),
    .fu_op(rr_ex.payload.fu_op),
    .imm(imm),
    .addr(fu_0_addr),
    .data()
  );

  // 今FFにあるbr_updateとflushを当てたmeta
  meta_t n_meta;

  always_comb begin
    n_meta        = meta_ff;
    n_meta.valid  = meta_ff.valid & !flush & !br_kill_check(meta_ff.brmask, br_update_ff);
    n_meta.brmask = apply_br_resolve(meta_ff.brmask, br_update_ff);
  end

  assign ex_ld.valid   = n_meta.valid;
  assign ex_ld.addr    = fu_0_addr;
  assign ex_ld.ldq_idx = n_meta.ldq_idx;

  always_ff @(posedge clk) begin
    meta_ff.valid   <= rr_ex.common.valid;
    meta_ff.brmask  <= rr_ex.common.brmask;
    meta_ff.ldq_idx <= rr_ex.payload.ldq_idx;
    if (rst) meta_ff.valid <= 1'b0;
  end

endmodule

`default_nettype wire
