`timescale 1ns / 1ps
`default_nettype none

module lsu_controller
  import types::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import ex_types::*;
  import lsu_types::*;
(
  input wire logic clk,
  input wire logic rst,
  input wire logic flush, // loadの順序違反でflush

  // EXから
  input wire br_update_t br_update_ff,

  // LDQ
  input wire ldq_controller_t ldq[LDQ_SIZE],
  input wire ldq_idx_t ldq_head_idx,  // loadの先頭
  output ldq_idx_with_valid_t ld_requested,
  output ldq_idx_with_valid_t ld_resp,  // D$の返事が来た
  output ldq_idx_with_valid_t ld_gone_to_wb,

  // AGUから
  input wire ex_ld_t ex_ld,  // LDQを飛ばしてD$に出す用

  // STQ
  input wire stq_controller_t head_store,  // 次にD$に送るstore
  input wire stq_cnt_t stq_cnt,  // STQの中身の数
  input wire stq_fwd_t stq_fwd[STQ_SIZE],  // forwardするデータ
  output logic st_requested,
  output logic st_accepted,

  // RFへ
  output lsu_wb_t wb_mem,

  // IQへ
  output wakeup_t slow_wakeup_mem,

  // D$
  // ここ3つはFF
  output dc_req_t dc_req_ff,  // acceptされるまで保持。毎サイクルbr_update_ffを当てる
  input wire logic dc_accepted,
  input wire dc_resp_t dc_resp,
  input wire logic dc_hit,
  input wire lsu_tag_t dc_hit_tag,

  // LDQへ
  output ldq_idx_with_valid_t ld_woken_up_by_hit
);

  ldq_idx_t resp_ldq_idx;
  assign resp_ldq_idx = dc_resp.tag.ldq_idx;
  logic resp_ld, resp_to_wb;
  always_comb begin
    // ldの返事が来た?
    resp_ld = dc_resp.valid && !dc_resp.tag.is_store && ldq[resp_ldq_idx].ld_requested;
    // RFに書き込む?
    resp_to_wb = resp_ld && ldq[resp_ldq_idx].valid &&
              (!ldq[resp_ldq_idx].gone_to_wb || ldq[resp_ldq_idx].woken_up_by_hit) &&
              !ldq[resp_ldq_idx].stale && !ldq[resp_ldq_idx].fwd_hit;
  end

  always_comb begin
    ld_resp.valid   = resp_ld;
    ld_resp.ldq_idx = resp_ldq_idx;
  end

  assign st_accepted = dc_req_ff.valid && dc_req_ff.we && dc_accepted;

  // storeからのreq
  dc_req_t store_req;
  always_comb begin
    store_req = '0;
    if (head_store.valid) begin
      store_req.valid = 1'b1;
      store_req.we = 1'b1;
      store_req.addr = head_store.addr;
      store_req.wdata = head_store.data;
      store_req.tag.is_store = 1'b1;
    end
  end

  // loadからのreq
  dc_req_t ld_req;
  always_comb begin
    ldq_mask_t ld_cand, ld_cand_half, ld_grant;
    ld_req = '0;
    for (int i = 0; i < LDQ_SIZE; i++) begin
      // violation前科とforward待ちはD$にreqしない
      ld_cand[i] = ldq[i].valid && ldq[i].addr_valid && !ldq[i].ld_requested && !ldq[i].gone_to_wb &&
        !ldq[i].fwd_hit && !ldq[i].waiting_for_addr && !ldq[i].waiting_for_search &&
        !br_kill_check(ldq[i].brmask, br_update_ff);
      ld_cand_half[i] = ld_cand[i] && ldq_idx_t'(i) >= ldq_head_idx;
    end

    // 条件満たす一番古いものをgrant
    if (|ld_cand_half) begin
      ld_grant = ld_cand_half & -ld_cand_half;
    end else begin
      ld_grant = ld_cand & -ld_cand;
    end

    for (int i = 0; i < LDQ_SIZE; i++) begin
      if (ld_grant[i]) begin
        ld_req.valid |= 1'b1;
        ld_req.addr |= ldq[i].addr;
        ld_req.tag.ldq_idx |= ldq_idx_t'(i);
        ld_req.brmask |= ldq[i].brmask;
      end
    end
    ld_req.brmask = apply_br_resolve(ld_req.brmask, br_update_ff);
  end

  dc_req_t agu_direct_req;
  always_comb begin
    agu_direct_req = '0;
    // violation前科とforward待ちは除外
    agu_direct_req.valid = ex_ld.valid && !ldq[ex_ld.ldq_idx].waiting_for_addr &&
                           !ldq[ex_ld.ldq_idx].waiting_for_search;
    agu_direct_req.addr = ex_ld.addr;
    agu_direct_req.tag.ldq_idx = ex_ld.ldq_idx;
    agu_direct_req.brmask = apply_br_resolve(ldq[ex_ld.ldq_idx].brmask, br_update_ff);
  end

  // fwdのreq
  fwd_cand_t fwd_req;
  always_comb begin
    ldq_mask_t fwd_cand, fwd_grant;
    fwd_req = '0;
    for (int i = 0; i < LDQ_SIZE; i++) begin
      // 今のサイクルのkillとflushは当てずにWBに回すがまあok
      fwd_cand[i] = ldq[i].fwd_ready;
    end

    // 条件満たすものを1つgrant
    fwd_grant = fwd_cand & -fwd_cand;

    for (int i = 0; i < LDQ_SIZE; i++) begin
      if (fwd_grant[i]) begin
        fwd_req.valid |= 1'b1;
        fwd_req.ldq_idx |= ldq_idx_t'(i);
        fwd_req.stq_idx |= ldq[i].fwd_stq_idx;
      end
    end
  end

  dc_req_t n_dc_req_ff;

  always_comb begin
    logic pri_store;

    n_dc_req_ff = dc_req_ff;
    ld_requested = '0;
    st_requested = 1'b0;
    pri_store = STQ_SIZE - int'(stq_cnt) <= (DISPATCH_W << 1);

    // loadはbr_killやflushでkill
    if (br_kill_check(dc_req_ff.brmask, br_update_ff) || (flush && !dc_req_ff.we)) begin
      n_dc_req_ff.valid = 1'b0;
    end
    n_dc_req_ff.brmask = apply_br_resolve(dc_req_ff.brmask, br_update_ff);

    if (!n_dc_req_ff.valid || dc_accepted) begin
      n_dc_req_ff.valid = 1'b0;
      if (ld_req.valid && !(pri_store && store_req.valid) && !flush) begin
        // loadをreq
        n_dc_req_ff = ld_req;
        ld_requested.valid = 1'b1;
        ld_requested.ldq_idx = ld_req.tag.ldq_idx;
      end else if (agu_direct_req.valid && !(pri_store && store_req.valid) && !flush) begin
        // AGUから来たloadをreq
        n_dc_req_ff = agu_direct_req;
        ld_requested.valid = 1'b1;
        ld_requested.ldq_idx = agu_direct_req.tag.ldq_idx;
      end else if (store_req.valid) begin
        // storeをreq
        n_dc_req_ff  = store_req;
        st_requested = 1'b1;
      end
    end
  end

  always_ff @(posedge clk) begin
    dc_req_ff <= n_dc_req_ff;
    if (rst) dc_req_ff.valid <= 1'b0;
  end

  // WBへ

  // D$のヒットでwakeup
  // 条件はエントリごとに先に作って、tagで選ぶ
  logic hit_wakeup_valid;
  always_comb begin
    ldq_mask_t hit_cand;
    logic dc_hit_wakeup, wb_slow_wakeup;
    for (int i = 0; i < LDQ_SIZE; i++) begin
      hit_cand[i] = ldq[i].valid && ldq[i].ld_requested && !ldq[i].stale && !ldq[i].fwd_hit && !ldq[i].gone_to_wb &&
                    !br_kill_check(ldq[i].brmask, br_update_ff);
    end
    dc_hit_wakeup = dc_hit && !dc_hit_tag.is_store && hit_cand[dc_hit_tag.ldq_idx] && !flush;
    // wakeupのバスは1本なので、返事のWBがwakeupを出しうるときは譲る
    wb_slow_wakeup = resp_ld && !ldq[resp_ldq_idx].gone_to_wb;
    hit_wakeup_valid = dc_hit_wakeup && !wb_slow_wakeup;
  end

  assign ld_woken_up_by_hit = '{valid: hit_wakeup_valid, ldq_idx: dc_hit_tag.ldq_idx};

  logic forwarded;
  always_comb begin
    forwarded = 1'b0;
    wb_mem = '0;
    if (resp_to_wb) begin
      // loadをWBへ送る
      wb_mem.valid = 1'b1;
      wb_mem.rd = ldq[resp_ldq_idx].rd;
      wb_mem.value = dc_resp.rdata;
      wb_mem.rob_idx = ldq[resp_ldq_idx].rob_idx;
    end else if (fwd_req.valid && !hit_grant) begin
      // 空いていて、hitのwakeupもないサイクルにforward
      wb_mem.valid = 1'b1;
      wb_mem.rd = ldq[fwd_req.ldq_idx].rd;
      wb_mem.value = stq_fwd[fwd_req.stq_idx].data;
      wb_mem.rob_idx = ldq[fwd_req.ldq_idx].rob_idx;
      forwarded = 1'b1;
    end
  end

  always_comb begin
    if (hit_grant) begin
      // hitしたloadのwakeup
      slow_wakeup_mem = wakeup_t'{valid: 1'b1, preg: ldq[dc_hit_tag.ldq_idx].rd};
    end else begin
      // forwardしたloadのwakeup
      slow_wakeup_mem = wakeup_t'{
        valid: wb_mem.valid && (forwarded || !ldq[resp_ldq_idx].woken_up_by_hit),
        preg: wb_mem.rd
      };
    end
  end

  // LDQへ報告
  always_comb begin
    ld_gone_to_wb = '0;
    ld_gone_to_wb.valid = wb_mem.valid;
    ld_gone_to_wb.ldq_idx = forwarded ? fwd_req.ldq_idx : resp_ldq_idx;
  end

endmodule

`default_nettype wire
