`timescale 1ns / 1ps
`default_nettype none

module core_top #(
    parameter int CLK_HZ = 80_000_000,  // コアで使う周波数
    parameter bit SIM_MODE = 1'b0,  // memory用
    // Frontend
    parameter int RAS_SIZE = frontend_pkg::DEFAULT_RAS_SIZE,
    parameter int GHR_ENTRY = frontend_pkg::DEFAULT_GHR_ENTRY,
    parameter int FETCHQ_IDX_WIDTH = frontend_pkg::DEFAULT_FETCHQ_IDX_WIDTH,
    parameter types::pc_t RESET_PC = frontend_pkg::DEFAULT_RESET_PC,
    parameter int RA = isa::RA,
    // Backend (IQ)
    parameter int IQ_SIZE_I = iq_types::DEFAULT_IQ_SIZE_I,
    parameter int IQ_SIZE_MEM = iq_types::DEFAULT_IQ_SIZE_MEM,
    parameter int IQ_SIZE_F = iq_types::DEFAULT_IQ_SIZE_F
) (
    input  wire logic CLK100MHZ,
    input  wire logic CPU_RESETN,
    input  wire logic UART_TXD_IN,
    output logic      UART_RXD_OUT,

    // 7セグメントLED用
    output logic [7:0] AN,
    output logic       CA,
    output logic       CB,
    output logic       CC,
    output logic       CD,
    output logic       CE,
    output logic       CF,
    output logic       CG,
    output logic       DP,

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
    output wire [ 0:0] ddr2_odt
);
  // パッケージ由来のアーキテクチャ / I/F 定数 (SSOT)
  localparam int FETCH_W        = frontend_pkg::FETCH_W;
  localparam int DISPATCH_W     = ooo_types::DISPATCH_W;
  localparam int MAX_BR         = ooo_types::MAX_BR;
  localparam int DC_TAG_W       = lsu_types::DC_TAG_W;
  localparam int NUM_PHYS_REGS  = ooo_types::PREG_NUM_INT;   // freelist は INT == FLOAT 前提
  localparam int NUM_LOGIC_REGS = ooo_types::LREG_NUM;
  localparam int COMPLETE_EU_W  = rob_types::COMPLETE_EU_W;
  localparam int WB_W           = rob_types::COMPLETE_W;

  // クロック生成
  logic clk, mig_clk, locked;
  clk_wiz_core u_clk_wiz_core (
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
  ) u_async_to_sync_reset (
      .clk  (clk),
      .async(CPU_RESETN),
      .sync (rstn_ff)
  );

  // locked
  logic locked_ff;
  async_to_sync #(
      .W(1)
  ) u_async_to_sync_locked (
      .clk  (clk),
      .async(locked),
      .sync (locked_ff)
  );

  logic mem_rstn_ff, core_rst_ff, boot_done;
  always_ff @(posedge clk) begin
    mem_rstn_ff <= rstn_ff && locked_ff;
    core_rst_ff <= !(rstn_ff && locked_ff) || !boot_done;
  end

  // 即値埋め込み用
  logic boot_imem_we;
  logic [31:0] boot_imem_addr;
  logic [31:0] boot_imem_wdata;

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

  // frontend -> decoder
  frontend_pkg::fetchq_entry_t fetchq_dout[DISPATCH_W];
  logic [DISPATCH_W-1:0] fetchq_valid;

  // rename -> frontend/decoder
  logic dispatch_stall, freelist_stall, rename_stall;

  // frontend -> rob
  frontend_pkg::fetch_lane_t ftq_head_pc_lsb;
  frontend_pkg::fetch_lane_t ftq_head_last_br_lane;

  // rob -> frontend
  logic ftq_pop;
  frontend_pkg::ghr_push_t ghr_push_comm;
  types::pc_t excp_pc;
  logic [FETCH_W-1:0] gshare_upd_taken;
  logic [FETCH_W-1:0] gshare_upd_valid;

  // rob -> broadcast
  logic excp;

  // backend -> broadcast
  ooo_types::br_update_t br_update_ff;

  // decoder -> rename,rob
  logic [DISPATCH_W-1:0] dec_valid;
  uop_types::dec_uop_t dec_uop[DISPATCH_W];
  types::rf_idx_t dec_ldst[DISPATCH_W];

  // decoder -> rename
  types::rf_idx_t dec_rd_reqr[DISPATCH_W];
  types::rf_idx_t dec_rs1_reqr[DISPATCH_W];
  types::rf_idx_t dec_rs2_reqr[DISPATCH_W];
  logic dec_snapshot[DISPATCH_W];
  ooo_types::br_tag_t dec_ss_brtag[DISPATCH_W];
  ooo_types::preg_type_t dec_req_alloc[DISPATCH_W];

  // rob -> rename(dispatch)
  logic rob_ready;
  ooo_types::rob_row_t rob_tail;

  // rob -> rename(freelist, rmt)
  ooo_types::preg_t com_stale_pdst[DISPATCH_W];
  types::rf_idx_t com_ldst[DISPATCH_W];
  ooo_types::preg_t com_rd[DISPATCH_W];
  logic [DISPATCH_W-1:0] com_rd_valid;

  // rename(dispatch) -> rob
  logic [DISPATCH_W-1:0] dis_mask;
  uop_types::disp_uop_t dis_uops[DISPATCH_W];
  types::rf_idx_t dis_ldst[DISPATCH_W];
  ooo_types::preg_t dis_stale_pdst[DISPATCH_W];

  // rename(dispatch) <-> backend(iq)
  logic disp_valid_i[DISPATCH_W];
  uop_types::disp_uop_t disp_uop_i[DISPATCH_W];
  logic disp_full_i_ff;

  logic disp_valid_mem[DISPATCH_W];
  uop_types::disp_uop_t disp_uop_mem[DISPATCH_W];
  logic disp_full_mem_ff;

  logic disp_valid_f[DISPATCH_W];
  uop_types::disp_uop_t disp_uop_f[DISPATCH_W];
  logic disp_full_f_ff;

  // rename(dispatch) <-> backend(lsu)
  lsu_types::disp_ldq_t disp_ld[DISPATCH_W];
  ooo_types::ldq_idx_t disp_ldq_idx[DISPATCH_W];
  logic disp_ld_full[DISPATCH_W];
  logic disp_ld_full_all;
  lsu_types::disp_stq_t disp_st[DISPATCH_W];
  ooo_types::stq_idx_t disp_stq_idx[DISPATCH_W];
  logic disp_st_full[DISPATCH_W];
  logic disp_st_full_all;
  logic disp_br_valid[DISPATCH_W];
  ooo_types::br_tag_t disp_br_tag[DISPATCH_W];

  // lsu -> rob
  rob_types::complete_t complete_idx[COMPLETE_EU_W];
  rob_types::complete_t complete_st;
  logic stq_store_done;
  rob_types::load_violation_t load_violation[DISPATCH_W];
  logic commit_ld[DISPATCH_W];
  logic commit_st[DISPATCH_W];

  // i_mem
  types::pc_t i_mem_addr[FETCH_W];
  isa::instr_t i_mem_rdata[FETCH_W];
  logic i_mem_fetch_en;
  logic i_mem_req_stall;

