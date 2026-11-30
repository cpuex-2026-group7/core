`timescale 1ns / 1ps
`default_nettype none

module rename_top #(
    parameter int NUM_PHYS_REGS = 64,
    parameter int NUM_LOGIC_REGS = 32,
    parameter int NUM_ROB_ENTRIES = 32,
    parameter int DISPATCH_W = 2,
    parameter int MAX_BR = 8
) (
    input wire logic clk,
    input wire logic rst
);

  rmt #(
      .LREG_COUNT(NUM_LOGIC_REGS),
      .DISPATCH_W(DISPATCH_W),
      .MAX_BR(MAX_BR)
  ) rmt_inst (
      .clk(clk),
      .rst(rst),

      .mispredict(rename_req.mispredict),
      .mis_brtag (rename_req.mis_brtag),

      .snapshot(rename_req.snapshot),
      .ss_brtag(rename_req.ss_brtag),

      .rd_reqr (rename_req.rd_reqr),
      .rs1_reqr(rename_req.rs1_reqr),
      .rs2_reqr(rename_req.rs2_reqr),

      .rd_respr (rename_resp.rd_respr),
      .rs1_respr(rename_resp.rs1_respr),
      .rs2_respr(rename_resp.rs2_respr),

      .key_reqw  (rename_req.key_reqw),
      .value_reqw(rename_req.value_reqw),
      .valid_reqw(rename_req.valid_reqw)
  );

  freelist #(
      .PREG_W(NUM_PHYS_REGS),
      .DISPATCH_W(DISPATCH_W),
      .MAX_BR(MAX_BR)
  ) freelist_inst (
      .rst(rst),
      .clk(clk),

      .mispredict(rename_req.mispredict),
      .brtag(rename_req.mis_brtag),

      .br_alive(rename_req.br_alive),

      .req_alloc (rename_req.req_alloc),
      .resp_alloc(rename_resp.resp_alloc),
      .resp_valid(rename_resp.resp_valid),

      .req_return(rename_req.req_return),

      .empty_I(rename_resp.empty_I),
      .empty_F(rename_resp.empty_F)
  );

  alloclist #(
      .MAX_BR(MAX_BR),
      .PREG_W(NUM_PHYS_REGS)
  ) alloclist_inst (
      .clk(clk),
      .rst(rst),

      .br_alive(rename_req.br_alive),
      .alloc_preg_I(rename_resp.resp_alloc[0]),
      .alloc_preg_F(rename_resp.resp_alloc[1]),

      .get_br(rename_req.mis_brtag),
      .out_alloclist_I(rename_resp.out_alloclist_I),
      .out_alloclist_F(rename_resp.out_alloclist_F)
  );

endmodule
`default_nettype wire
