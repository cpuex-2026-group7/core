`timescale 1ns / 1ps
`default_nettype none

module lsu_top
  import types::*;
  import ooo_types::*;
  import back_types::*;
  import ex_types::*;
  import rob_types::*;
  import lsu_types::*;
#(
  parameter int DISP_W   = 2,
  parameter int COMMIT_W = 1
) (
  input wire logic clk,
  input wire logic rst,
  input wire logic flush, // loadの順序違反でflush(ROBのFF)

  // dispatch(スロットが小さい方が古い)
  // load
  input wire disp_ldq_t disp_ld[DISP_W],
  input wire pc_t disp_ld_pc[DISP_W],
  output ldq_idx_t disp_ldq_idx[DISP_W],
  output logic disp_ld_full[DISP_W],
  output logic disp_ld_full_all,
  // store
  input wire disp_stq_t disp_st[DISP_W],
  output stq_idx_t disp_stq_idx[DISP_W],
  output logic disp_st_full[DISP_W],
  output logic disp_st_full_all,
  // branch(tail snapshotをLSU内で取らせる)
  input wire logic disp_br_valid[DISP_W],
  input wire br_tag_t disp_br_tag[DISP_W],

  // AGUから
  input wire ex_ld_t ex_ld,
  input wire ex_st_t ex_st,

  // EXから
  input wire br_update_t br_update_ff,

  // ROB
  input wire logic commit_ld[COMMIT_W],  // loadをコミットしたヨ
  input wire logic commit_st[COMMIT_W],  // storeをコミットしたヨ
  output complete_t complete_st_ff,  // addressとdata揃ったらcomplete出す
  output logic stq_store_done,  // commit済みのstoreも全部D$に書き終わった(halt用)
  output load_violation_t load_violation[COMMIT_W],  // headからk番目のloadまでについて情報提供

  // RFへ
  output lsu_wb_t wb_mem[DC_PORT_W],  // loadをRFへ

  // IQへ
  output wakeup_t slow_wakeup_mem[DC_PORT_W],

  // D$へ

  output logic dc_req_valid_ff[DC_PORT_W],
  output logic dc_req_we_ff[DC_PORT_W],
  output logic [31:0] dc_req_addr_ff[DC_PORT_W],  // ワードアドレッシング
  output logic [31:0] dc_req_wdata_ff[DC_PORT_W],
  output logic [DC_TAG_W-1:0] dc_req_tag_ff[DC_PORT_W],
  output logic [MAX_BR-1:0] dc_req_brmask_ff[DC_PORT_W],  // storeはcommit後なので'0

  input wire logic dc_req_accepted[DC_PORT_W],

  input wire logic dc_resp_valid_ff[DC_PORT_W],
  input wire logic [31:0] dc_resp_rdata_ff[DC_PORT_W],
  input wire logic [DC_TAG_W-1:0] dc_resp_tag_ff[DC_PORT_W],
  input wire logic dc_hit[DC_PORT_W],
  input wire logic [DC_TAG_W-1:0] dc_hit_tag[DC_PORT_W],

  output logic [MAX_BR-1:0] dc_br_kill_mask_ff,  // 予測ミスしていてkillすべき分岐のmask
  output logic [MAX_BR-1:0] dc_br_resolve_mask_ff,  // 予測あっていてbitを落とすべき分岐のmask
  output logic dc_kill_all_ff  // loadを全kill
);

  dc_req_t dc_req_ff[DC_PORT_W];
  dc_resp_t dc_resp[DC_PORT_W];
  lsu_tag_t dc_hit_lsu_tag[DC_PORT_W];

  always_comb begin
    for (int i = 0; i < DC_PORT_W; i++) begin
      dc_req_valid_ff[i] = dc_req_ff[i].valid;
      dc_req_we_ff[i] = dc_req_ff[i].we;
      dc_req_addr_ff[i] = dc_req_ff[i].addr;
      dc_req_wdata_ff[i] = dc_req_ff[i].wdata;
      dc_req_tag_ff[i] = dc_req_ff[i].tag;
      dc_req_brmask_ff[i] = dc_req_ff[i].brmask;

      dc_resp[i].valid = dc_resp_valid_ff[i];
      dc_resp[i].tag = lsu_tag_t'(dc_resp_tag_ff[i]);
      dc_resp[i].rdata = dc_resp_rdata_ff[i];
      dc_hit_lsu_tag[i] = lsu_tag_t'(dc_hit_tag[i]);
    end
  end

  assign dc_br_kill_mask_ff = br_update_ff.kill_mask;
  assign dc_br_resolve_mask_ff = br_update_ff.resolve_mask;

  assign dc_kill_all_ff = flush;

  older_st_t older_st[DISP_W];
  stq_mask_t stq_release_mask;
  stq_mask_t stq_data_valid;

  ldq_controller_t ldq_controller[LDQ_SIZE];
  ldq_searcher_t ldq_searcher[LDQ_SIZE];
  ldq_idx_t ldq_head_idx;
  stq_controller_t stq_controller;
  stq_cnt_t stq_cnt;
  stq_searcher_t stq_searcher[STQ_SIZE];

  // load wait table
  lwt_idx_t lwt_idx[DISP_W];
  lwt_entry_t lwt_data[DISP_W];
  logic lwt_vio_wen, lwt_fwd_wen;
  lwt_idx_t lwt_vio_widx, lwt_fwd_widx;
  stq_mask_t stq_addr_valid;
  always_comb begin
    for (int i = 0; i < DISP_W; i++) lwt_idx[i] = lwt_hash(disp_ld_pc[i]);
    for (int i = 0; i < STQ_SIZE; i++) stq_addr_valid[i] = stq_searcher[i].addr_valid;
  end

  load_wait_table #(
    .DISP_W(DISP_W)
  ) u_load_wait_table (
    .clk(clk),
    .rst(rst),
    .r_idx(lwt_idx),
    .lwt_data(lwt_data),
    .vio_w_en(lwt_vio_wen),
    .vio_w_idx(lwt_vio_widx),
    .fwd_w_en(lwt_fwd_wen),
    .fwd_w_idx(lwt_fwd_widx)
  );
  stq_fwd_t stq_fwd[STQ_SIZE];

  ldq_idx_with_valid_t
    ld_requested[DC_PORT_W], ld_resp[DC_PORT_W], ld_gone_to_wb[DC_PORT_W], ld_woken_up_by_hit[DC_PORT_W];
  logic st_requested;
  logic st_accepted;

  ld_search_t ld_search;
  st_search_t st_search;

  ldq #(
    .DISP_W  (DISP_W),
    .COMMIT_W(COMMIT_W)
  ) u_ldq (
    .clk(clk),
    .rst(rst),
    .flush(flush),
    .disp_ld(disp_ld),
    .lwt_idx(lwt_idx),
    .lwt_data(lwt_data),
    .lwt_vio_wen(lwt_vio_wen),
    .lwt_vio_widx(lwt_vio_widx),
    .lwt_fwd_wen_ff(lwt_fwd_wen),
    .lwt_fwd_widx_ff(lwt_fwd_widx),
    .stq_addr_valid(stq_addr_valid),
    .disp_ldq_idx(disp_ldq_idx),
    .disp_full(disp_ld_full),
    .disp_full_all(disp_ld_full_all),
    .older_st(older_st),
    .stq_release_mask(stq_release_mask),
    .stq_data_valid_ff(stq_data_valid),
    .disp_br_valid(disp_br_valid),
    .disp_br_tag(disp_br_tag),
    .ex_ld(ex_ld),
    .ex_st(ex_st),
    .ld_search(ld_search),
    .st_search(st_search),
    .ld_requested(ld_requested),
    .ld_resp(ld_resp),
    .ld_gone_to_wb(ld_gone_to_wb),
    .ld_woken_up_by_hit(ld_woken_up_by_hit),
    .br_update_ff(br_update_ff),
    .commit_ld(commit_ld),
    .ldq_controller_ff(ldq_controller),
    .ldq_searcher_ff(ldq_searcher),
    .ldq_head_idx(ldq_head_idx),
    .load_violation(load_violation)
  );

  stq #(
    .DISP_W  (DISP_W),
    .COMMIT_W(COMMIT_W)
  ) u_stq (
    .clk(clk),
    .rst(rst),
    .flush(flush),
    .disp_st(disp_st),
    .disp_stq_idx(disp_stq_idx),
    .disp_full(disp_st_full),
    .disp_full_all(disp_st_full_all),
    .older_st(older_st),
    .stq_release_mask(stq_release_mask),
    .disp_br_valid(disp_br_valid),
    .disp_br_tag(disp_br_tag),
    .ex_st(ex_st),
    .st_requested(st_requested),
    .st_accepted(st_accepted),
    .br_update_ff(br_update_ff),
    .commit_st(commit_st),
    .stq_controller(stq_controller),
    .stq_cnt(stq_cnt),
    .stq_searcher_ff(stq_searcher),
    .stq_fwd_ff(stq_fwd),
    .stq_data_valid_ff(stq_data_valid),
    .complete_st_ff(complete_st_ff),
    .stq_store_done(stq_store_done)
  );

  lsu_controller u_lsu_controller (
    .clk(clk),
    .rst(rst),
    .flush(flush),
    .br_update_ff(br_update_ff),
    .ldq(ldq_controller),
    .ldq_head_idx(ldq_head_idx),
    .head_store(stq_controller),
    .stq_cnt(stq_cnt),
    .ld_requested(ld_requested),
    .ld_resp(ld_resp),
    .ld_gone_to_wb(ld_gone_to_wb),
    .ex_ld(ex_ld),
    .st_requested(st_requested),
    .st_accepted(st_accepted),
    .stq_fwd(stq_fwd),
    .wb_mem(wb_mem),
    .slow_wakeup_mem(slow_wakeup_mem),
    .dc_req_ff(dc_req_ff),
    .dc_accepted(dc_req_accepted),
    .dc_resp(dc_resp),
    .dc_hit(dc_hit),
    .dc_hit_tag(dc_hit_lsu_tag),
    .ld_woken_up_by_hit(ld_woken_up_by_hit)
  );

  lsu_searcher u_lsu_searcher (
    .clk(clk),
    .rst(rst),
    .flush(flush),
    .ldq(ldq_searcher),
    .stq(stq_searcher),
    .ex_ld(ex_ld),
    .ex_st(ex_st),
    .ld_search(ld_search),
    .st_search(st_search),
    .stq_release_mask(stq_release_mask)
  );

endmodule

`default_nettype wire
