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
  parameter int SIZE_MEM = DEFAULT_IQ_SIZE_MEM,
  parameter int SIZE_F = DEFAULT_IQ_SIZE_F,
  parameter int DISPATCH_W_I = 1,
  parameter int DISPATCH_W_MEM = 1,
  parameter int DISPATCH_W_F = 1
) (
  input wire logic clk,
  input wire logic rst,
  input wire logic flush, // loadの順序違反でflush

  // dispatch
  input wire logic disp_valid_i[DISPATCH_W_I],
  input wire disp_uop_t disp_uop_i[DISPATCH_W_I],
  output logic disp_full_i,

  input wire logic disp_valid_mem[DISPATCH_W_MEM],
  input wire disp_uop_t disp_uop_mem[DISPATCH_W_MEM],
  output logic disp_full_mem,

  input wire logic disp_valid_f[DISPATCH_W_F],
  input wire disp_uop_t disp_uop_f[DISPATCH_W_F],
  output logic disp_full_f,

  // slow wakeup
  input wire wakeup_t slow_wakeup_mem,

  // ex_topのFFから
  input wire br_update_t br_update_ff,

  // to RR
  output iq_rr_t rr_i_ff[1],
  output i_payload_t rr_payload_i_ff[1],

  output iq_rr_t rr_mem_ff[1],
  output mem_payload_t rr_payload_mem_ff[1],
  output logic [1:0] rr_issue_part_mem_ff[1],

  output iq_rr_t rr_f_ff[3],
  output f_payload_t rr_payload_f_ff[3]
);

  // MEMはissue時にwakeupを出さない(slow_wakeupで来る)
  wakeup_t iq_i_wakeup[1];
  wakeup_t iq_f_wakeup[3];  // {F1, F2, F3}

  // Iはintにしかならないのでそのまま入れる。F1はintかfloatかなし、F2とF3はfloatかなし
  localparam int WAKEUP_W_INT   = 3;
  localparam int WAKEUP_W_FLOAT = 4;
  wakeup_t wakeup_int[WAKEUP_W_INT];
  wakeup_t wakeup_float[WAKEUP_W_FLOAT];

  logic disp_rs1_ready_i[DISPATCH_W_I];
  logic disp_rs2_ready_i[DISPATCH_W_I];
  logic disp_rs1_ready_mem[DISPATCH_W_MEM];
  logic disp_rs2_ready_mem[DISPATCH_W_MEM];
  logic disp_rs1_ready_f[DISPATCH_W_F];
  logic disp_rs2_ready_f[DISPATCH_W_F];

  localparam int WAKEUP_DELAY_1 = 1;
  localparam int WAKEUP_DELAY_2 = 2;
  wakeup_t f_2_wakeup_ff[WAKEUP_DELAY_1];
  wakeup_t f_3_wakeup_ff[WAKEUP_DELAY_2];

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
    .disp_full(disp_full_i),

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
    .disp_full(disp_full_mem),

    // wakeup bus
    .coming_wakeup_int(wakeup_int),
    .coming_wakeup_float(wakeup_float),
    .sending_wakeup(),

    // ex_topのFFから
    .br_update_ff(br_update_ff),

    // to RR
    .rr_ff(rr_mem_ff),
    .rr_payload_ff(rr_payload_mem_ff),
    .rr_issue_part_ff(rr_issue_part_mem_ff)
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
    .disp_full(disp_full_f),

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

  function automatic wakeup_t type_check(input wakeup_t w, input preg_type_t typ);
    type_check = w;
    type_check.valid = w.valid && w.preg.typ == typ;
  endfunction

  always_comb begin
    wakeup_int[0]   = iq_i_wakeup[0];
    wakeup_int[1]   = type_check(slow_wakeup_mem, PREG_TYPE_INT);
    wakeup_int[2]   = type_check(iq_f_wakeup[0], PREG_TYPE_INT);

    wakeup_float[0] = type_check(slow_wakeup_mem, PREG_TYPE_FLOAT);
    wakeup_float[1] = type_check(iq_f_wakeup[0], PREG_TYPE_FLOAT);
    wakeup_float[2] = f_2_wakeup_ff[WAKEUP_DELAY_1-1];
    wakeup_float[3] = f_3_wakeup_ff[WAKEUP_DELAY_2-1];
  end

  function automatic logic get_preg_ready(input preg_t preg);
    if (preg.typ == PREG_TYPE_INT) return preg_ready_int[preg.idx];
    else if (preg.typ == PREG_TYPE_FLOAT) return preg_ready_float[preg.idx];
    else return 1'b1;
  endfunction

  // 同じサイクルにdispatchされたrdとrsの依存を検知
  function automatic logic block_dispatched_rd(input preg_t p);
    logic found = 1'b0;
    for (int i = 0; i < DISPATCH_W_I; i++) begin
      if (disp_valid_i[i] && disp_uop_i[i].rd == p) found = 1'b1;
    end
    for (int i = 0; i < DISPATCH_W_MEM; i++) begin
      if (disp_valid_mem[i] && disp_uop_mem[i].rd == p) found = 1'b1;
    end
    for (int i = 0; i < DISPATCH_W_F; i++) begin
      if (disp_valid_f[i] && disp_uop_f[i].rd == p) found = 1'b1;
    end
    return p.typ != PREG_TYPE_NONE && found;
  endfunction

  always_comb begin
    for (int i = 0; i < DISPATCH_W_I; i++) begin
      disp_rs1_ready_i[i] = get_preg_ready(disp_uop_i[i].rs1);
      if (block_dispatched_rd(disp_uop_i[i].rs1)) disp_rs1_ready_i[i] = 1'b0;
      disp_rs2_ready_i[i] = get_preg_ready(disp_uop_i[i].rs2);
      if (block_dispatched_rd(disp_uop_i[i].rs2)) disp_rs2_ready_i[i] = 1'b0;
    end
    for (int i = 0; i < DISPATCH_W_MEM; i++) begin
      disp_rs1_ready_mem[i] = get_preg_ready(disp_uop_mem[i].rs1);
      if (block_dispatched_rd(disp_uop_mem[i].rs1)) disp_rs1_ready_mem[i] = 1'b0;
      disp_rs2_ready_mem[i] = get_preg_ready(disp_uop_mem[i].rs2);
      if (block_dispatched_rd(disp_uop_mem[i].rs2)) disp_rs2_ready_mem[i] = 1'b0;
    end
    for (int i = 0; i < DISPATCH_W_F; i++) begin
      disp_rs1_ready_f[i] = get_preg_ready(disp_uop_f[i].rs1);
      if (block_dispatched_rd(disp_uop_f[i].rs1)) disp_rs1_ready_f[i] = 1'b0;
      disp_rs2_ready_f[i] = get_preg_ready(disp_uop_f[i].rs2);
      if (block_dispatched_rd(disp_uop_f[i].rs2)) disp_rs2_ready_f[i] = 1'b0;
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
      for (int j = 0; j < DISPATCH_W_MEM; j++) begin
        if (disp_valid_mem[j] && disp_uop_mem[j].rd.typ == PREG_TYPE_INT && disp_uop_mem[j].rd.idx == preg_idx_t'(i))
          n_preg_ready_int[i] = 1'b0;
      end
      for (int j = 0; j < DISPATCH_W_F; j++) begin
        if (disp_valid_f[j] && disp_uop_f[j].rd.typ == PREG_TYPE_INT && disp_uop_f[j].rd.idx == preg_idx_t'(i))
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
      for (int j = 0; j < DISPATCH_W_MEM; j++) begin
        if (disp_valid_mem[j] && disp_uop_mem[j].rd.typ == PREG_TYPE_FLOAT && disp_uop_mem[j].rd.idx == preg_idx_t'(i))
          n_preg_ready_float[i] = 1'b0;
      end
      for (int j = 0; j < DISPATCH_W_F; j++) begin
        if (disp_valid_f[j] && disp_uop_f[j].rd.typ == PREG_TYPE_FLOAT && disp_uop_f[j].rd.idx == preg_idx_t'(i))
          n_preg_ready_float[i] = 1'b0;
      end
    end
  end

  always_ff @(posedge clk) begin
    f_2_wakeup_ff[0] <= iq_f_wakeup[1];
    for (int i = 1; i < WAKEUP_DELAY_1; i++) f_2_wakeup_ff[i] <= f_2_wakeup_ff[i-1];
    f_3_wakeup_ff[0] <= iq_f_wakeup[2];
    for (int i = 1; i < WAKEUP_DELAY_2; i++) f_3_wakeup_ff[i] <= f_3_wakeup_ff[i-1];
    if (rst || flush) begin
      for (int i = 0; i < WAKEUP_DELAY_1; i++) f_2_wakeup_ff[i].valid <= 1'b0;
      for (int i = 0; i < WAKEUP_DELAY_2; i++) f_3_wakeup_ff[i].valid <= 1'b0;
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
