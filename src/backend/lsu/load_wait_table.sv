`timescale 1ns / 1ps
`default_nettype none

module load_wait_table
  import lsu_types::*;
#(
  parameter int DISP_W = 1,
  parameter int VIO_RST_CNT_W = 15,  // 2^VIO_RST_CNT_Wサイクルごとに全部消す
  parameter int FWD_RST_CNT_W = 15  // 2^FWD_RST_CNT_Wサイクルごとに全部消す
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

  lwt_entry_t [LWT_SIZE-1:0] wait_table;
  logic [VIO_RST_CNT_W-1:0] vio_rst_cnt;
  logic [FWD_RST_CNT_W-1:0] fwd_rst_cnt;

  always_comb begin
    for (int i = 0; i < DISP_W; i++) begin
      lwt_data[i] = wait_table[r_idx[i]];
    end
  end

  logic [VIO_RST_CNT_W-1:0] n_vio_rst_cnt;
  logic [FWD_RST_CNT_W-1:0] n_fwd_rst_cnt;
  assign n_vio_rst_cnt = vio_rst_cnt + 1'b1;
  assign n_fwd_rst_cnt = fwd_rst_cnt + 1'b1;
  always_ff @(posedge clk) begin
    if (rst) begin
      vio_rst_cnt <= 0;
      fwd_rst_cnt <= 0;
    end else begin
      vio_rst_cnt <= n_vio_rst_cnt;
      fwd_rst_cnt <= n_fwd_rst_cnt;
    end

    if (vio_rst_cnt == '0) begin
      for (int i = 0; i < LWT_SIZE; i++) begin
        wait_table[i].violation <= 1'b0;
      end
    end
    if (fwd_rst_cnt == '0) begin
      for (int i = 0; i < LWT_SIZE; i++) begin
        wait_table[i].fwd <= 1'b0;
      end
    end
    if (vio_w_en) begin
      wait_table[vio_w_idx].violation <= 1'b1;
    end
    if (fwd_w_en) begin
      wait_table[fwd_w_idx].fwd <= 1'b1;
    end
  end

endmodule

`default_nettype wire
