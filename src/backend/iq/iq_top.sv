`timescale 1ns / 1ps
`default_nettype none

module iq_top
  import types::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import iq_types::*;
#(
  parameter int SIZE_I = DEFAULT_IQ_SIZE_I,
  parameter int SIZE_F = DEFAULT_IQ_SIZE_F,
  parameter int SIZE_MEM = DEFAULT_IQ_SIZE_MEM,
  parameter int DISPATCH_W_I = 1,
  parameter int DISPATCH_W_F = 1,
  parameter int DISPATCH_W_MEM = 1
) (
  input wire logic clk,
  input wire logic rst,
  input wire logic flush, // loadの順序違反でflush

  // dispatch
  input wire logic disp_valid_i[DISPATCH_W_I],
  input wire disp_uop_t disp_uop_i[DISPATCH_W_I],
  output logic disp_full_i_ff,

  input wire logic disp_valid_f[DISPATCH_W_F],
  input wire disp_uop_t disp_uop_f[DISPATCH_W_F],
  output logic disp_full_f_ff,

  input wire logic disp_valid_mem[DISPATCH_W_MEM],
  input wire disp_uop_t disp_uop_mem[DISPATCH_W_MEM],
  output logic disp_full_mem_ff,

  // slow wakeup
  input wire wakeup_t slow_wakeup_mem[DC_PORT_W],

  // ex_topのFFから
  input wire br_update_t br_update_ff,

  // to RR
  output iq_rr_t rr_i_ff[2],
  output i_payload_t rr_payload_i_ff[2],

  output iq_rr_t rr_f_ff[1],
  output f_payload_t rr_payload_f_ff[1],

  output iq_rr_t rr_mem_ff[2],
  output mem_payload_t rr_payload_mem_ff[2],
  output logic [1:0] rr_issue_part_mem_ff[2]
);

  // MEMはissue時にwakeupを出さない(slow_wakeupで来る)
  wakeup_t iq_i_wakeup[2];
  wakeup_t iq_f_wakeup[1];

  // Iはintにしかならないのでそのまま入れる。Fはintかfloatかなし
  localparam int WAKEUP_W_INT   = 3 + DC_PORT_W;
  localparam int WAKEUP_W_FLOAT = 1 + DC_PORT_W;
  wakeup_t wakeup_int[WAKEUP_W_INT];
  wakeup_t wakeup_float[WAKEUP_W_FLOAT];

  logic disp_rs1_ready_i[DISPATCH_W_I];
  logic disp_rs2_ready_i[DISPATCH_W_I];
  logic disp_rs1_ready_f[DISPATCH_W_F];
  logic disp_rs2_ready_f[DISPATCH_W_F];
  logic disp_rs1_ready_mem[DISPATCH_W_MEM];
  logic disp_rs2_ready_mem[DISPATCH_W_MEM];

  logic preg_ready_int[PREG_NUM_INT];
  logic preg_ready_float[PREG_NUM_FLOAT];

  logic n_preg_ready_int[PREG_NUM_INT];
  logic n_preg_ready_float[PREG_NUM_FLOAT];

  iq_i #(
    .SIZE(SIZE_I),
    .DISP_W(DISPATCH_W_I),
    .WAKEUP_W_INT(WAKEUP_W_INT),
    .WAKEUP_W_FLOAT(WAKEUP_W_FLOAT)
  ) u_iq_i (
    .clk  (clk),
    .rst  (rst),
    .flush(flush),

    // dispatch
    .disp_valid(disp_valid_i),
    .disp_uop(disp_uop_i),
    .disp_rs1_ready(disp_rs1_ready_i),
    .disp_rs2_ready(disp_rs2_ready_i),
    .disp_full_ff(disp_full_i_ff),

    // wakeup bus
    .coming_wakeup_int(wakeup_int),
    .coming_wakeup_float(wakeup_float),
    .sending_wakeup(iq_i_wakeup),

    // ex_topのFFから
    .br_update_ff(br_update_ff),

    // to RR
    .rr_ff(rr_i_ff),
    .rr_payload_ff(rr_payload_i_ff)
  );

  iq_f #(
    .SIZE(SIZE_F),
    .DISP_W(DISPATCH_W_F),
    .WAKEUP_W_INT(WAKEUP_W_INT),
    .WAKEUP_W_FLOAT(WAKEUP_W_FLOAT)
  ) u_iq_f (
    .clk  (clk),
    .rst  (rst),
    .flush(flush),

    // dispatch
    .disp_valid(disp_valid_f),
    .disp_uop(disp_uop_f),
    .disp_rs1_ready(disp_rs1_ready_f),
    .disp_rs2_ready(disp_rs2_ready_f),
    .disp_full_ff(disp_full_f_ff),

    // wakeup bus
    .coming_wakeup_int(wakeup_int),
    .coming_wakeup_float(wakeup_float),
    .sending_wakeup(iq_f_wakeup),

    // ex_topのFFから
    .br_update_ff(br_update_ff),

    // to RR
    .rr_ff(rr_f_ff),
    .rr_payload_ff(rr_payload_f_ff)
  );

  iq_mem #(
    .SIZE(SIZE_MEM),
    .DISP_W(DISPATCH_W_MEM),
    .WAKEUP_W_INT(WAKEUP_W_INT),
    .WAKEUP_W_FLOAT(WAKEUP_W_FLOAT)
  ) u_iq_mem (
    .clk  (clk),
    .rst  (rst),
    .flush(flush),

    // dispatch
    .disp_valid(disp_valid_mem),
    .disp_uop(disp_uop_mem),
    .disp_rs1_ready(disp_rs1_ready_mem),
    .disp_rs2_ready(disp_rs2_ready_mem),
    .disp_full_ff(disp_full_mem_ff),

    // wakeup bus
    .coming_wakeup_int  (wakeup_int),
    .coming_wakeup_float(wakeup_float),

    // ex_topのFFから
    .br_update_ff(br_update_ff),

    // to RR
    .rr_ff(rr_mem_ff),
    .rr_payload_ff(rr_payload_mem_ff),
    .rr_issue_part_ff(rr_issue_part_mem_ff)
  );

  function automatic wakeup_t type_check(input wakeup_t w, input preg_type_t typ);
    type_check = w;
    type_check.valid = w.valid && w.preg.typ == typ;
  endfunction

  always_comb begin
    wakeup_int[0]   = iq_i_wakeup[0];
    wakeup_int[1]   = iq_i_wakeup[1];
    wakeup_int[2]   = type_check(iq_f_wakeup[0], PREG_TYPE_INT);  // ftoi

    wakeup_float[0] = type_check(iq_f_wakeup[0], PREG_TYPE_FLOAT);

    for (int p = 0; p < DC_PORT_W; p++) begin
      wakeup_int[3+p]   = type_check(slow_wakeup_mem[p], PREG_TYPE_INT);
      wakeup_float[1+p] = type_check(slow_wakeup_mem[p], PREG_TYPE_FLOAT);
    end
  end

  function automatic logic get_preg_ready(input preg_t preg, input logic ready_int[PREG_NUM_INT],
                                          input logic ready_float[PREG_NUM_FLOAT]);
    if (preg.typ == PREG_TYPE_INT) return ready_int[preg.idx];
    else if (preg.typ == PREG_TYPE_FLOAT) return ready_float[preg.idx];
    else return 1'b1;
  endfunction

  // 同じサイクルにdispatchされるrdをまとめておく(無効ならNONE)
  localparam int DISPATCH_W_ALL = DISPATCH_W_I + DISPATCH_W_F + DISPATCH_W_MEM;
  localparam preg_t PREG_NONE = '{typ: PREG_TYPE_NONE, idx: '0};
  preg_t dispatched_rd[DISPATCH_W_ALL];
  always_comb begin
    for (int i = 0; i < DISPATCH_W_I; i++) begin
      dispatched_rd[i] = disp_valid_i[i] ? disp_uop_i[i].rd : PREG_NONE;
    end
    for (int i = 0; i < DISPATCH_W_F; i++) begin
      dispatched_rd[DISPATCH_W_I+i] = disp_valid_f[i] ? disp_uop_f[i].rd : PREG_NONE;
    end
    for (int i = 0; i < DISPATCH_W_MEM; i++) begin
      dispatched_rd[DISPATCH_W_I+DISPATCH_W_F+i] = disp_valid_mem[i] ? disp_uop_mem[i].rd : PREG_NONE;
    end
  end

  // 同じサイクルにdispatchされたrdとrsの依存を検知
  function automatic logic block_dispatched_rd(input preg_t p, input preg_t rd[DISPATCH_W_ALL]);
    logic found = 1'b0;
    for (int i = 0; i < DISPATCH_W_ALL; i++) begin
      if (rd[i] == p) found |= 1'b1;
    end
    return p.typ != PREG_TYPE_NONE && found;
  endfunction

  always_comb begin
    for (int i = 0; i < DISPATCH_W_I; i++) begin
      disp_rs1_ready_i[i] = get_preg_ready(disp_uop_i[i].rs1, preg_ready_int, preg_ready_float);
      if (block_dispatched_rd(disp_uop_i[i].rs1, dispatched_rd)) disp_rs1_ready_i[i] = 1'b0;
      disp_rs2_ready_i[i] = get_preg_ready(disp_uop_i[i].rs2, preg_ready_int, preg_ready_float);
      if (block_dispatched_rd(disp_uop_i[i].rs2, dispatched_rd)) disp_rs2_ready_i[i] = 1'b0;
    end
    for (int i = 0; i < DISPATCH_W_F; i++) begin
      disp_rs1_ready_f[i] = get_preg_ready(disp_uop_f[i].rs1, preg_ready_int, preg_ready_float);
      if (block_dispatched_rd(disp_uop_f[i].rs1, dispatched_rd)) disp_rs1_ready_f[i] = 1'b0;
      disp_rs2_ready_f[i] = get_preg_ready(disp_uop_f[i].rs2, preg_ready_int, preg_ready_float);
      if (block_dispatched_rd(disp_uop_f[i].rs2, dispatched_rd)) disp_rs2_ready_f[i] = 1'b0;
    end
    for (int i = 0; i < DISPATCH_W_MEM; i++) begin
      disp_rs1_ready_mem[i] = get_preg_ready(disp_uop_mem[i].rs1, preg_ready_int, preg_ready_float);
      if (block_dispatched_rd(disp_uop_mem[i].rs1, dispatched_rd)) disp_rs1_ready_mem[i] = 1'b0;
      disp_rs2_ready_mem[i] = get_preg_ready(disp_uop_mem[i].rs2, preg_ready_int, preg_ready_float);
      if (block_dispatched_rd(disp_uop_mem[i].rs2, dispatched_rd)) disp_rs2_ready_mem[i] = 1'b0;
    end
  end

  always_comb begin
    // I PREG
    for (int i = 0; i < PREG_NUM_INT; i++) begin
      n_preg_ready_int[i] = preg_ready_int[i];
      for (int j = 0; j < WAKEUP_W_INT; j++) begin
        if (wakeup_int[j].valid && wakeup_int[j].preg.idx == preg_idx_t'(i)) n_preg_ready_int[i] = 1'b1;
      end
      // dispatchのrdを結果待ちでマーク
      for (int j = 0; j < DISPATCH_W_I; j++) begin
        if (disp_valid_i[j] && disp_uop_i[j].rd.typ == PREG_TYPE_INT && disp_uop_i[j].rd.idx == preg_idx_t'(i))
          n_preg_ready_int[i] = 1'b0;
      end
      for (int j = 0; j < DISPATCH_W_F; j++) begin
        if (disp_valid_f[j] && disp_uop_f[j].rd.typ == PREG_TYPE_INT && disp_uop_f[j].rd.idx == preg_idx_t'(i))
          n_preg_ready_int[i] = 1'b0;
      end
      for (int j = 0; j < DISPATCH_W_MEM; j++) begin
        if (disp_valid_mem[j] && disp_uop_mem[j].rd.typ == PREG_TYPE_INT && disp_uop_mem[j].rd.idx == preg_idx_t'(i))
          n_preg_ready_int[i] = 1'b0;
      end
    end
    // F PREG
    for (int i = 0; i < PREG_NUM_FLOAT; i++) begin
      n_preg_ready_float[i] = preg_ready_float[i];
      for (int j = 0; j < WAKEUP_W_FLOAT; j++) begin
        if (wakeup_float[j].valid && wakeup_float[j].preg.idx == preg_idx_t'(i)) n_preg_ready_float[i] = 1'b1;
      end
      for (int j = 0; j < DISPATCH_W_I; j++) begin
        if (disp_valid_i[j] && disp_uop_i[j].rd.typ == PREG_TYPE_FLOAT && disp_uop_i[j].rd.idx == preg_idx_t'(i))
          n_preg_ready_float[i] = 1'b0;
      end
      for (int j = 0; j < DISPATCH_W_F; j++) begin
        if (disp_valid_f[j] && disp_uop_f[j].rd.typ == PREG_TYPE_FLOAT && disp_uop_f[j].rd.idx == preg_idx_t'(i))
          n_preg_ready_float[i] = 1'b0;
      end
      for (int j = 0; j < DISPATCH_W_MEM; j++) begin
        if (disp_valid_mem[j] && disp_uop_mem[j].rd.typ == PREG_TYPE_FLOAT && disp_uop_mem[j].rd.idx == preg_idx_t'(i))
          n_preg_ready_float[i] = 1'b0;
      end
    end
  end

  always_ff @(posedge clk) begin
    for (int i = 0; i < PREG_NUM_INT; i++) begin
      if (rst || flush) begin
        preg_ready_int[i] <= 1'b1;
      end else begin
        preg_ready_int[i] <= n_preg_ready_int[i];
      end
    end
    for (int i = 0; i < PREG_NUM_FLOAT; i++) begin
      if (rst || flush) begin
        preg_ready_float[i] <= 1'b1;
      end else begin
        preg_ready_float[i] <= n_preg_ready_float[i];
      end
    end
  end

endmodule

`default_nettype wire
