`timescale 1ns / 1ps
`default_nettype none

// core_top の中の backend_top の代わり
// 本物（Makefile が src/backend/backend_top.sv のモジュール名を backend_top_real に変えたもの）を包む。
// clk / rst / D$ のポートは core_top が繋いだものをそのまま通し、dispatch / ROB のポートはテストベンチ
// （tb_core_top_backend_only）の信号に繋ぐ。core_top の frontend / rename / ROB から来る入力は捨て、
// それらへの出力は dispatch が満杯のままで分岐も complete も無い定数にして、frontend 側を止めておく。
// backend_top のポートが変わったらここも合わせる
module backend_top
  import ooo_types::*;
  import uop_types::*;
  import rob_types::*;
  import lsu_types::*;
#(
  parameter int SIZE_I = iq_types::DEFAULT_IQ_SIZE_I,
  parameter int SIZE_MEM = iq_types::DEFAULT_IQ_SIZE_MEM,
  parameter int SIZE_F = iq_types::DEFAULT_IQ_SIZE_F,
  parameter int DISPATCH_W_I = DISPATCH_W,
  parameter int DISPATCH_W_MEM = DISPATCH_W,
  parameter int DISPATCH_W_F = DISPATCH_W,
  parameter int LSU_DISP_W = DISPATCH_W,
  parameter int COMMIT_W = DISPATCH_W
) (
  input wire logic clk,
  input wire logic rst,
  input wire logic flush,

  input wire logic disp_valid_i[DISPATCH_W_I],
  input wire disp_uop_t disp_uop_i[DISPATCH_W_I],
  output logic disp_full_i_ff,

  input wire logic disp_valid_mem[DISPATCH_W_MEM],
  input wire disp_uop_t disp_uop_mem[DISPATCH_W_MEM],
  output logic disp_full_mem_ff,

  input wire logic disp_valid_f[DISPATCH_W_F],
  input wire disp_uop_t disp_uop_f[DISPATCH_W_F],
  output logic disp_full_f_ff,

  input wire disp_ldq_t disp_ld[LSU_DISP_W],
  output ldq_idx_t disp_ldq_idx[LSU_DISP_W],
  output logic disp_ld_full[LSU_DISP_W],
  output logic disp_ld_full_all,
  input wire disp_stq_t disp_st[LSU_DISP_W],
  output stq_idx_t disp_stq_idx[LSU_DISP_W],
  output logic disp_st_full[LSU_DISP_W],
  output logic disp_st_full_all,
  input wire logic disp_br_valid[LSU_DISP_W],
  input wire br_tag_t disp_br_tag[LSU_DISP_W],

  output br_update_t br_update_ff,

  output complete_t complete_idx[COMPLETE_EU_W],
  output complete_t complete_st,
  output logic stq_store_done,
  output load_violation_t load_violation[COMMIT_W],
  input wire logic commit_ld[COMMIT_W],
  input wire logic commit_st[COMMIT_W],

  output logic dc_req_valid_ff,
  output logic dc_req_we_ff,
  output logic [31:0] dc_req_addr_ff,
  output logic [31:0] dc_req_wdata_ff,
  output logic [DC_TAG_W-1:0] dc_req_tag_ff,
  output logic [MAX_BR-1:0] dc_req_brmask_ff,

  input wire logic dc_req_accepted,

  input wire logic dc_resp_valid_ff,
  input wire logic dc_resp_ack_ff,
  input wire logic [31:0] dc_resp_rdata_ff,
  input wire logic [DC_TAG_W-1:0] dc_resp_tag_ff,

  output logic [MAX_BR-1:0] dc_br_kill_mask_ff,
  output logic [MAX_BR-1:0] dc_br_resolve_mask_ff,
  output logic dc_kill_all_ff
);
  // core_top の rename / ROB / frontend へは止めておく値を返す
  assign disp_full_i_ff = 1'b1;
  assign disp_full_mem_ff = 1'b1;
  assign disp_full_f_ff = 1'b1;
  assign disp_ld_full_all = 1'b1;
  assign disp_st_full_all = 1'b1;
  assign br_update_ff = '0;
  assign complete_st = '0;
  assign stq_store_done = 1'b1;
  always_comb begin
    for (int i = 0; i < LSU_DISP_W; i++) begin
      disp_ldq_idx[i] = '0;
      disp_ld_full[i] = 1'b1;
      disp_stq_idx[i] = '0;
      disp_st_full[i] = 1'b1;
    end
    for (int i = 0; i < COMPLETE_EU_W; i++) complete_idx[i] = '0;
    for (int i = 0; i < COMMIT_W; i++) load_violation[i] = '0;
  end

  backend_top_real #(
    .SIZE_I(SIZE_I),
    .SIZE_MEM(SIZE_MEM),
    .SIZE_F(SIZE_F),
    .LSU_DISP_W(tb_core_top_backend_only_pkg::LSU_DISP_W),
    .COMMIT_W(tb_core_top_backend_only_pkg::COMMIT_W)
  ) u_real (
    .clk(clk),
    .rst(rst),
    .flush(tb_core_top_backend_only.flush),
    .disp_valid_i(tb_core_top_backend_only.disp_valid_int),
    .disp_uop_i(tb_core_top_backend_only.disp_uop_int),
    .disp_full_i_ff(tb_core_top_backend_only.disp_full_int),
    .disp_valid_mem(tb_core_top_backend_only.disp_valid_mem),
    .disp_uop_mem(tb_core_top_backend_only.disp_uop_mem),
    .disp_full_mem_ff(tb_core_top_backend_only.disp_full_mem),
    .disp_valid_f(tb_core_top_backend_only.disp_valid_fpu),
    .disp_uop_f(tb_core_top_backend_only.disp_uop_fpu),
    .disp_full_f_ff(tb_core_top_backend_only.disp_full_fpu),
    .disp_ld(tb_core_top_backend_only.disp_ld),
    .disp_ldq_idx(tb_core_top_backend_only.disp_ldq_idx),
    .disp_ld_full(tb_core_top_backend_only.disp_ld_full),
    .disp_ld_full_all(),
    .disp_st(tb_core_top_backend_only.disp_st),
    .disp_stq_idx(tb_core_top_backend_only.disp_stq_idx),
    .disp_st_full(tb_core_top_backend_only.disp_st_full),
    .disp_st_full_all(),
    .disp_br_valid(tb_core_top_backend_only.disp_br_valid),
    .disp_br_tag(tb_core_top_backend_only.disp_br_tag),
    .br_update_ff(tb_core_top_backend_only.br_update_ff),
    .complete_idx(tb_core_top_backend_only.complete_idx),
    .complete_st(tb_core_top_backend_only.complete_st),
    .stq_store_done(tb_core_top_backend_only.stq_store_done),
    .load_violation(tb_core_top_backend_only.load_violation),
    .commit_ld(tb_core_top_backend_only.commit_ld),
    .commit_st(tb_core_top_backend_only.commit_st),
    .dc_req_valid_ff(dc_req_valid_ff),
    .dc_req_we_ff(dc_req_we_ff),
    .dc_req_addr_ff(dc_req_addr_ff),
    .dc_req_wdata_ff(dc_req_wdata_ff),
    .dc_req_tag_ff(dc_req_tag_ff),
    .dc_req_brmask_ff(dc_req_brmask_ff),
    .dc_req_accepted(dc_req_accepted),
    .dc_resp_valid_ff(dc_resp_valid_ff),
    .dc_resp_ack_ff(dc_resp_ack_ff),
    .dc_resp_rdata_ff(dc_resp_rdata_ff),
    .dc_resp_tag_ff(dc_resp_tag_ff),
    .dc_br_kill_mask_ff(dc_br_kill_mask_ff),
    .dc_br_resolve_mask_ff(dc_br_resolve_mask_ff),
    .dc_kill_all_ff(dc_kill_all_ff)
  );
endmodule

`default_nettype wire
