`timescale 1ns / 1ps
`default_nettype none

module stq
  import types::*;
  import ooo_types::*;
  import back_types::*;
  import ex_types::*;
  import rob_types::*;
  import lsu_types::*;
#(
  parameter int DISP_W   = 1,
  parameter int COMMIT_W = 1
) (
  input wire logic clk,
  input wire logic rst,
  input wire logic flush, // loadの順序違反でflush(ROBのFF)。commit済みは残す

  // dispatch
  input wire disp_stq_t disp_st[DISP_W],
  output stq_idx_t disp_stq_idx[DISP_W],
  output logic disp_full[DISP_W],
  output logic disp_full_all,  // 入力非依存の保守的full (空き < DISP_W)
  // dispatch(branch)
  input wire logic disp_br_valid[DISP_W],
  input wire br_tag_t disp_br_tag[DISP_W],

  // LDQへ
  output older_st_t older_st[DISP_W],
  output stq_mask_t stq_release_mask,  // このサイクルに解放したエントリ
  output stq_mask_t stq_data_valid_ff,

  // AGUから
  input wire ex_st_t ex_st,

  // controller
  input wire logic st_requested,  // stq_exec_headを進める
  input wire logic st_accepted,
  output stq_controller_t stq_controller,  // stq_exec_headのstore
  output stq_cnt_t stq_cnt,  // STQの中身の数

  // searcherへ
  output stq_searcher_t stq_searcher_ff[STQ_SIZE],
  // controllerへ(forwardするデータ)
  output stq_fwd_t stq_fwd_ff[STQ_SIZE],

  // EXから
  input wire br_update_t br_update_ff,

  // ROB
  input wire logic commit_st[COMMIT_W],
  output complete_t complete_st_ff,
  output logic stq_store_done  // commit済みのstoreも全部D$に書き終わった(halt用)
);

  stq_ptr_t stq_head, stq_commit_head, stq_exec_head, stq_tail;
  stq_ptr_t stq_tail_snapshot[MAX_BR];
  stq_entry_t stq_ff[STQ_SIZE];

  always_comb begin
    for (int i = 0; i < STQ_SIZE; i++) begin
      stq_searcher_ff[i].addr_valid = stq_ff[i].addr_valid;
      stq_searcher_ff[i].addr = stq_ff[i].addr;
      stq_searcher_ff[i].data_valid = stq_ff[i].data_valid;
      stq_fwd_ff[i].data_valid = stq_ff[i].data_valid;
      stq_fwd_ff[i].data = stq_ff[i].data;
      stq_data_valid_ff[i] = stq_ff[i].data_valid;
    end
  end

  // commit済みでまだ要求していないものがある (uartのstoreはstq_headの時のみ)
  assign stq_controller.valid = stq_exec_head != stq_commit_head && (stq_ff[stq_exec_head.stq_idx].addr != MMIO_TX_ADDR || stq_exec_head == stq_head);
  assign stq_controller.addr = stq_ff[stq_exec_head.stq_idx].addr;
  assign stq_controller.data = stq_ff[stq_exec_head.stq_idx].data;

  assign stq_cnt = stq_ptr_dist(stq_head, stq_tail);
  assign disp_full_all = (stq_cnt_t'(STQ_SIZE) - stq_cnt) < stq_cnt_t'(DISP_W);

  assign stq_store_done = stq_head == stq_commit_head;

  // acceptされたstoreを次のサイクルに解放する
  logic st_accepted_ff;
  always_ff @(posedge clk) begin
    st_accepted_ff <= st_accepted;
    if (rst) st_accepted_ff <= 1'b0;
  end

  always_comb begin
    stq_release_mask = '0;
    stq_release_mask[stq_head.stq_idx] = st_accepted_ff;
  end

  // disp_tailとtail_snapshot
  stq_ptr_t disp_tail[DISP_W+1];
  stq_ptr_t n_stq_tail_snapshot[MAX_BR];
  always_comb begin
    for (int i = 0; i < MAX_BR; i++) begin
      n_stq_tail_snapshot[i] = stq_tail_snapshot[i];
    end
    disp_tail[0] = stq_tail;
    for (int i = 0; i < DISP_W; i++) begin
      disp_stq_idx[i] = disp_tail[i].stq_idx;
      disp_full[i] = stq_ptr_full(stq_head, disp_tail[i]);

      // olderを詰める
      older_st[i].tail_stq_idx = disp_tail[i].stq_idx;
      for (int j = 0; j < STQ_SIZE; j++) begin
        older_st[i].older_st_mask[j] = stq_in_range(stq_idx_t'(j), stq_head, disp_tail[i]) && !stq_release_mask[j];
      end

      // snapshotを詰める
      if (disp_br_valid[i]) begin
        n_stq_tail_snapshot[disp_br_tag[i]] = disp_tail[i];
      end

      // 命令が入った場合disp_tailを進める
      if (disp_st[i].valid && !disp_full[i]) begin
        disp_tail[i+1] = stq_ptr_inc(disp_tail[i]);
      end else begin
        disp_tail[i+1] = disp_tail[i];
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      for (int i = 0; i < MAX_BR; i++) begin
        stq_tail_snapshot[i] <= '0;
      end
    end else begin
      for (int i = 0; i < MAX_BR; i++) begin
        stq_tail_snapshot[i] <= n_stq_tail_snapshot[i];
      end
    end
  end

  // AGUからの入力
  complete_t n_complete_st;
  assign n_complete_st.valid = (ex_st.addr_valid || ex_st.data_valid)
      && (ex_st.addr_valid || stq_ff[ex_st.stq_idx].addr_valid)
      && (ex_st.data_valid || stq_ff[ex_st.stq_idx].data_valid);
  assign n_complete_st.rob_idx = stq_ff[ex_st.stq_idx].rob_idx;

  always_ff @(posedge clk) begin
    complete_st_ff <= n_complete_st;
    if (rst || flush) complete_st_ff.valid <= 1'b0;
  end

  // stq_ffとhead,tail
  stq_ptr_t n_stq_head, n_stq_commit_head, n_stq_exec_head, n_stq_tail;
  stq_entry_t n_stq_ff[STQ_SIZE];
  always_comb begin
    for (int i = 0; i < STQ_SIZE; i++) begin
      n_stq_ff[i] = stq_ff[i];
    end
    n_stq_head = stq_head;
    n_stq_commit_head = stq_commit_head;
    n_stq_exec_head = stq_exec_head;
    n_stq_tail = disp_tail[DISP_W];

    // dispatch
    if (!br_update_ff.mispredict && !flush) begin
      for (int i = 0; i < DISP_W; i++) begin
        if (disp_st[i].valid && !disp_full[i]) begin
          n_stq_ff[disp_stq_idx[i]].valid = 1'b1;
          n_stq_ff[disp_stq_idx[i]].addr_valid = 1'b0;
          n_stq_ff[disp_stq_idx[i]].data_valid = 1'b0;
          n_stq_ff[disp_stq_idx[i]].rob_idx = disp_st[i].rob_idx;
        end
      end
    end

    // AGUから
    if (ex_st.addr_valid) begin
      n_stq_ff[ex_st.stq_idx].addr_valid = 1'b1;
      n_stq_ff[ex_st.stq_idx].addr = ex_st.addr;
    end
    if (ex_st.data_valid) begin
      n_stq_ff[ex_st.stq_idx].data_valid = 1'b1;
      n_stq_ff[ex_st.stq_idx].data = ex_st.data;
    end

    // commitでcommit_headを進める
    for (int i = 0; i < COMMIT_W; i++) begin
      if (commit_st[i]) begin
        n_stq_commit_head = stq_ptr_inc(n_stq_commit_head);
      end
    end

    // exec_headを進める
    if (st_requested) begin
      n_stq_exec_head = stq_ptr_inc(stq_exec_head);
    end

    // acceptedでheadを進める
    if (st_accepted_ff) begin
      n_stq_ff[stq_head.stq_idx].valid = 1'b0;
      n_stq_head = stq_ptr_inc(stq_head);
    end

    // 最後にflush確認
    if (flush) begin
      n_stq_tail = n_stq_commit_head;
    end else if (br_update_ff.mispredict) begin
      n_stq_tail = stq_tail_snapshot[br_update_ff.tag];
    end
  end

  always_ff @(posedge clk) begin
    for (int i = 0; i < STQ_SIZE; i++) begin
      stq_ff[i] <= n_stq_ff[i];
    end
    if (rst) begin
      for (int i = 0; i < STQ_SIZE; i++) begin
        stq_ff[i].valid <= 1'b0;
        stq_ff[i].addr_valid <= 1'b0;
        stq_ff[i].data_valid <= 1'b0;
      end
      stq_head <= '0;
      stq_commit_head <= '0;
      stq_exec_head <= '0;
      stq_tail <= '0;
    end else begin
      stq_head <= n_stq_head;
      stq_commit_head <= n_stq_commit_head;
      stq_exec_head <= n_stq_exec_head;
      stq_tail <= n_stq_tail;
    end
  end

endmodule

`default_nettype wire
