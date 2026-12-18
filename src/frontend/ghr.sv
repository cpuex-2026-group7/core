`timescale 1ns / 1ps
`default_nettype none

// priority is
// comm_recov > snap_recov > spec push
module ghr #(
    parameter int GHR_ENTRY = frontend_pkg::DEFAULT_GHR_ENTRY
) (
    input wire logic clk,
    input wire logic rst,

    output logic [GHR_ENTRY-1:0] ghr,

    input wire logic [frontend_pkg::FETCH_W-1:0] spec_valid,
    input wire logic [frontend_pkg::FETCH_W-1:0] spec_taken,
    input wire frontend_pkg::ghr_push_t ghr_push_comm,

    input wire logic [frontend_pkg::FETCH_W-1:0] snap_push,
    input wire ooo_types::br_tag_t snap_push_tag[frontend_pkg::FETCH_W],

    input wire logic snap_recov,
    input wire ooo_types::br_tag_t snap_recov_tag,
    input wire logic snap_recov_taken,

    input wire logic comm_recov,
    input wire logic fire_instr
);

  localparam int MAX_BR  = ooo_types::MAX_BR;
  localparam int FETCH_W = frontend_pkg::FETCH_W;

  logic [GHR_ENTRY-1:0] ghr_snapshot[MAX_BR];
  logic [MAX_BR-1:0] snap_is_cond;
  logic [GHR_ENTRY-1:0] ghr_commited;

  function automatic logic [GHR_ENTRY-1:0] push_comm(input logic [GHR_ENTRY-1:0] hist,
                                                     input frontend_pkg::ghr_push_t push_info);
    logic [GHR_ENTRY-1:0] mask;
    mask = (GHR_ENTRY'(1) << push_info.size) - GHR_ENTRY'(1);
    return (hist << push_info.size) | (GHR_ENTRY'(push_info.taken) & mask);
  endfunction

  logic [GHR_ENTRY-1:0] ghr_before_lane[FETCH_W];
  logic [GHR_ENTRY-1:0] ghr_spec_next;
  always_comb begin : calc_spec_ghr
    logic [GHR_ENTRY-1:0] cur;
    cur = ghr;
    for (int i = 0; i < FETCH_W; i++) begin
      ghr_before_lane[i] = cur;
      if (spec_valid[i]) begin
        cur = {cur[GHR_ENTRY-2:0], spec_taken[i]};
      end
    end
    ghr_spec_next = cur;
  end

  logic [GHR_ENTRY-1:0] ghr_recov_next;
  assign ghr_recov_next = snap_is_cond[snap_recov_tag]
      ? {ghr_snapshot[snap_recov_tag][GHR_ENTRY-2:0], snap_recov_taken}
      : ghr_snapshot[snap_recov_tag];

  logic [GHR_ENTRY-1:0] ghr_comm_next;
  assign ghr_comm_next = push_comm(ghr_commited, ghr_push_comm);

  always_ff @(posedge clk) begin : update_ghr
    if (rst) begin
      ghr <= '0;
    end else if (comm_recov) begin
      ghr <= ghr_comm_next;
    end else if (snap_recov) begin
      ghr <= ghr_recov_next;
    end else if (fire_instr) begin
      ghr <= ghr_spec_next;
    end
  end

  always_ff @(posedge clk) begin : update_snapshot
    if (rst) begin
      for (int i = 0; i < MAX_BR; i++) begin
        ghr_snapshot[i] <= '0;
      end
      snap_is_cond <= '0;
    end else if (!comm_recov && !snap_recov && fire_instr) begin
      for (int i = 0; i < FETCH_W; i++) begin
        if (snap_push[i]) begin
          ghr_snapshot[snap_push_tag[i]] <= ghr_before_lane[i];
          snap_is_cond[snap_push_tag[i]] <= spec_valid[i];
        end
      end
    end
  end

  always_ff @(posedge clk) begin : update_commit
    if (rst) begin
      ghr_commited <= '0;
    end else begin  // commit recovery is accepted even on frontend stall.
      ghr_commited <= ghr_comm_next;
    end
  end

endmodule
`default_nettype wire
