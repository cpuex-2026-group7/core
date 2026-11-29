`timescale 1ns / 1ps
`default_nettype none

// bidxが違くても奇跡的にtargetが同じ場合、もしかしたらpassさせてもいいかもしれない
// ひとまずfailさせておく。
module br_checker #(
    parameter int FETCH_W = 2
) (
    // input wire frontend_pkg::nlp_resp_t nlp_resp,
    // input wire frontend_pkg::bpd_resp_t bpd_resp,
    // input wire frontend_pkg::brdec_resp_t brdec_resp,

    // output logic [FETCH_W-1:0] instr_valid,  // apply bidx
    // output types::pc_t redirect_F_target,
    // output frontend_pkg::branch_type_t br_type_F3_actual  // bidxのbrtype

    input wire logic valid,
    input wire frontend_pkg::btb_resp_t btb_resp,
    input wire frontend_pkg::bpd_resp_t bpd_resp,
    input wire types::pc_t ras_target,
    input wire frontend_pkg::brdec_resp_t brdec_resp,
    input wire types::pc_t pcs[FETCH_W],  // F1 pcs
    input wire types::pc_t pc_seq,  // F0 pc_head + FETCH_W

    output logic [FETCH_W-1:0] instr_valid,
    output logic branch_taken,  // 1 if valid F1 redirects F0 to target_pc
    output types::pc_t target_pc,  // next fetch pc unless backend redirect
    output types::pc_t predict_pcs[FETCH_W],
    output frontend_pkg::branch_type_t br_type,  // bidxのbrtype
    output logic [FETCH_W-1:0] alive_branch_mask,
    output logic [FETCH_W-1:0] cond_branch_mask,
    output logic [FETCH_W-1:0] takens,  // cond_branch_maskの各レーンがtakenかどうか
    output logic [FETCH_W-1:0] call_mask,
    output logic [FETCH_W-1:0] ret_mask,
    output types::pc_t call_ret_pcs[FETCH_W]
);

  logic [FETCH_W-1:0] do_branch;
  logic [FETCH_W-1:0] is_branch;
  logic [FETCH_W-1:0] is_cond_branch;
  logic [$clog2(FETCH_W)-1:0] bidx;

  assign instr_valid = valid ? ('1 >> (FETCH_W - bidx - 1)) : '0;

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

  always_comb begin : calc_bidx
    bidx = $clog2(FETCH_W)'(FETCH_W - 1);
    for (int i = FETCH_W - 1; i >= 0; i--) begin
      if (do_branch[i]) bidx = $clog2(FETCH_W)'(i);
    end
  end

  assign branch_taken = valid && do_branch[bidx];
  assign target_pc = branch_taken ? predict_pcs[bidx] : pc_seq;

  always_comb begin : calc_takens
    for (int i = 0; i < FETCH_W; i++) begin
      takens[i] = cond_branch_mask[i] ? do_branch[i] : 1'b0;
    end
  end

  assign br_type = brdec_resp.branch_types[bidx];
  assign alive_branch_mask = instr_valid & is_branch;
  assign cond_branch_mask = instr_valid & is_cond_branch;
  assign call_mask = instr_valid & brdec_resp.call;
  assign ret_mask = instr_valid & brdec_resp.ret;

endmodule

`default_nettype wire
