`timescale 1ns / 1ps
`default_nettype none

module alloclist #(
    parameter int NUM_PREG = ooo_types::PREG_NUM_INT,
    parameter int DISPATCH_W = ooo_types::DISPATCH_W
) (
    // mask for alloclist update target
    input wire logic clk,
    input wire logic rst,

    input wire ooo_types::brmask_t br_alive[DISPATCH_W],
    input wire logic [NUM_PREG-1:1] alloc_preg_I[DISPATCH_W],
    input wire logic [NUM_PREG-1:1] alloc_preg_F[DISPATCH_W],

    input wire logic snapshot[DISPATCH_W],
    input wire ooo_types::br_tag_t ss_brtag[DISPATCH_W],

    input wire ooo_types::br_tag_t get_br,
    output logic [NUM_PREG-1:1] out_alloclist_I,
    output logic [NUM_PREG-1:1] out_alloclist_F
);

  localparam int MAX_BR = ooo_types::MAX_BR;

  // FF. bitvector.
  logic [NUM_PREG-1:1] alloclist_I[MAX_BR];
  logic [NUM_PREG-1:1] alloclist_F[MAX_BR];

  logic [NUM_PREG-1:1] add_I[MAX_BR];
  logic [NUM_PREG-1:1] add_F[MAX_BR];
  ooo_types::brmask_t clear_mask;

  assign out_alloclist_I = alloclist_I[get_br];
  assign out_alloclist_F = alloclist_F[get_br];

  always_comb begin : calc_update
    clear_mask = '0;
    for (int k = 0; k < DISPATCH_W; ++k) begin
      if (snapshot[k]) begin
        clear_mask[ss_brtag[k]] = 1'b1;
      end
    end

    for (int i = 0; i < MAX_BR; ++i) begin
      add_I[i] = '0;
      add_F[i] = '0;
      for (int k = 0; k < DISPATCH_W; ++k) begin
        if (br_alive[k][i]) begin
          add_I[i] |= alloc_preg_I[k];
          add_F[i] |= alloc_preg_F[k];
        end
      end
    end
  end

  always_ff @(posedge clk) begin : update_alloc_list
    if (rst) begin
      for (int i = 0; i < MAX_BR; ++i) begin
        alloclist_I[i] <= '0;
        alloclist_F[i] <= '0;
      end
    end else begin
      for (int i = 0; i < MAX_BR; ++i) begin
        if (clear_mask[i]) begin
          alloclist_I[i] <= add_I[i];
          alloclist_F[i] <= add_F[i];
        end else begin
          alloclist_I[i] <= alloclist_I[i] | add_I[i];
          alloclist_F[i] <= alloclist_F[i] | add_F[i];
        end
      end
    end
  end


endmodule

`default_nettype wire
