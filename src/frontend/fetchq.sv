`timescale 1ns / 1ps
`default_nettype none

module fetchq #(
    parameter int IDX_WIDTH = frontend_pkg::DEFAULT_FETCHQ_IDX_WIDTH,
    parameter int DISPATCH_W = ooo_types::DISPATCH_W
) (
    input wire logic clk,
    input wire logic rst,

    input wire frontend_pkg::fetch_packet_t din,
    input wire logic push,

    input wire ooo_types::brmask_t resolve_mask,

    output frontend_pkg::fetchq_entry_t dout [DISPATCH_W],
    input wire logic pop,

    output logic ready,
    output logic [DISPATCH_W-1:0] valid
);

  localparam int FETCH_W = frontend_pkg::FETCH_W;
  localparam int FETCH_IDX_W = (FETCH_W > 1) ? $clog2(FETCH_W) : 1;
  localparam int NENTRY = 2 ** IDX_WIDTH;
  localparam int PTR_W = IDX_WIDTH + 1;

  localparam int MAX_W = (FETCH_W > DISPATCH_W) ? FETCH_W : DISPATCH_W;
  localparam int BANK_IDX_W = (MAX_W > 1) ? $clog2(MAX_W) : 1;
  localparam int BANK_SIZE = (MAX_W > 1) ? 2 ** BANK_IDX_W : 1;

  localparam int LUTRAM_SIZE = NENTRY / BANK_SIZE;
  localparam int ROW_W = (LUTRAM_SIZE > 1) ? $clog2(LUTRAM_SIZE) : 1;

  typedef struct packed {
    isa::instr_t         instr;
    types::pc_t          pc;
    types::pc_t          predict_pc;
    ooo_types::ftq_idx_t ftq_idx;
    ooo_types::br_tag_t  brtag;
  } payload_t;

  logic data_w_en [BANK_SIZE];
  logic [ROW_W-1:0] data_w_addr [BANK_SIZE];
  payload_t data_w_data [BANK_SIZE];
  logic [ROW_W-1:0] data_r_addr [BANK_SIZE];
  payload_t data_r_data [BANK_SIZE];

  generate
    for (genvar i = 0; i < BANK_SIZE; i++) begin : gen_bank
      lutram_1r1w #(
        .SIZE(LUTRAM_SIZE),
        .ENTRY_WIDTH($bits(payload_t))
      ) u_lutram_1r1w (
        .clk(clk),
        .w_en(data_w_en[i]),
        .w_addr(data_w_addr[i]),
        .w_data(data_w_data[i]),
        .r_addr(data_r_addr[i]),
        .r_data(data_r_data[i])
      );
    end
  endgenerate

  ooo_types::brmask_t brmask_data [NENTRY];

  // Compact valid lanes of the incoming fetch packet into contiguous entries.
  frontend_pkg::fetchq_entry_t compacted[FETCH_W];
  logic [PTR_W-1:0] push_cnt;

  always_comb begin : compact_din
    push_cnt = '0;
    for (int i = 0; i < FETCH_W; i++) begin
      compacted[i] = '0;
    end
    for (int i = 0; i < FETCH_W; i++) begin
      if (din.valid[i]) begin
        compacted[push_cnt[FETCH_IDX_W-1:0]].instr      = din.instr[i];
        compacted[push_cnt[FETCH_IDX_W-1:0]].pc         = din.pc_head + types::pc_t'(i);
        compacted[push_cnt[FETCH_IDX_W-1:0]].predict_pc = din.predict_pc[i];
        compacted[push_cnt[FETCH_IDX_W-1:0]].ftq_idx    = din.ftq_idx;
        compacted[push_cnt[FETCH_IDX_W-1:0]].brmask     = din.brmask[i] & ~resolve_mask;
        compacted[push_cnt[FETCH_IDX_W-1:0]].brtag      = din.brtag[i];
        push_cnt = push_cnt + PTR_W'(1);
      end
    end
  end

  logic [PTR_W-1:0] ptr_head, ptr_tail;
  logic [PTR_W-1:0] count, free_slots;

  assign count = ptr_tail - ptr_head;
  assign free_slots = PTR_W'(NENTRY) - count;
  assign ready = (free_slots >= PTR_W'(FETCH_W));

  logic [PTR_W-1:0] pop_cnt;
  assign pop_cnt = (count >= PTR_W'(DISPATCH_W)) ? PTR_W'(DISPATCH_W) : count;

  logic do_push;
  assign do_push = push && ready && (push_cnt != '0);

  logic do_pop;
  assign do_pop = pop && (pop_cnt != '0);

  generate
    if (BANK_SIZE == 1) begin : gen_single_bank
      always_comb begin : calc_w_single
        data_w_en[0]   = do_push && !rst;
        data_w_addr[0] = ptr_tail[IDX_WIDTH-1:0];
        data_w_data[0] = '{
          instr:      compacted[0].instr,
          pc:         compacted[0].pc,
          predict_pc: compacted[0].predict_pc,
          ftq_idx:    compacted[0].ftq_idx,
          brtag:      compacted[0].brtag
        };
      end

      assign data_r_addr[0] = ptr_head[IDX_WIDTH-1:0];

      always_comb begin : calc_dout_single
        logic [IDX_WIDTH-1:0] ridx;
        ridx               = ptr_head[IDX_WIDTH-1:0];
        valid[0]           = (count > PTR_W'(0));
        dout[0].instr      = data_r_data[0].instr;
        dout[0].pc         = data_r_data[0].pc;
        dout[0].predict_pc = data_r_data[0].predict_pc;
        dout[0].ftq_idx    = data_r_data[0].ftq_idx;
        dout[0].brtag      = data_r_data[0].brtag;
        dout[0].brmask     = brmask_data[ridx] & ~resolve_mask;
      end
    end else begin : gen_multi_bank
      logic [BANK_IDX_W-1:0] ptr_tail_bank;
      logic [ROW_W-1:0]      ptr_tail_row;
      logic [ROW_W-1:0]      ptr_tail_row_p1;
      assign ptr_tail_bank   = ptr_tail[BANK_IDX_W-1:0];
      assign ptr_tail_row    = ptr_tail[IDX_WIDTH-1:BANK_IDX_W];
      assign ptr_tail_row_p1 = ptr_tail_row + ROW_W'(1);

      always_comb begin : calc_w_en_addr_data
        for (int i = 0; i < BANK_SIZE; i++) begin
          logic [BANK_IDX_W-1:0] lane;
          logic [FETCH_IDX_W-1:0] cidx;
          lane = BANK_IDX_W'(i) - ptr_tail_bank;
          cidx = (FETCH_W == 1) ? '0 : lane[FETCH_IDX_W-1:0];
          if (do_push && !rst && (PTR_W'(lane) < push_cnt)) begin
            data_w_en[i] = 1'b1;
            data_w_data[i] = '{
              instr:      compacted[cidx].instr,
              pc:         compacted[cidx].pc,
              predict_pc: compacted[cidx].predict_pc,
              ftq_idx:    compacted[cidx].ftq_idx,
              brtag:      compacted[cidx].brtag
            };
          end else begin
            data_w_en[i]   = 1'b0;
            data_w_data[i] = '0;
          end
          data_w_addr[i] = (BANK_IDX_W'(i) < ptr_tail_bank) ? ptr_tail_row_p1 : ptr_tail_row;
        end
      end

      logic [BANK_IDX_W-1:0] ptr_head_bank;
      logic [ROW_W-1:0]      ptr_head_row;
      logic [ROW_W-1:0]      ptr_head_row_p1;
      assign ptr_head_bank   = ptr_head[BANK_IDX_W-1:0];
      assign ptr_head_row    = ptr_head[IDX_WIDTH-1:BANK_IDX_W];
      assign ptr_head_row_p1 = ptr_head_row + ROW_W'(1);

      always_comb begin : calc_r_addr
        for (int i = 0; i < BANK_SIZE; i++) begin
          data_r_addr[i] = (BANK_IDX_W'(i) < ptr_head_bank) ? ptr_head_row_p1 : ptr_head_row;
        end
      end

      always_comb begin : calc_dout
        for (int k = 0; k < DISPATCH_W; k++) begin
          logic [BANK_IDX_W-1:0] rbank;
          logic [IDX_WIDTH-1:0]  ridx;
          rbank              = ptr_head_bank + BANK_IDX_W'(k);
          ridx               = {data_r_addr[rbank], rbank};
          valid[k]           = (count > PTR_W'(k));
          dout[k].instr      = data_r_data[rbank].instr;
          dout[k].pc         = data_r_data[rbank].pc;
          dout[k].predict_pc = data_r_data[rbank].predict_pc;
          dout[k].ftq_idx    = data_r_data[rbank].ftq_idx;
          dout[k].brtag      = data_r_data[rbank].brtag;
          dout[k].brmask     = brmask_data[ridx] & ~resolve_mask;
        end
      end
    end
  endgenerate

  always_ff @(posedge clk) begin
    if (rst) begin
      ptr_head <= '0;
      ptr_tail <= '0;
    end else begin
      for (int j = 0; j < NENTRY; j++) begin
        brmask_data[j] <= brmask_data[j] & ~resolve_mask;
      end
      if (do_push) begin
        for (int k = 0; k < FETCH_W; k++) begin
          if (PTR_W'(k) < push_cnt) begin
            brmask_data[ptr_tail[IDX_WIDTH-1:0] + IDX_WIDTH'(k)] <= compacted[k].brmask;
          end
        end
        ptr_tail <= ptr_tail + push_cnt;
      end
      if (do_pop) begin
        ptr_head <= ptr_head + pop_cnt;
      end
    end
  end

endmodule

`default_nettype wire
