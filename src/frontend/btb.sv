`timescale 1ns / 1ps
`default_nettype none

module btb
  import types::*;
(
    input wire logic clk,
    input wire logic rst,
    input wire logic en,

    input wire pc_t pc,

    output frontend_pkg::btb_resp_t resp,

    input wire logic update_en,
    input wire frontend_pkg::btb_update_t btb_update
);

  localparam int BTB_ENTRY_SIZE = frontend_pkg::BTB_ENTRY_SIZE;
  localparam int BTB_TAG_WIDTH  = frontend_pkg::BTB_TAG_WIDTH;

  (* ram_style = "block" *)
  frontend_pkg::btb_entry_t btb_entry[BTB_ENTRY_SIZE];

  logic [BTB_ENTRY_SIZE-1:0] btb_entry_valid;
  logic btb_entry_valid_F1;

  frontend_pkg::btb_idx_t pc_idx, btb_upd_idx;
  frontend_pkg::btb_tag_t pc_tag, btb_upd_tag;
  frontend_pkg::btb_tag_t pc_tag_F1;

  function automatic frontend_pkg::btb_idx_t get_idx(input types::pc_t in_pc);
    return in_pc[$clog2(BTB_ENTRY_SIZE)-1:0];
  endfunction

  function automatic frontend_pkg::btb_tag_t get_tag(input types::pc_t in_pc);
    return in_pc[BTB_TAG_WIDTH+$clog2(BTB_ENTRY_SIZE)-1:$clog2(BTB_ENTRY_SIZE)];
  endfunction

  assign pc_idx = get_idx(pc);
  assign pc_tag = get_tag(pc);
  assign btb_upd_idx = get_idx(btb_update.pc);
  assign btb_upd_tag = get_tag(btb_update.pc);

  frontend_pkg::btb_entry_t btb_entry_o;

  always_ff @(posedge clk) begin : get_entry
    if (en) btb_entry_o <= btb_entry[pc_idx];
  end

  always_ff @(posedge clk) begin : propagate_tag
    if (en) begin
      pc_tag_F1 <= pc_tag;
    end
  end

  always_comb begin : make_resp
    resp = '0;
    if (btb_entry_valid_F1 && btb_entry_o.tag == pc_tag_F1) begin
      resp.hit = 1'b1;
      resp.content = btb_entry_o;
    end
  end

  always_ff @(posedge clk) begin : propagate_valid
    if (rst)
      btb_entry_valid_F1 <= '0;
    else if (en)
      btb_entry_valid_F1 <= btb_entry_valid[pc_idx];
  end

  always_ff @(posedge clk) begin : update_valid
    if (rst)
      btb_entry_valid <= '0;
    else if (update_en)
      btb_entry_valid[btb_upd_idx] <= btb_update.valid;
  end

  always_ff @(posedge clk) begin : update_btb_entries
    if (update_en) begin
      btb_entry[btb_upd_idx] <= '{
        tag: btb_upd_tag,
        target: btb_update.target
      };
    end
  end

endmodule

`default_nettype wire
