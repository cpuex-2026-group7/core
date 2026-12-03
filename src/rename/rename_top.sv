`timescale 1ns / 1ps
`default_nettype none

module rename_top #(
    parameter int NUM_PHYS_REGS = ooo_types::PREG_NUM_INT,
    parameter int NUM_LOGIC_REGS = ooo_types::LREG_NUM,
    parameter int DISPATCH_W = ooo_types::DISPATCH_W,
    parameter int DISPATCH_W_I = DISPATCH_W,
    parameter int DISPATCH_W_MEM = DISPATCH_W,
    parameter int DISPATCH_W_F = DISPATCH_W
) (
    input wire logic clk,
    input wire logic rst,

    // from backend
    input wire logic mispredict,
    input wire ooo_types::br_tag_t mis_brtag,

    input wire logic excp,

    // from decode
    input wire types::rf_idx_t rd_reqr[DISPATCH_W],
    input wire types::rf_idx_t rs1_reqr[DISPATCH_W],
    input wire types::rf_idx_t rs2_reqr[DISPATCH_W],
    input wire ooo_types::brmask_t br_alive[DISPATCH_W],
    input wire logic snapshot[DISPATCH_W],
    input wire ooo_types::br_tag_t ss_brtag[DISPATCH_W],
    input wire ooo_types::preg_type_t req_alloc[DISPATCH_W],
    input wire logic [DISPATCH_W-1:0] dec_valid_after_FF,
    input wire uop_types::dec_uop_t dec_uop_after_FF[DISPATCH_W],
    input wire types::rf_idx_t ldst_after_FF[DISPATCH_W],

    // to decode / frontend (stall control)
    output logic dispatch_stall,  // Stage 2 stall -> decoder.stall
    output logic freelist_stall,  // Stage 1 only stall -> decoder.bubble
    output logic rename_stall,    // Stage 1 stall -> fetchq_pop = !rename_stall

    // from/to iq_top
    output logic disp_valid_i[DISPATCH_W_I],
    output uop_types::disp_uop_t disp_uop_i[DISPATCH_W_I],
    input wire logic disp_full_i,

    output logic disp_valid_mem[DISPATCH_W_MEM],
    output uop_types::disp_uop_t disp_uop_mem[DISPATCH_W_MEM],
    input wire logic disp_full_mem,

    output logic disp_valid_f[DISPATCH_W_F],
    output uop_types::disp_uop_t disp_uop_f[DISPATCH_W_F],
    input wire logic disp_full_f,

    // from/to LSU
    output lsu_types::disp_ldq_t disp_ld[DISPATCH_W],
    input wire ooo_types::ldq_idx_t disp_ldq_idx[DISPATCH_W],
    input wire logic disp_ld_full,  // input-independent conservative full (free_slots < DISPATCH_W)

    output lsu_types::disp_stq_t disp_st[DISPATCH_W],
    input wire ooo_types::stq_idx_t disp_stq_idx[DISPATCH_W],
    input wire logic disp_st_full,  // input-independent conservative full (free_slots < DISPATCH_W)

    output logic disp_br_valid[DISPATCH_W],
    output ooo_types::br_tag_t disp_br_tag[DISPATCH_W],

    // from/to ROB
    input wire logic rob_ready,
    input wire ooo_types::rob_row_t rob_tail,
    output ooo_types::preg_t disp_stale[DISPATCH_W],
    output uop_types::disp_uop_t disp_uops[DISPATCH_W],
    output logic [DISPATCH_W-1:0] disp_valid,
    output types::rf_idx_t disp_ldst[DISPATCH_W],

    // from ROB (commit)
    input wire ooo_types::preg_t req_return[DISPATCH_W],

    input wire types::rf_idx_t rmt_comm_key_reqw[DISPATCH_W],
    input wire ooo_types::preg_t rmt_comm_value_reqw[DISPATCH_W],
    input wire logic [DISPATCH_W-1:0] rmt_comm_valid_reqw
);


  localparam int MAX_BR = ooo_types::MAX_BR;
  localparam int ROB_BANK_W = (DISPATCH_W > 1) ? $clog2(DISPATCH_W) : 1;
  localparam ooo_types::preg_t PREG_NONE = '{typ: ooo_types::PREG_TYPE_NONE, idx: '0};

  logic flush;
  assign flush = mispredict || excp || rst;

  logic freelist_ready;

  // Stage 2 (Dispatch -> IQ / ROB / LSU):
  // FF 出力 (dec_valid_after_FF / dec_uop_after_FF) のみから実際に必要な資源を判定し、
  // 未使用資源の full ではストールしない (LSU/IQ/ROB との組合せループも発生しない)
  logic need_i, need_mem, need_f, need_ld, need_st;
  always_comb begin : calc_resource_need
    need_i   = 1'b0;
    need_mem = 1'b0;
    need_f   = 1'b0;
    need_ld  = 1'b0;
    need_st  = 1'b0;
    for (int i = 0; i < DISPATCH_W; i++) begin
      if (dec_valid_after_FF[i]) begin
        if (dec_uop_after_FF[i].dest_eu == uop_types::EU_I) begin
          need_i = 1'b1;
        end
        if (dec_uop_after_FF[i].dest_eu == uop_types::EU_MEM) begin
          need_mem = 1'b1;
          if (dec_uop_after_FF[i].is_store) need_st = 1'b1;
          else                              need_ld = 1'b1;
        end
        if (dec_uop_after_FF[i].dest_eu == uop_types::EU_F_1 ||
            dec_uop_after_FF[i].dest_eu == uop_types::EU_F_2 ||
            dec_uop_after_FF[i].dest_eu == uop_types::EU_F_3) begin
          need_f = 1'b1;
        end
      end
    end
  end

  assign dispatch_stall =
      ((|dec_valid_after_FF) && !rob_ready) ||
      (need_i   && disp_full_i)             ||
      (need_mem && disp_full_mem)           ||
      (need_f   && disp_full_f)             ||
      (need_ld  && disp_ld_full)            ||
      (need_st  && disp_st_full);

  // Stage 1 (Decode / Rename -> Stage 1-2 FF)
  assign freelist_stall = !freelist_ready;
  assign rename_stall   = dispatch_stall || freelist_stall;

  ooo_types::preg_t rmt_rd_respr[DISPATCH_W];
  ooo_types::preg_t rmt_rs1_respr[DISPATCH_W];
  ooo_types::preg_t rmt_rs2_respr[DISPATCH_W];

  ooo_types::preg_t freelist_resp_alloc[DISPATCH_W];
  logic [DISPATCH_W-1:0] freelist_resp_valid;

  typedef struct packed {
    ooo_types::preg_t rd;
    ooo_types::preg_t rs1;
    ooo_types::preg_t rs2;
    ooo_types::preg_t stale;
  } rename_pipeline_reg_t;

  rename_pipeline_reg_t rename_pipeline_reg[DISPATCH_W];

  always_ff @(posedge clk) begin : update_pipeline_reg
    if (flush) begin
      for (int i = 0; i < DISPATCH_W; i++) begin
        rename_pipeline_reg[i].rd    <= PREG_NONE;
        rename_pipeline_reg[i].rs1   <= PREG_NONE;
        rename_pipeline_reg[i].rs2   <= PREG_NONE;
        rename_pipeline_reg[i].stale <= PREG_NONE;
      end
    end else if (!dispatch_stall) begin
      if (freelist_stall) begin
        // Stage 2 はディスパッチして空になり、Stage 1 は freelist 不足で止まるためバブル挿入
        for (int i = 0; i < DISPATCH_W; i++) begin
          rename_pipeline_reg[i].rd    <= PREG_NONE;
          rename_pipeline_reg[i].rs1   <= PREG_NONE;
          rename_pipeline_reg[i].rs2   <= PREG_NONE;
          rename_pipeline_reg[i].stale <= PREG_NONE;
        end
      end else begin
        for (int i = 0; i < DISPATCH_W; i++) begin
          rename_pipeline_reg[i].rd    <= freelist_resp_valid[i] ? freelist_resp_alloc[i] : PREG_NONE;
          rename_pipeline_reg[i].rs1   <= (rs1_reqr[i][4:0] != 5'd0) ? rmt_rs1_respr[i] : PREG_NONE;
          rename_pipeline_reg[i].rs2   <= (rs2_reqr[i][4:0] != 5'd0) ? rmt_rs2_respr[i] : PREG_NONE;
          rename_pipeline_reg[i].stale <= freelist_resp_valid[i] ? rmt_rd_respr[i] : PREG_NONE;
          for (int j = 0; j < i; j++) begin
            if (freelist_resp_valid[j]) begin
              if (freelist_resp_valid[i] && (rd_reqr[j] == rd_reqr[i]))
                rename_pipeline_reg[i].stale <= freelist_resp_alloc[j];
              if ((rs1_reqr[i][4:0] != 5'd0) && (rd_reqr[j] == rs1_reqr[i]))
                rename_pipeline_reg[i].rs1 <= freelist_resp_alloc[j];
              if ((rs2_reqr[i][4:0] != 5'd0) && (rd_reqr[j] == rs2_reqr[i]))
                rename_pipeline_reg[i].rs2 <= freelist_resp_alloc[j];
            end
          end
        end
      end
    end
  end

  rmt #(
      .LREG_COUNT(NUM_LOGIC_REGS),
      .DISPATCH_W(DISPATCH_W),
      .MAX_BR(MAX_BR)
  ) u_rmt (
      .clk(clk),
      .rst(rst),

      .mispredict(mispredict),
      .mis_brtag(mis_brtag),
      .excp(excp),
      .stall(rename_stall),

      .snapshot(snapshot),
      .ss_brtag(ss_brtag),

      .rd_reqr (rd_reqr),
      .rs1_reqr(rs1_reqr),
      .rs2_reqr(rs2_reqr),

      .rd_respr (rmt_rd_respr),
      .rs1_respr(rmt_rs1_respr),
      .rs2_respr(rmt_rs2_respr),

      .key_reqw  (rd_reqr),
      .value_reqw(freelist_resp_alloc),
      .valid_reqw(freelist_resp_valid),

      .comm_key_reqw  (rmt_comm_key_reqw),
      .comm_value_reqw(rmt_comm_value_reqw),
      .comm_valid_reqw(rmt_comm_valid_reqw)
  );

  ooo_types::preg_t freelist_com_payout[DISPATCH_W];
  always_comb begin : calc_freelist_com_payout
    for (int i = 0; i < DISPATCH_W; i++) begin
      freelist_com_payout[i] = rmt_comm_valid_reqw[i] ? rmt_comm_value_reqw[i] : PREG_NONE;
    end
  end

  freelist #(
      .NUM_PREG(NUM_PHYS_REGS),
      .DISPATCH_W(DISPATCH_W)
  ) u_freelist (
      .rst(rst),
      .clk(clk),

      .mispredict(mispredict),
      .brtag(mis_brtag),
      .excp(excp),

      .br_alive(br_alive),
      .snapshot(snapshot),
      .ss_brtag(ss_brtag),

      .alloc_en  (!rename_stall),
      .req_alloc (req_alloc),
      .resp_alloc(freelist_resp_alloc),
      .resp_valid(freelist_resp_valid),

      .req_return(req_return),
      .com_payout(freelist_com_payout),

      .ready(freelist_ready)
  );

  always_comb begin : calc_disp_valid
    for (int i = 0; i < DISPATCH_W; i++) begin
      disp_valid[i] = dec_valid_after_FF[i] && !dispatch_stall && !flush;
    end
  end

  // これはdecoderにやらせてもいいかもしれないが、いまのところ、decoderの情報を
  // renameに渡して、renameがdispatchする形にしている。
  always_comb begin : calc_disp_valid_imf
    for (int i = 0; i < DISPATCH_W_I; i++) begin
      disp_valid_i[i] = disp_valid[i] && (dec_uop_after_FF[i].dest_eu == uop_types::EU_I);
    end
    for (int i = 0; i < DISPATCH_W_MEM; i++) begin
      disp_valid_mem[i] = disp_valid[i] && (dec_uop_after_FF[i].dest_eu == uop_types::EU_MEM);
    end
    for (int i = 0; i < DISPATCH_W_F; i++) begin
      disp_valid_f[i] = disp_valid[i] && (
        dec_uop_after_FF[i].dest_eu == uop_types::EU_F_1 ||
        dec_uop_after_FF[i].dest_eu == uop_types::EU_F_2 ||
        dec_uop_after_FF[i].dest_eu == uop_types::EU_F_3
      );
    end
  end

  always_comb begin : calc_disp_ldst
    for (int i = 0; i < DISPATCH_W; i++) begin
      disp_ldst[i] = ldst_after_FF[i];
    end
  end

  always_comb begin : calc_disp_stale
    for (int i = 0; i < DISPATCH_W; i++) begin
      disp_stale[i] = rename_pipeline_reg[i].stale;
    end
  end

  always_comb begin : calc_disp_lsu
    for (int i = 0; i < DISPATCH_W; i++) begin
      logic is_br;
      ooo_types::rob_idx_t lane_rob_idx;
      lane_rob_idx = '{row: rob_tail, bank: ROB_BANK_W'(i)};

      disp_ld[i].valid   = disp_valid_mem[i] && !dec_uop_after_FF[i].is_store;
      disp_ld[i].rd      = rename_pipeline_reg[i].rd;
      disp_ld[i].rob_idx = lane_rob_idx;
      disp_ld[i].brmask  = dec_uop_after_FF[i].brmask;

      disp_st[i].valid   = disp_valid_mem[i] && dec_uop_after_FF[i].is_store;
      disp_st[i].rob_idx = lane_rob_idx;

      // brtag を持つ分岐 (beq..bge, jalr, fbeq..fbge) を LSU へ通知して tail snapshot を取る
      is_br = ((dec_uop_after_FF[i].dest_eu == uop_types::EU_I) &&
               (dec_uop_after_FF[i].dest_fu == uop_types::FU_IBR) &&
               dec_uop_after_FF[i].fu_op[3]) ||
              ((dec_uop_after_FF[i].dest_eu == uop_types::EU_F_1) &&
               (dec_uop_after_FF[i].dest_fu == uop_types::FU_FBR));
      disp_br_valid[i] = disp_valid[i] && is_br;
      disp_br_tag[i]   = dec_uop_after_FF[i].br_tag;
    end
  end

  always_comb begin : assign_disp_uop
    for (int i = 0; i < DISPATCH_W; i++) begin
      disp_uops[i]            = '0;
      disp_uops[i].rd         = rename_pipeline_reg[i].rd;
      disp_uops[i].rs1        = rename_pipeline_reg[i].rs1;
      disp_uops[i].rs2        = rename_pipeline_reg[i].rs2;
      disp_uops[i].pc         = dec_uop_after_FF[i].pc;
      disp_uops[i].predict_pc = dec_uop_after_FF[i].predict_pc;
      disp_uops[i].ftq_idx    = dec_uop_after_FF[i].ftq_idx;
      disp_uops[i].rob_idx    = '{row: rob_tail, bank: ROB_BANK_W'(i)};
      disp_uops[i].brmask     = dec_uop_after_FF[i].brmask;
      disp_uops[i].br_tag     = dec_uop_after_FF[i].br_tag;
      disp_uops[i].imm_type   = dec_uop_after_FF[i].imm_type;
      disp_uops[i].imm        = dec_uop_after_FF[i].imm;
      disp_uops[i].is_store   = dec_uop_after_FF[i].is_store;
      disp_uops[i].dest_eu    = dec_uop_after_FF[i].dest_eu;
      disp_uops[i].dest_fu    = dec_uop_after_FF[i].dest_fu;
      disp_uops[i].fu_op      = dec_uop_after_FF[i].fu_op;
      disp_uops[i].ldq_idx    = disp_ldq_idx[i];
      disp_uops[i].stq_idx    = disp_stq_idx[i];
    end
    for (int i = 0; i < DISPATCH_W_I; i++) begin
      disp_uop_i[i] = disp_uops[i];
    end
    for (int i = 0; i < DISPATCH_W_MEM; i++) begin
      disp_uop_mem[i] = disp_uops[i];
    end
    for (int i = 0; i < DISPATCH_W_F; i++) begin
      disp_uop_f[i] = disp_uops[i];
    end
  end

endmodule
`default_nettype wire
