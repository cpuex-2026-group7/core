`timescale 1ns / 1ps
`default_nettype none

module lsu_searcher
  import types::*;
  import ooo_types::*;
  import ex_types::*;
  import lsu_types::*;
(
  // forward元とload違反を探す
  input wire logic clk,
  input wire logic rst,
  input wire logic flush, // loadの順序違反でflush

  // LDQ
  input wire ldq_searcher_t ldq[LDQ_SIZE],

  // STQから
  input wire stq_searcher_t stq[STQ_SIZE],
  input wire stq_mask_t stq_release_mask,

  // AGUから
  input wire ex_ld_t ex_ld,
  input wire ex_st_t ex_st,

  // LDQへ
  output ld_search_t ld_search,
  output st_search_t st_search
);

  // 最上位の1を取り出す
  function automatic stq_mask_t msb_one(input stq_mask_t x);
    stq_mask_t r;
    for (int i = 0; i < STQ_SIZE; i++) r[i] = x[STQ_SIZE-1-i];  //反転させる
    r = r & -r;
    for (int i = 0; i < STQ_SIZE; i++) msb_one[i] = r[STQ_SIZE-1-i];
  endfunction

  // loadのtail基準のofs
  function automatic stq_cnt_t ofs_from_tail(input stq_idx_t tail, input stq_idx_t st);
    stq_ptr_t from;
    from.wrap = 1'b0;
    from.stq_idx = tail;
    ofs_from_tail = stq_ptr_ofs(st, from);
  endfunction

  // 入口のFF
  ex_ld_t ex_ld_ff;
  ex_st_t ex_st_ff;
  // タイミング的にこれらもFF
  stq_mask_t ld_older_ff;
  stq_idx_t ld_tail_ff;

  always_ff @(posedge clk) begin
    ex_ld_ff <= ex_ld;
    ex_st_ff <= ex_st;
    ld_older_ff <= apply_st_resolve(ldq[ex_ld.ldq_idx].older_st_mask, stq_release_mask);
    ld_tail_ff <= ldq[ex_ld.ldq_idx].tail_stq_idx;
    if (rst || flush) begin
      ex_ld_ff.valid <= 1'b0;
      ex_st_ff.addr_valid <= 1'b0;
    end
  end

  // violation,stale
  // storeより新しくて同じアドレスのload
  always_comb begin
    st_search = '0;
    st_search.valid = ex_st_ff.addr_valid;
    st_search.stq_idx = ex_st_ff.stq_idx;
    if (ex_st_ff.addr_valid) begin
      for (int i = 0; i < LDQ_SIZE; i++) begin
        // 依存したより古いstoreのアドレスが来た?
        // ex_ld_ffのloadは外す
        if (ldq[i].valid && ldq[i].addr_valid && ldq[i].addr == ex_st_ff.addr &&
            ldq[i].older_st_mask[ex_st_ff.stq_idx] && !(ex_ld_ff.valid && ex_ld_ff.ldq_idx == ldq_idx_t'(i))) begin
          if (ldq[i].gone_to_wb) begin
            // もっと新しいstoreからforwardしている場合以外違反
            st_search.violation_mask[i] = !(ldq[i].fwd_hit && ofs_from_tail(ldq[i].tail_stq_idx, ldq[i].fwd_stq_idx) >
                                            ofs_from_tail(ldq[i].tail_stq_idx, ex_st_ff.stq_idx));
            st_search.stale_mask[i] = 1'b0;
          end else begin
            st_search.violation_mask[i] = 1'b0;
            // もっと新しいstoreがforward元の場合以外stale
            st_search.stale_mask[i] = !(ldq[i].fwd_hit && ofs_from_tail(ldq[i].tail_stq_idx, ldq[i].fwd_stq_idx) >
                                        ofs_from_tail(ldq[i].tail_stq_idx, ex_st_ff.stq_idx));
          end
        end
      end
    end
  end

  // loadより古いstoreのうち一番新しいものをfoward元とする
  always_comb begin
    stq_mask_t src_cand, src_cand_half, src_grant;
    ld_search = '0;
    ld_search.valid = ex_ld_ff.valid;
    ld_search.ldq_idx = ex_ld_ff.ldq_idx;
    src_grant = '0;
    for (int i = 0; i < STQ_SIZE; i++) begin
      src_cand[i] = ex_ld_ff.valid && ld_older_ff[i] && stq[i].addr_valid && stq[i].addr == ex_ld_ff.addr;
      src_cand_half[i] = src_cand[i] && stq_idx_t'(i) < ld_tail_ff;
    end

    // 条件満たす一番新しいものをgrant
    if (|src_cand_half) begin
      src_grant = msb_one(src_cand_half);
    end else begin
      src_grant = msb_one(src_cand);
    end

    for (int i = 0; i < STQ_SIZE; i++) begin
      if (src_grant[i]) begin
        ld_search.hit = 1'b1;
        ld_search.stq_idx |= stq_idx_t'(i);
        // AGUから来たデータも含める
        ld_search.data_valid |= stq[i].data_valid || (ex_st.data_valid && ex_st.stq_idx == stq_idx_t'(i));
        ld_search.released |= stq_release_mask[i];
      end
    end
  end

endmodule

`default_nettype wire
