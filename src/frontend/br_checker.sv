`timescale 1ns / 1ps
`default_nettype none

module br_checker (
    input wire logic valid,
    input wire frontend_pkg::btb_resp_t btb_resp,
    input wire frontend_pkg::bpd_resp_t bpd_resp,
    input wire types::pc_t ras_target,
    input wire frontend_pkg::brdec_resp_t brdec_resp,
    input wire types::pc_t pcs[frontend_pkg::FETCH_W],  // F1 pcs
    input wire types::pc_t pc_seq,  // F0 pc_head + FETCH_W

    output logic [frontend_pkg::FETCH_W-1:0] instr_valid,
    output logic branch_taken,  // 1 if valid F1 redirects F0 to target_pc
    output types::pc_t target_pc,  // next fetch pc unless backend redirect
    output types::pc_t predict_pcs[frontend_pkg::FETCH_W],
    output logic [frontend_pkg::FETCH_W-1:0] alive_branch_mask,
    output logic [frontend_pkg::FETCH_W-1:0] cond_branch_mask,
    output logic [frontend_pkg::FETCH_W-1:0] takens,  // cond_branch_maskの各レーンがtakenかどうか
    output logic [frontend_pkg::FETCH_W-1:0] call_mask,
    output logic [frontend_pkg::FETCH_W-1:0] ret_mask,
    output types::pc_t call_ret_pcs[frontend_pkg::FETCH_W]
);

  localparam int FETCH_W = frontend_pkg::FETCH_W;

  logic [FETCH_W-1:0] do_branch;
  logic [FETCH_W-1:0] is_branch;
  logic [FETCH_W-1:0] is_cond_branch;

  always_comb begin : calc_do_branch
    for (int i = 0; i < FETCH_W; i++) begin
      is_cond_branch[i] = 1'b0;
      unique case (brdec_resp.branch_types[i])
        frontend_pkg::BR_NONE: begin
          is_branch[i] = 1'b0;
          do_branch[i] = 1'b0;
        end
        frontend_pkg::BR_BRANCH: begin
          is_branch[i] = 1'b1;
          is_cond_branch[i] = 1'b1;
          do_branch[i] = bpd_resp.taken[i];
        end
        frontend_pkg::BR_JAL: begin
          is_branch[i] = 1'b0;
          do_branch[i] = 1'b1;
        end
        frontend_pkg::BR_JALR: begin
          is_branch[i] = 1'b1;
          do_branch[i] = brdec_resp.ret[i] || btb_resp.hit;
        end
      endcase
    end
  end

  always_comb begin : calc_predict_pcs
    for (int i = 0; i < FETCH_W; i++) begin
      call_ret_pcs[i] = pcs[i] + types::pc_t'(1);
      unique case (brdec_resp.branch_types[i])
        frontend_pkg::BR_NONE: predict_pcs[i] = pcs[i] + types::pc_t'(1);
        frontend_pkg::BR_BRANCH:
        predict_pcs[i] = do_branch[i] ? brdec_resp.target_pcs[i] : (pcs[i] + types::pc_t'(1));
        frontend_pkg::BR_JAL: predict_pcs[i] = brdec_resp.target_pcs[i];
        frontend_pkg::BR_JALR:
        predict_pcs[i] = brdec_resp.ret[i] ? ras_target
                       : (btb_resp.hit ? btb_resp.content.target : (pcs[i] + types::pc_t'(1)));
      endcase
    end
  end

  generate
    if (FETCH_W == 1) begin : gen_single_fetch
      assign instr_valid[0] = valid;
      assign branch_taken   = valid && do_branch[0];
      assign target_pc      = branch_taken ? predict_pcs[0] : pc_seq;
    end else begin : gen_multi_fetch
      frontend_pkg::fetch_lane_t bidx;

      always_comb begin : calc_bidx
        bidx = frontend_pkg::fetch_lane_t'(FETCH_W - 1);
        for (int i = FETCH_W - 1; i >= 0; i--) begin
          if (do_branch[i]) bidx = frontend_pkg::fetch_lane_t'(i);
        end
      end

      always_comb begin : calc_instr_valid
        for (int i = 0; i < FETCH_W; i++) begin
          instr_valid[i] = valid && (frontend_pkg::fetch_lane_t'(i) <= bidx);
        end
      end

      assign branch_taken = valid && do_branch[bidx];
      assign target_pc    = branch_taken ? predict_pcs[bidx] : pc_seq;
    end
  endgenerate

  always_comb begin : calc_takens
    for (int i = 0; i < FETCH_W; i++) begin
      takens[i] = cond_branch_mask[i] ? do_branch[i] : 1'b0;
    end
  end

  assign alive_branch_mask = instr_valid & is_branch;
  assign cond_branch_mask = instr_valid & is_cond_branch;
  assign call_mask = instr_valid & brdec_resp.call;
  assign ret_mask = instr_valid & brdec_resp.ret;

endmodule

`default_nettype wire
