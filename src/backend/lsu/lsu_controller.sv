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
  output ldq_idx_with_valid_t ld_requested[DC_PORT_W],
  output ldq_idx_with_valid_t ld_resp[DC_PORT_W],  // D$の返事が来た
  output ldq_idx_with_valid_t ld_gone_to_wb[DC_PORT_W],
  output ldq_idx_with_valid_t ld_woken_up_by_hit[DC_PORT_W],

  // AGUから
  input wire ex_ld_t ex_ld,  // LDQを飛ばしてD$に出す用

  // STQ
  input wire stq_controller_t head_store,  // 次にD$に送るstore
  input wire stq_cnt_t stq_cnt,  // STQの中身の数
  input wire stq_fwd_t stq_fwd[STQ_SIZE],  // forwardするデータ
  output logic st_requested,
  output logic st_accepted,

  // RFへ
  output lsu_wb_t wb_mem[DC_PORT_W],

  // IQへ
  output wakeup_t slow_wakeup_mem[DC_PORT_W],

  // D$
  output dc_req_t dc_req_ff[DC_PORT_W],  // acceptされるまで保持。毎サイクルbr_update_ffを当てる
  input wire logic dc_accepted[DC_PORT_W],
  input wire dc_resp_t dc_resp[DC_PORT_W],
  input wire logic dc_hit[DC_PORT_W],
  input wire lsu_tag_t dc_hit_tag[DC_PORT_W]
);

  ldq_idx_t resp_ldq_idx[DC_PORT_W];
  logic resp_is_ld[DC_PORT_W], resp_to_wb[DC_PORT_W];
  always_comb begin
    for (int p = 0; p < DC_PORT_W; p++) begin
      resp_ldq_idx[p] = dc_resp[p].tag.ldq_idx;
      // ldの返事が来た?
      resp_is_ld[p] = dc_resp[p].valid && !dc_resp[p].tag.is_store && ldq[resp_ldq_idx[p]].ld_requested;
      // RFに書き込む?
      resp_to_wb[p] = resp_is_ld[p] && ldq[resp_ldq_idx[p]].valid &&
                      (!ldq[resp_ldq_idx[p]].gone_to_wb || ldq[resp_ldq_idx[p]].woken_up_by_hit) &&
                      !ldq[resp_ldq_idx[p]].stale && !ldq[resp_ldq_idx[p]].fwd_hit;
      ld_resp[p] = '{valid: resp_is_ld[p], ldq_idx: resp_ldq_idx[p]};
    end
  end

  always_comb begin
    st_accepted = 1'b0;
    for (int p = 0; p < DC_PORT_W; p++) begin
      st_accepted |= dc_req_ff[p].valid && dc_req_ff[p].we && dc_accepted[p];
    end
  end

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

  // LDQからのreq
  dc_req_t ld_req[DC_PORT_W];
  always_comb begin
    ldq_mask_t ld_cand, ld_cand_half, ld_grant;
    for (int i = 0; i < LDQ_SIZE; i++) begin
      // violation前科とforward待ちはD$にreqしない
      ld_cand[i] = ldq[i].valid && ldq[i].addr_valid && !ldq[i].ld_requested && !ldq[i].gone_to_wb &&
        !ldq[i].fwd_hit && !ldq[i].waiting_for_addr && !ldq[i].waiting_for_search &&
        !br_kill_check(ldq[i].brmask, br_update_ff);
    end
    // 古い順にポートの数まで選ぶ
    for (int k = 0; k < DC_PORT_W; k++) begin
      for (int i = 0; i < LDQ_SIZE; i++) begin
        ld_cand_half[i] = ld_cand[i] && ldq_idx_t'(i) >= ldq_head_idx;
      end
      // 条件満たす一番古いものをgrant
      if (|ld_cand_half) begin
        ld_grant = ld_cand_half & -ld_cand_half;
      end else begin
        ld_grant = ld_cand & -ld_cand;
      end
      ld_cand &= ~ld_grant;  // 落とす

      ld_req[k] = '0;
      for (int i = 0; i < LDQ_SIZE; i++) begin
        if (ld_grant[i]) begin
          ld_req[k].valid |= 1'b1;
          ld_req[k].addr |= ldq[i].addr;
          ld_req[k].tag.ldq_idx |= ldq_idx_t'(i);
          ld_req[k].brmask |= ldq[i].brmask;
        end
      end
      ld_req[k].brmask = apply_br_resolve(ld_req[k].brmask, br_update_ff);
    end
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

  // 空いたポートに (詰まりそうなstore) -> LDQのload -> AGUのload -> storeの順に入れる
  dc_req_t n_dc_req_ff[DC_PORT_W];
  always_comb begin
    logic agu_requested;
    logic store_pending;  // storeのaccept待ち
    logic port_is_free[DC_PORT_W];
    int ld_req_cnt;

    st_requested = 1'b0;
    agu_requested = 1'b0;
    store_pending = 1'b0;
    ld_req_cnt = 0;

    for (int p = 0; p < DC_PORT_W; p++) begin
      n_dc_req_ff[p]  = dc_req_ff[p];
      ld_requested[p] = '0;
      // loadはbr_killやflushでkill
      if (br_kill_check(dc_req_ff[p].brmask, br_update_ff) || (flush && !dc_req_ff[p].we)) begin
        n_dc_req_ff[p].valid = 1'b0;
      end
      n_dc_req_ff[p].brmask = apply_br_resolve(dc_req_ff[p].brmask, br_update_ff);
      port_is_free[p] = !n_dc_req_ff[p].valid || dc_accepted[p];
      store_pending |= n_dc_req_ff[p].valid && n_dc_req_ff[p].we && !dc_accepted[p];
    end

    for (int p = 0; p < DC_PORT_W; p++) begin
      if (port_is_free[p]) begin
        n_dc_req_ff[p].valid = 1'b0;
        if (STQ_SIZE - int'(stq_cnt) <= (DISPATCH_W << 1) && store_req.valid && !store_pending && !st_requested) begin
          // STQが詰まりそうなのでstoreを先に
          n_dc_req_ff[p] = store_req;
          st_requested   = 1'b1;
        end else if (ld_req_cnt < DC_PORT_W && ld_req[ld_req_cnt].valid && !flush) begin
          // LDQのloadをreq
          n_dc_req_ff[p] = ld_req[ld_req_cnt];
          ld_requested[p].valid = 1'b1;
          ld_requested[p].ldq_idx = ld_req[ld_req_cnt].tag.ldq_idx;
          ld_req_cnt++;
        end else if (agu_direct_req.valid && !agu_requested && !flush) begin
          // AGUから来たloadをreq
          n_dc_req_ff[p] = agu_direct_req;
          ld_requested[p].valid = 1'b1;
          ld_requested[p].ldq_idx = agu_direct_req.tag.ldq_idx;
          agu_requested = 1'b1;
        end else if (store_req.valid && !store_pending && !st_requested) begin
          // storeをreq
          n_dc_req_ff[p] = store_req;
          st_requested   = 1'b1;
        end
      end
    end
  end

  always_ff @(posedge clk) begin
    for (int p = 0; p < DC_PORT_W; p++) begin
      dc_req_ff[p] <= n_dc_req_ff[p];
      if (rst) dc_req_ff[p].valid <= 1'b0;
    end
  end

  // D$のヒットでwakeup
  // 条件はエントリごとに先に作って、tagで選ぶ
  logic hit_wakeup_valid[DC_PORT_W];
  always_comb begin
    ldq_mask_t hit_cand;
    logic dc_hit_wakeup, wb_slow_wakeup;
    for (int i = 0; i < LDQ_SIZE; i++) begin
      hit_cand[i] = ldq[i].valid && ldq[i].ld_requested && !ldq[i].stale && !ldq[i].fwd_hit && !ldq[i].gone_to_wb &&
                    !br_kill_check(ldq[i].brmask, br_update_ff);
    end
    for (int p = 0; p < DC_PORT_W; p++) begin
      dc_hit_wakeup = dc_hit[p] && !dc_hit_tag[p].is_store && hit_cand[dc_hit_tag[p].ldq_idx] && !flush;
      // 同じポートのWBがwakeupを出しうるときは譲る
      wb_slow_wakeup = resp_is_ld[p] && !ldq[resp_ldq_idx[p]].gone_to_wb;
      hit_wakeup_valid[p] = dc_hit_wakeup && !wb_slow_wakeup;
      ld_woken_up_by_hit[p] = '{valid: hit_wakeup_valid[p], ldq_idx: dc_hit_tag[p].ldq_idx};
    end
  end

  logic forwarded[DC_PORT_W];
  always_comb begin
    // 1サイクルに1つまでforward
    logic fwd_found;
    fwd_found = 1'b0;
    for (int p = 0; p < DC_PORT_W; p++) begin
      forwarded[p] = 1'b0;
      wb_mem[p] = '0;
      if (resp_to_wb[p]) begin
        // loadをWBへ送る
        wb_mem[p].valid = 1'b1;
        wb_mem[p].rd = ldq[resp_ldq_idx[p]].rd;
        wb_mem[p].value = dc_resp[p].rdata;
        wb_mem[p].rob_idx = ldq[resp_ldq_idx[p]].rob_idx;
      end else if (fwd_req.valid && !hit_wakeup_valid[p] && !fwd_found) begin
        // 空いていて、hitのwakeupもないポートでforward
        wb_mem[p].valid = 1'b1;
        wb_mem[p].rd = ldq[fwd_req.ldq_idx].rd;
        wb_mem[p].value = stq_fwd[fwd_req.stq_idx].data;
        wb_mem[p].rob_idx = ldq[fwd_req.ldq_idx].rob_idx;
        forwarded[p] = 1'b1;
        fwd_found = 1'b1;
      end
    end
  end

  always_comb begin
    for (int p = 0; p < DC_PORT_W; p++) begin
      if (hit_wakeup_valid[p]) begin
        // hitしたloadのwakeup
        slow_wakeup_mem[p] = wakeup_t'{valid: 1'b1, preg: ldq[dc_hit_tag[p].ldq_idx].rd};
      end else begin
        // WBのwakeup
        slow_wakeup_mem[p] = wakeup_t'{
          valid: wb_mem[p].valid && (forwarded[p] || !ldq[resp_ldq_idx[p]].woken_up_by_hit),
          preg: wb_mem[p].rd
        };
      end
    end
  end

  // LDQへ報告
  always_comb begin
    for (int p = 0; p < DC_PORT_W; p++) begin
      ld_gone_to_wb[p].valid   = wb_mem[p].valid;
      ld_gone_to_wb[p].ldq_idx = forwarded[p] ? fwd_req.ldq_idx : resp_ldq_idx[p];
    end
  end

endmodule

`default_nettype wire
