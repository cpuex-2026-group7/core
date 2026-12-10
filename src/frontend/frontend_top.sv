`timescale 1ns / 1ps
`default_nettype none

module frontend_top #(
    parameter int RAS_SIZE = frontend_pkg::DEFAULT_RAS_SIZE,
    parameter int GHR_ENTRY = frontend_pkg::DEFAULT_GHR_ENTRY,
    parameter int FETCHQ_IDX_WIDTH = frontend_pkg::DEFAULT_FETCHQ_IDX_WIDTH,
    parameter types::pc_t RESET_PC = frontend_pkg::DEFAULT_RESET_PC,
    parameter int RA = isa::RA
) (
    input wire logic clk,
    input wire logic rst,

    output types::pc_t fetch_pcs[frontend_pkg::FETCH_W],
    output logic fetch_en,
    input wire isa::instr_t instrs[frontend_pkg::FETCH_W],

    input wire ooo_types::br_update_t br_update,

    // backend redirect以外でstallする場合、frontend_stallを1にする
    input wire logic req_stall,

    output frontend_pkg::fetchq_entry_t fetchq_dout[ooo_types::DISPATCH_W],
    input wire logic fetchq_pop,
    output logic [ooo_types::DISPATCH_W-1:0] fetchq_valid,

    input wire logic ftq_pop,
    output frontend_pkg::fetch_lane_t ftq_head_pc_lsb,
    output frontend_pkg::fetch_lane_t ftq_head_last_br_lane,

    input wire frontend_pkg::ghr_push_t ghr_push_comm,

    // load violation
    input wire logic excp,
    input wire types::pc_t excp_pc,

    // from commit
    input wire logic [frontend_pkg::FETCH_W-1:0] gshare_upd_taken,
    input wire logic [frontend_pkg::FETCH_W-1:0] gshare_upd_valid
);

  localparam int FETCH_W = frontend_pkg::FETCH_W;
  localparam int MAX_BR = ooo_types::MAX_BR;

  types::pc_t pc_seq;
  assign pc_seq = fetch_pcs[0] + types::pc_t'(FETCH_W);

  frontend_pkg::btb_resp_t btb_resp;

  logic ber;
  types::pc_t ber_target_pc;
  assign ber = br_update.mispredict;
  assign ber_target_pc = br_update.target;

  types::pc_t target_pc;
  logic branch_taken;

  types::pc_t next_pc;
  assign next_pc = excp ? excp_pc : (ber ? ber_target_pc : target_pc);

  always_ff @(posedge clk) begin : update_fetch_pcs
    if (rst) begin
      for (int i = 0; i < FETCH_W; i++) begin
        fetch_pcs[i] <= RESET_PC + types::pc_t'(i);
      end
    end else if (!frontend_stall) begin
      fetch_pcs[0] <= next_pc;
      for (int i = 1; i < FETCH_W; i++) begin
        fetch_pcs[i] <= next_pc + types::pc_t'(i);
      end
    end
  end

  types::pc_t pcs_F1[FETCH_W];
  logic valid_F1;
  always_ff @(posedge clk) begin : update_pcs_F1
    if (rst) begin
      for (int i = 0; i < FETCH_W; i++) begin
        pcs_F1[i] <= '0;
      end
      valid_F1 <= 1'b0;
    end else if (ber || excp) begin
      valid_F1 <= 1'b0;
    end else if (!frontend_stall) begin
      pcs_F1 <= fetch_pcs;
      valid_F1 <= !branch_taken;
    end
  end

  logic [FETCH_W-1:0] instr_valid;

  // 1 = fetchq is not full; output of fetchq
  logic fetchq_ready;

  logic ftq_full;

  logic ftq_ready;
  assign ftq_ready = !(|alive_branch_mask && ftq_full);

  logic brtag_ready;
  assign brtag_ready = !(|(alive_branch_mask & ~brtag_resp_valid));

  logic frontend_stall;
  assign frontend_stall =
    !excp && !ber &&
    (req_stall ||
      (|instr_valid && !(fetchq_ready && ftq_ready && brtag_ready)));
  assign fetch_en = !frontend_stall;

  logic fire_instr;
  assign fire_instr = !ber && !excp && |instr_valid && !frontend_stall;

  // output of ftq
  frontend_pkg::ftq_data_t ftq_resp_redirect;
  frontend_pkg::ftq_data_t ftq_head_dout;

  // Record per br_tag whether the branch is a non-ret JALR (only these train BTB).
  logic [MAX_BR-1:0] brtag_is_jalr_nonret;
  always_ff @(posedge clk) begin : update_brtag_is_jalr_nonret
    if (rst || excp) begin
      brtag_is_jalr_nonret <= '0;
    end else if (fire_instr) begin
      for (int i = 0; i < FETCH_W; i++) begin
        if (alive_branch_mask[i]) begin
          brtag_is_jalr_nonret[brtag_resp[i]] <=
              (brdec_resp.branch_types[i] == frontend_pkg::BR_JALR) && !brdec_resp.ret[i];
        end
      end
    end
  end

  logic btb_update_en;
  assign btb_update_en = !excp && ber && brtag_is_jalr_nonret[br_update.tag];

  btb u_btb (
      .clk(clk),
      .rst(rst),
      .en(!frontend_stall),
      .pc(fetch_pcs[0]),
      .resp(btb_resp),
      .update_en(btb_update_en),
      .btb_update('{pc: ftq_resp_redirect.pc, valid: 1'b1, target: ber_target_pc})
  );

  // output from br_checker
  logic [FETCH_W-1:0] call_mask;
  logic [FETCH_W-1:0] ret_mask;
  types::pc_t call_ret_pcs[FETCH_W];

  types::pc_t ras_target;

  ras #(
      .RAS_SIZE(RAS_SIZE)
  ) u_ras (
      .clk(clk),
      .rst(rst),
      .ras_push(fire_instr ? call_mask : '0),
      .ras_push_pc(call_ret_pcs),
      .ras_pop(fire_instr ? ret_mask : '0),
      .snap_push(fire_instr ? alive_branch_mask : '0),
      .snap_push_tag(brtag_resp),
      .snap_recov(ber),
      .snap_recov_tag(br_update.tag),
      .comm_recov(excp),
      .ras_target(ras_target)
  );

  logic [GHR_ENTRY-1:0] ghr;

  // output from br_checker
  logic [FETCH_W-1:0] cond_branch_mask;
  logic [FETCH_W-1:0] takens;

  ghr #(
      .GHR_ENTRY(GHR_ENTRY)
  ) u_ghr (
      .clk(clk),
      .rst(rst),
      .ghr(ghr),
      .spec_valid(fire_instr ? cond_branch_mask : '0),
      .spec_taken(takens),
      .ghr_push_comm(ghr_push_comm),
      .snap_push(fire_instr ? alive_branch_mask : '0),
      .snap_push_tag(brtag_resp),
      .snap_recov(ber),
      .snap_recov_tag(br_update.tag),
      .snap_recov_taken(br_update.taken),
      .comm_recov(excp)
  );

  frontend_pkg::bpd_resp_t bpd_resp;
  gshare #(
      .GHR_SIZE(GHR_ENTRY)
  ) u_gshare (
      .clk(clk),
      .rst(rst),
      .en(!frontend_stall),
      .req_pc(fetch_pcs[0]),
      .ghr(ghr),
      .resp(bpd_resp),
      .upd_req_idx(ftq_head_dout.bp_data.gshare_idx),
      .upd_req_taken(gshare_upd_taken),
      .upd_req_valid(gshare_upd_valid),
      .upd_req_old_p(ftq_head_dout.bp_data.p),
      .upd_req_old_h(ftq_head_dout.bp_data.h)
  );

  frontend_pkg::brdec_resp_t brdec_resp;

  br_decoder #(
      .RA(RA)
  ) u_br_decoder (
      .instr(instrs),
      .pcs(pcs_F1),
      .brdec_resp(brdec_resp)
  );

  // output from br_checker
  logic [FETCH_W-1:0] alive_branch_mask;
  types::pc_t predict_pcs[FETCH_W];

  br_checker u_br_checker (
      .valid(valid_F1),
      .btb_resp(btb_resp),
      .bpd_resp(bpd_resp),
      .ras_target(ras_target),
      .brdec_resp(brdec_resp),
      .pcs(pcs_F1),
      .pc_seq(pc_seq),
      .instr_valid(instr_valid),
      .branch_taken(branch_taken),
      .target_pc(target_pc),
      .predict_pcs(predict_pcs),
      .alive_branch_mask(alive_branch_mask),
      .cond_branch_mask(cond_branch_mask),
      .takens(takens),
      .call_mask(call_mask),
      .ret_mask(ret_mask),
      .call_ret_pcs(call_ret_pcs)
  );

  ooo_types::br_tag_t brtag_resp[FETCH_W];
  logic [FETCH_W-1:0] brtag_resp_valid;
  ooo_types::brmask_t brmask_resp[FETCH_W];

  brtag_mng #(
      .FETCH_W(FETCH_W)
  ) u_brtag_mng (
      .clk(clk),
      .rst(rst || excp),
      .req(alive_branch_mask),
      .alloc_en(fire_instr),
      .resp(brtag_resp),
      .resp_valid(brtag_resp_valid),
      .resolve_mask(br_update.resolve_mask),
      .kill_mask(br_update.kill_mask),
      .brmask(brmask_resp)
  );

  // output of ftq
  ooo_types::ftq_idx_t ftq_next_idx;

  frontend_pkg::fetch_packet_t fetchq_din;
  always_comb begin : calc_fetchq_din
    // packed-unpackedの変換が入っている。パフォーマンスに影響があるかは不明。
    for (int i = 0; i < FETCH_W; i++) begin
      fetchq_din.instr[i]      = instrs[i];
      fetchq_din.brmask[i]     = brmask_resp[i];
      fetchq_din.brtag[i]      = brtag_resp[i];
      fetchq_din.predict_pc[i] = predict_pcs[i];
    end
    fetchq_din.ftq_idx = ftq_next_idx;
    fetchq_din.pc_head = pcs_F1[0];
    fetchq_din.valid   = instr_valid;
  end

  fetchq #(
      .IDX_WIDTH(FETCHQ_IDX_WIDTH)
  ) u_fetchq (
      .clk  (clk),
      .rst  (rst || ber || excp),
      .din  (fetchq_din),
      .push (fire_instr),
      .resolve_mask(br_update.resolve_mask),
      .dout (fetchq_dout),
      .pop  (fetchq_pop),
      .ready(fetchq_ready),
      .valid(fetchq_valid)
  );

  frontend_pkg::ftq_data_t ftq_din;
  always_comb begin : calc_ftq_din
    ftq_din.pc = pcs_F1[0];
    ftq_din.bp_data.gshare_idx = bpd_resp.gshare_idx;
    ftq_din.bp_data.p = bpd_resp.taken;
    ftq_din.bp_data.h = bpd_resp.h;
    ftq_din.last_br_lane = '0;
    for (int i = 0; i < FETCH_W; i++) begin
      if (alive_branch_mask[i]) begin
        ftq_din.last_br_lane = frontend_pkg::fetch_lane_t'(i);
      end
    end
  end

  assign ftq_head_pc_lsb = ftq_head_dout.pc[frontend_pkg::FETCH_LANE_W-1:0];
  assign ftq_head_last_br_lane = ftq_head_dout.last_br_lane;

  ftq u_ftq (
      .clk(clk),
      .rst(rst || excp),
      .din(ftq_din),
      .push(fire_instr && |alive_branch_mask),
      .next_ftq_idx(ftq_next_idx),
      .ftq_idx_req_redirect(br_update.ftq_idx),
      .ftq_resp_redirect(ftq_resp_redirect),
      .ftq_head_dout(ftq_head_dout),
      .pop(ftq_pop),
      .full(ftq_full),
      .restore_en(!excp && ber),
      .restore_pc_lsb(br_update.pc[frontend_pkg::FETCH_LANE_W-1:0])
  );

endmodule


`default_nettype wire
