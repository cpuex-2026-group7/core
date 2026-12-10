`timescale 1ns / 1ps
`default_nettype none

module gshare #(
    parameter int GHR_SIZE = frontend_pkg::DEFAULT_GHR_ENTRY
) (
    input wire logic clk,
    input wire logic rst,
    input wire logic en,

    input wire types::pc_t req_pc,
    input wire logic [GHR_SIZE-1:0] ghr,
    output frontend_pkg::bpd_resp_t resp,

    input wire frontend_pkg::gshare_idx_t upd_req_idx,
    input wire logic [frontend_pkg::FETCH_W-1:0] upd_req_taken,
    input wire logic [frontend_pkg::FETCH_W-1:0] upd_req_valid,

    input wire logic [frontend_pkg::FETCH_W-1:0] upd_req_old_p,
    input wire logic [frontend_pkg::FETCH_W-1:0] upd_req_old_h
);

  localparam int GSHARE_ENTRY_SIZE = frontend_pkg::GSHARE_ENTRY_SIZE;
  localparam int FETCH_W = frontend_pkg::FETCH_W;

  localparam int IDX_W = $clog2(GSHARE_ENTRY_SIZE);
  localparam int PC_W  = $bits(types::pc_t);

  function automatic logic [IDX_W-1:0] hash_pc_ghr(input types::pc_t pc,
                                                   input logic [GHR_SIZE-1:0] hist);
    logic [IDX_W-1:0] hash;
    hash = '0;
    for (int offset = 0; offset < PC_W; offset = offset + IDX_W) begin
      hash = hash ^ IDX_W'(pc >> offset);
    end
    for (int offset = 0; offset < GHR_SIZE; offset = offset + IDX_W) begin
      hash = hash ^ IDX_W'(hist >> offset);
    end
    return hash;
  endfunction

  logic [IDX_W-1:0] hashed_PC;
  always_comb begin : calc_hashed_pc
    hashed_PC = hash_pc_ghr(req_pc, ghr);
  end

  logic [FETCH_W-1:0] gshare_req_p_w;
  logic [FETCH_W-1:0] gshare_req_h_w;

  always_comb begin : calc_write_content
    for (int i = 0; i < FETCH_W; i++) begin
      gshare_req_p_w[i] = (upd_req_old_p[i] != upd_req_taken[i]) ? upd_req_old_h[i] : upd_req_old_p[i];
      gshare_req_h_w[i] = upd_req_taken[i];
    end
  end

  logic [FETCH_W-1:0] taken_out;
  logic [FETCH_W-1:0] h_out;

  generate
    for (genvar i = 0; i < FETCH_W; i++) begin : gen_pht
      (* ram_style = "block" *)
      logic [1:0] pht[GSHARE_ENTRY_SIZE];
      logic [1:0] pht_r;

      initial begin : init_pht
        for (int j = 0; j < GSHARE_ENTRY_SIZE; j++) begin
          pht[j] = 2'b01;  // {p=0, h=1}
        end
      end

      always_ff @(posedge clk) begin : pht_rw
        if (en) begin
          pht_r <= pht[hashed_PC];
        end
        if (!rst && upd_req_valid[i]) begin
          pht[upd_req_idx] <= {gshare_req_p_w[i], gshare_req_h_w[i]};
        end
      end

      assign taken_out[i] = pht_r[1];
      assign h_out[i]     = pht_r[0];
    end
  endgenerate

  logic [IDX_W-1:0] gshare_idx_r_F1;
  logic resp_valid_F1;
  always_ff @(posedge clk) begin : propagate_idx
    if (rst) begin
      gshare_idx_r_F1 <= '0;
      resp_valid_F1   <= 1'b0;
    end else if (en) begin
      gshare_idx_r_F1 <= hashed_PC;
      resp_valid_F1   <= 1'b1;
    end
  end

  always_comb begin : calc_resp
    if (resp_valid_F1) begin
      resp = '{
        taken: taken_out,
        h: h_out,
        gshare_idx: gshare_idx_r_F1
      };
    end else begin
      resp = '0;
    end
  end

endmodule

`default_nettype wire
