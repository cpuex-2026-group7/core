`timescale 1ns / 1ps
`default_nettype none

module fetchq #(
    parameter int IDX_WIDTH = 5
) (
    input wire logic clk,
    input wire logic rst,

    input wire frontend_pkg::fetch_packet_t din,
    input wire logic push,

    input wire ooo_types::brmask_t resolve_mask,

    output frontend_pkg::fetch_packet_t dout,
    input wire logic pop,

    output logic ready,
    output logic valid
);

  localparam int NENTRY = 2 ** IDX_WIDTH;

  frontend_pkg::fetch_packet_t data[NENTRY];
  frontend_pkg::fetch_packet_t din_resolved;

  always_comb begin : calc_din_dout
    din_resolved = din;
    dout = data[ptr_head];
    for (int k = 0; k < frontend_pkg::FETCH_W; k++) begin
      din_resolved.brmask[k] = din.brmask[k] & ~resolve_mask;
      dout.brmask[k] = data[ptr_head].brmask[k] & ~resolve_mask;
    end
  end

  logic [IDX_WIDTH-1:0] ptr_head, ptr_tail, ptr_head_next, ptr_tail_next;
  assign ptr_head_next = ptr_head + IDX_WIDTH'(1);
  assign ptr_tail_next = ptr_tail + IDX_WIDTH'(1);

  assign ready = ptr_head != ptr_tail_next;  // !full
  assign valid = ptr_head != ptr_tail;  // !empty

  logic do_push;
  assign do_push = push & ready;
  logic do_pop;
  assign do_pop = pop & valid;

  always_ff @(posedge clk) begin
    if (rst) begin
      ptr_head <= IDX_WIDTH'(0);
      ptr_tail <= IDX_WIDTH'(0);
    end else begin
      for (int j = 0; j < NENTRY; j++) begin
        if (!(do_push && (IDX_WIDTH'(j) == ptr_tail))) begin
          for (int k = 0; k < frontend_pkg::FETCH_W; k++) begin
            data[j].brmask[k] <= data[j].brmask[k] & ~resolve_mask;
          end
        end
      end
      if (do_push) begin
        data[ptr_tail] <= din_resolved;
        ptr_tail <= ptr_tail_next;
      end
      if (do_pop) begin
        ptr_head <= ptr_head_next;
      end
    end
  end

endmodule

`default_nettype wire
