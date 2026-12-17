`timescale 1ns / 1ps
`default_nettype none

module load_wait_table
  import types::*;
#(
  parameter int LD_DISP_W = 1,
  parameter int WAIT_TABLE_SIZE = 1024,
  parameter int RST_CNT_W = 15
) (
  input wire logic clk,
  input wire logic rst,

  // dispatch
  input wire pc_t r_pc[LD_DISP_W],
  output logic wait_load[LD_DISP_W],

  // 順序違反でflushしたloadのpc
  input wire logic flush,
  input wire pc_t  w_pc
);

  localparam int IDX_W = $clog2(WAIT_TABLE_SIZE);

  function automatic logic [IDX_W-1:0] pc_hash(input pc_t pc);
    return pc[IDX_W-1:0];
  endfunction

  logic [WAIT_TABLE_SIZE-1:0] wait_table;
  logic [RST_CNT_W-1:0] rst_cnt;

  always_comb begin
    for (int i = 0; i < LD_DISP_W; i++) begin
      wait_load[i] = wait_table[pc_hash(r_pc[i])];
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
    if (flush) begin
      wait_table[pc_hash(w_pc)] <= 1'b1;
    end
  end

endmodule

`default_nettype wire
