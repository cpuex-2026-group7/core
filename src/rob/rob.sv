`timescale 1ns / 1ps
`default_nettype none

// これは、BOOMのdocsを参考にしたが、BOOMのdocsのROBの説明はBOOMv3のものとは異なる。
// そのため、このモジュールには改善の余地がある。
module rob #(
    parameter int DISPATCH_W = ooo_types::DISPATCH_W,
    parameter int WB_W = 6
) (
    input wire logic clk,
    input wire logic rst,

    input wire ooo_types::br_update_t br_update,

    // check the br_update_t usage (mispredict/resolve)

    // when the load instruction comes to the oldest instruction
    // in ROB, then fire flush signals (1-cycle FF pulse).
    output logic excp, // assert on LD violation (FF); fire when violating LD inst becomes the oldest uncommitted inst.
    output types::pc_t excp_pc,  // restart from this pc on load violation (FF; = the pc of the violating load instruction)

    output logic ready,
    output logic valid,  // this may be unnecessary

    // disp stage uses this row information.
    // disp stage adds lane information and send that to later stages.
    output ooo_types::rob_row_t rob_tail_o,

    // for now, disp_uop_t is used both in ROB and IQ
    // I/F. I suppose this type is originally made for IQ.
    // There is also the option of creating a new type for
    // ROB because ROB requires input of ldst, stale_pdst
    // , which disp_uop_t does not have.
    input wire logic [DISPATCH_W-1:0] dis_mask,
    input wire uop_types::disp_uop_t dis_uops[DISPATCH_W],
    output logic [DISPATCH_W-1:0] com_mask,
    output uop_types::disp_uop_t com_uops[DISPATCH_W],

    input wire rob_types::complete_t wb_comp[WB_W],

    // the following 4 kind of signals may be included in
    // a type like disp_uop_t. We could also create a new
    // type for this like `rob_uop_t`.
    input wire types::rf_idx_t dis_ldst[DISPATCH_W],
    input wire ooo_types::preg_t dis_stale_pdst[DISPATCH_W],
    output types::rf_idx_t com_ldst[DISPATCH_W],
    output ooo_types::preg_t com_stale_pdst[DISPATCH_W],

    input wire rob_types::load_violation_t load_violation[DISPATCH_W]
);

  localparam int ROB_BANK_W = (ooo_types::DISPATCH_W > 1) ? $clog2(ooo_types::DISPATCH_W) : 1;

  ooo_types::rob_row_t rob_head, rob_head_next;
  ooo_types::rob_row_t rob_tail, rob_tail_next;

  rob_types::rob_entry_t entries[DISPATCH_W][ooo_types::ROB_SIZE];

  assign rob_tail_o = rob_tail;

  assign rob_head_next = rob_head + ooo_types::rob_row_t'(1);
  assign rob_tail_next = rob_tail + ooo_types::rob_row_t'(1);

  assign ready = !(rob_head == rob_tail_next);  //!full
  assign valid = !(rob_head == rob_tail);  //!empty

  logic [DISPATCH_W-1:0] head_valids;
  logic [DISPATCH_W-1:0] head_viol;
  logic do_dispatch;
  uop_types::disp_uop_t dis_uops_resolved[DISPATCH_W];
  logic excp_next;
  types::pc_t excp_pc_next;

  assign do_dispatch = (|dis_mask) && ready;

  for (genvar i = 0; i < DISPATCH_W; i++) begin : gen_head_valids
    assign head_valids[i] = entries[i][rob_head].valid;
  end

  always_comb begin : resolve_dispatch_brmask
    for (int i = 0; i < DISPATCH_W; i++) begin
      dis_uops_resolved[i] = dis_uops[i];
      dis_uops_resolved[i].brmask = dis_uops[i].brmask & ~br_update.resolve_mask;
    end
  end

  always_comb begin : detect_head_violation
    for (int i = 0; i < DISPATCH_W; i++) begin
      head_viol[i] = 1'b0;
      for (int k = 0; k < DISPATCH_W; k++) begin
        if (load_violation[k].valid &&
            (load_violation[k].rob_idx.row == rob_head) &&
            (load_violation[k].rob_idx.bank == ROB_BANK_W'(i))) begin
          head_viol[i] = 1'b1;
        end
      end
    end
  end

  // commitability is judged PER INSTRUCTION; not per row.
  // This means 0x200 is commited when 0x200(bsy=0) and 0x201(bsy=1)
  // even if 0x200 and 0x201 are in the same fetch packet.
  always_ff @(posedge clk) begin : entry_manipulation
    if (rst || excp) begin
      excp <= 1'b0;
      excp_pc <= '0;
      rob_head <= '0;
      rob_tail <= '0;
      for (int i = 0; i < ooo_types::ROB_SIZE; i++) begin
        for (int j = 0; j < DISPATCH_W; j++) begin
          entries[j][i].valid <= 1'b0;
        end
      end
    end else if (br_update.mispredict) begin
      excp <= 1'b0;
      excp_pc <= '0;
      rob_tail <= br_update.rob_idx.row + ooo_types::rob_row_t'(1);
      for (int i = 0; i < ooo_types::ROB_SIZE; i++) begin
        for (int j = 0; j < DISPATCH_W; j++) begin
          if (entries[j][i].valid) begin
            if (|(entries[j][i].uop.brmask & br_update.kill_mask)) begin
              entries[j][i].valid <= 1'b0;
            end else begin
              entries[j][i].uop.brmask <= entries[j][i].uop.brmask & ~br_update.resolve_mask;
            end
          end
        end
      end

      for (int i = 0; i < WB_W; i++) begin
        if (wb_comp[i].valid) entries[wb_comp[i].rob_idx.bank][wb_comp[i].rob_idx.row].busy <= 1'b0;
      end
    end else begin
      excp <= excp_next;
      excp_pc <= excp_pc_next;

      for (int i = 0; i < ooo_types::ROB_SIZE; i++) begin : apply_br_resolve
        for (int j = 0; j < DISPATCH_W; j++) begin
          if (entries[j][i].valid) begin
            entries[j][i].uop.brmask <= entries[j][i].uop.brmask & ~br_update.resolve_mask;
          end
        end
      end

      for (int i = 0; i < DISPATCH_W; i++) begin : pop_on_commit
        if (com_mask[i]) begin
          entries[i][rob_head].valid <= 1'b0;
        end
      end
      if ((|com_mask) && (com_mask == head_valids)) begin
        rob_head <= rob_head_next;
      end

      if (do_dispatch) begin : push_on_dispatch
        for (int i = 0; i < DISPATCH_W; i++) begin
          entries[i][rob_tail].valid <= dis_mask[i];
          entries[i][rob_tail].busy <= (dis_uops[i].dest_eu != uop_types::EU_NONE);
          entries[i][rob_tail].ldst <= dis_ldst[i];
          entries[i][rob_tail].stale_pdst <= dis_stale_pdst[i];
          entries[i][rob_tail].uop <= dis_uops_resolved[i];
        end
        rob_tail <= rob_tail_next;
      end

      for (int i = 0; i < WB_W; i++) begin : clr_bsy_on_comp
        if (wb_comp[i].valid) entries[wb_comp[i].rob_idx.bank][wb_comp[i].rob_idx.row].busy <= 1'b0;
      end
    end
  end

  always_comb begin : commit_flags
    logic found;
    found = 1'b0;  // assert if valid & (bsy | load_violation)
    excp_next = 1'b0;
    excp_pc_next = '0;
    for (int i = 0; i < DISPATCH_W; i++) begin
      if (!valid || rst || excp || br_update.mispredict) begin
        com_mask[i] = 1'b0;
      end else if (!found && entries[i][rob_head].valid) begin
        if (head_viol[i]) begin
          excp_next = 1'b1;
          excp_pc_next = entries[i][rob_head].uop.pc;
          found = 1'b1;
          com_mask[i] = 1'b0;
        end else if (entries[i][rob_head].busy) begin
          found = 1'b1;
          com_mask[i] = 1'b0;
        end else begin
          com_mask[i] = 1'b1;
        end
      end else begin
        com_mask[i] = 1'b0;
      end
      com_uops[i] = entries[i][rob_head].uop;
      com_ldst[i] = entries[i][rob_head].ldst;
      com_stale_pdst[i] = entries[i][rob_head].stale_pdst;
    end
  end


endmodule

`default_nettype wire
