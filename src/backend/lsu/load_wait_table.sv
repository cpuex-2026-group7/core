`timescale 1ns / 1ps
`default_nettype none

module load_wait_table
  import lsu_types::*;
#(
  parameter int DISP_W = 1,
  parameter int RST_CNT_W = 15  // 2^RST_CNT_Wサイクルごとに全部消す
) (
  input wire logic clk,
  input wire logic rst,

  // dispatch
  input wire lwt_idx_t r_idx[DISP_W],
  output logic wait_load[DISP_W],

  // 順序違反でflushしたload
  input wire logic w_en,
  input wire lwt_idx_t w_idx
);

  logic [ LWT_SIZE-1:0] wait_table;
  logic [RST_CNT_W-1:0] rst_cnt;

  always_comb begin
    for (int i = 0; i < DISP_W; i++) begin
      wait_load[i] = wait_table[r_idx[i]];
    end
  end

  logic [RST_CNT_W-1:0] n_rst_cnt;
  assign n_rst_cnt = rst_cnt + 1'b1;
  always_ff @(posedge clk) begin
    if (rst) begin
      rst_cnt <= 0;
    end else begin
      rst_cnt <= n_rst_cnt;
    end

    if (rst_cnt == '0) begin
      wait_table <= '0;
    end
    if (w_en) begin
      wait_table[w_idx] <= 1'b1;
    end
  end

endmodule

`default_nettype wire
