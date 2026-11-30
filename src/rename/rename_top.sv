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

  logic stall;
  assign stall = disp_full_i || disp_full_mem || disp_full_f;

  typedef struct packed {logic data;} rename_pipeline_reg_t;

  rename_pipeline_reg_t rename_pipeline_reg[DISPATCH_W];

  always_ff @(posedge clk) begin : update_pipeline_reg
    if (flush) begin
      for (int i = 0; i < DISPATCH_W; i++) begin
        rename_pipeline_reg[i] <= '0;
      end
    end else if (!stall) begin
      // Update the pipeline registers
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

      .rd_reqr (),
      .rs1_reqr(),
      .rs2_reqr(),

      .rd_respr (),
      .rs1_respr(),
      .rs2_respr(),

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

      .req_alloc (),
      .resp_alloc(),
      .resp_valid(),

      .req_return(),

      .empty_I(),
      .empty_F()
  );

endmodule
`default_nettype wire
