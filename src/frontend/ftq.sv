`timescale 1ns / 1ps
`default_nettype none

module ftq (
    input wire logic clk,
    input wire logic rst,

    input wire frontend_pkg::ftq_data_t din,
    input wire logic push,

    output ooo_types::ftq_idx_t next_ftq_idx,

    input wire ooo_types::ftq_idx_t ftq_idx_req_redirect,
    output frontend_pkg::ftq_data_t ftq_resp_redirect,

    output frontend_pkg::ftq_data_t ftq_head_dout,
    input wire logic pop,

    output logic full,

    input wire logic restore_en,
    input wire ooo_types::ftq_idx_t restore_idx,
    input wire frontend_pkg::fetch_lane_t restore_pc_lsb
);

  localparam int IDX_WIDTH = ooo_types::FTQ_IDX_WIDTH;
  localparam int NENTRY = 2 ** IDX_WIDTH;

  frontend_pkg::ftq_data_t data[NENTRY];

  assign ftq_resp_redirect = data[ftq_idx_req_redirect];
  assign ftq_head_dout = data[ptr_head];

  ooo_types::ftq_idx_t ptr_head, ptr_tail, ptr_head_next, ptr_tail_next;
  assign ptr_head_next = ptr_head + ooo_types::ftq_idx_t'(1);
  assign ptr_tail_next = ptr_tail + ooo_types::ftq_idx_t'(1);

  assign next_ftq_idx = ptr_tail;

  logic empty;
  assign full = ptr_head == ptr_tail_next;
  assign empty = ptr_head == ptr_tail;

  logic do_push;
  assign do_push = push & !full & !restore_en;  // reject push on backend redirect
  logic do_pop;
  assign do_pop = pop & !empty;

  always_ff @(posedge clk) begin
    if (rst) begin
      ptr_head <= ooo_types::ftq_idx_t'(0);
      ptr_tail <= ooo_types::ftq_idx_t'(0);
    end else begin
      if (do_push) begin
        data[ptr_tail] <= din;
        ptr_tail <= ptr_tail_next;
      end
      if (do_pop) begin
        ptr_head <= ptr_head_next;
      end
      if (restore_en) begin
        ptr_tail <= restore_idx + ooo_types::ftq_idx_t'(1);
        data[restore_idx].last_br_lane <= (frontend_pkg::FETCH_W > 1)
            ? (restore_pc_lsb - data[restore_idx].pc[frontend_pkg::FETCH_LANE_W-1:0])
            : '0;
      end
    end
  end

endmodule

`default_nettype wire
