`timescale 1ns / 1ps
`default_nettype none

module load_wait_table
  import lsu_types::*;
#(
  parameter int DISP_W = 1,
  parameter int VIO_RST_CNT_W = 15,  // 各エントリを2^VIO_RST_CNT_Wサイクルごとに消す
  parameter int FWD_RST_CNT_W = 12  // 各エントリを2^FWD_RST_CNT_Wサイクルごとに消す
) (
  input wire logic clk,
  input wire logic rst,

  // dispatch
  input wire lwt_idx_t r_idx[DISP_W],
  output lwt_entry_t lwt_data[DISP_W],

  // 順序違反でflushしたload
  input wire logic vio_w_en,
  input wire lwt_idx_t vio_w_idx,
  // forward元が見つかったload
  input wire logic fwd_w_en,
  input wire lwt_idx_t fwd_w_idx
);

  logic vio_table[1 << LWT_VIO_W];
  logic fwd_table[1 << LWT_FWD_W];

  initial begin
    for (int i = 0; i < (1 << LWT_VIO_W); i++) vio_table[i] = 1'b0;
    for (int i = 0; i < (1 << LWT_FWD_W); i++) fwd_table[i] = 1'b0;
  end

  logic [LWT_VIO_W-1:0] vio_r_index [DISP_W];
  logic [LWT_VIO_W-1:0] vio_w_index;
  logic [LWT_FWD_W-1:0] fwd_r_index [DISP_W];
  logic [LWT_FWD_W-1:0] fwd_w_index;

  always_comb begin
    for (int i = 0; i < DISP_W; i++) begin
      vio_r_index[i] = r_idx[i][LWT_VIO_W-1:0];
      fwd_r_index[i] = r_idx[i][LWT_FWD_W-1:0];
    end
    vio_w_index = vio_w_idx[LWT_VIO_W-1:0];
    fwd_w_index = fwd_w_idx[LWT_FWD_W-1:0];
  end

  always_comb begin
    for (int i = 0; i < DISP_W; i++) begin
      lwt_data[i].violation = vio_table[vio_r_index[i]];
      lwt_data[i].fwd = fwd_table[fwd_r_index[i]];
    end
  end

  localparam int RST_CNT_W = VIO_RST_CNT_W > FWD_RST_CNT_W ? VIO_RST_CNT_W : FWD_RST_CNT_W;
  logic [RST_CNT_W-1:0] rst_cnt;

  // RST_CNT_W == エントリ数のbit幅なら毎サイクル消す
  localparam logic [RST_CNT_W-1:0] VIO_RST_MASK = RST_CNT_W'((1 << (VIO_RST_CNT_W - LWT_VIO_W)) - 1);
  localparam logic [RST_CNT_W-1:0] FWD_RST_MASK = RST_CNT_W'((1 << (FWD_RST_CNT_W - LWT_FWD_W)) - 1);

  always_ff @(posedge clk) begin
    rst_cnt <= rst_cnt + 1'b1;
    if (rst) rst_cnt <= '0;
  end

  // 1Wにまとめる
  logic vio_we, vio_wdata;
  logic [LWT_VIO_W-1:0] vio_waddr;
  logic fwd_we, fwd_wdata;
  logic [LWT_FWD_W-1:0] fwd_waddr;

  always_comb begin
    vio_we = vio_w_en || (rst_cnt & VIO_RST_MASK) == '0;
    vio_wdata = vio_w_en;  // vio記録なら1 rstなら0
    vio_waddr = vio_w_en ? vio_w_index : rst_cnt[VIO_RST_CNT_W-1-:LWT_VIO_W];

    fwd_we = fwd_w_en || (rst_cnt & FWD_RST_MASK) == '0;
    fwd_wdata = fwd_w_en;
    fwd_waddr = fwd_w_en ? fwd_w_index : rst_cnt[FWD_RST_CNT_W-1-:LWT_FWD_W];
  end

  always_ff @(posedge clk) begin
    if (vio_we) vio_table[vio_waddr] <= vio_wdata;
    if (fwd_we) fwd_table[fwd_waddr] <= fwd_wdata;
  end

endmodule

`default_nettype wire
