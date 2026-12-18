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
    input wire logic update_en,

    output types::pc_t ras_target
);

  localparam int MAX_BR = ooo_types::MAX_BR;
  localparam int FETCH_W = frontend_pkg::FETCH_W;

  localparam int RAS_IDX_W = (RAS_SIZE > 1) ? $clog2(RAS_SIZE) : 1;
  typedef logic [RAS_IDX_W-1:0] ras_idx_t;
  localparam ras_idx_t LAST_IDX = ras_idx_t'(RAS_SIZE - 1);

  typedef struct packed {
    ras_idx_t   head;
    types::pc_t tos;
  } ras_snap_t;

  ras_idx_t                  head;
  types::pc_t [RAS_SIZE-1:0] entry;
  ras_snap_t                 snap  [MAX_BR];

  function automatic ras_idx_t inc_idx(input ras_idx_t idx);
    return (idx == LAST_IDX) ? '0 : (idx + ras_idx_t'(1));
  endfunction

  function automatic ras_idx_t dec_idx(input ras_idx_t idx);
    return (idx == '0) ? LAST_IDX : (idx - ras_idx_t'(1));
  endfunction

  localparam int POPCOUNT_W = $clog2(FETCH_W + 1);

  // 現時点では、汎用性のため、forを使っているが、
  // もしcriticalになるようであれば、(x[0] + x[1]) + (x[2] + x[3])のように展開することも検討する
  function automatic logic [POPCOUNT_W-1:0] popcount(input logic [FETCH_W-1:0] x);
    logic [POPCOUNT_W-1:0] count;
    count = '0;
    for (int i = 0; i < FETCH_W; i++) begin
      count = count + POPCOUNT_W'(x[i]);
    end
    return count;
  endfunction

  assign ras_target = entry[head];

  ras_idx_t                    head_next;
  types::pc_t [  RAS_SIZE-1:0] entry_next;
  ras_snap_t                   snap_after_lane[FETCH_W];

  ras_idx_t                    head_after_lane[FETCH_W];

  logic       [POPCOUNT_W-1:0] popcount_push  [FETCH_W];
  logic       [POPCOUNT_W-1:0] popcount_pop   [FETCH_W];

  for (genvar i = 0; i < FETCH_W; i++) begin : gen_calc_popcount_and_head_after_lane
    assign popcount_push[i] = popcount(FETCH_W'(ras_push[i:0]));
    assign popcount_pop[i] = popcount(FETCH_W'(ras_pop[i:0]));
    assign head_after_lane[i] = head + popcount_push[i] - popcount_pop[i];
  end

  assign head_next = head + popcount_push[FETCH_W-1] - popcount_pop[FETCH_W-1];

  for (genvar i = 0; i < RAS_SIZE; i++) begin : gen_calc_entry_next
    always_comb begin : calc_entry_next
      entry_next[i] = entry[i];
      for (int j = 0; j < FETCH_W; j++) begin
        if (ras_push[j] && (head_after_lane[j] == i)) entry_next[i] = ras_push_pc[j];
      end
    end
  end

  for (genvar i = 0; i < FETCH_W; i++) begin : gen_calc_snap_after_lane
    always_comb begin : calc_tos
      types::pc_t tos;
      tos = entry[head_after_lane[i]];
      for (int j = 0; j <= i; j++) begin
        if (ras_push[j] && (head_after_lane[j] == head_after_lane[i])) tos = ras_push_pc[j];
      end
      snap_after_lane[i] = '{head: head_after_lane[i], tos: tos};
    end
  end


  /*
  always_comb begin : calc_next_state
    ras_idx_t                  cur_head;
    types::pc_t [RAS_SIZE-1:0] cur_entry;
    cur_head  = head;
    cur_entry = entry;
    for (int i = 0; i < FETCH_W; i++) begin
      unique case ({
        ras_push[i], ras_pop[i]
      })
        2'b10: begin
          cur_head            = inc_idx(cur_head);
          cur_entry[cur_head] = ras_push_pc[i];
        end
        2'b01: begin
          cur_head = dec_idx(cur_head);
        end
        2'b11: begin
          cur_entry[cur_head] = ras_push_pc[i];
        end
        default: ;
      endcasen
      snap_after_lane[i] = '{head: cur_head, tos: cur_entry[cur_head]};
    end
    head_next  = cur_head;
    entry_next = cur_entry;
  end
  */

  always_ff @(posedge clk) begin : update_ras
    if (rst || comm_recov) begin
      entry <= '0;
      head  <= LAST_IDX;
    end else if (snap_recov) begin
      head                             <= snap[snap_recov_tag].head;
      entry[snap[snap_recov_tag].head] <= snap[snap_recov_tag].tos;
    end else if (update_en) begin
      head  <= head_next;
      entry <= entry_next;
    end
  end

  always_ff @(posedge clk) begin : update_snap
    if (rst || comm_recov) begin
      for (int i = 0; i < MAX_BR; i++) begin
        snap[i] <= '{head: LAST_IDX, tos: '0};
      end
    end else if (update_en && !snap_recov) begin
      for (int i = 0; i < FETCH_W; i++) begin
        if (snap_push[i]) begin
          snap[snap_push_tag[i]] <= snap_after_lane[i];
        end
      end
    end
  end

endmodule
`default_nettype wire
