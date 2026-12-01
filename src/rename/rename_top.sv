`timescale 1ns / 1ps
`default_nettype none

module rename_top #(
    parameter int NUM_PHYS_REGS = 64,
    parameter int NUM_LOGIC_REGS = 32,
    parameter int NUM_ROB_ENTRIES = 32,
    parameter int DISPATCH_W = 2,
    parameter int MAX_BR = 8,
    parameter int DISPATCH_W_I = 1,
    parameter int DISPATCH_W_MEM = 1,
    parameter int DISPATCH_W_F = 1
) (
    input wire logic clk,
    input wire logic rst,

    // from backend
    input wire logic mispredict,
    input wire ooo_types::br_tag_t mis_brtag,

    input wire logic excp,

    // from decode
    input wire types::rf_idx_t rd_reqr [DISPATCH_W],
    input wire types::rf_idx_t rs1_reqr[DISPATCH_W],
    input wire types::rf_idx_t rs2_reqr[DISPATCH_W],

    // from/to iq_top
    output logic disp_valid_i[DISPATCH_W_I],
    output uop_types::disp_uop_t disp_uop_i[DISPATCH_W_I],
    input wire logic disp_full_i,

    output logic disp_valid_mem[DISPATCH_W_MEM],
    output uop_types::disp_uop_t disp_uop_mem[DISPATCH_W_MEM],
    input wire logic disp_full_mem,

    output logic disp_valid_f[DISPATCH_W_F],
    output uop_types::disp_uop_t disp_uop_f[DISPATCH_W_F],
    input wire logic disp_full_f
);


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
        rename_pipeline_reg[i] <= '0;
      end
    end else if (!stall) begin
      for (int i = 0; i < DISPATCH_W; i++) begin
        rename_pipeline_reg[i].rd <= freelist_resp_valid[i] ? freelist_resp_alloc[i] : '0;
        rename_pipeline_reg[i].rs1 <= rmt_rs1_respr[i];
        rename_pipeline_reg[i].rs2 <= rmt_rs2_respr[i];
        rename_pipeline_reg[i].stale <= rmt_rd_respr[i];
        for (int j = 0; j < i; j++) begin
          if (freelist_resp_alloc[j] == rmt_rd_respr[i])
            rename_pipeline_reg[i].stale <= freelist_resp_alloc[j];
          if (freelist_resp_alloc[j] == rmt_rs1_respr[i])
            rename_pipeline_reg[i].rs1 <= freelist_resp_alloc[j];
          if (freelist_resp_alloc[j] == rmt_rs2_respr[i])
            rename_pipeline_reg[i].rs2 <= freelist_resp_alloc[j];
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
      .mis_brtag (mis_brtag),

      .snapshot(),
      .ss_brtag(),

      .rd_reqr (rd_reqr),
      .rs1_reqr(rs1_reqr),
      .rs2_reqr(rs2_reqr),

      .rd_respr (rmt_rd_respr),
      .rs1_respr(rmt_rs1_respr),
      .rs2_respr(rmt_rs2_respr),

      .key_reqw  (),
      .value_reqw(),
      .valid_reqw()
  );

  freelist #(
      .PREG_W(NUM_PHYS_REGS),
      .DISPATCH_W(DISPATCH_W),
      .MAX_BR(MAX_BR)
  ) u_freelist (
      .rst(rst),
      .clk(clk),

      .mispredict(),
      .brtag(),

      .br_alive(),

      .alloc_en  (!stall),
      .req_alloc (),
      .resp_alloc(),
      .resp_valid(),

      .req_return(),

      .ready(freelist_ready)
  );

endmodule
`default_nettype wire