`ifdef ADHOC_SINGLE_PORT_IMEM
  // 1-port / en 無し IMEM を req_stall でシリアライズして FETCH_W-way へ橋渡しする暫定 FSM
  localparam int IMEM_ADDR_PAD_W = 32 - $bits(types::pc_t);
  logic [31:0] imem_single_addr;
  logic [31:0] imem_single_rdata;

  typedef enum logic [1:0] {
    IMEM_S_IDLE,
    IMEM_S_GATHER,
    IMEM_S_READY,
    IMEM_S_HOLD
  } imem_bridge_state_t;

  imem_bridge_state_t imem_state;
  frontend_pkg::fetch_lane_t imem_lane_cnt;
  types::pc_t imem_f1_pcs[FETCH_W];
  isa::instr_t imem_instr_buf[FETCH_W];
  logic imem_flush;

  assign imem_flush = excp || br_update_ff.mispredict;
  assign i_mem_req_stall = (imem_state == IMEM_S_GATHER);

  always_comb begin : calc_imem_single_addr
    if (imem_state == IMEM_S_GATHER) begin
      imem_single_addr = {{IMEM_ADDR_PAD_W{1'b0}}, imem_f1_pcs[imem_lane_cnt]};
    end else begin
      imem_single_addr = {{IMEM_ADDR_PAD_W{1'b0}}, i_mem_addr[0]};
    end
  end

  always_comb begin : calc_imem_rdata
    for (int i = 0; i < FETCH_W; i++) begin
      unique case (imem_state)
        IMEM_S_READY: begin
          if (i == FETCH_W - 1) begin
            i_mem_rdata[i] = isa::instr_t'(imem_single_rdata);
          end else begin
            i_mem_rdata[i] = imem_instr_buf[i];
          end
        end
        IMEM_S_HOLD: begin
          i_mem_rdata[i] = imem_instr_buf[i];
        end
        default: begin
          i_mem_rdata[i] = '0;
        end
      endcase
    end
  end

  always_ff @(posedge clk) begin : update_imem_bridge
    if (core_rst_ff) begin
      imem_state <= IMEM_S_IDLE;
      imem_lane_cnt <= '0;
      for (int i = 0; i < FETCH_W; i++) begin
        imem_f1_pcs[i] <= '0;
        imem_instr_buf[i] <= '0;
      end
    end else if (imem_flush) begin
      imem_state <= IMEM_S_IDLE;
      imem_lane_cnt <= '0;
    end else begin
      unique case (imem_state)
        IMEM_S_IDLE: begin
          if (i_mem_fetch_en) begin
            imem_f1_pcs <= i_mem_addr;
            if (FETCH_W > 1) begin
              imem_state <= IMEM_S_GATHER;
              imem_lane_cnt <= frontend_pkg::fetch_lane_t'(1);
            end else begin
              imem_state <= IMEM_S_READY;
            end
          end
        end

        IMEM_S_GATHER: begin
          imem_instr_buf[imem_lane_cnt-frontend_pkg::fetch_lane_t'(1)] <= isa::instr_t'(imem_single_rdata);
          if (imem_lane_cnt == frontend_pkg::fetch_lane_t'(FETCH_W - 1)) begin
            imem_state <= IMEM_S_READY;
          end else begin
            imem_lane_cnt <= imem_lane_cnt + frontend_pkg::fetch_lane_t'(1);
          end
        end

        IMEM_S_READY: begin
          if (i_mem_fetch_en) begin
            imem_f1_pcs <= i_mem_addr;
            if (FETCH_W > 1) begin
              imem_state <= IMEM_S_GATHER;
              imem_lane_cnt <= frontend_pkg::fetch_lane_t'(1);
            end else begin
              imem_state <= IMEM_S_READY;
            end
          end else begin
            imem_instr_buf[FETCH_W-1] <= isa::instr_t'(imem_single_rdata);
            imem_state <= IMEM_S_HOLD;
          end
        end

        IMEM_S_HOLD: begin
          if (i_mem_fetch_en) begin
            imem_f1_pcs <= i_mem_addr;
            if (FETCH_W > 1) begin
              imem_state <= IMEM_S_GATHER;
              imem_lane_cnt <= frontend_pkg::fetch_lane_t'(1);
            end else begin
              imem_state <= IMEM_S_READY;
            end
          end
        end
      endcase
    end
  end
`else
  assign i_mem_req_stall = 1'b0;
