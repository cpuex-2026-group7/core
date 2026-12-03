`timescale 1ns / 1ps
`default_nettype none

module fetchq #(
    parameter int IDX_WIDTH = frontend_pkg::DEFAULT_FETCHQ_IDX_WIDTH,
    parameter int DISPATCH_W = ooo_types::DISPATCH_W
) (
    input wire logic clk,
    input wire logic rst,

    input wire frontend_pkg::fetch_packet_t din,
    input wire logic push,

    input wire ooo_types::brmask_t resolve_mask,

    output frontend_pkg::fetchq_entry_t dout [DISPATCH_W],
    input wire logic pop,

    output logic ready,
    output logic [DISPATCH_W-1:0] valid
);

  localparam int FETCH_W = frontend_pkg::FETCH_W;
  localparam int FETCH_IDX_W = (FETCH_W > 1) ? $clog2(FETCH_W) : 1;
  localparam int NENTRY = 2 ** IDX_WIDTH;
  localparam int PTR_W = IDX_WIDTH + 1;

  frontend_pkg::fetchq_entry_t data[NENTRY];

  // Compact valid lanes of the incoming fetch packet into contiguous entries.
  frontend_pkg::fetchq_entry_t compacted[FETCH_W];
  logic [PTR_W-1:0] push_cnt;

  always_comb begin : compact_din
    push_cnt = '0;
    for (int i = 0; i < FETCH_W; i++) begin
      compacted[i] = '0;
    end
    for (int i = 0; i < FETCH_W; i++) begin
      if (din.valid[i]) begin
        compacted[push_cnt[FETCH_IDX_W-1:0]].instr      = din.instr[i];
        compacted[push_cnt[FETCH_IDX_W-1:0]].pc         = din.pc_head + types::pc_t'(i);
        compacted[push_cnt[FETCH_IDX_W-1:0]].predict_pc = din.predict_pc[i];
        compacted[push_cnt[FETCH_IDX_W-1:0]].ftq_idx    = din.ftq_idx;
        compacted[push_cnt[FETCH_IDX_W-1:0]].brmask     = din.brmask[i] & ~resolve_mask;
        compacted[push_cnt[FETCH_IDX_W-1:0]].brtag      = din.brtag[i];
        push_cnt = push_cnt + PTR_W'(1);
      end
    end
  end

  logic [PTR_W-1:0] ptr_head, ptr_tail;
  logic [PTR_W-1:0] count, free_slots;

  assign count = ptr_tail - ptr_head;
  assign free_slots = PTR_W'(NENTRY) - count;
  assign ready = (free_slots >= PTR_W'(FETCH_W));

  always_comb begin : calc_dout
    for (int k = 0; k < DISPATCH_W; k++) begin
      logic [IDX_WIDTH-1:0] ridx;
      ridx = ptr_head[IDX_WIDTH-1:0] + IDX_WIDTH'(k);
      valid[k] = (count > PTR_W'(k));
      dout[k] = data[ridx];
      dout[k].brmask = data[ridx].brmask & ~resolve_mask;
    end
  end

  logic [PTR_W-1:0] pop_cnt;
  assign pop_cnt = (count >= PTR_W'(DISPATCH_W)) ? PTR_W'(DISPATCH_W) : count;

  logic do_push;
  assign do_push = push && ready && (push_cnt != '0);

  logic do_pop;
  assign do_pop = pop && (pop_cnt != '0);

  always_ff @(posedge clk) begin
    if (rst) begin
      ptr_head <= '0;
      ptr_tail <= '0;
    end else begin
      for (int j = 0; j < NENTRY; j++) begin
        data[j].brmask <= data[j].brmask & ~resolve_mask;
      end
      if (do_push) begin
        for (int k = 0; k < FETCH_W; k++) begin
          if (PTR_W'(k) < push_cnt) begin
            data[ptr_tail[IDX_WIDTH-1:0] + IDX_WIDTH'(k)] <= compacted[k];
          end
        end
        ptr_tail <= ptr_tail + push_cnt;
      end
      if (do_pop) begin
        ptr_head <= ptr_head + pop_cnt;
      end
    end
  end

endmodule

`default_nettype wire
