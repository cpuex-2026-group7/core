`timescale 1ns / 1ps
`default_nettype none

// free list (banked LUTRAM FIFO)
// Allocates physical registers 0 .. NUM_PREG-1 (zero register is represented by PREG_TYPE_NONE).
// assumes NUM_PREG_I = NUM_PREG_F and NUM_PREG is a power of 2 >= 2^ceil(log2(DISPATCH_W)).
module freelist #(
    parameter int NUM_PREG   = ooo_types::PREG_NUM_INT,
    parameter int DISPATCH_W = ooo_types::DISPATCH_W
) (
    input wire logic rst,
    input wire logic clk,

    input wire logic mispredict,
    input wire ooo_types::br_tag_t brtag,  // miss recovery request brtag
    input wire logic excp,

    input wire logic snapshot[DISPATCH_W],  // snapshot request
    input wire ooo_types::br_tag_t ss_brtag[DISPATCH_W],  // snapshot request brtag

    input wire logic alloc_en,
    input wire ooo_types::preg_type_t req_alloc[DISPATCH_W],
    output ooo_types::preg_t resp_alloc[DISPATCH_W],
    output logic [DISPATCH_W-1:0] resp_valid,

    input wire ooo_types::preg_t req_return[DISPATCH_W],
    input wire ooo_types::preg_t com_payout[DISPATCH_W],

    output logic ready
);

  localparam int IDX_W = (NUM_PREG > 1) ? $clog2(NUM_PREG) : 1;
  localparam int EXTIDX_W = IDX_W + 1;  // wrap bit extension
  localparam int MAX_BR = ooo_types::MAX_BR;
  localparam int BANK_IDX_W = (DISPATCH_W > 1) ? $clog2(DISPATCH_W) : 1;
  localparam int BANK_SIZE = (DISPATCH_W > 1) ? (1 << BANK_IDX_W) : 1;
  localparam int LUTRAM_SIZE = NUM_PREG / BANK_SIZE;
  localparam int ROW_W = (LUTRAM_SIZE > 1) ? $clog2(LUTRAM_SIZE) : 1;
  localparam int CNT_W = $clog2(DISPATCH_W + 1);
  localparam ooo_types::preg_t PREG_NONE = '{typ: ooo_types::PREG_TYPE_NONE, idx: '0};

  logic [EXTIDX_W-1:0] head_ptr_I, tail_ptr_I, count_I;
  logic [EXTIDX_W-1:0] head_ptr_F, tail_ptr_F, count_F;

  // No tail snapshot needed: tail advances monotonically on commit returns.
  logic [EXTIDX_W-1:0] head_ptr_ss_I  [MAX_BR];
  logic [EXTIDX_W-1:0] head_ptr_ss_F  [MAX_BR];
  logic [EXTIDX_W-1:0] head_ptr_com_I;
  logic [EXTIDX_W-1:0] head_ptr_com_F;

  // Saturating count of written returns (0 .. NUM_PREG) for 0-cycle reset initialization.
  // Before slot_idx is written by a return (slot_idx >= return_count), its value is preg slot_idx.
  logic [EXTIDX_W-1:0] return_count_I;
  logic [EXTIDX_W-1:0] return_count_F;

  always_comb begin : calc_count
    count_I = tail_ptr_I - head_ptr_I;
    count_F = tail_ptr_F - head_ptr_F;
  end

  assign ready = (count_I >= EXTIDX_W'(DISPATCH_W)) && (count_F >= EXTIDX_W'(DISPATCH_W));

  logic do_alloc;
  assign do_alloc = alloc_en && ready && !mispredict && !excp;

  logic do_return;
  assign do_return = !rst && !excp;

  // Per-lane allocation offset and cumulative counts after each lane (for branch snapshots).
  logic [CNT_W-1:0] alloc_offset_I[DISPATCH_W];
  logic [CNT_W-1:0] alloc_offset_F[DISPATCH_W];
  logic [CNT_W-1:0] alloc_count_I;
  logic [CNT_W-1:0] alloc_count_F;
  logic [CNT_W-1:0] alloc_count_I_after[DISPATCH_W];
  logic [CNT_W-1:0] alloc_count_F_after[DISPATCH_W];

  always_comb begin : calc_alloc_count
    alloc_count_I = '0;
    alloc_count_F = '0;
    for (int i = 0; i < DISPATCH_W; i++) begin
      alloc_offset_I[i] = alloc_count_I;
      alloc_offset_F[i] = alloc_count_F;
      if (req_alloc[i] == ooo_types::PREG_TYPE_INT) begin
        alloc_count_I = alloc_count_I + CNT_W'(1);
      end else if (req_alloc[i] == ooo_types::PREG_TYPE_FLOAT) begin
        alloc_count_F = alloc_count_F + CNT_W'(1);
      end
      alloc_count_I_after[i] = alloc_count_I;
      alloc_count_F_after[i] = alloc_count_F;
    end
  end

  // Compact INT and FLOAT returns separately so mixed-type returns pack contiguously from tail_ptr.
  ooo_types::preg_idx_t ret_I_compact[BANK_SIZE];
  ooo_types::preg_idx_t ret_F_compact[BANK_SIZE];
  logic [CNT_W-1:0] return_count_I_add;
  logic [CNT_W-1:0] return_count_F_add;

  always_comb begin : compact_returns
    return_count_I_add = '0;
    return_count_F_add = '0;
    for (int b = 0; b < BANK_SIZE; b++) begin
      ret_I_compact[b] = '0;
      ret_F_compact[b] = '0;
    end
    for (int i = 0; i < DISPATCH_W; i++) begin
      if (req_return[i].typ == ooo_types::PREG_TYPE_INT) begin
        ret_I_compact[return_count_I_add[BANK_IDX_W-1:0]] = req_return[i].idx;
        return_count_I_add = return_count_I_add + CNT_W'(1);
      end else if (req_return[i].typ == ooo_types::PREG_TYPE_FLOAT) begin
        ret_F_compact[return_count_F_add[BANK_IDX_W-1:0]] = req_return[i].idx;
        return_count_F_add = return_count_F_add + CNT_W'(1);
      end
    end
  end

  logic [CNT_W-1:0] com_payout_count_I;
  logic [CNT_W-1:0] com_payout_count_F;

  always_comb begin : calc_com_payout_count
    com_payout_count_I = '0;
    com_payout_count_F = '0;
    for (int i = 0; i < DISPATCH_W; i++) begin
      if (com_payout[i].typ == ooo_types::PREG_TYPE_INT) begin
        com_payout_count_I = com_payout_count_I + CNT_W'(1);
      end else if (com_payout[i].typ == ooo_types::PREG_TYPE_FLOAT) begin
        com_payout_count_F = com_payout_count_F + CNT_W'(1);
      end
    end
  end

  // Banked LUTRAMs for INT and FLOAT free lists
  logic                             w_en_I  [BANK_SIZE];
  logic                 [ROW_W-1:0] w_addr_I[BANK_SIZE];
  ooo_types::preg_idx_t             w_data_I[BANK_SIZE];
  logic                 [ROW_W-1:0] r_addr_I[BANK_SIZE];
  ooo_types::preg_idx_t             r_data_I[BANK_SIZE];

  logic                             w_en_F  [BANK_SIZE];
  logic                 [ROW_W-1:0] w_addr_F[BANK_SIZE];
  ooo_types::preg_idx_t             w_data_F[BANK_SIZE];
  logic                 [ROW_W-1:0] r_addr_F[BANK_SIZE];
  ooo_types::preg_idx_t             r_data_F[BANK_SIZE];

  generate
    for (genvar b = 0; b < BANK_SIZE; b++) begin : gen_freelist
      lutram_1r1w #(
          .SIZE(LUTRAM_SIZE),
          .ENTRY_WIDTH($bits(ooo_types::preg_idx_t))
      ) u_freelist_I (
          .clk(clk),
          .w_en(w_en_I[b]),
          .w_addr(w_addr_I[b]),
          .w_data(w_data_I[b]),
          .r_addr(r_addr_I[b]),
          .r_data(r_data_I[b])
      );

      lutram_1r1w #(
          .SIZE(LUTRAM_SIZE),
          .ENTRY_WIDTH($bits(ooo_types::preg_idx_t))
      ) u_freelist_F (
          .clk(clk),
          .w_en(w_en_F[b]),
          .w_addr(w_addr_F[b]),
          .w_data(w_data_F[b]),
          .r_addr(r_addr_F[b]),
          .r_data(r_data_F[b])
      );
    end

    if (BANK_SIZE == 1) begin : gen_single_bank
      always_comb begin : calc_w_single
        w_en_I[0]   = do_return && (return_count_I_add != '0);
        w_addr_I[0] = tail_ptr_I[IDX_W-1:0];
        w_data_I[0] = ret_I_compact[0];

        w_en_F[0]   = do_return && (return_count_F_add != '0);
        w_addr_F[0] = tail_ptr_F[IDX_W-1:0];
        w_data_F[0] = ret_F_compact[0];
      end

      assign r_addr_I[0] = head_ptr_I[IDX_W-1:0];
      assign r_addr_F[0] = head_ptr_F[IDX_W-1:0];

      always_comb begin : assign_resp_single
        logic [IDX_W-1:0] slot_I, slot_F;
        slot_I = head_ptr_I[IDX_W-1:0];
        slot_F = head_ptr_F[IDX_W-1:0];
        resp_alloc[0] = PREG_NONE;
        resp_valid[0] = 1'b0;
        if (ready) begin
          if (req_alloc[0] == ooo_types::PREG_TYPE_INT) begin
            resp_alloc[0] = '{
                typ: ooo_types::PREG_TYPE_INT,
                idx:
                (
                EXTIDX_W'(slot_I) >= return_count_I
                ) ?
                ooo_types::preg_idx_t'(slot_I)
                :
                r_data_I[0]
            };
            resp_valid[0] = 1'b1;
          end else if (req_alloc[0] == ooo_types::PREG_TYPE_FLOAT) begin
            resp_alloc[0] = '{
                typ: ooo_types::PREG_TYPE_FLOAT,
                idx:
                (
                EXTIDX_W'(slot_F) >= return_count_F
                ) ?
                ooo_types::preg_idx_t'(slot_F)
                :
                r_data_F[0]
            };
            resp_valid[0] = 1'b1;
          end
        end
      end
    end else begin : gen_multi_bank
      logic [BANK_IDX_W-1:0] tail_bank_I, tail_bank_F;
      logic [ROW_W-1:0] tail_row_I, tail_row_I_p1;
      logic [ROW_W-1:0] tail_row_F, tail_row_F_p1;

      assign tail_bank_I   = tail_ptr_I[BANK_IDX_W-1:0];
      assign tail_row_I    = tail_ptr_I[IDX_W-1:BANK_IDX_W];
      assign tail_row_I_p1 = tail_row_I + ROW_W'(1);

      assign tail_bank_F   = tail_ptr_F[BANK_IDX_W-1:0];
      assign tail_row_F    = tail_ptr_F[IDX_W-1:BANK_IDX_W];
      assign tail_row_F_p1 = tail_row_F + ROW_W'(1);

      always_comb begin : calc_w_multi
        for (int b = 0; b < BANK_SIZE; b++) begin
          logic [BANK_IDX_W-1:0] lane_I, lane_F;
          lane_I = BANK_IDX_W'(b) - tail_bank_I;
          lane_F = BANK_IDX_W'(b) - tail_bank_F;

          w_en_I[b] = do_return && (CNT_W'(lane_I) < return_count_I_add);
          w_data_I[b] = ret_I_compact[lane_I];
          w_addr_I[b] = (BANK_IDX_W'(b) < tail_bank_I) ? tail_row_I_p1 : tail_row_I;

          w_en_F[b] = do_return && (CNT_W'(lane_F) < return_count_F_add);
          w_data_F[b] = ret_F_compact[lane_F];
          w_addr_F[b] = (BANK_IDX_W'(b) < tail_bank_F) ? tail_row_F_p1 : tail_row_F;
        end
      end

      logic [BANK_IDX_W-1:0] head_bank_I, head_bank_F;
      logic [ROW_W-1:0] head_row_I, head_row_I_p1;
      logic [ROW_W-1:0] head_row_F, head_row_F_p1;

      assign head_bank_I   = head_ptr_I[BANK_IDX_W-1:0];
      assign head_row_I    = head_ptr_I[IDX_W-1:BANK_IDX_W];
      assign head_row_I_p1 = head_row_I + ROW_W'(1);

      assign head_bank_F   = head_ptr_F[BANK_IDX_W-1:0];
      assign head_row_F    = head_ptr_F[IDX_W-1:BANK_IDX_W];
      assign head_row_F_p1 = head_row_F + ROW_W'(1);

      always_comb begin : calc_r_addr_multi
        for (int b = 0; b < BANK_SIZE; b++) begin
          r_addr_I[b] = (BANK_IDX_W'(b) < head_bank_I) ? head_row_I_p1 : head_row_I;
          r_addr_F[b] = (BANK_IDX_W'(b) < head_bank_F) ? head_row_F_p1 : head_row_F;
        end
      end

      always_comb begin : assign_resp_multi
        for (int i = 0; i < DISPATCH_W; i++) begin
          logic [IDX_W-1:0] slot_I, slot_F;
          logic [BANK_IDX_W-1:0] rbank_I, rbank_F;
          slot_I = head_ptr_I[IDX_W-1:0] + IDX_W'(alloc_offset_I[i]);
          slot_F = head_ptr_F[IDX_W-1:0] + IDX_W'(alloc_offset_F[i]);
          rbank_I = slot_I[BANK_IDX_W-1:0];
          rbank_F = slot_F[BANK_IDX_W-1:0];

          resp_alloc[i] = PREG_NONE;
          resp_valid[i] = 1'b0;
          if (ready) begin
            if (req_alloc[i] == ooo_types::PREG_TYPE_INT) begin
              resp_alloc[i] = '{
                  typ: ooo_types::PREG_TYPE_INT,
                  idx:
                  (
                  EXTIDX_W'(slot_I) >= return_count_I
                  ) ?
                  ooo_types::preg_idx_t'(slot_I)
                  :
                  r_data_I[rbank_I]
              };
              resp_valid[i] = 1'b1;
            end else if (req_alloc[i] == ooo_types::PREG_TYPE_FLOAT) begin
              resp_alloc[i] = '{
                  typ: ooo_types::PREG_TYPE_FLOAT,
                  idx:
                  (
                  EXTIDX_W'(slot_F) >= return_count_F
                  ) ?
                  ooo_types::preg_idx_t'(slot_F)
                  :
                  r_data_F[rbank_F]
              };
              resp_valid[i] = 1'b1;
            end
          end
        end
      end
    end
  endgenerate

  always_ff @(posedge clk) begin : update_state
    if (rst) begin
      head_ptr_I     <= '0;
      tail_ptr_I     <= EXTIDX_W'(NUM_PREG);
      head_ptr_com_I <= '0;
      return_count_I <= '0;

      head_ptr_F     <= '0;
      tail_ptr_F     <= EXTIDX_W'(NUM_PREG);
      head_ptr_com_F <= '0;
      return_count_F <= '0;

      for (int t = 0; t < MAX_BR; t++) begin
        head_ptr_ss_I[t] <= '0;
        head_ptr_ss_F[t] <= '0;
      end
    end else if (excp) begin
      head_ptr_I <= head_ptr_com_I;
      head_ptr_F <= head_ptr_com_F;
      for (int t = 0; t < MAX_BR; t++) begin
        head_ptr_ss_I[t] <= head_ptr_com_I;
        head_ptr_ss_F[t] <= head_ptr_com_F;
      end
    end else begin
      logic [EXTIDX_W:0] next_ret_cnt_I;
      logic [EXTIDX_W:0] next_ret_cnt_F;

      next_ret_cnt_I = {1'b0, return_count_I} + (EXTIDX_W + 1)'(return_count_I_add);
      next_ret_cnt_F = {1'b0, return_count_F} + (EXTIDX_W + 1)'(return_count_F_add);

      return_count_I <= (next_ret_cnt_I >= (EXTIDX_W + 1)'(NUM_PREG))
                      ? EXTIDX_W'(NUM_PREG) : next_ret_cnt_I[EXTIDX_W-1:0];
      return_count_F <= (next_ret_cnt_F >= (EXTIDX_W + 1)'(NUM_PREG))
                      ? EXTIDX_W'(NUM_PREG) : next_ret_cnt_F[EXTIDX_W-1:0];

      tail_ptr_I <= tail_ptr_I + EXTIDX_W'(return_count_I_add);
      tail_ptr_F <= tail_ptr_F + EXTIDX_W'(return_count_F_add);
      head_ptr_com_I <= head_ptr_com_I + EXTIDX_W'(com_payout_count_I);
      head_ptr_com_F <= head_ptr_com_F + EXTIDX_W'(com_payout_count_F);

      if (mispredict) begin
        head_ptr_I <= head_ptr_ss_I[brtag];
        head_ptr_F <= head_ptr_ss_F[brtag];
      end else if (do_alloc) begin
        head_ptr_I <= head_ptr_I + EXTIDX_W'(alloc_count_I);
        head_ptr_F <= head_ptr_F + EXTIDX_W'(alloc_count_F);
        for (int i = 0; i < DISPATCH_W; i++) begin
          if (snapshot[i]) begin
            head_ptr_ss_I[ss_brtag[i]] <= head_ptr_I + EXTIDX_W'(alloc_count_I_after[i]);
            head_ptr_ss_F[ss_brtag[i]] <= head_ptr_F + EXTIDX_W'(alloc_count_F_after[i]);
          end
        end
      end
    end
  end

endmodule

`default_nettype wire
