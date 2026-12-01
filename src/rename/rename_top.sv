`timescale 1ns / 1ps
`default_nettype none

module rename_top #(
    parameter int NUM_PHYS_REGS = 64,
    parameter int NUM_LOGIC_REGS = 64,
    parameter int DISPATCH_W = ooo_types::DISPATCH_W,
    parameter int DISPATCH_W_I = 2,
    parameter int DISPATCH_W_MEM = 2,
    parameter int DISPATCH_W_F = 2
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
    input wire uop_types::dec_uop_t dec_uop_after_FF[DISPATCH_W],
    input wire types::rf_idx_t ldst_after_FF[DISPATCH_W],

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

    // to ROB
    output ooo_types::preg_t disp_stale[DISPATCH_W],
    output uop_types::disp_uop_t disp_uops[DISPATCH_W],
    output logic [DISPATCH_W-1:0] disp_valid,
    output types::rf_idx_t disp_ldst[DISPATCH_W],

    // from where? (rob or backend)
    input wire ooo_types::preg_t req_return[DISPATCH_W],

    input wire types::rf_idx_t rmt_comm_key_reqw[DISPATCH_W],
    input wire ooo_types::preg_t rmt_comm_value_reqw[DISPATCH_W],
    input wire logic [DISPATCH_W-1:0] rmt_comm_valid_reqw
);


  localparam int MAX_BR = ooo_types::MAX_BR;
  localparam ooo_types::preg_t PREG_NONE = '{typ: ooo_types::PREG_TYPE_NONE, idx: '0};

  logic flush;
  assign flush = mispredict || excp || rst;

  logic freelist_ready;

  logic stall;
  assign stall = disp_full_i || disp_full_mem || disp_full_f || !freelist_ready;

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
    end else if (!stall) begin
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
      .stall(stall),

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

  freelist #(
      .PREG_W(NUM_PHYS_REGS),
      .DISPATCH_W(DISPATCH_W)
  ) u_freelist (
      .rst(rst),
      .clk(clk),

      .mispredict(mispredict),
      .brtag(mis_brtag),

      .br_alive(br_alive),
      .snapshot(snapshot),
      .ss_brtag(ss_brtag),

      .alloc_en  (!stall),
      .req_alloc (req_alloc),
      .resp_alloc(freelist_resp_alloc),
      .resp_valid(freelist_resp_valid),

      .req_return(req_return),

      .ready(freelist_ready)
  );

  // これはdecoderにやらせてもいいかもしれないが、いまのところ、decoderの情報を
  // renameに渡して、renameがdispatchする形にしている。
  always_comb begin : calc_disp_valid_imf
    for (int i = 0; i < DISPATCH_W_I; i++) begin
      disp_valid_i[i] = !stall && dec_uop_after_FF[i].dest_eu == uop_types::EU_I;
    end
    for (int i = 0; i < DISPATCH_W_MEM; i++) begin
      disp_valid_mem[i] = !stall && dec_uop_after_FF[i].dest_eu == uop_types::EU_MEM;
    end
    for (int i = 0; i < DISPATCH_W_F; i++) begin
      disp_valid_f[i] = !stall && dec_uop_after_FF[i].dest_eu >= uop_types::EU_F_1;
    end
  end

  // 無効命令の切り詰めをfetch bufferで行うようにしたため。冗長かも。
  always_comb begin : calc_disp_valid
    for (int i = 0; i < DISPATCH_W; i++) begin
      disp_valid[i] = !stall;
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

  always_comb begin : calc_disp_uops
    for (int i = 0; i < DISPATCH_W; i++) begin
      unique case ({
        disp_valid_i[i], disp_valid_mem[i], disp_valid_f[i]
      })
        3'b100: begin
          disp_uops[i] = disp_uop_i[i];
        end
        3'b010: begin
          disp_uops[i] = disp_uop_mem[i];
        end
        3'b001: begin
          disp_uops[i] = disp_uop_f[i];
        end
        default: begin  // something is wrong.
          disp_uops[i] = '0;
