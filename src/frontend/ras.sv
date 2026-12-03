`timescale 1ns / 1ps
`default_nettype none

module ras #(
    parameter int RAS_SIZE = frontend_pkg::DEFAULT_RAS_SIZE
) (
    input wire logic clk,
    input wire logic rst,

    input wire logic [frontend_pkg::FETCH_W-1:0] ras_push,
    input wire types::pc_t ras_push_pc[frontend_pkg::FETCH_W],
    input wire logic [frontend_pkg::FETCH_W-1:0] ras_pop,

    input wire logic [frontend_pkg::FETCH_W-1:0] snap_push,
    input wire ooo_types::br_tag_t snap_push_tag[frontend_pkg::FETCH_W],

    input wire logic snap_recov,
    input wire ooo_types::br_tag_t snap_recov_tag,

    // load violation flush (committed call/ret tracking can replace reset when added)
    input wire logic comm_recov,

    output types::pc_t ras_target
);

  localparam int MAX_BR = ooo_types::MAX_BR;
  localparam int FETCH_W = frontend_pkg::FETCH_W;

  localparam int RAS_IDX_W = (RAS_SIZE > 1) ? $clog2(RAS_SIZE) : 1;
  typedef logic [RAS_IDX_W-1:0] ras_idx_t;
  localparam ras_idx_t LAST_IDX = ras_idx_t'(RAS_SIZE - 1);

  typedef struct packed {
    ras_idx_t head;
    types::pc_t [RAS_SIZE-1:0] entry;
  } ras_state_t;

  ras_state_t state;
  ras_state_t snap[MAX_BR];

  function automatic ras_idx_t inc_idx(input ras_idx_t idx);
    return (idx == LAST_IDX) ? '0 : (idx + ras_idx_t'(1));
  endfunction

  function automatic ras_idx_t dec_idx(input ras_idx_t idx);
    return (idx == '0) ? LAST_IDX : (idx - ras_idx_t'(1));
  endfunction

  assign ras_target = state.entry[state.head];

  ras_state_t state_after_lane[FETCH_W];
  ras_state_t state_next;
  always_comb begin : calc_next_state
    ras_state_t cur;
    cur = state;
    for (int i = 0; i < FETCH_W; i++) begin
      unique case ({ras_push[i], ras_pop[i]})
        2'b10: begin
          cur.head = inc_idx(cur.head);
          cur.entry[cur.head] = ras_push_pc[i];
        end
        2'b01: begin
          cur.head = dec_idx(cur.head);
        end
        2'b11: begin
          cur.entry[cur.head] = ras_push_pc[i];
        end
        default: ;
      endcase
      state_after_lane[i] = cur;
    end
    state_next = cur;
  end

  always_ff @(posedge clk) begin : update_ras
    if (rst || comm_recov) begin
      state.entry <= '0;
      state.head  <= LAST_IDX;
    end else if (snap_recov) begin
      state <= snap[snap_recov_tag];
    end else begin
      state <= state_next;
    end
  end

  always_ff @(posedge clk) begin : update_snap
    if (rst || comm_recov) begin
      for (int i = 0; i < MAX_BR; i++) begin
        snap[i].entry <= '0;
        snap[i].head  <= LAST_IDX;
      end
    end else if (!snap_recov) begin
      for (int i = 0; i < FETCH_W; i++) begin
        if (snap_push[i]) begin
          snap[snap_push_tag[i]] <= state_after_lane[i];
        end
      end
    end
  end

endmodule
`default_nettype wire
