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
  input wire logic flush, // loadの順序違反でflush

  // from IQ
  input wire iq_rr_t rr_i_ff[2],
  input wire i_payload_t rr_payload_i_ff[2],

  input wire iq_rr_t rr_f_ff[1],
  input wire f_payload_t rr_payload_f_ff[1],

  input wire iq_rr_t rr_mem_ff[2],
  input wire mem_payload_t rr_payload_mem_ff[2],
  input wire logic [1:0] rr_issue_part_mem_ff[2],

  // to EX
  output rr_ex_i_t   rr_ex_i  [2],
  output rr_ex_f_t   rr_ex_f  [1],
  output rr_ex_mem_t rr_ex_mem[2],

  // WB input
  input wire ex_wb_t wb_i_int[2],
  input wire ex_wb_t wb_f_float,
  input wire ex_wb_t wb_f_int,
  input wire ex_wb_t wb_mem[DC_PORT_W],

  // FSHORTからのバイパス
  input wire ex_wb_t bypass_f_float,

  // to ROB
  output complete_t complete_idx[COMPLETE_EU_W],

  // ex_topのFFから
  input wire br_update_t br_update_ff,

  // from loader
  input wire logic  boot_imem_we,
  input wire addr_t boot_imem_addr,
  input wire word_t boot_imem_wdata
);

  localparam int ENTRY_WIDTH_INT = 32;
  localparam int R_INT = 9;
  localparam int W_INT = 3 + DC_PORT_W;

  localparam int ENTRY_WIDTH_FLOAT = 32;
  localparam int R_FLOAT = 3;
  localparam int W_FLOAT = 1 + DC_PORT_W;
  localparam int BP_FLOAT = W_FLOAT + 1;

  // 書き込みをint/floatに分ける
  ex_wb_t wb_int[W_INT];
  ex_wb_t wb_float[W_FLOAT];
  ex_wb_t bp_float[BP_FLOAT];

  function automatic ex_wb_t type_check(input ex_wb_t w, input preg_type_t typ);
    type_check = w;
    type_check.valid = w.valid && w.rd.typ == typ;
  endfunction

  always_comb begin
    wb_int[0]   = type_check(wb_i_int[0], PREG_TYPE_INT);
    wb_int[1]   = type_check(wb_i_int[1], PREG_TYPE_INT);
    wb_int[2]   = type_check(wb_f_int, PREG_TYPE_INT);

    wb_float[0] = type_check(wb_f_float, PREG_TYPE_FLOAT);

    for (int p = 0; p < DC_PORT_W; p++) begin
      wb_int[3+p]   = type_check(wb_mem[p], PREG_TYPE_INT);
      wb_float[1+p] = type_check(wb_mem[p], PREG_TYPE_FLOAT);
    end

    bp_float[0] = bypass_f_float;
    for (int i = 0; i < W_FLOAT; i++) bp_float[1+i] = wb_float[i];
  end

  // (まとめるだけ)
  logic w_en_int[W_INT];
  preg_idx_t w_addr_int[W_INT];
  word_t w_data_int[W_INT];
  logic w_en_float[W_FLOAT];
  preg_idx_t w_addr_float[W_FLOAT];
  word_t w_data_float[W_FLOAT];
  always_comb begin
    for (int i = 0; i < W_INT; i++) begin
      w_en_int[i]   = wb_int[i].valid;
      w_addr_int[i] = wb_int[i].rd.idx;
      w_data_int[i] = wb_int[i].value;
    end
    for (int i = 0; i < W_FLOAT; i++) begin
      w_en_float[i]   = wb_float[i].valid;
      w_addr_float[i] = wb_float[i].rd.idx;
      w_data_float[i] = wb_float[i].value;
    end
  end

  localparam int HC_SIZE = 64;
  localparam int HC_R_INT = 1;
  localparam int HC_R_FLOAT = 1;

  logic hc_we_int;
  logic hc_we_float;
  word_t hc_int[HC_R_INT];
  word_t hc_float[HC_R_FLOAT];

  assign hc_we_int   = boot_imem_we && boot_imem_addr[31:6] == 26'h0;
  assign hc_we_float = boot_imem_we && boot_imem_addr[31:6] == 26'h1;

  multi_port_ram #(
    .SIZE(HC_SIZE),
    .ENTRY_WIDTH(ENTRY_WIDTH_INT),
    .R(HC_R_INT),
    .W(1)
  ) u_hc_int (
    .clk(clk),
    .w_en('{hc_we_int}),
    .w_addr('{boot_imem_addr[5:0]}),
    .w_data('{boot_imem_wdata}),
    .r_addr('{rr_payload_i_ff[0].hc_idx}),
    .r_data(hc_int)
  );

  multi_port_ram #(
    .SIZE(HC_SIZE),
    .ENTRY_WIDTH(ENTRY_WIDTH_FLOAT),
    .R(HC_R_FLOAT),
    .W(1)
  ) u_hc_float (
    .clk(clk),
    .w_en('{hc_we_float}),
    .w_addr('{boot_imem_addr[5:0]}),
    .w_data('{boot_imem_wdata}),
    .r_addr('{rr_payload_f_ff[0].hc_idx}),
    .r_data(hc_float)
  );

  word_t rf_i[R_INT];
  // INT
  multi_port_ram #(
    .SIZE(PREG_NUM_INT),
    .ENTRY_WIDTH(ENTRY_WIDTH_INT),
    .R(R_INT),
    .W(W_INT)
  ) u_rf_int (
    .clk(clk),
    .w_en(w_en_int),
    .w_addr(w_addr_int),
    .w_data(w_data_int),
    .r_addr(
    '{
      rr_i_ff[0].rs1.idx,
      rr_i_ff[0].rs2.idx,
      rr_i_ff[1].rs1.idx,
      rr_i_ff[1].rs2.idx,
      rr_f_ff[0].rs1.idx,
      rr_mem_ff[0].rs1.idx,
      rr_mem_ff[0].rs2.idx,
      rr_mem_ff[1].rs1.idx,
      rr_mem_ff[1].rs2.idx
    }
    ),
    .r_data(rf_i)
  );

  word_t rf_f[R_FLOAT];
  // FLOAT
  multi_port_ram #(
    .SIZE(PREG_NUM_FLOAT),
    .ENTRY_WIDTH(ENTRY_WIDTH_FLOAT),
    .R(R_FLOAT),
    .W(W_FLOAT)
  ) u_rf_float (
    .clk(clk),
    .w_en(w_en_float),
    .w_addr(w_addr_float),
    .w_data(w_data_float),
    .r_addr('{rr_f_ff[0].rs1.idx, rr_f_ff[0].rs2.idx, rr_mem_ff[1].rs2.idx}),
    .r_data(rf_f)
  );

  // WBからのバイパス
  function automatic word_t apply_bypass_int(preg_idx_t idx, word_t val, ex_wb_t wb[W_INT]);
    for (int i = 0; i < W_INT; i++) begin
      if (wb[i].valid && wb[i].rd.idx == idx) begin
        return wb[i].value;
      end
    end
    return val;
  endfunction

  function automatic word_t apply_bypass_float(preg_idx_t idx, word_t val, ex_wb_t wb[BP_FLOAT]);
    for (int i = 0; i < BP_FLOAT; i++) begin
      if (wb[i].valid && wb[i].rd.idx == idx) begin
        return wb[i].value;
      end
    end
    return val;
  endfunction

  function automatic word_t get_val_int(preg_t preg, word_t val, ex_wb_t wb[W_INT]);
    return preg.typ == PREG_TYPE_NONE ? '0 : apply_bypass_int(preg.idx, val, wb);
  endfunction

  function automatic word_t get_val_float(preg_t preg, word_t val, ex_wb_t wb[BP_FLOAT]);
    return preg.typ == PREG_TYPE_NONE ? '0 : apply_bypass_float(preg.idx, val, wb);
  endfunction

  function automatic word_t get_val_int_or_float(preg_t preg, word_t val_int, word_t val_float, ex_wb_t wb_i[W_INT],
                                                 ex_wb_t wb_f[BP_FLOAT]);
    case (preg.typ)
      PREG_TYPE_INT: return apply_bypass_int(preg.idx, val_int, wb_i);
      PREG_TYPE_FLOAT: return apply_bypass_float(preg.idx, val_float, wb_f);
      default: return '0;  // PREG_TYPE_NONE
    endcase
  endfunction

  always_comb begin
    // I1
    rr_ex_i[0].common.valid = !flush & rr_i_ff[0].valid & !br_kill_check(rr_i_ff[0].brmask, br_update_ff);
    rr_ex_i[0].common.rd = rr_i_ff[0].rd;
    rr_ex_i[0].common.rs1 = rr_i_ff[0].rs1;
    rr_ex_i[0].common.rs2 = rr_i_ff[0].rs2;
    rr_ex_i[0].common.rs1_val = get_val_int(rr_i_ff[0].rs1, rf_i[0], wb_int);
    rr_ex_i[0].common.rs2_val = rr_payload_i_ff[0].hc_sel == HC_RS2 ? hc_int[0] :
      get_val_int(rr_i_ff[0].rs2, rf_i[1], wb_int);
    rr_ex_i[0].common.dest_fu = rr_i_ff[0].dest_fu;
    rr_ex_i[0].common.brmask = apply_br_resolve(rr_i_ff[0].brmask, br_update_ff);
    rr_ex_i[0].payload = rr_payload_i_ff[0];

    // I2
    rr_ex_i[1].common.valid = !flush & rr_i_ff[1].valid & !br_kill_check(rr_i_ff[1].brmask, br_update_ff);
    rr_ex_i[1].common.rd = rr_i_ff[1].rd;
    rr_ex_i[1].common.rs1 = rr_i_ff[1].rs1;
    rr_ex_i[1].common.rs2 = rr_i_ff[1].rs2;
    rr_ex_i[1].common.rs1_val = get_val_int(rr_i_ff[1].rs1, rf_i[2], wb_int);
    rr_ex_i[1].common.rs2_val = get_val_int(rr_i_ff[1].rs2, rf_i[3], wb_int);
    rr_ex_i[1].common.dest_fu = rr_i_ff[1].dest_fu;
    rr_ex_i[1].common.brmask = apply_br_resolve(rr_i_ff[1].brmask, br_update_ff);
    rr_ex_i[1].payload = rr_payload_i_ff[1];

    // F
    rr_ex_f[0].common.valid = !flush & rr_f_ff[0].valid & !br_kill_check(rr_f_ff[0].brmask, br_update_ff);
    rr_ex_f[0].common.rd = rr_f_ff[0].rd;
    rr_ex_f[0].common.rs1 = rr_f_ff[0].rs1;
    rr_ex_f[0].common.rs2 = rr_f_ff[0].rs2;
    rr_ex_f[0].common.rs1_val = rr_payload_f_ff[0].hc_sel == HC_RS1 ? hc_float[0] :
      get_val_int_or_float(rr_f_ff[0].rs1, rf_i[4], rf_f[0], wb_int, bp_float);
    rr_ex_f[0].common.rs2_val = rr_payload_f_ff[0].hc_sel == HC_RS2 ? hc_float[0] :
      get_val_float(rr_f_ff[0].rs2, rf_f[1], bp_float);
    rr_ex_f[0].common.dest_fu = rr_f_ff[0].dest_fu;
    rr_ex_f[0].common.brmask = apply_br_resolve(rr_f_ff[0].brmask, br_update_ff);
    rr_ex_f[0].payload = rr_payload_f_ff[0];

    // MEM(load)
    rr_ex_mem[0].common.valid = !flush & rr_mem_ff[0].valid & !br_kill_check(rr_mem_ff[0].brmask, br_update_ff);
    rr_ex_mem[0].common.rd = rr_mem_ff[0].rd;
    rr_ex_mem[0].common.rs1 = rr_mem_ff[0].rs1;
    rr_ex_mem[0].common.rs2 = rr_mem_ff[0].rs2;
    rr_ex_mem[0].common.rs1_val = get_val_int(rr_mem_ff[0].rs1, rf_i[5], wb_int);
    rr_ex_mem[0].common.rs2_val = get_val_int(rr_mem_ff[0].rs2, rf_i[6], wb_int);
    rr_ex_mem[0].common.dest_fu = rr_mem_ff[0].dest_fu;
    rr_ex_mem[0].common.brmask = apply_br_resolve(rr_mem_ff[0].brmask, br_update_ff);
    rr_ex_mem[0].payload = rr_payload_mem_ff[0];
    rr_ex_mem[0].issue_part = rr_issue_part_mem_ff[0];

    // MEM(store)
    rr_ex_mem[1].common.valid = !flush & rr_mem_ff[1].valid & !br_kill_check(rr_mem_ff[1].brmask, br_update_ff);
    rr_ex_mem[1].common.rd = rr_mem_ff[1].rd;
    rr_ex_mem[1].common.rs1 = rr_mem_ff[1].rs1;
    rr_ex_mem[1].common.rs2 = rr_mem_ff[1].rs2;
    rr_ex_mem[1].common.rs1_val = get_val_int(rr_mem_ff[1].rs1, rf_i[7], wb_int);
    rr_ex_mem[1].common.rs2_val = get_val_int_or_float(rr_mem_ff[1].rs2, rf_i[8], rf_f[2], wb_int, bp_float);
    rr_ex_mem[1].common.dest_fu = rr_mem_ff[1].dest_fu;
    rr_ex_mem[1].common.brmask = apply_br_resolve(rr_mem_ff[1].brmask, br_update_ff);
    rr_ex_mem[1].payload = rr_payload_mem_ff[1];
    rr_ex_mem[1].issue_part = rr_issue_part_mem_ff[1];
  end

  always_comb begin
    // EXで分岐ミスkillできていれば復帰より前に書き込まれてok
    complete_idx[0].valid   = wb_i_int[0].valid;
    complete_idx[0].rob_idx = wb_i_int[0].rob_idx;
    complete_idx[1].valid   = wb_i_int[1].valid;
    complete_idx[1].rob_idx = wb_i_int[1].rob_idx;
    complete_idx[2].valid   = wb_f_float.valid;
    complete_idx[2].rob_idx = wb_f_float.rob_idx;
    for (int p = 0; p < DC_PORT_W; p++) begin
      complete_idx[3+p].valid   = wb_mem[p].valid;  // loadはここ
      complete_idx[3+p].rob_idx = wb_mem[p].rob_idx;
    end
  end

endmodule

`default_nettype wire
