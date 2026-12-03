`timescale 1ns / 1ps
`default_nettype none

module rf_top
  import types::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import iq_types::*;
  import rr_types::*;
  import ex_types::*;
  import rob_types::*;
(
  input wire logic clk,
  input wire logic rst,
  input wire logic flush, // loadの順序違反でflush

  // from IQ
  input wire iq_rr_t rr_i_ff[1],
  input wire i_payload_t rr_payload_i_ff[1],

  input wire iq_rr_t rr_mem_ff[1],
  input wire mem_payload_t rr_payload_mem_ff[1],
  input wire logic [1:0] rr_issue_part_mem_ff[1],

  input wire iq_rr_t rr_f_ff[3],
  input wire f_payload_t rr_payload_f_ff[3],

  // to EX
  output rr_ex_i_t   rr_ex_i  [1],
  output rr_ex_mem_t rr_ex_mem[1],
  output rr_ex_f_t   rr_ex_f  [3],

  // WB input
  input wire ex_wb_t wb_i_int[1],
  input wire ex_wb_t wb_mem[1],
  input wire ex_wb_t wb_f_float[3],
  input wire ex_wb_t wb_f_int,

  // to ROB
  output complete_t complete_idx[COMPLETE_EU_W],

  // ex_topのFFから
  input wire br_update_t br_update_ff
);

  localparam int ENTRY_WIDTH_INT = 32;
  localparam int R_INT = 5;
  localparam int W_INT = 3;

  localparam int ENTRY_WIDTH_FLOAT = 32;
  localparam int R_FLOAT = 7;
  localparam int W_FLOAT = 4;

  // 書き込みをint/floatに分ける
  ex_wb_t wb_int  [  W_INT];
  ex_wb_t wb_float[W_FLOAT];

  function automatic ex_wb_t type_check(input ex_wb_t w, input preg_type_t typ);
    type_check = w;
    type_check.valid = w.valid && w.rd.typ == typ;
  endfunction

  always_comb begin
    wb_int[0]   = type_check(wb_i_int[0], PREG_TYPE_INT);
    wb_int[1]   = type_check(wb_mem[0], PREG_TYPE_INT);
    wb_int[2]   = type_check(wb_f_int, PREG_TYPE_INT);

    wb_float[0] = type_check(wb_mem[0], PREG_TYPE_FLOAT);
    wb_float[1] = type_check(wb_f_float[0], PREG_TYPE_FLOAT);
    wb_float[2] = type_check(wb_f_float[1], PREG_TYPE_FLOAT);
    wb_float[3] = type_check(wb_f_float[2], PREG_TYPE_FLOAT);
  end

  word_t r_data_int[R_INT];
  // INT
  multi_port_ram #(
    .SIZE(PREG_NUM_INT),
    .ENTRY_WIDTH(ENTRY_WIDTH_INT),
    .R(R_INT),
    .W(W_INT)
  ) u_rf_int (
    .clk(clk),
    .w_en('{wb_int[0].valid, wb_int[1].valid, wb_int[2].valid}),
    .w_addr('{wb_int[0].rd.idx, wb_int[1].rd.idx, wb_int[2].rd.idx}),
    .w_data('{wb_int[0].value, wb_int[1].value, wb_int[2].value}),
    .r_addr('{rr_i_ff[0].rs1.idx, rr_i_ff[0].rs2.idx, rr_mem_ff[0].rs1.idx, rr_mem_ff[0].rs2.idx, rr_f_ff[1].rs1.idx}),
    .r_data(r_data_int)
  );

  word_t r_data_float[R_FLOAT];
  // FLOAT
  multi_port_ram #(
    .SIZE(PREG_NUM_FLOAT),
    .ENTRY_WIDTH(ENTRY_WIDTH_FLOAT),
    .R(R_FLOAT),
    .W(W_FLOAT)
  ) u_rf_float (
    .clk(clk),
    .w_en('{wb_float[0].valid, wb_float[1].valid, wb_float[2].valid, wb_float[3].valid}),
    .w_addr('{wb_float[0].rd.idx, wb_float[1].rd.idx, wb_float[2].rd.idx, wb_float[3].rd.idx}),
    .w_data('{wb_float[0].value, wb_float[1].value, wb_float[2].value, wb_float[3].value}),
    .r_addr(
    '{
      rr_mem_ff[0].rs2.idx,
      rr_f_ff[0].rs1.idx,
      rr_f_ff[0].rs2.idx,
      rr_f_ff[1].rs1.idx,
      rr_f_ff[1].rs2.idx,
      rr_f_ff[2].rs1.idx,
      rr_f_ff[2].rs2.idx
    }
    ),
    .r_data(r_data_float)
  );

  // WBからのバイパス
  function automatic word_t apply_bypass_int(preg_idx_t idx, word_t val);
    for (int i = 0; i < W_INT; i++) begin
      if (wb_int[i].valid && wb_int[i].rd.idx == idx) begin
        return wb_int[i].value;
      end
    end
    return val;
  endfunction

  function automatic word_t apply_bypass_float(preg_idx_t idx, word_t val);
    for (int i = 0; i < W_FLOAT; i++) begin
      if (wb_float[i].valid && wb_float[i].rd.idx == idx) begin
        return wb_float[i].value;
      end
    end
    return val;
  endfunction

  function automatic word_t get_val_int(preg_t preg, word_t val);
    return preg.typ == PREG_TYPE_NONE ? '0 : apply_bypass_int(preg.idx, val);
  endfunction

  function automatic word_t get_val_float(preg_t preg, word_t val);
    return preg.typ == PREG_TYPE_NONE ? '0 : apply_bypass_float(preg.idx, val);
  endfunction

  function automatic word_t get_val_int_or_float(preg_t preg, word_t val_int, word_t val_float);
    case (preg.typ)
      PREG_TYPE_INT: return apply_bypass_int(preg.idx, val_int);
      PREG_TYPE_FLOAT: return apply_bypass_float(preg.idx, val_float);
      default: return '0;  // PREG_TYPE_NONE
    endcase
  endfunction

  always_comb begin
    // I
    rr_ex_i[0].common.valid = !flush & rr_i_ff[0].valid & !br_kill_check(rr_i_ff[0].brmask, br_update_ff);
    rr_ex_i[0].common.rd = rr_i_ff[0].rd;
    rr_ex_i[0].common.rs1 = rr_i_ff[0].rs1;
    rr_ex_i[0].common.rs2 = rr_i_ff[0].rs2;
    rr_ex_i[0].common.rs1_val = get_val_int(rr_i_ff[0].rs1, r_data_int[0]);
    rr_ex_i[0].common.rs2_val = get_val_int(rr_i_ff[0].rs2, r_data_int[1]);
    rr_ex_i[0].common.dest_fu = rr_i_ff[0].dest_fu;
    rr_ex_i[0].common.brmask = apply_br_resolve(rr_i_ff[0].brmask, br_update_ff);
    rr_ex_i[0].payload = rr_payload_i_ff[0];

    // MEM
    rr_ex_mem[0].common.valid = !flush & rr_mem_ff[0].valid & !br_kill_check(rr_mem_ff[0].brmask, br_update_ff);
    rr_ex_mem[0].common.rd = rr_mem_ff[0].rd;
    rr_ex_mem[0].common.rs1 = rr_mem_ff[0].rs1;
    rr_ex_mem[0].common.rs2 = rr_mem_ff[0].rs2;
    rr_ex_mem[0].common.rs1_val = get_val_int(rr_mem_ff[0].rs1, r_data_int[2]);
    rr_ex_mem[0].common.rs2_val = get_val_int_or_float(rr_mem_ff[0].rs2, r_data_int[3], r_data_float[0]);
    rr_ex_mem[0].common.dest_fu = rr_mem_ff[0].dest_fu;
    rr_ex_mem[0].common.brmask = apply_br_resolve(rr_mem_ff[0].brmask, br_update_ff);
    rr_ex_mem[0].payload = rr_payload_mem_ff[0];
    rr_ex_mem[0].issue_part = rr_issue_part_mem_ff[0];

    // F1
    rr_ex_f[0].common.valid = !flush & rr_f_ff[0].valid & !br_kill_check(rr_f_ff[0].brmask, br_update_ff);
    rr_ex_f[0].common.rd = rr_f_ff[0].rd;
    rr_ex_f[0].common.rs1 = rr_f_ff[0].rs1;
    rr_ex_f[0].common.rs2 = rr_f_ff[0].rs2;
    rr_ex_f[0].common.rs1_val = get_val_float(rr_f_ff[0].rs1, r_data_float[1]);
    rr_ex_f[0].common.rs2_val = get_val_float(rr_f_ff[0].rs2, r_data_float[2]);
    rr_ex_f[0].common.dest_fu = rr_f_ff[0].dest_fu;
    rr_ex_f[0].common.brmask = apply_br_resolve(rr_f_ff[0].brmask, br_update_ff);
    rr_ex_f[0].payload = rr_payload_f_ff[0];

    // F2
    rr_ex_f[1].common.valid = !flush & rr_f_ff[1].valid & !br_kill_check(rr_f_ff[1].brmask, br_update_ff);
    rr_ex_f[1].common.rd = rr_f_ff[1].rd;
    rr_ex_f[1].common.rs1 = rr_f_ff[1].rs1;
    rr_ex_f[1].common.rs2 = rr_f_ff[1].rs2;
    rr_ex_f[1].common.rs1_val = get_val_int_or_float(rr_f_ff[1].rs1, r_data_int[4], r_data_float[3]);
    rr_ex_f[1].common.rs2_val = get_val_float(rr_f_ff[1].rs2, r_data_float[4]);
    rr_ex_f[1].common.dest_fu = rr_f_ff[1].dest_fu;
    rr_ex_f[1].common.brmask = apply_br_resolve(rr_f_ff[1].brmask, br_update_ff);
    rr_ex_f[1].payload = rr_payload_f_ff[1];

    // F3
    rr_ex_f[2].common.valid = !flush & rr_f_ff[2].valid & !br_kill_check(rr_f_ff[2].brmask, br_update_ff);
    rr_ex_f[2].common.rd = rr_f_ff[2].rd;
    rr_ex_f[2].common.rs1 = rr_f_ff[2].rs1;
    rr_ex_f[2].common.rs2 = rr_f_ff[2].rs2;
    rr_ex_f[2].common.rs1_val = get_val_float(rr_f_ff[2].rs1, r_data_float[5]);
    rr_ex_f[2].common.rs2_val = get_val_float(rr_f_ff[2].rs2, r_data_float[6]);
    rr_ex_f[2].common.dest_fu = rr_f_ff[2].dest_fu;
    rr_ex_f[2].common.brmask = apply_br_resolve(rr_f_ff[2].brmask, br_update_ff);
    rr_ex_f[2].payload = rr_payload_f_ff[2];
  end

  always_comb begin
    // EXで分岐ミスkillできていれば復帰より前に書き込まれてok
    complete_idx[0].valid   = wb_i_int[0].valid;
    complete_idx[0].rob_idx = wb_i_int[0].rob_idx;
    complete_idx[1].valid   = wb_mem[0].valid;  // loadはここ
    complete_idx[1].rob_idx = wb_mem[0].rob_idx;
    complete_idx[2].valid   = wb_f_float[0].valid | wb_f_int.valid;
    complete_idx[2].rob_idx = wb_f_float[0].rob_idx;
    complete_idx[3].valid   = wb_f_float[1].valid;
    complete_idx[3].rob_idx = wb_f_float[1].rob_idx;
    complete_idx[4].valid   = wb_f_float[2].valid;
    complete_idx[4].rob_idx = wb_f_float[2].rob_idx;
  end

endmodule

`default_nettype wire
