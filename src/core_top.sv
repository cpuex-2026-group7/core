`timescale 1ns / 1ps
`default_nettype none

module core_top #(
    parameter int CLK_HZ = 80_000_000,  // コアで使う周波数
    parameter bit SIM_MODE = 1'b0  // memory用
) (
    input  wire logic CLK100MHZ,
    input  wire logic CPU_RESETN,
    input  wire logic UART_TXD_IN,
    output logic      UART_RXD_OUT,

    // DDR2用
    output wire [12:0] ddr2_addr,
    output wire [ 2:0] ddr2_ba,
    output wire        ddr2_cas_n,
    output wire [ 0:0] ddr2_ck_n,
    output wire [ 0:0] ddr2_ck_p,
    output wire [ 0:0] ddr2_cke,
    output wire        ddr2_ras_n,
    output wire        ddr2_we_n,
    inout  wire [15:0] ddr2_dq,
    inout  wire [ 1:0] ddr2_dqs_n,
    inout  wire [ 1:0] ddr2_dqs_p,
    output wire [ 0:0] ddr2_cs_n,
    output wire [ 1:0] ddr2_dm,
    output wire [ 0:0] ddr2_odt,

    // i_mem
    output types::pc_t i_mem_addr[FETCH_W],
    input wire isa::instr_t i_mem_rdata[FETCH_W]
);
  localparam int DC_TAG_W = lsu_types::DC_TAG_W;
  localparam int MAX_BR   = ooo_types::MAX_BR;

  // クロック生成
  logic clk, mig_clk, locked;
  clk_wiz_core clk_gen (
      .clk_out1(clk),
      .clk_out2(mig_clk),
      .reset(1'b0),
      .locked(locked),  // 1のときクロックが安定中
      .clk_in1(CLK100MHZ)
  );

  // リセット
  logic rstn_ff;
  async_to_sync #(
      .W(1)
  ) sync_reset (
      .clk  (clk),
      .async(CPU_RESETN),
      .sync (rstn_ff)
  );

  logic mem_rstn_ff, core_rst_ff, boot_done;
  always_ff @(posedge clk) begin
    mem_rstn_ff <= rstn_ff && locked;
    core_rst_ff <= !(rstn_ff && locked) || !boot_done;
  end

  // D$
  logic dc_req_valid_ff;
  logic dc_req_we_ff;
  logic [31:0] dc_req_addr_ff;
  logic [31:0] dc_req_wdata_ff;
  logic [DC_TAG_W-1:0] dc_req_tag_ff;
  logic [MAX_BR-1:0] dc_req_brmask_ff;
  logic dc_req_accepted;
  logic dc_resp_valid_ff;
  logic dc_resp_ack_ff;
  logic [31:0] dc_resp_rdata_ff;
  logic [DC_TAG_W-1:0] dc_resp_tag_ff;
  logic [MAX_BR-1:0] dc_br_kill_mask_ff;
  logic [MAX_BR-1:0] dc_br_resolve_mask_ff;
  logic dc_kill_all_ff;

  // backend -> frontend
  ooo_types::br_update_t br_update_ff;

  // frontend -> decoder
  frontend_pkg::fetchq_entry_t fetchq_dout[ooo_types::DISPATCH_W];

  frontend_top #(
      .RAS_SIZE(RAS_SIZE),
      .GHR_ENTRY(GHR_ENTRY),
      .FETCHQ_IDX_WIDTH(FETCHQ_IDX_WIDTH),
      .RESET_PC(RESET_PC),
      .RA(RA)
  ) u_frontend_top (
      .clk(clk),
      .rst(core_rst_ff),
      .fetch_pcs(i_mem_addr),
      .fetch_en(),  // necessary?
      .instrs(i_mem_rdata),
      .br_update(br_update_ff),
      .req_stall(),  // necessary?
      .fetchq_dout(fetchq_dout),
      .fetchq_pop(),
      .fetchq_valid(),
      .ftq_pop(),
      .ftq_head_pc_lsb(),
      .ftq_head_last_br_lane(),
      .ghr_push_comm(),
      .excp(),
      .excp_pc(),
      .gshare_upd_taken(),
      .gshare_upd_valid()
  );

  decoder u_decoder (
      .clk(clk),
      .rst(core_rst_ff),
      .flush(),
      .stall(),
      .bubble(),
      .resolve_mask(),
      .fetchq_valid(),
      .fetchq_out(),
      .dec_valid(),
      .dec_uop(),
      .ldst(),
      .rd_reqr(),
      .rs1_reqr(),
      .rs2_reqr(),
      .br_alive(),
      .snapshot(),
      .ss_brtag(),
      .req_alloc()
  );

  rename_top #(
      .NUM_PHYS_REGS(NUM_PHYS_REGS),
      .NUM_LOGICAL_REGS(NUM_LOGICAL_REGS)
  ) u_rename_top (
      .clk(clk),
      .rst(core_rst_ff),
      .mispredict(),
      .mis_brtag(),
      .excp(),
      .rd_reqr(),
      .rs1_reqr(),
      .rs2_reqr(),
      .br_alive(),
      .snapshot(),
      .ss_brtag(),
      .req_alloc(),
      .dec_valid_after_FF(),
      .dec_uop_after_FF(),
      .ldst_after_FF(),
      .dispatch_stall(),
      .freelist_stall(),
      .rename_stall(),
      .disp_valid_i(),
      .disp_uop_i(),
      .disp_full_i(),
      .disp_valid_mem(),
      .diso_uop_mem(),
      .disp_full_mem(),
      .disp_valid_f(),
      .disp_uop_f(),
      .disp_full_f(),
      .disp_ld(),
      .disp_ldq_idx(),
      .disp_ld_full(),
      .disp_st(),
      .disp_stq_idx(),
      .disp_st_full(),
      .disp_br_valid(),
      .disp_br_tag(),
      .rob_ready(),
      .rob_tail(),
      .disp_stale(),
      .disp_uops(),
      .disp_valid(),
      .disp_ldst(),
      .req_return(),
      .rmt_comm_key_reqw(),
      .rmt_comm_value_reqw(),
      .rmt_comm_valid_reqw()
  );

  rob #(
      .WB_W(WB_W)
  ) u_rob (
      .clk(clk),
      .rst(core_rst_ff),
      .br_update(),
      .excp(),
      .excp_pc(),
      .ready(),
      .valid(),
      .rob_tail_o(),
      .dis_mask(),
      .dis_uops(),
      .dis_ldst(),
      .dis_stale_pdst(),
      .wb_comp(),
      .load_violation(),
      .stq_empty(),
      .commit_ld(),
      .commit_st(),
      .com_mask(),
      .com_ldst(),
      .com_rd(),
      .com_rd_valid(),
      .com_stale_pdst(),
      .ftq_head_pc_lsb(),
      .ftq_head_last_br_lane(),
      .ftq_pop(),
      .ghr_push_comm(),
      .gshare_upd_taken(),
      .gshare_upd_valid(),
      .halted(),
      .com_pc()
  );

  backend_top u_backend_top (
      .clk(clk),
      .rst(core_rst_ff),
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

  mem_top #(
      .CORE_CLK_HZ(CLK_HZ),
      .DC_TAG_W(DC_TAG_W),
      .MAX_BR(MAX_BR),
      .SIM_MODE(SIM_MODE)
  ) u_mem_top (
      .ddr2_addr(ddr2_addr),
      .ddr2_ba(ddr2_ba),
      .ddr2_cas_n(ddr2_cas_n),
      .ddr2_ck_n(ddr2_ck_n),
      .ddr2_ck_p(ddr2_ck_p),
      .ddr2_cke(ddr2_cke),
      .ddr2_ras_n(ddr2_ras_n),
      .ddr2_we_n(ddr2_we_n),
      .ddr2_dq(ddr2_dq),
      .ddr2_dqs_n(ddr2_dqs_n),
      .ddr2_dqs_p(ddr2_dqs_p),
      .ddr2_cs_n(ddr2_cs_n),
      .ddr2_dm(ddr2_dm),
      .ddr2_odt(ddr2_odt),
      .clk(clk),
      .mig_clk(mig_clk),
      .rstn(mem_rstn_ff),
      .uart_txd_in(UART_TXD_IN),
      .uart_rxd_out(UART_RXD_OUT),
      .boot_done(boot_done),
      .dc_req_valid_ff(dc_req_valid_ff),
      .dc_req_we_ff(dc_req_we_ff),
      .dc_req_addr_ff(dc_req_addr_ff),
      .dc_req_wdata_ff(dc_req_wdata_ff),
      .dc_req_tag_ff(dc_req_tag_ff),
      .dc_req_brmask_ff(dc_req_brmask_ff),
      .dc_br_kill_mask_ff(dc_br_kill_mask_ff),
      .dc_br_resolve_mask_ff(dc_br_resolve_mask_ff),
      .dc_kill_all_ff(dc_kill_all_ff),
      .dc_req_accepted(dc_req_accepted),
      .dc_resp_valid_ff(dc_resp_valid_ff),
      .dc_resp_ack_ff(dc_resp_ack_ff),
      .dc_resp_rdata_ff(dc_resp_rdata_ff),
      .dc_resp_tag_ff(dc_resp_tag_ff)
  );
endmodule

`default_nettype wire
