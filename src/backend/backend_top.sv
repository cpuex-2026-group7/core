`timescale 1ns / 1ps
`default_nettype none

module backend_top
  import types::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import iq_types::*;
  import rr_types::*;
  import ex_types::*;
  import rob_types::*;
  import lsu_types::*;
#(
  parameter int SIZE_I = DEFAULT_IQ_SIZE_I,
  parameter int SIZE_F = DEFAULT_IQ_SIZE_F,
  parameter int SIZE_MEM = DEFAULT_IQ_SIZE_MEM,
  parameter int DISPATCH_W_I = DISPATCH_W,
  parameter int DISPATCH_W_F = DISPATCH_W,
  parameter int DISPATCH_W_MEM = DISPATCH_W,
  parameter int LSU_DISP_W = DISPATCH_W,
  parameter int COMMIT_W = DISPATCH_W
) (
  input wire logic clk,
  input wire logic rst,
  input wire logic flush, // loadの順序違反でflush(ROBのFF)

  // dispatchからIQへ
  input wire logic disp_valid_i[DISPATCH_W_I],
  input wire disp_uop_t disp_uop_i[DISPATCH_W_I],
  output logic disp_full_i_ff,

  input wire logic disp_valid_f[DISPATCH_W_F],
  input wire disp_uop_t disp_uop_f[DISPATCH_W_F],
  output logic disp_full_f_ff,

  input wire logic disp_valid_mem[DISPATCH_W_MEM],
  input wire disp_uop_t disp_uop_mem[DISPATCH_W_MEM],
  output logic disp_full_mem_ff,

  // dispatchからLSUへ(スロットが小さい方が古い)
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

  // 全体へ
  output br_update_t br_update_ff,

  // ROB
  output complete_t complete_idx[COMPLETE_EU_W],
  output complete_t complete_st_ff,
  output logic stq_store_done,
  output load_violation_t load_violation[COMMIT_W],
  input wire logic commit_ld[COMMIT_W],
  input wire logic commit_st[COMMIT_W],

  // D$
  output logic dc_req_valid_ff[DC_PORT_W],
  output logic dc_req_we_ff[DC_PORT_W],
  output logic [31:0] dc_req_addr_ff[DC_PORT_W],
  output logic [31:0] dc_req_wdata_ff[DC_PORT_W],
  output logic [DC_TAG_W-1:0] dc_req_tag_ff[DC_PORT_W],
  output logic [MAX_BR-1:0] dc_req_brmask_ff[DC_PORT_W],

  input wire logic dc_req_accepted[DC_PORT_W],

  input wire logic dc_resp_valid_ff[DC_PORT_W],
  input wire logic [31:0] dc_resp_rdata_ff[DC_PORT_W],
  input wire logic [DC_TAG_W-1:0] dc_resp_tag_ff[DC_PORT_W],
  input wire logic dc_hit[DC_PORT_W],
  input wire logic [DC_TAG_W-1:0] dc_hit_tag[DC_PORT_W],

  output logic [MAX_BR-1:0] dc_br_kill_mask_ff,
  output logic [MAX_BR-1:0] dc_br_resolve_mask_ff,
  output logic dc_kill_all_ff,

  input wire logic  boot_imem_we,
  input wire addr_t boot_imem_addr,
  input wire word_t boot_imem_wdata
);

  // IQ -> RR
  iq_rr_t rr_i_ff[2];
  i_payload_t rr_payload_i_ff[2];
  iq_rr_t rr_f_ff[1];
  f_payload_t rr_payload_f_ff[1];
  iq_rr_t rr_mem_ff[2];
  mem_payload_t rr_payload_mem_ff[2];
  logic [1:0] rr_issue_part_mem_ff[2];

  // RR -> EX
  rr_ex_i_t rr_ex_i[2];
  rr_ex_f_t rr_ex_f[1];
  rr_ex_mem_t rr_ex_mem[2];

  // EX, LSU -> WB
  ex_wb_t wb_i_int[2];
  ex_wb_t wb_f_float;
  ex_wb_t wb_f_int;
  ex_wb_t bypass_f_float;
  ex_wb_t wb_mem[DC_PORT_W];

  // LDQとMEM IQには同じスロットでdispatchされる
  pc_t disp_ld_pc[LSU_DISP_W];
  always_comb begin
    for (int i = 0; i < LSU_DISP_W; i++) disp_ld_pc[i] = disp_uop_mem[i].pc;
  end

  // EX -> LSU
  ex_ld_t ex_ld;
  ex_st_t ex_st;

  // EX, LSU -> IQ
  wakeup_t slow_wakeup_mem[DC_PORT_W];

  iq_top #(
    .SIZE_I(SIZE_I),
    .SIZE_F(SIZE_F),
    .SIZE_MEM(SIZE_MEM),
    .DISPATCH_W_I(DISPATCH_W_I),
    .DISPATCH_W_F(DISPATCH_W_F),
    .DISPATCH_W_MEM(DISPATCH_W_MEM)
  ) u_iq_top (
    .clk(clk),
    .rst(rst),
    .flush(flush),
    .disp_valid_i(disp_valid_i),
    .disp_uop_i(disp_uop_i),
    .disp_full_i_ff(disp_full_i_ff),
    .disp_valid_f(disp_valid_f),
    .disp_uop_f(disp_uop_f),
    .disp_full_f_ff(disp_full_f_ff),
    .disp_valid_mem(disp_valid_mem),
    .disp_uop_mem(disp_uop_mem),
    .disp_full_mem_ff(disp_full_mem_ff),
    .slow_wakeup_mem(slow_wakeup_mem),
    .br_update_ff(br_update_ff),
    .rr_i_ff(rr_i_ff),
    .rr_payload_i_ff(rr_payload_i_ff),
    .rr_f_ff(rr_f_ff),
    .rr_payload_f_ff(rr_payload_f_ff),
    .rr_mem_ff(rr_mem_ff),
    .rr_payload_mem_ff(rr_payload_mem_ff),
    .rr_issue_part_mem_ff(rr_issue_part_mem_ff)
  );

  rf_top u_rf_top (
    .clk(clk),
    .flush(flush),
    .rr_i_ff(rr_i_ff),
    .rr_payload_i_ff(rr_payload_i_ff),
    .rr_f_ff(rr_f_ff),
    .rr_payload_f_ff(rr_payload_f_ff),
    .rr_mem_ff(rr_mem_ff),
    .rr_payload_mem_ff(rr_payload_mem_ff),
    .rr_issue_part_mem_ff(rr_issue_part_mem_ff),
    .rr_ex_i(rr_ex_i),
    .rr_ex_f(rr_ex_f),
    .rr_ex_mem(rr_ex_mem),
    .wb_i_int(wb_i_int),
    .wb_f_float(wb_f_float),
    .wb_f_int(wb_f_int),
    .bypass_f_float(bypass_f_float),
    .wb_mem(wb_mem),
    .complete_idx(complete_idx),
    .br_update_ff(br_update_ff),
    .boot_imem_we(boot_imem_we),
    .boot_imem_addr(boot_imem_addr),
    .boot_imem_wdata(boot_imem_wdata)
  );

  ex_top u_ex_top (
    .clk(clk),
    .rst(rst),
    .flush(flush),
    .rr_ex_i(rr_ex_i),
    .rr_ex_f(rr_ex_f),
    .rr_ex_mem(rr_ex_mem),
    .wb_i_int(wb_i_int),
    .wb_f_float(wb_f_float),
    .wb_f_int(wb_f_int),
    .bypass_f_float(bypass_f_float),
    .ex_ld(ex_ld),
    .ex_st(ex_st),
    .br_update_ff(br_update_ff)
  );

  lsu_top #(
    .DISP_W  (LSU_DISP_W),
    .COMMIT_W(COMMIT_W)
  ) u_lsu_top (
    .clk(clk),
    .rst(rst),
    .flush(flush),
    .disp_ld(disp_ld),
    .disp_ld_pc(disp_ld_pc),
    .disp_ldq_idx(disp_ldq_idx),
    .disp_ld_full(disp_ld_full),
    .disp_ld_full_all(disp_ld_full_all),
    .disp_st(disp_st),
    .disp_stq_idx(disp_stq_idx),
    .disp_st_full(disp_st_full),
    .disp_st_full_all(disp_st_full_all),
    .disp_br_valid(disp_br_valid),
    .disp_br_tag(disp_br_tag),
    .ex_ld(ex_ld),
    .ex_st(ex_st),
    .br_update_ff(br_update_ff),
    .commit_ld(commit_ld),
    .commit_st(commit_st),
    .complete_st_ff(complete_st_ff),
    .stq_store_done(stq_store_done),
    .load_violation(load_violation),
    .wb_mem(wb_mem),
    .slow_wakeup_mem(slow_wakeup_mem),
    .dc_req_valid_ff(dc_req_valid_ff),
    .dc_req_we_ff(dc_req_we_ff),
    .dc_req_addr_ff(dc_req_addr_ff),
    .dc_req_wdata_ff(dc_req_wdata_ff),
    .dc_req_tag_ff(dc_req_tag_ff),
    .dc_req_brmask_ff(dc_req_brmask_ff),
    .dc_req_accepted(dc_req_accepted),
    .dc_resp_valid_ff(dc_resp_valid_ff),
    .dc_resp_rdata_ff(dc_resp_rdata_ff),
    .dc_resp_tag_ff(dc_resp_tag_ff),
    .dc_hit(dc_hit),
    .dc_hit_tag(dc_hit_tag),
    .dc_br_kill_mask_ff(dc_br_kill_mask_ff),
    .dc_br_resolve_mask_ff(dc_br_resolve_mask_ff),
    .dc_kill_all_ff(dc_kill_all_ff)
  );

endmodule

`default_nettype wire