`endif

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
      .fetch_en(i_mem_fetch_en),
      .instrs(i_mem_rdata),
      .br_update(br_update_ff),
      .req_stall(i_mem_req_stall),
      .fetchq_dout(fetchq_dout),
      .fetchq_pop(!rename_stall),
      .fetchq_valid(fetchq_valid),
      .ftq_pop(ftq_pop),
      .ftq_head_pc_lsb(ftq_head_pc_lsb),
      .ftq_head_last_br_lane(ftq_head_last_br_lane),
      .ghr_push_comm(ghr_push_comm),
      .excp(excp),
      .excp_pc(excp_pc),
      .gshare_upd_taken(gshare_upd_taken),
      .gshare_upd_valid(gshare_upd_valid)
  );

  decoder #(
      .DISPATCH_W(DISPATCH_W)
  ) u_decoder (
      .clk(clk),
      .rst(core_rst_ff),
      .flush(excp || br_update_ff.mispredict),
      .stall(dispatch_stall),
      .bubble(freelist_stall),
      .resolve_mask(br_update_ff.resolve_mask),
      .fetchq_valid(fetchq_valid),
      .fetchq_out(fetchq_dout),
      .dec_valid(dec_valid),
      .dec_uop(dec_uop),
      .ldst(dec_ldst),
      .rd_reqr(dec_rd_reqr),
      .rs1_reqr(dec_rs1_reqr),
      .rs2_reqr(dec_rs2_reqr),
      .snapshot(dec_snapshot),
      .ss_brtag(dec_ss_brtag),
      .req_alloc(dec_req_alloc)
  );

  rename_top #(
      .NUM_PHYS_REGS(NUM_PHYS_REGS),
      .NUM_LOGIC_REGS(NUM_LOGIC_REGS),
      .DISPATCH_W(DISPATCH_W),
      .DISPATCH_W_I(DISPATCH_W),
      .DISPATCH_W_MEM(DISPATCH_W),
      .DISPATCH_W_F(DISPATCH_W)
  ) u_rename_top (
      .clk(clk),
      .rst(core_rst_ff),
      .mispredict(br_update_ff.mispredict),
      .mis_brtag(br_update_ff.tag),
      .excp(excp),
      .rd_reqr(dec_rd_reqr),
      .rs1_reqr(dec_rs1_reqr),
      .rs2_reqr(dec_rs2_reqr),
      .snapshot(dec_snapshot),
      .ss_brtag(dec_ss_brtag),
      .req_alloc(dec_req_alloc),
      .dec_valid_after_FF(dec_valid),
      .dec_uop_after_FF(dec_uop),
      .ldst_after_FF(dec_ldst),
      .dispatch_stall(dispatch_stall),
      .freelist_stall(freelist_stall),
      .rename_stall(rename_stall),
      .disp_valid_i(disp_valid_i),
      .disp_uop_i(disp_uop_i),
      .disp_full_i(disp_full_i_ff),
      .disp_valid_mem(disp_valid_mem),
      .disp_uop_mem(disp_uop_mem),
      .disp_full_mem(disp_full_mem_ff),
      .disp_valid_f(disp_valid_f),
      .disp_uop_f(disp_uop_f),
      .disp_full_f(disp_full_f_ff),
      .disp_ld(disp_ld),
      .disp_ldq_idx(disp_ldq_idx),
      .disp_ld_full(disp_ld_full_all),
      .disp_st(disp_st),
      .disp_stq_idx(disp_stq_idx),
      .disp_st_full(disp_st_full_all),
      .disp_br_valid(disp_br_valid),
      .disp_br_tag(disp_br_tag),
      .rob_ready(rob_ready),
      .rob_tail(rob_tail),
      .disp_stale(dis_stale_pdst),
      .disp_uops(dis_uops),
      .disp_valid(dis_mask),
      .disp_ldst(dis_ldst),
      .req_return(com_stale_pdst),
      .rmt_comm_key_reqw(com_ldst),
      .rmt_comm_value_reqw(com_rd),
      .rmt_comm_valid_reqw(com_rd_valid)
  );

  rob #(
      .DISPATCH_W(DISPATCH_W),
      .WB_W(WB_W)
  ) u_rob (
      .clk(clk),
      .rst(core_rst_ff),
      .br_update(br_update_ff),
      .excp(excp),
      .excp_pc(excp_pc),
      .ready(rob_ready),
      .valid(),  // necessary?
      .rob_tail_o(rob_tail),
      .dis_mask(dis_mask),
      .dis_uops(dis_uops),
      .dis_ldst(dis_ldst),
      .dis_stale_pdst(dis_stale_pdst),
      .wb_comp({complete_idx, complete_st}),
      .load_violation(load_violation),
      .stq_store_done(stq_store_done),
      .commit_ld(commit_ld),
      .commit_st(commit_st),
      .com_mask(),  // necessary?
      .com_ldst(com_ldst),
      .com_rd(com_rd),
      .com_rd_valid(com_rd_valid),
      .com_stale_pdst(com_stale_pdst),
      .ftq_head_pc_lsb(ftq_head_pc_lsb),
      .ftq_head_last_br_lane(ftq_head_last_br_lane),
      .ftq_pop(ftq_pop),
      .ghr_push_comm(ghr_push_comm),
      .gshare_upd_taken(gshare_upd_taken),
      .gshare_upd_valid(gshare_upd_valid),
      .halted(),  // debug
      .com_pc()  // debug
  );

  backend_top #(
      .SIZE_I(IQ_SIZE_I),
      .SIZE_MEM(IQ_SIZE_MEM),
      .SIZE_F(IQ_SIZE_F),
      .DISPATCH_W_I(DISPATCH_W),
      .DISPATCH_W_MEM(DISPATCH_W),
      .DISPATCH_W_F(DISPATCH_W),
      .LSU_DISP_W(DISPATCH_W),
      .COMMIT_W(DISPATCH_W)
  ) u_backend_top (
      .clk(clk),
      .rst(core_rst_ff),
      .flush(excp),
      .disp_valid_i(disp_valid_i),
      .disp_uop_i(disp_uop_i),
      .disp_full_i_ff(disp_full_i_ff),
      .disp_valid_mem(disp_valid_mem),
      .disp_uop_mem(disp_uop_mem),
      .disp_full_mem_ff(disp_full_mem_ff),
      .disp_valid_f(disp_valid_f),
      .disp_uop_f(disp_uop_f),
      .disp_full_f_ff(disp_full_f_ff),
      .disp_ld(disp_ld),
      .disp_ldq_idx(disp_ldq_idx),
      .disp_ld_full(disp_ld_full),
      .disp_ld_full_all(disp_ld_full_all),
      .disp_st(disp_st),
      .disp_stq_idx(disp_stq_idx),
      .disp_st_full(disp_st_full),
      .disp_st_full_all(disp_st_full_all),
      .disp_br_valid(disp_br_valid),
      .disp_br_tag(disp_br_tag),
      .br_update_ff(br_update_ff),
      .complete_idx(complete_idx),
      .complete_st(complete_st),
      .stq_store_done(stq_store_done),
      .load_violation(load_violation),
      .commit_ld(commit_ld),
      .commit_st(commit_st),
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
      .SIM_MODE(SIM_MODE),
      .FETCH_W(FETCH_W),
      .INST_ADDR_W($bits(types::pc_t))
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
      .boot_imem_we(boot_imem_we),
      .boot_imem_addr(boot_imem_addr),
      .boot_imem_wdata(boot_imem_wdata),
`ifdef ADHOC_SINGLE_PORT_IMEM
      .core_inst_addr(imem_single_addr),
      .core_inst_rdata(imem_single_rdata),
`else
      .core_inst_en(i_mem_fetch_en),
      .core_inst_addr(i_mem_addr),
      .core_inst_rdata(i_mem_rdata),
`endif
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

  // 7セグメントLED表示 (Fetch PC)
  types::pc_t fetch_pc_disp_ff;
  always_ff @(posedge clk) begin
    if (core_rst_ff) begin
      fetch_pc_disp_ff <= RESET_PC;
    end else begin
      fetch_pc_disp_ff <= i_mem_addr[0];
    end
  end

  logic [6:0] seg;
  seven_seg u_seg (
      .clk          (clk),
      .rst          (!mem_rstn_ff),
      .value        ({{(32 - $bits(types::pc_t)) {1'b0}}, fetch_pc_disp_ff}),
      .anode        (AN),
      .seg          (seg),
      .decimal_point(DP)
  );
  assign {CG, CF, CE, CD, CC, CB, CA} = seg;
endmodule

`undef ADHOC_SINGLE_PORT_IMEM
`default_nettype wire
