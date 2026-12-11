`timescale 1ns / 1ps
`default_nettype none

module rmt #(
    parameter int LREG_COUNT = ooo_types::LREG_NUM,
    parameter int DISPATCH_W = ooo_types::DISPATCH_W,
    parameter int MAX_BR = ooo_types::MAX_BR
) (
    input wire logic clk,
    input wire logic rst,

    input wire logic mispredict,
    input wire ooo_types::br_tag_t mis_brtag,
    input wire logic excp,
    input wire logic stall,

    input wire logic snapshot[DISPATCH_W],
    input wire ooo_types::br_tag_t ss_brtag[DISPATCH_W],

    input wire types::rf_idx_t rd_reqr [DISPATCH_W],
    input wire types::rf_idx_t rs1_reqr[DISPATCH_W],
    input wire types::rf_idx_t rs2_reqr[DISPATCH_W],

    output ooo_types::preg_t rd_respr [DISPATCH_W],
    output ooo_types::preg_t rs1_respr[DISPATCH_W],
    output ooo_types::preg_t rs2_respr[DISPATCH_W],

    input wire types::rf_idx_t                    key_reqw  [DISPATCH_W],
    input wire ooo_types::preg_t                  value_reqw[DISPATCH_W],
    input wire logic             [DISPATCH_W-1:0] valid_reqw,

    input wire types::rf_idx_t                    comm_key_reqw  [DISPATCH_W],
    input wire ooo_types::preg_t                  comm_value_reqw[DISPATCH_W],
    input wire logic             [DISPATCH_W-1:0] comm_valid_reqw
);
  localparam ooo_types::preg_t PREG_NONE = '{typ: ooo_types::PREG_TYPE_NONE, idx: '0};
  localparam int PREG_BITS = $bits(ooo_types::preg_t);
  localparam int SNAP_W    = LREG_COUNT * PREG_BITS;
  localparam int PORT_W    = (DISPATCH_W > 1) ? $clog2(DISPATCH_W) : 1;
  localparam int TAG_W     = (MAX_BR > 1) ? $clog2(MAX_BR) : 1;

  // FF arrays for active and committed RMT
  ooo_types::preg_t rmt_entry[LREG_COUNT];
  ooo_types::preg_t rmt_commited[LREG_COUNT];

  always_comb begin : assign_read_result
    for (int i = 0; i < DISPATCH_W; i++) begin
      rd_respr[i]  = rmt_entry[rd_reqr[i]];
      rs1_respr[i] = rmt_entry[rs1_reqr[i]];
      rs2_respr[i] = rmt_entry[rs2_reqr[i]];
    end
  end

  ooo_types::preg_t next_rmt[DISPATCH_W][LREG_COUNT];

  always_comb begin : calc_next_rmt_and_snapshot
    for (int i = 0; i < DISPATCH_W; i++) begin
      if (i == 0) for (int j = 0; j < LREG_COUNT; j++) next_rmt[i][j] = rmt_entry[j];
      else for (int j = 0; j < LREG_COUNT; j++) next_rmt[i][j] = next_rmt[i-1][j];

      if (valid_reqw[i]) next_rmt[i][key_reqw[i]] = value_reqw[i];
    end
  end

  // Banked LUTRAM + FF LVT for rmt_snapshot (W = DISPATCH_W, R = 1, depth = MAX_BR, width = SNAP_W)
  logic              snap_w_en  [DISPATCH_W];
  logic [TAG_W-1:0]  snap_w_addr[DISPATCH_W];
  logic [SNAP_W-1:0] snap_w_data[DISPATCH_W];
  logic [SNAP_W-1:0] snap_r_data[DISPATCH_W];
  logic [SNAP_W-1:0] snap_r_sel;

  always_comb begin : pack_snap_write
    for (int i = 0; i < DISPATCH_W; i++) begin
      snap_w_en[i]   = !rst && !excp && !mispredict && !stall && snapshot[i];
      snap_w_addr[i] = ss_brtag[i][TAG_W-1:0];
      for (int j = 0; j < LREG_COUNT; j++) begin
        snap_w_data[i][j*PREG_BITS+:PREG_BITS] = next_rmt[i][j];
      end
    end
  end

  generate
    for (genvar i = 0; i < DISPATCH_W; i++) begin : gen_snap_bank
      lutram_1r1w #(
          .SIZE(MAX_BR),
          .ENTRY_WIDTH(SNAP_W)
      ) u_snap_lutram (
          .clk(clk),
          .w_en(snap_w_en[i]),
          .w_addr(snap_w_addr[i]),
          .w_data(snap_w_data[i]),
          .r_addr(mis_brtag[TAG_W-1:0]),
          .r_data(snap_r_data[i])
      );
    end

    if (DISPATCH_W == 1) begin : gen_single_snap
      assign snap_r_sel = snap_r_data[0];
    end else begin : gen_lvt_snap
      logic [PORT_W-1:0] snap_lvt[MAX_BR];

      always_ff @(posedge clk) begin : update_snap_lvt
        if (rst) begin
          for (int t = 0; t < MAX_BR; t++) begin
            snap_lvt[t] <= '0;
          end
        end else begin
          for (int i = 0; i < DISPATCH_W; i++) begin
            if (snap_w_en[i]) begin
              snap_lvt[snap_w_addr[i]] <= PORT_W'(i);
            end
          end
        end
      end

      assign snap_r_sel = snap_r_data[snap_lvt[mis_brtag[TAG_W-1:0]]];
    end
  endgenerate

  always_ff @(posedge clk) begin : update_entry
    if (rst) begin
      // initialize all mapping to PREG_NONE (value 0 / always ready)
      for (int i = 0; i < LREG_COUNT; i++) begin
        rmt_entry[i]    <= PREG_NONE;
        rmt_commited[i] <= PREG_NONE;
      end
    end else if (excp) begin
      for (int i = 0; i < LREG_COUNT; i++) begin
        rmt_entry[i] <= rmt_commited[i];
      end
    end else if (mispredict) begin
      for (int i = 0; i < DISPATCH_W; i++) begin
        if (comm_valid_reqw[i]) rmt_commited[comm_key_reqw[i]] <= comm_value_reqw[i];
      end
      for (int i = 0; i < LREG_COUNT; i++) begin
        rmt_entry[i] <= ooo_types::preg_t'(snap_r_sel[i*PREG_BITS+:PREG_BITS]);
      end
    end else begin
      for (int i = 0; i < DISPATCH_W; i++) begin
        if (comm_valid_reqw[i]) rmt_commited[comm_key_reqw[i]] <= comm_value_reqw[i];
      end

      if (!stall) begin
        for (int i = 0; i < LREG_COUNT; i++) begin
          rmt_entry[i] <= next_rmt[DISPATCH_W-1][i];
        end
      end
    end
  end

endmodule

`default_nettype wire
