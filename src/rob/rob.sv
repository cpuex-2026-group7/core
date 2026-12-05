`timescale 1ns / 1ps
`default_nettype none

module rob #(
    parameter int DISPATCH_W = ooo_types::DISPATCH_W,
    parameter int WB_W = rob_types::COMPLETE_W
) (
    input wire logic clk,
    input wire logic rst,

    input wire ooo_types::br_update_t br_update,

    // load violation flush (1-cycle FF pulse)
    output logic excp,
    output types::pc_t excp_pc,

    output logic ready,
    output logic valid,

    // disp stage uses this row information.
    // disp stage adds lane information and sends that to later stages.
    output ooo_types::rob_row_t rob_tail_o,

    // dispatch inputs (from rename_top)
    input wire logic [DISPATCH_W-1:0] dis_mask,
    input wire uop_types::disp_uop_t dis_uops[DISPATCH_W],
    input wire types::rf_idx_t dis_ldst[DISPATCH_W],
    input wire ooo_types::preg_t dis_stale_pdst[DISPATCH_W],

    // writeback / completion inputs (from rf_top + stq)
    input wire rob_types::complete_t wb_comp[WB_W],

    // LSU inputs / commit outputs
    input wire rob_types::load_violation_t load_violation[DISPATCH_W],
    input wire logic stq_store_done,
    output logic commit_ld[DISPATCH_W],
    output logic commit_st[DISPATCH_W],

    // Rename commit outputs (gated by com_mask)
    output logic [DISPATCH_W-1:0] com_mask,
    output types::rf_idx_t com_ldst[DISPATCH_W],
    output ooo_types::preg_t com_rd[DISPATCH_W],
    output logic [DISPATCH_W-1:0] com_rd_valid,
    output ooo_types::preg_t com_stale_pdst[DISPATCH_W],

    // Frontend FTQ / GHR / GShare commit interface
    input wire frontend_pkg::fetch_lane_t ftq_head_pc_lsb,
    input wire frontend_pkg::fetch_lane_t ftq_head_last_br_lane,
    output logic ftq_pop,
    output frontend_pkg::ghr_push_t ghr_push_comm,
    output logic [frontend_pkg::FETCH_W-1:0] gshare_upd_taken,
    output logic [frontend_pkg::FETCH_W-1:0] gshare_upd_valid,

    // Halt & debug / trace outputs
    output logic halted,
    output types::pc_t com_pc[DISPATCH_W]
);

  localparam int ROB_BANK_W = (ooo_types::DISPATCH_W > 1) ? $clog2(ooo_types::DISPATCH_W) : 1;
  localparam int FETCH_W = frontend_pkg::FETCH_W;
  localparam int FETCH_LANE_W = frontend_pkg::FETCH_LANE_W;
  localparam int GHR_SIZE_W = $clog2(FETCH_W + 1);
  localparam ooo_types::preg_t PREG_NONE = '{typ: ooo_types::PREG_TYPE_NONE, idx: '0};

  ooo_types::rob_row_t rob_head, rob_head_next;
  ooo_types::rob_row_t rob_tail, rob_tail_next;

  typedef struct packed {
    types::pc_t pc;
    ooo_types::preg_t rd;
    types::rf_idx_t ldst;
    ooo_types::preg_t stale_pdst;
    logic is_load;
    logic is_store;
    logic is_branch;
    logic is_cond_branch;
    logic is_halt;
  } payload_lutram_t;

  typedef struct packed {
    logic valid;
    logic busy;
    ooo_types::brmask_t brmask;
    logic br_taken;
  } payload_ff_t;

  localparam int ROB_SIZE = ooo_types::ROB_SIZE;
  localparam int ROW_W = (ROB_SIZE > 1) ? $clog2(ROB_SIZE) : 1;

  logic lut_w_en[DISPATCH_W];
  logic [ROW_W-1:0] lut_w_addr[DISPATCH_W];
  payload_lutram_t lut_w_data[DISPATCH_W];
  logic [ROW_W-1:0] lut_r_addr[DISPATCH_W];
  payload_lutram_t lut_r_data[DISPATCH_W];

  //rob_types::rob_entry_t entries[DISPATCH_W][ooo_types::ROB_SIZE];
  generate
    for (genvar i = 0; i < DISPATCH_W; i++) begin : gen_entries
      lutram_1r1w #(
        .SIZE(ROB_SIZE),
        .ENTRY_WIDTH($bits(payload_lutram_t))
      ) u_entries_lutram (
        .clk(clk),
        .w_en(lut_w_en[i]),
        .w_addr(lut_w_addr[i]),
        .w_data(lut_w_data[i]),
        .r_addr(lut_r_addr[i]),
        .r_data(lut_r_data[i])
      );
    end
  endgenerate
  payload_ff_t entries_ff[DISPATCH_W][ooo_types::ROB_SIZE];

  assign rob_tail_o = rob_tail;

  assign rob_head_next = rob_head + ooo_types::rob_row_t'(1);
  assign rob_tail_next = rob_tail + ooo_types::rob_row_t'(1);

  assign ready = !halted && !(rob_head == rob_tail_next);  // !full && !halted
  assign valid = !(rob_head == rob_tail);  // !empty

  logic [DISPATCH_W-1:0] head_valids;
  logic [DISPATCH_W-1:0] head_viol;
  logic do_dispatch;
  rob_types::rob_entry_t dis_entries[DISPATCH_W];
  logic excp_next;
  types::pc_t excp_pc_next;
  logic halt_commit;

  assign do_dispatch = (|dis_mask) && ready;

  for (genvar i = 0; i < DISPATCH_W; i++) begin : gen_head_valids
    assign head_valids[i] = entries_ff[i][rob_head].valid;
  end

  always_comb begin : build_disp_entries
    for (int i = 0; i < DISPATCH_W; i++) begin
      logic is_br;
      logic is_cond_br;
      is_br = ((dis_uops[i].dest_eu == uop_types::EU_I) &&
               (dis_uops[i].dest_fu == uop_types::FU_IBR) &&
               dis_uops[i].fu_op[3]) ||
              ((dis_uops[i].dest_eu == uop_types::EU_F_1) &&
               (dis_uops[i].dest_fu == uop_types::FU_FBR));
      is_cond_br = ((dis_uops[i].dest_eu == uop_types::EU_I) &&
                    (dis_uops[i].dest_fu == uop_types::FU_IBR) &&
                    (dis_uops[i].fu_op[3:2] == 2'b11)) ||
                   ((dis_uops[i].dest_eu == uop_types::EU_F_1) &&
                    (dis_uops[i].dest_fu == uop_types::FU_FBR));

      dis_entries[i].valid = dis_mask[i];
      dis_entries[i].busy = (dis_uops[i].dest_eu != uop_types::EU_NONE);
      dis_entries[i].pc = dis_uops[i].pc;
      dis_entries[i].rd = dis_uops[i].rd;
      dis_entries[i].ldst = dis_ldst[i];
      dis_entries[i].stale_pdst = dis_stale_pdst[i];
      dis_entries[i].brmask = dis_uops[i].brmask & ~br_update.resolve_mask;
      dis_entries[i].is_load = (dis_uops[i].dest_eu == uop_types::EU_MEM) && !dis_uops[i].is_store;
      dis_entries[i].is_store = (dis_uops[i].dest_eu == uop_types::EU_MEM) && dis_uops[i].is_store;
      dis_entries[i].is_branch = is_br;
      dis_entries[i].is_cond_branch = is_cond_br;
      dis_entries[i].br_taken = is_cond_br &&
                                (dis_uops[i].predict_pc != (dis_uops[i].pc + types::pc_t'(1)));
      dis_entries[i].is_halt = (dis_uops[i].dest_eu == uop_types::EU_NONE) &&
                               (dis_uops[i].dest_fu == uop_types::FU_HALT);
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
    if (rst) begin
      excp <= 1'b0;
      excp_pc <= '0;
      halted <= 1'b0;
      rob_head <= '0;
      rob_tail <= '0;
      for (int i = 0; i < ooo_types::ROB_SIZE; i++) begin
        for (int j = 0; j < DISPATCH_W; j++) begin
          entries_ff[j][i].valid <= 1'b0;
        end
      end
    end else if (excp) begin
      excp <= 1'b0;
      excp_pc <= '0;
      rob_head <= '0;
      rob_tail <= '0;
      for (int i = 0; i < ooo_types::ROB_SIZE; i++) begin
        for (int j = 0; j < DISPATCH_W; j++) begin
          entries_ff[j][i].valid <= 1'b0;
        end
      end
    end else if (br_update.mispredict) begin
      excp <= 1'b0;
      excp_pc <= '0;
      rob_tail <= br_update.rob_idx.row + ooo_types::rob_row_t'(1);
      for (int i = 0; i < ooo_types::ROB_SIZE; i++) begin
        for (int j = 0; j < DISPATCH_W; j++) begin
          if (entries_ff[j][i].valid) begin
            if (|(entries_ff[j][i].brmask & br_update.kill_mask)) begin
              entries_ff[j][i].valid <= 1'b0;
            end else begin
              entries_ff[j][i].brmask <= entries_ff[j][i].brmask & ~br_update.resolve_mask;
            end
          end
        end
      end
      entries_ff[br_update.rob_idx.bank][br_update.rob_idx.row].br_taken <= br_update.taken;

      for (int i = 0; i < WB_W; i++) begin
        if (wb_comp[i].valid) entries_ff[wb_comp[i].rob_idx.bank][wb_comp[i].rob_idx.row].busy <= 1'b0;
      end
    end else begin
      excp <= excp_next;
      excp_pc <= excp_pc_next;
      if (halt_commit) begin
        halted <= 1'b1;
      end

      for (int i = 0; i < ooo_types::ROB_SIZE; i++) begin : apply_br_resolve
        for (int j = 0; j < DISPATCH_W; j++) begin
          if (entries_ff[j][i].valid) begin
            entries_ff[j][i].brmask <= entries_ff[j][i].brmask & ~br_update.resolve_mask;
          end
        end
      end

      for (int i = 0; i < DISPATCH_W; i++) begin : pop_on_commit
        if (com_mask[i]) begin
          entries_ff[i][rob_head].valid <= 1'b0;
        end
      end
      if ((|com_mask) && (com_mask == head_valids)) begin
        rob_head <= rob_head_next;
      end

      if (do_dispatch) begin : push_on_dispatch
        for (int i = 0; i < DISPATCH_W; i++) begin
          entries_ff[i][rob_tail] <= '{
            busy: dis_entries[i].busy,
            valid: dis_entries[i].valid,
            br_taken: dis_entries[i].br_taken,
            brmask: dis_entries[i].brmask
          };
        end
        rob_tail <= rob_tail_next;
      end
     
      for (int i = 0; i < WB_W; i++) begin : clr_bsy_on_comp
        if (wb_comp[i].valid) entries_ff[wb_comp[i].rob_idx.bank][wb_comp[i].rob_idx.row].busy <= 1'b0;
      end
    end
  end

  always_comb begin : lut_w_calc
    for (int i = 0; i < DISPATCH_W; i++) begin
      lut_w_en[i]   = !rst && !excp && !br_update.mispredict && do_dispatch;
      lut_w_addr[i] = rob_tail;
      lut_w_data[i] = '{
        pc: dis_entries[i].pc,
        rd: dis_entries[i].rd,
        ldst: dis_entries[i].ldst,
        stale_pdst: dis_entries[i].stale_pdst,
        is_load: dis_entries[i].is_load,
        is_store: dis_entries[i].is_store,
        is_branch: dis_entries[i].is_branch,
        is_cond_branch: dis_entries[i].is_cond_branch,
        is_halt: dis_entries[i].is_halt
      };
    end
  end

  always_comb begin : lut_r_calc
    for (int i = 0; i < DISPATCH_W; i++) begin
      lut_r_addr[i] = rob_head;
    end
  end

  always_comb begin : commit_flags
    logic found;
    logic any_committed;
    logic ftq_popped;
    logic [GHR_SIZE_W-1:0] ghr_cnt;
    logic [FETCH_W-1:0] ghr_taken;
    frontend_pkg::fetch_lane_t br_lane;

    found = 1'b0;
    any_committed = 1'b0;
    ftq_popped = 1'b0;
    ghr_cnt = '0;
    ghr_taken = '0;
    br_lane = '0;

    excp_next = 1'b0;
    excp_pc_next = '0;
    halt_commit = 1'b0;
    ftq_pop = 1'b0;
    gshare_upd_taken = '0;
    gshare_upd_valid = '0;

    for (int i = 0; i < DISPATCH_W; i++) begin
      com_mask[i]       = 1'b0;
      com_ldst[i]       = '0;
      com_rd[i]         = PREG_NONE;
      com_rd_valid[i]   = 1'b0;
      com_stale_pdst[i] = PREG_NONE;
      com_pc[i]         = lut_r_data[i].pc;
      commit_ld[i]      = 1'b0;
      commit_st[i]      = 1'b0;

      if (!valid || rst || excp || halted || br_update.mispredict) begin
        com_mask[i] = 1'b0;
      end else if (!found && entries_ff[i][rob_head].valid) begin
        if (head_viol[i]) begin
          excp_next = 1'b1;
          excp_pc_next = lut_r_data[i].pc;
          found = 1'b1;
        end else if (entries_ff[i][rob_head].busy) begin
          found = 1'b1;
        end else if (lut_r_data[i].is_halt) begin
          // halt commits alone as the oldest valid instruction once STQ is empty
          if (!any_committed && stq_store_done) begin
            com_mask[i] = 1'b1;
            any_committed = 1'b1;
            halt_commit = 1'b1;
          end
          found = 1'b1;
        end else if (ftq_popped && lut_r_data[i].is_branch) begin
          // Next FTQ entry's branch waits until the next cycle after ftq_pop advances ftq_head
          found = 1'b1;
        end else begin
          com_mask[i] = 1'b1;
          any_committed = 1'b1;
        end
      end

      if (com_mask[i]) begin
        com_ldst[i]       = lut_r_data[i].ldst;
        com_rd[i]         = lut_r_data[i].rd;
        com_rd_valid[i]   = (lut_r_data[i].rd.typ != ooo_types::PREG_TYPE_NONE);
        com_stale_pdst[i] = lut_r_data[i].stale_pdst;
        commit_ld[i]      = lut_r_data[i].is_load;
        commit_st[i]      = lut_r_data[i].is_store;

        if (lut_r_data[i].is_branch) begin
          if (FETCH_W == 1) begin
            if (lut_r_data[i].is_cond_branch) begin
              gshare_upd_valid[0] = 1'b1;
              gshare_upd_taken[0] = entries_ff[i][rob_head].br_taken;
              ghr_cnt = ghr_cnt + GHR_SIZE_W'(1);
              ghr_taken = FETCH_W'(entries_ff[i][rob_head].br_taken);
            end
            ftq_pop = 1'b1;
            ftq_popped = 1'b1;
          end else begin
            br_lane = lut_r_data[i].pc[FETCH_LANE_W-1:0] - ftq_head_pc_lsb;
            if (lut_r_data[i].is_cond_branch) begin
              gshare_upd_valid[br_lane] = 1'b1;
              gshare_upd_taken[br_lane] = entries_ff[i][rob_head].br_taken;
              ghr_cnt = ghr_cnt + GHR_SIZE_W'(1);
              ghr_taken = (ghr_taken << 1) | FETCH_W'(entries_ff[i][rob_head].br_taken);
            end
            if (br_lane == ftq_head_last_br_lane) begin
              ftq_pop = 1'b1;
              ftq_popped = 1'b1;
            end
          end
        end
      end
    end

    ghr_push_comm.size  = ghr_cnt;
    ghr_push_comm.taken = ghr_taken;
  end

endmodule

`default_nettype wire