`ifndef SYNTHESIS
          $warning("Unexpected case at rename_top.sv/calc_disp_uops");
`endif
        end
      endcase
    end
  end

  always_comb begin : assign_disp_uop
    for (int i = 0; i < DISPATCH_W_I; i++) begin
      disp_uop_i[i].rd = rename_pipeline_reg[i].rd;
      disp_uop_i[i].rs1 = rename_pipeline_reg[i].rs1;
      disp_uop_i[i].rs2 = rename_pipeline_reg[i].rs2;
      disp_uop_i[i].pc = dec_uop_after_FF[i].pc;
      disp_uop_i[i].predict_pc = dec_uop_after_FF[i].predict_pc;
      disp_uop_i[i].ftq_idx = dec_uop_after_FF[i].ftq_idx;
      disp_uop_i[i].brmask = dec_uop_after_FF[i].brmask;
      disp_uop_i[i].br_tag = dec_uop_after_FF[i].br_tag;
      disp_uop_i[i].imm_type = dec_uop_after_FF[i].imm_type;
      disp_uop_i[i].imm = dec_uop_after_FF[i].imm;
      disp_uop_i[i].is_store = dec_uop_after_FF[i].is_store;
      disp_uop_i[i].dest_eu = dec_uop_after_FF[i].dest_eu;
      disp_uop_i[i].dest_fu = dec_uop_after_FF[i].dest_fu;
      disp_uop_i[i].fu_op = dec_uop_after_FF[i].fu_op;
    end
    for (int i = 0; i < DISPATCH_W_MEM; i++) begin
      disp_uop_mem[i].rd = rename_pipeline_reg[i].rd;
      disp_uop_mem[i].rs1 = rename_pipeline_reg[i].rs1;
      disp_uop_mem[i].rs2 = rename_pipeline_reg[i].rs2;
      disp_uop_mem[i].pc = dec_uop_after_FF[i].pc;
      disp_uop_mem[i].predict_pc = dec_uop_after_FF[i].predict_pc;
      disp_uop_mem[i].ftq_idx = dec_uop_after_FF[i].ftq_idx;
      disp_uop_mem[i].brmask = dec_uop_after_FF[i].brmask;
      disp_uop_mem[i].br_tag = dec_uop_after_FF[i].br_tag;
      disp_uop_mem[i].imm_type = dec_uop_after_FF[i].imm_type;
      disp_uop_mem[i].imm = dec_uop_after_FF[i].imm;
      disp_uop_mem[i].is_store = dec_uop_after_FF[i].is_store;
      disp_uop_mem[i].dest_eu = dec_uop_after_FF[i].dest_eu;
      disp_uop_mem[i].dest_fu = dec_uop_after_FF[i].dest_fu;
      disp_uop_mem[i].fu_op = dec_uop_after_FF[i].fu_op;
    end
    for (int i = 0; i < DISPATCH_W_F; i++) begin
      disp_uop_f[i].rd = rename_pipeline_reg[i].rd;
      disp_uop_f[i].rs1 = rename_pipeline_reg[i].rs1;
      disp_uop_f[i].rs2 = rename_pipeline_reg[i].rs2;
      disp_uop_f[i].pc = dec_uop_after_FF[i].pc;
      disp_uop_f[i].predict_pc = dec_uop_after_FF[i].predict_pc;
      disp_uop_f[i].ftq_idx = dec_uop_after_FF[i].ftq_idx;
      disp_uop_f[i].brmask = dec_uop_after_FF[i].brmask;
      disp_uop_f[i].br_tag = dec_uop_after_FF[i].br_tag;
      disp_uop_f[i].imm_type = dec_uop_after_FF[i].imm_type;
      disp_uop_f[i].imm = dec_uop_after_FF[i].imm;
      disp_uop_f[i].is_store = dec_uop_after_FF[i].is_store;
      disp_uop_f[i].dest_eu = dec_uop_after_FF[i].dest_eu;
      disp_uop_f[i].dest_fu = dec_uop_after_FF[i].dest_fu;
      disp_uop_f[i].fu_op = dec_uop_after_FF[i].fu_op;
    end
  end

endmodule
`default_nettype wire
