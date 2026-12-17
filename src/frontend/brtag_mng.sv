`timescale 1ns / 1ps
`default_nettype none

module brtag_mng #(
    parameter int FETCH_W = frontend_pkg::FETCH_W
) (
    input wire logic rst,
    input wire logic clk,

    input wire logic [FETCH_W-1:0] req,
    input wire logic alloc_en,
    output ooo_types::br_tag_t resp[FETCH_W],
    output logic resp_valid,

    // squashed_brtag_mask[i] = |(brmask[i] & kill_mask)
    // return_mask = resolve_mask | kill_mask | squashed_brtag_mask
    input wire ooo_types::brmask_t resolve_mask,
    input wire ooo_types::brmask_t kill_mask,

    output ooo_types::brmask_t brmask[FETCH_W]
);

  localparam int MAX_BR = ooo_types::MAX_BR;

  // 分岐命令のbrtag
  ooo_types::brmask_t brmask_storage[MAX_BR];
  logic [MAX_BR-1:0] brtag_freelist;
  logic [MAX_BR-1:0] remaining;
  logic [MAX_BR-1:0] selected_onehot[FETCH_W];
  ooo_types::br_tag_t selected_num[FETCH_W];

  ooo_types::brmask_t return_mask;
  ooo_types::brmask_t squashed_brtag_mask;

  for (genvar i = 0; i < MAX_BR; i++) begin : gen_calc_sqbrtag_mask
    assign squashed_brtag_mask[i] = !brtag_freelist[i] && (|(brmask_storage[i] & kill_mask));
  end

  assign return_mask = resolve_mask | kill_mask | squashed_brtag_mask;

  always_ff @(posedge clk) begin : update_list
    if (rst) begin
      brtag_freelist <= '1;
    end else begin
      brtag_freelist <= (alloc_en ? remaining : brtag_freelist) | return_mask;
    end
  end

  always_ff @(posedge clk) begin : update_brmask_storage
    if (rst) begin
      for (int i = 0; i < MAX_BR; i++) begin
        brmask_storage[i] <= '0;
      end
    end else begin
      for (int i = 0; i < MAX_BR; i++) begin
        if (return_mask[i]) begin
          brmask_storage[i] <= '0;
        end else begin
          brmask_storage[i] <= brmask_storage[i] & ~resolve_mask;
        end
      end
      if (alloc_en) begin
        for (int i = 0; i < FETCH_W; i++) begin
          if (resp_valid && req[i]) begin
            brmask_storage[resp[i]] <= brmask[i];
          end
        end
      end
    end
  end

  generate
    if (FETCH_W == 4 && MAX_BR == 8) begin : optimized
      function automatic logic [2:0] popcount4(input logic [3:0] x);
        return (x[0] + x[1]) + (x[2] + x[3]);
      endfunction

      function automatic logic [3:0] popcount8(input logic [7:0] x);
        return ((x[0] + x[1]) + (x[2] + x[3])) + ((x[4] + x[5]) + (x[6] + x[7]));
      endfunction

      logic [1:0] req_rank[FETCH_W];
      assign req_rank[0] = 2'b00;
      for (genvar i = 1; i < FETCH_W; i++) begin : gen_calc_req_rank
        assign req_rank[i] = 2'(popcount4(req[i-1:0]));
      end

      logic [3:0] freelist_rank[MAX_BR];
      assign freelist_rank[0] = 4'b0000;
      for (genvar i = 1; i < MAX_BR; i++) begin : gen_calc_freelist_rank
        assign freelist_rank[i] = 4'(popcount8(brtag_freelist[i-1:0]));
      end

      // candicate_onehot[i] = 1-hot of the rank-i req resp
      logic [MAX_BR-1:0] candicate_onehot[FETCH_W];
      for (genvar i = 0; i < FETCH_W; i++) begin : gen_calc_candicate_onehot
        for (genvar j = 0; j < MAX_BR; j++) begin : gen_calc_candicate_onehot_inner
          assign candicate_onehot[i][j] = brtag_freelist[j] && (freelist_rank[j] == i);
        end
      end

      logic [MAX_BR-1:0] candicate_onehot_acc[FETCH_W];
      for (genvar i = 0; i < FETCH_W; i++) begin : gen_calc_candicate_onehot_acc
        for (genvar j = 0; j < MAX_BR; j++) begin : gen_calc_candicate_onehot_acc_inner
          assign candicate_onehot_acc[i][j] = brtag_freelist[j] && (freelist_rank[j] <= i);
        end
      end

      function automatic logic [$clog2(MAX_BR)-1:0] onehot_to_num(input logic [MAX_BR-1:0] onehot);
        logic [$clog2(MAX_BR)-1:0] num;
        num = '0;
        case (onehot)
          8'b0000_0001: num = 3'd0;
          8'b0000_0010: num = 3'd1;
          8'b0000_0100: num = 3'd2;
          8'b0000_1000: num = 3'd3;
          8'b0001_0000: num = 3'd4;
          8'b0010_0000: num = 3'd5;
          8'b0100_0000: num = 3'd6;
          8'b1000_0000: num = 3'd7;
          default: num = '0;
        endcase
        return num;
      endfunction

      for (genvar i = 0; i < FETCH_W; i++) begin : gen_calc_resp
        assign resp[i] = onehot_to_num(candicate_onehot[req_rank[i]]);
      end

      always_comb begin : calc_brmask
        for (int i = 0; i < FETCH_W; i++) begin
          if (req_rank[i] == 0) begin
            brmask[i] = (~brtag_freelist) & ~resolve_mask;
          end else begin
            brmask[i] = ((~brtag_freelist)
              | candicate_onehot_acc[req_rank[i]-2'd1])
              & ~resolve_mask;
          end
        end
      end

      assign resp_valid = 4'(popcount4(req)) <= popcount8(brtag_freelist);

      for (genvar j = 0; j < MAX_BR; j++) begin : gen_calc_remaining
        assign remaining[j] = brtag_freelist[j] && (freelist_rank[j] >= 4'(popcount4(req)));
      end

    end else begin : fallback
      always_comb begin : find_entry
        remaining  = brtag_freelist;
        resp_valid = 1'b1;
        for (int i = 0; i < FETCH_W; i++) begin
          brmask[i] = (~remaining) & ~resolve_mask;
          selected_onehot[i] = '0;
          if (req[i]) begin
            selected_onehot[i] = remaining & (~remaining + 1);
            remaining = remaining & ~selected_onehot[i];
            resp_valid &= |selected_onehot[i];
          end
        end
      end

      for (genvar i = 0; i < FETCH_W; ++i) begin : gen_one_hot_enc
        one_hot_enc #(
            .SIZE(MAX_BR)
        ) u_one_hot_enc (
            .onehot(selected_onehot[i]),
            .num(selected_num[i])
        );
      end

      always_comb begin : finalize
        for (int i = 0; i < FETCH_W; i++) begin
          resp[i] = selected_num[i];
        end
      end
    end
  endgenerate

endmodule

`default_nettype wire
