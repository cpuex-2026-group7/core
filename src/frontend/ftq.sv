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
    input wire frontend_pkg::fetch_lane_t restore_pc_lsb
);

  localparam int IDX_WIDTH = ooo_types::FTQ_IDX_WIDTH;
  localparam int NENTRY = 2 ** IDX_WIDTH;

  ooo_types::ftq_idx_t restore_idx;
  assign restore_idx = ftq_idx_req_redirect;

  frontend_pkg::ftq_data_imm_t din_imm;
  always_comb begin
    din_imm.pc = din.pc;
    din_imm.bp_data = din.bp_data;
  end

  // frontend_pkg::ftq_data_t data[NENTRY];

  logic [$clog2(NENTRY)-1:0] data_r_addr[2];
  frontend_pkg::ftq_data_imm_t data_r_data[2];
  always_comb begin : construct_lut_i
    data_r_addr[0] = ftq_idx_req_redirect;
    data_r_addr[1] = ptr_head;
  end

  logic w_en_i[1];
  ooo_types::ftq_idx_t w_addr_i[1];
  frontend_pkg::ftq_data_imm_t w_data_i[1];
  assign w_en_i[0] = !rst && do_push;
  assign w_addr_i[0] = ptr_tail;
  assign w_data_i[0] = din_imm;

  multi_port_ram #(
    .SIZE(NENTRY),
    .ENTRY_WIDTH($bits(frontend_pkg::ftq_data_imm_t)),
    .R(2),
    .W(1)
  ) u_entries (
    .clk(clk),
    .w_en(w_en_i),
    .w_addr(w_addr_i),
    .w_data(w_data_i),
    .r_addr(data_r_addr),
    .r_data(data_r_data)
  );

  frontend_pkg::fetch_lane_t last_br_lane[NENTRY];

  assign ftq_resp_redirect = '{
    pc: data_r_data[0].pc,
    bp_data: data_r_data[0].bp_data,
    last_br_lane: last_br_lane[ftq_idx_req_redirect]
  };
  assign ftq_head_dout = '{
    pc: data_r_data[1].pc,
    bp_data: data_r_data[1].bp_data,
    last_br_lane: last_br_lane[ptr_head]
  };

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
        last_br_lane[ptr_tail] <= din.last_br_lane;
        ptr_tail <= ptr_tail_next;
      end
      if (do_pop) begin
        ptr_head <= ptr_head_next;
      end
      if (restore_en) begin
        ptr_tail <= restore_idx + ooo_types::ftq_idx_t'(1);
        last_br_lane[restore_idx] <= (frontend_pkg::FETCH_W > 1)
            ? (restore_pc_lsb - data_r_data[0].pc[frontend_pkg::FETCH_LANE_W-1:0])
            : '0;
      end
    end
  end

endmodule

`default_nettype wire
