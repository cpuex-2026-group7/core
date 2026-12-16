`timescale 1ns / 1ps
`default_nettype none

module test_decoder;
  import types::*;
  import isa::*;
  import ooo_types::*;
  import frontend_pkg::*;
  import uop_types::*;

  localparam int W_DEF = ooo_types::DISPATCH_W;
  localparam int W_3   = 3;

  logic clk;
  initial clk = 1'b0;
  always #5 clk = ~clk;

  logic rst;
  logic flush;
  logic stall;
  logic bubble;
  brmask_t resolve_mask;

  logic [W_DEF-1:0] fetchq_valid_def;
  fetchq_entry_t    fetchq_def[W_DEF];
  logic [W_DEF-1:0] dec_valid_def;
  dec_uop_t         dec_def[W_DEF];
  rf_idx_t          ldst_def[W_DEF];
  rf_idx_t          rd_reqr_def[W_DEF];
  rf_idx_t          rs1_reqr_def[W_DEF];
  rf_idx_t          rs2_reqr_def[W_DEF];
  logic             snapshot_def[W_DEF];
  br_tag_t          ss_brtag_def[W_DEF];
  preg_type_t       req_alloc_def[W_DEF];

  logic [W_3-1:0]   fetchq_valid_3;
  fetchq_entry_t    fetchq_3[W_3];
  logic [W_3-1:0]   dec_valid_3;
  dec_uop_t         dec_3[W_3];
  rf_idx_t          ldst_3[W_3];
  rf_idx_t          rd_reqr_3[W_3];
  rf_idx_t          rs1_reqr_3[W_3];
  rf_idx_t          rs2_reqr_3[W_3];
  logic             snapshot_3[W_3];
  br_tag_t          ss_brtag_3[W_3];
  preg_type_t       req_alloc_3[W_3];

  int checks = 0;

  decoder dut_def (
      .clk(clk),
      .rst(rst),
      .flush(flush),
      .stall(stall),
      .bubble(bubble),
      .resolve_mask(resolve_mask),
      .fetchq_valid(fetchq_valid_def),
      .fetchq_out(fetchq_def),
      .dec_valid(dec_valid_def),
      .dec_uop(dec_def),
      .ldst(ldst_def),
      .rd_reqr(rd_reqr_def),
      .rs1_reqr(rs1_reqr_def),
      .rs2_reqr(rs2_reqr_def),
      .snapshot(snapshot_def),
      .ss_brtag(ss_brtag_def),
      .req_alloc(req_alloc_def)
  );

  decoder #(
      .DISPATCH_W(W_3)
  ) dut_3 (
      .clk(clk),
      .rst(rst),
      .flush(flush),
      .stall(stall),
      .bubble(bubble),
      .resolve_mask(resolve_mask),
      .fetchq_valid(fetchq_valid_3),
      .fetchq_out(fetchq_3),
      .dec_valid(dec_valid_3),
      .dec_uop(dec_3),
      .ldst(ldst_3),
      .rd_reqr(rd_reqr_3),
      .rs1_reqr(rs1_reqr_3),
      .rs2_reqr(rs2_reqr_3),
      .snapshot(snapshot_3),
      .ss_brtag(ss_brtag_3),
      .req_alloc(req_alloc_3)
  );

  task automatic tick();
    @(posedge clk);
    #1;
  endtask

  function automatic word_t sext18(input imm_raw_t imm);
    return {{14{imm[17]}}, imm};
  endfunction

  function automatic fetchq_entry_t mk_entry(
      input word_t    raw_v,
      input pc_t      pc_v,
      input pc_t      pred_pc_v,
      input ftq_idx_t ftq_idx_v,
      input brmask_t  brmask_v,
      input br_tag_t  brtag_v
  );
    fetchq_entry_t e;
    e.instr      = instr_t'(raw_v);
    e.pc         = pc_v;
    e.predict_pc = pred_pc_v;
    e.ftq_idx    = ftq_idx_v;
    e.brmask     = brmask_v;
    e.brtag      = brtag_v;
    return e;
  endfunction

  function automatic rf_idx_t mk_rf_idx(input preg_type_t typ, input logic [4:0] reg_num);
    if (typ == PREG_TYPE_NONE || reg_num == 5'd0) return '0;
    return {(typ == PREG_TYPE_FLOAT), reg_num};
  endfunction

  // ISA v3.0 instruction encoders
  function automatic word_t enc_0_00_r(input logic [2:0] id, input logic [4:0] rs1, input logic [4:0] rs2, input logic signed [14:0] ofs);
    return {3'b0_00, id, 1'b0, ofs[14:6], rs2, ofs[5], rs1, ofs[4:0]};
  endfunction

  function automatic word_t enc_0_00_hc(input logic [2:0] id, input logic [4:0] rs1, input hc_idx_t hc, input logic signed [13:0] ofs);
    return {3'b0_00, id, 1'b1, ofs[13:6], hc, ofs[5], rs1, ofs[4:0]};
  endfunction

  function automatic word_t enc_fsw(input logic [4:0] rs1, input logic [4:0] rs2, input logic signed [17:0] ofs);
    return {3'b0_10, 1'b0, ofs[17:6], rs2, ofs[5], rs1, ofs[4:0]};
  endfunction

  function automatic word_t enc_fbr1(input logic [1:0] id, input logic [4:0] rs1, input logic [4:0] rs2, input fpu_flag_t f1, input logic signed [13:0] ofs);
    return {3'b0_11, id, 1'b0, ofs[13:7], f1, ofs[6], rs2, ofs[5], rs1, ofs[4:0]};
  endfunction

  function automatic word_t enc_fbr2(input logic [1:0] id, input logic [4:0] rs1, input hc_idx_t hc, input fpu_flag_t f1, input logic signed [12:0] ofs);
    return {3'b0_11, id, 1'b1, ofs[12:6], f1, hc, ofs[5], rs1, ofs[4:0]};
  endfunction

  function automatic word_t enc_1_00_r(input logic [2:0] id, input logic [4:0] rd, input logic [4:0] rs1, input logic [4:0] rs2);
    return {3'b1_00, id, 10'd0, rs2, 1'b0, rs1, rd};
  endfunction

  function automatic word_t enc_1_00_i(input logic [2:0] id, input logic [4:0] rd, input logic [4:0] rs1, input logic signed [15:0] imm);
    return {3'b1_00, id, imm, rs1, rd};
  endfunction

  function automatic word_t enc_sra(input logic [4:0] rd, input logic [4:0] rs1, input logic signed [5:0] sh);
    return {3'b1_00, 3'b011, 10'd0, sh, rs1, rd};
  endfunction

  function automatic word_t enc_1_11_rr(input logic [2:0] id, input logic [4:0] rd, input logic [4:0] rs1, input logic [4:0] rs2,
                                        input fpu_flag_t f1 = FLAG_POS, input fpu_flag_t f2 = FLAG_POS);
    return {3'b1_11, id, 1'b0, 4'd0, f2, f1, 1'b0, rs2, 1'b0, rs1, rd};
  endfunction

  function automatic word_t enc_1_11_hc2(input logic [2:0] id, input logic [4:0] rd, input logic [4:0] rs1, input hc_idx_t hc,
                                         input fpu_flag_t f1 = FLAG_POS);
    return {3'b1_11, id, 1'b1, 6'd0, f1, hc, 1'b0, rs1, rd};
  endfunction

  function automatic word_t enc_1_11_hc1(input logic [2:0] id, input logic [4:0] rd, input hc_idx_t hc, input logic [4:0] rs2);
    return {3'b1_11, id, 1'b1, 9'd0, rs2, hc, rd};
  endfunction

  task automatic check_uop(
      input string         label,
      input fetchq_entry_t in_e,
      input dec_uop_t      got,
      input word_t         exp_ext_imm,
      input hc_sel_t       exp_hc_sel,
      input hc_idx_t       exp_hc_idx,
      input fpu_flag_t     exp_flag1,
      input fpu_flag_t     exp_flag2,
      input logic          exp_is_branch,
      input logic          exp_is_cond_branch,
      input logic          exp_is_store,
      input uop_route_t    exp_route,
      input fu_op_t        exp_fu_op
  );
    word_t got_ext_imm;
    got_ext_imm = sext18(got.imm);

    if (got.pc             !== in_e.pc            ||
        got.predict_pc     !== in_e.predict_pc    ||
        got.ftq_idx        !== in_e.ftq_idx       ||
        got.brmask         !== in_e.brmask        ||
        got.br_tag         !== in_e.brtag         ||
        got_ext_imm        !== exp_ext_imm        ||
        got.hc_sel         !== exp_hc_sel         ||
        got.hc_idx         !== exp_hc_idx         ||
        got.flag1          !== exp_flag1          ||
        got.flag2          !== exp_flag2          ||
        got.is_branch      !== exp_is_branch      ||
        got.is_cond_branch !== exp_is_cond_branch ||
        got.is_store       !== exp_is_store       ||
        got.dest_eu        !== exp_route.dest_eu  ||
        got.dest_fu        !== exp_route.dest_fu  ||
        got.fu_op          !== exp_fu_op) begin
      $fatal(
          1,
          "[%s] instr=%h mismatch:\n  got: ext=%h hc=(%0d,%0d) flg=(%b,%b) br=(%b,%b) st=%b eu=%0d fu=%0d fu_op=%b\n  exp: ext=%h hc=(%0d,%0d) flg=(%b,%b) br=(%b,%b) st=%b eu=%0d fu=%0d fu_op=%b",
          label, in_e.instr,
          got_ext_imm, got.hc_sel, got.hc_idx, got.flag1, got.flag2, got.is_branch, got.is_cond_branch, got.is_store, got.dest_eu, got.dest_fu, got.fu_op,
          exp_ext_imm, exp_hc_sel, exp_hc_idx, exp_flag1, exp_flag2, exp_is_branch, exp_is_cond_branch, exp_is_store, exp_route.dest_eu, exp_route.dest_fu, exp_fu_op
      );
    end
    checks++;
  endtask

  task automatic test_instr_all_lanes(
      input string      name,
      input word_t      raw_v,
      input word_t      exp_ext_imm,
      input hc_sel_t    exp_hc_sel,
      input hc_idx_t    exp_hc_idx,
      input fpu_flag_t  exp_flag1,
      input fpu_flag_t  exp_flag2,
      input logic       exp_is_branch,
      input logic       exp_is_cond_branch,
      input logic       exp_is_store,
      input uop_route_t exp_route,
      input fu_op_t     exp_fu_op,
      input preg_type_t exp_rd_type,
      input preg_type_t exp_rs1_type,
      input preg_type_t exp_rs2_type
  );
    instr_t        ins;
    preg_type_t    exp_req_alloc;
    rf_idx_t       exp_rd_idx;
    rf_idx_t       exp_rs1_idx;
    rf_idx_t       exp_rs2_idx;
    fetchq_entry_t e;

    ins           = instr_t'(raw_v);
    exp_req_alloc = (ins.rd == 5'd0) ? PREG_TYPE_NONE : exp_rd_type;
    exp_rd_idx    = mk_rf_idx(exp_rd_type, ins.rd);
    exp_rs1_idx   = mk_rf_idx(exp_rs1_type, ins.rs1);
    exp_rs2_idx   = mk_rf_idx(exp_rs2_type, ins.rs2);

    for (int lane = 0; lane < W_DEF; lane++) begin
      for (int k = 0; k < W_DEF; k++) begin
        fetchq_def[k] = mk_entry(
            enc_1_11_rr(3'b000, 5'd31, 5'd30, 5'd29, FLAG_NEG, FLAG_ABS),
            16'h9000 + pc_t'(k),
            16'h9100 + pc_t'(k),
            ftq_idx_t'(5'd10 + k[4:0]),
            brmask_t'(8'h80 >> k),
            br_tag_t'(3'd7 - k[2:0])
        );
      end

      e = mk_entry(
          raw_v,
          16'h1000 + pc_t'(lane * 4),
          16'h2000 + pc_t'(lane * 4 + 1),
          ftq_idx_t'(5'd3 + lane[4:0]),
          brmask_t'(8'h05 << lane),
          br_tag_t'(3'd1 + lane[2:0])
      );
      fetchq_def[lane] = e;
      fetchq_valid_def = '1;
      #1;

      if (req_alloc_def[lane] !== exp_req_alloc ||
          rd_reqr_def[lane]   !== exp_rd_idx    ||
          rs1_reqr_def[lane]  !== exp_rs1_idx   ||
          rs2_reqr_def[lane]  !== exp_rs2_idx   ||
          snapshot_def[lane]  !== exp_is_branch ||
          ss_brtag_def[lane]  !== e.brtag) begin
        $fatal(1, "[%s lane%0d comb] got alloc=%0d rd=%0d rs1=%0d rs2=%0d ss=%b tag=%0d, exp alloc=%0d rd=%0d rs1=%0d rs2=%0d ss=%b tag=%0d",
               name, lane,
               req_alloc_def[lane], rd_reqr_def[lane], rs1_reqr_def[lane], rs2_reqr_def[lane], snapshot_def[lane], ss_brtag_def[lane],
               exp_req_alloc, exp_rd_idx, exp_rs1_idx, exp_rs2_idx, exp_is_branch, e.brtag);
      end
      checks++;

      tick();

      if (dec_valid_def !== '1) begin
        $fatal(1, "[%s lane%0d] expected dec_valid_def='1, got=%b", name, lane, dec_valid_def);
      end
      if (ldst_def[lane] !== exp_rd_idx) begin
        $fatal(1, "[%s lane%0d] expected ldst=%0d, got=%0d", name, lane, exp_rd_idx, ldst_def[lane]);
      end
      checks++;
      check_uop(
          $sformatf("%s lane%0d", name, lane),
          e, dec_def[lane],
          exp_ext_imm, exp_hc_sel, exp_hc_idx, exp_flag1, exp_flag2,
          exp_is_branch, exp_is_cond_branch, exp_is_store, exp_route, exp_fu_op
      );
    end
  endtask

  initial begin
    dec_uop_t prev_def[W_DEF];

    rst              = 1'b1;
    flush            = 1'b0;
    stall            = 1'b0;
    bubble           = 1'b0;
    resolve_mask     = '0;
    fetchq_valid_def = '0;
    fetchq_valid_3   = '0;
    for (int i = 0; i < W_DEF; i++) fetchq_def[i] = '0;
    for (int i = 0; i < W_3; i++)   fetchq_3[i]   = '0;

    tick();
    if (dec_valid_def !== '0 || dec_valid_3 !== '0) begin
      $fatal(1, "[reset] expected dec_valid=0, got def=%b w3=%b", dec_valid_def, dec_valid_3);
    end
    for (int i = 0; i < W_DEF; i++) begin
      if (dec_def[i] !== '0) $fatal(1, "[reset] expected dec_def[%0d]=0", i);
    end
    checks++;
    rst = 1'b0;

    // =========================================================================
    // Exhaustive check of all 44 ISA v3.0 instructions on all lanes
    // =========================================================================

    // --- 0_00: halt, sw, beq1..bge1, beq2..bge2 (10 instrs) ---
    test_instr_all_lanes("halt", 32'h0000_0000,
                         32'd0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_HALT, FU_OP_HALT, PREG_TYPE_NONE, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("sw_pos", enc_0_00_r(3'b001, 5'd1, 5'd5, 15'sd3104),
                         32'h0000_0c20, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b1,
                         ROUTE_SW, FU_OP_STORE_IMM, PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("sw_neg", enc_0_00_r(3'b001, 5'd1, 5'd5, -15'sd16384),
                         32'hffff_c000, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b1,
                         ROUTE_SW, FU_OP_STORE_IMM, PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("beq1", enc_0_00_r(3'b100, 5'd1, 5'd2, 15'sd5411),
                         32'h0000_1523, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_BEQ, FU_OP_BEQ, PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("bne1", enc_0_00_r(3'b101, 5'd3, 5'd4, -15'sd1),
                         32'hffff_ffff, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_BNE, FU_OP_BNE, PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("blt1", enc_0_00_r(3'b110, 5'd5, 5'd6, -15'sd16384),
                         32'hffff_c000, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_BLT, FU_OP_BLT, PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("bge1", enc_0_00_r(3'b111, 5'd7, 5'd8, 15'sd16383),
                         32'h0000_3fff, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_BGE, FU_OP_BGE, PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("beq2", enc_0_00_hc(3'b100, 5'd1, 6'd15, 14'sd1234),
                         32'd1234, HC_RS2, 6'd15, FLAG_POS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_BEQ, FU_OP_BEQ, PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("bne2", enc_0_00_hc(3'b101, 5'd3, 6'd45, -14'sd1),
                         32'hffff_ffff, HC_RS2, 6'd45, FLAG_POS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_BNE, FU_OP_BNE, PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("blt2", enc_0_00_hc(3'b110, 5'd5, 6'd33, -14'sd8192),
                         32'hffff_e000, HC_RS2, 6'd33, FLAG_POS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_BLT, FU_OP_BLT, PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("bge2", enc_0_00_hc(3'b111, 5'd7, 6'd63, 14'sd8191),
                         32'h0000_1fff, HC_RS2, 6'd63, FLAG_POS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_BGE, FU_OP_BGE, PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_NONE);

    // --- 0_01: nop (1 instr) ---
    test_instr_all_lanes("nop", 32'h2000_0000,
                         32'd0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_NOP, FU_OP_NOP, PREG_TYPE_NONE, PREG_TYPE_NONE, PREG_TYPE_NONE);

    // --- 0_10: fsw (1 instr, 18-bit signed) ---
    test_instr_all_lanes("fsw_pos", enc_fsw(5'd1, 5'd6, 18'sd131071),
                         32'h0001_ffff, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b1,
                         ROUTE_FSW, FU_OP_STORE_IMM, PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fsw_neg", enc_fsw(5'd1, 5'd6, -18'sd131072),
                         32'hfffe_0000, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b1,
                         ROUTE_FSW, FU_OP_STORE_IMM, PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_FLOAT);

    // --- 0_11: fbeq1..fbge1, fbeq2..fbge2 (8 instrs) ---
    test_instr_all_lanes("fbeq1", enc_fbr1(2'b00, 5'd1, 5'd2, FLAG_POS, 14'sd1028),
                         32'd1028, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_FBEQ, FU_OP_FBEQ, PREG_TYPE_NONE, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fbne1", enc_fbr1(2'b01, 5'd1, 5'd2, FLAG_NEG, -14'sd4),
                         32'hffff_fffc, HC_NONE, 6'd0, FLAG_NEG, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_FBNE, FU_OP_FBNE, PREG_TYPE_NONE, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fblt1", enc_fbr1(2'b10, 5'd1, 5'd2, FLAG_ABS, 14'sd97),
                         32'd97, HC_NONE, 6'd0, FLAG_ABS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_FBLT, FU_OP_FBLT, PREG_TYPE_NONE, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fbge1", enc_fbr1(2'b11, 5'd1, 5'd2, FLAG_NEG_ABS, -14'sd8192),
                         32'hffff_e000, HC_NONE, 6'd0, FLAG_NEG_ABS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_FBGE, FU_OP_FBGE, PREG_TYPE_NONE, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fbeq2", enc_fbr2(2'b00, 5'd1, 6'd0, FLAG_POS, 13'sd512),
                         32'd512, HC_RS2, 6'd0, FLAG_POS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_FBEQ, FU_OP_FBEQ, PREG_TYPE_NONE, PREG_TYPE_FLOAT, PREG_TYPE_NONE);
    test_instr_all_lanes("fbne2", enc_fbr2(2'b01, 5'd1, 6'd44, FLAG_NEG, -13'sd1),
                         32'hffff_ffff, HC_RS2, 6'd44, FLAG_NEG, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_FBNE, FU_OP_FBNE, PREG_TYPE_NONE, PREG_TYPE_FLOAT, PREG_TYPE_NONE);
    test_instr_all_lanes("fblt2", enc_fbr2(2'b10, 5'd1, 6'd25, FLAG_ABS, 13'sd4095),
                         32'h0000_0fff, HC_RS2, 6'd25, FLAG_ABS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_FBLT, FU_OP_FBLT, PREG_TYPE_NONE, PREG_TYPE_FLOAT, PREG_TYPE_NONE);
    test_instr_all_lanes("fbge2", enc_fbr2(2'b11, 5'd1, 6'd47, FLAG_NEG_ABS, -13'sd4096),
                         32'hffff_f000, HC_RS2, 6'd47, FLAG_NEG_ABS, FLAG_POS, 1'b1, 1'b1, 1'b0,
                         ROUTE_FBGE, FU_OP_FBGE, PREG_TYPE_NONE, PREG_TYPE_FLOAT, PREG_TYPE_NONE);

    // --- 1_00: add, sub, addi, sra, jalr, jal, lw1, lw2 (8 instrs) ---
    test_instr_all_lanes("add", enc_1_00_r(3'b000, 5'd7, 5'd8, 5'd9),
                         32'd0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_ADD, FU_OP_ADD, PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("sub", enc_1_00_r(3'b001, 5'd10, 5'd11, 5'd12),
                         32'd0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_SUB, FU_OP_SUB, PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("addi_pos", enc_1_00_i(3'b010, 5'd3, 5'd4, 16'sd32767),
                         32'h0000_7fff, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_ADDI, FU_OP_ADDI, PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("addi_neg", enc_1_00_i(3'b010, 5'd3, 5'd4, -16'sd32768),
                         32'hffff_8000, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_ADDI, FU_OP_ADDI, PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("sra_neg", enc_sra(5'd5, 5'd6, -6'sd32),
                         32'hffff_ffe0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_SRA, FU_OP_SRA, PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("sra_pos", enc_sra(5'd5, 5'd6, 6'sd31),
                         32'h0000_001f, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_SRA, FU_OP_SRA, PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("jalr", enc_1_00_i(3'b100, 5'd2, 5'd3, -16'sd2),
                         32'hffff_fffe, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b1, 1'b0, 1'b0,
                         ROUTE_JALR, FU_OP_JALR, PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("jal", enc_1_00_i(3'b101, 5'd2, 5'd0, -16'sd100),
                         32'hffff_ff9c, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_JAL, FU_OP_JAL, PREG_TYPE_INT, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("lw1", enc_1_00_r(3'b110, 5'd3, 5'd4, 5'd5),
                         32'd0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_LW, FU_OP_LOAD_REG, PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("lw2", enc_1_00_i(3'b111, 5'd3, 5'd1, -16'sd16),
                         32'hffff_fff0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_LW, FU_OP_LOAD_IMM, PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_NONE);

    // --- 1_01: ftoi (1 instr) ---
    test_instr_all_lanes("ftoi", {3'b1_01, 1'b0, 18'd0, 5'd4, 5'd3},
                         32'd0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FTOI, FU_OP_FTOI, PREG_TYPE_INT, PREG_TYPE_FLOAT, PREG_TYPE_NONE);

    // --- 1_10: itof, flw1, flw2 (3 instrs) ---
    test_instr_all_lanes("itof", {3'b1_10, 2'b00, 17'd0, 5'd4, 5'd3},
                         32'd0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_ITOF, FU_OP_ITOF, PREG_TYPE_FLOAT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("flw1", {3'b1_10, 2'b10, 11'd0, 5'd5, 1'b0, 5'd1, 5'd4},
                         32'd0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FLW, FU_OP_LOAD_REG, PREG_TYPE_FLOAT, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("flw2_neg", {3'b1_10, 2'b11, -17'sd65536, 5'd1, 5'd4},
                         32'hffff_0000, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FLW, FU_OP_LOAD_IMM, PREG_TYPE_FLOAT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("flw2_pos", {3'b1_10, 2'b11, 17'sd65535, 5'd1, 5'd4},
                         32'h0000_ffff, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FLW, FU_OP_LOAD_IMM, PREG_TYPE_FLOAT, PREG_TYPE_INT, PREG_TYPE_NONE);

    // --- 1_11: fadd1/2, fdiv1/2/3, fsqrt, fdsqrt1/2, fmv, flhi, fmul1/2 (12 instrs) ---
    test_instr_all_lanes("fadd1", enc_1_11_rr(3'b000, 5'd7, 5'd8, 5'd9, FLAG_ABS, FLAG_NEG),
                         32'd0, HC_NONE, 6'd0, FLAG_ABS, FLAG_NEG, 1'b0, 1'b0, 1'b0,
                         ROUTE_FADD, FU_OP_FADD, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fadd2", enc_1_11_hc2(3'b000, 5'd7, 5'd8, 6'd42, FLAG_NEG_ABS),
                         32'd0, HC_RS2, 6'd42, FLAG_NEG_ABS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FADD, FU_OP_FADD, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_NONE);
    test_instr_all_lanes("fdiv1", enc_1_11_rr(3'b001, 5'd13, 5'd14, 5'd15, FLAG_NEG),
                         32'd0, HC_NONE, 6'd0, FLAG_NEG, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FDIV, FU_OP_FDIV, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fdiv2", enc_1_11_hc2(3'b001, 5'd13, 5'd14, 6'd38, FLAG_ABS),
                         32'd0, HC_RS2, 6'd38, FLAG_ABS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FDIV, FU_OP_FDIV, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_NONE);
    test_instr_all_lanes("fsqrt", enc_1_11_rr(3'b010, 5'd5, 5'd6, 5'd0),
                         32'd0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FSQRT, FU_OP_FSQRT, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_NONE);
    test_instr_all_lanes("fdsqrt1", enc_1_11_rr(3'b011, 5'd5, 5'd6, 5'd7),
                         32'd0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FDSQRT, FU_OP_FDSQRT, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fdsqrt2", enc_1_11_hc1(3'b011, 5'd5, 6'd45, 5'd7),
                         32'd0, HC_RS1, 6'd45, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FDSQRT, FU_OP_FDSQRT, PREG_TYPE_FLOAT, PREG_TYPE_NONE, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fmv", enc_1_11_rr(3'b101, 5'd3, 5'd4, 5'd0, FLAG_ABS),
                         32'd0, HC_NONE, 6'd0, FLAG_ABS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FMV, FU_OP_FMV, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_NONE);
    test_instr_all_lanes("flhi", enc_1_11_hc1(3'b101, 5'd2, 6'd41, 5'd0),
                         32'd0, HC_RS1, 6'd41, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FLHI, FU_OP_FLHI, PREG_TYPE_FLOAT, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("fmul1", enc_1_11_rr(3'b110, 5'd5, 5'd6, 5'd7, FLAG_NEG_ABS),
                         32'd0, HC_NONE, 6'd0, FLAG_NEG_ABS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FMUL, FU_OP_FMUL, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fmul2", enc_1_11_hc2(3'b110, 5'd5, 5'd6, 6'd37, FLAG_NEG),
                         32'd0, HC_RS2, 6'd37, FLAG_NEG, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FMUL, FU_OP_FMUL, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_NONE);
    test_instr_all_lanes("fdiv3", enc_1_11_hc1(3'b111, 5'd10, 6'd44, 5'd11),
                         32'd0, HC_RS1, 6'd44, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FDIV, FU_OP_FDIV, PREG_TYPE_FLOAT, PREG_TYPE_NONE, PREG_TYPE_FLOAT);

    // Zero register (x0 / f0) checks for rd, rs1, rs2
    test_instr_all_lanes("jal_x0", enc_1_00_i(3'b101, 5'd0, 5'd0, 16'sd32),
                         32'd32, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_JAL, FU_OP_JAL, PREG_TYPE_NONE, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("add_x0", enc_1_00_r(3'b000, 5'd0, 5'd0, 5'd0),
                         32'd0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_ADD, FU_OP_ADD, PREG_TYPE_NONE, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("fadd1_f0", enc_1_11_rr(3'b000, 5'd0, 5'd0, 5'd0),
                         32'd0, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FADD, FU_OP_FADD, PREG_TYPE_NONE, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("flw2_f0_x0", {3'b1_10, 2'b11, 17'sd4, 5'd0, 5'd0},
                         32'd4, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0,
                         ROUTE_FLW, FU_OP_LOAD_IMM, PREG_TYPE_NONE, PREG_TYPE_NONE, PREG_TYPE_NONE);

    // =========================================================================
    // Simultaneous multi-lane decode with non-default DISPATCH_W = 3
    // =========================================================================
    fetchq_valid_3 = 3'b111;
    fetchq_3[0] = mk_entry(enc_1_00_i(3'b010, 5'd3, 5'd4, 16'sd42),
                           16'h0100, 16'h0101, 5'd1, 8'h01, 3'd0);  // addi
    fetchq_3[1] = mk_entry(enc_fsw(5'd1, 5'd5, 18'sd2055),
                           16'h0101, 16'h0102, 5'd2, 8'h03, 3'd1);  // fsw
    fetchq_3[2] = mk_entry(enc_1_11_hc1(3'b011, 5'd8, 6'd25, 5'd9),
                           16'h0102, 16'h0103, 5'd3, 8'h07, 3'd2);  // fdsqrt2
    tick();

    if (dec_valid_3 !== 3'b111) begin
      $fatal(1, "[w3] expected dec_valid_3=3'b111, got=%b", dec_valid_3);
    end
    check_uop("w3 lane0 addi", fetchq_3[0], dec_3[0],
              32'd42, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0, ROUTE_ADDI, FU_OP_ADDI);
    check_uop("w3 lane1 fsw", fetchq_3[1], dec_3[1],
              32'd2055, HC_NONE, 6'd0, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b1, ROUTE_FSW, FU_OP_STORE_IMM);
    check_uop("w3 lane2 fdsqrt2", fetchq_3[2], dec_3[2],
              32'd0, HC_RS1, 6'd25, FLAG_POS, FLAG_POS, 1'b0, 1'b0, 1'b0, ROUTE_FDSQRT, FU_OP_FDSQRT);

    // =========================================================================
    // FF stage control checks: registered timing, valid mask, stall, resolve, flush
    // =========================================================================

    // 1. Registered output: changing inputs before posedge must not change outputs
    for (int i = 0; i < W_DEF; i++) prev_def[i] = dec_def[i];
    fetchq_valid_def = 2'b01;
    fetchq_def[0] = mk_entry(enc_1_00_i(3'b010, 5'd1, 5'd2, 16'sd99),
                             16'h0500, 16'h0501, 5'd4, 8'h0f, 3'd2);
    fetchq_def[1] = mk_entry(enc_1_00_r(3'b000, 5'd3, 5'd4, 5'd5),
                             16'h0501, 16'h0502, 5'd5, 8'h1f, 3'd3);
    #1;
    for (int i = 0; i < W_DEF; i++) begin
      if (dec_def[i] !== prev_def[i]) begin
        $fatal(1, "[ff_timing] dec_def[%0d] changed before posedge clk", i);
      end
    end
    checks++;

    // 2. Partial valid + resolve_mask on latch
    resolve_mask = 8'h03;
    #1;
    if (req_alloc_def[0] !== PREG_TYPE_INT || req_alloc_def[1] !== PREG_TYPE_NONE ||
        rd_reqr_def[1] !== '0 || rs1_reqr_def[1] !== '0 || rs2_reqr_def[1] !== '0) begin
      $fatal(1, "[partial_valid invalid_lane] got alloc=%0d/%0d lane1 rd=%0d rs1=%0d rs2=%0d",
             req_alloc_def[0], req_alloc_def[1], rd_reqr_def[1], rs1_reqr_def[1], rs2_reqr_def[1]);
    end
    checks++;
    tick();
    if (dec_valid_def !== 2'b01) begin
      $fatal(1, "[partial_valid] expected dec_valid_def=2'b01, got=%b", dec_valid_def);
    end
    if (dec_def[0].pc !== 16'h0500 || dec_def[0].brmask !== 8'h0c || dec_def[1] !== '0 ||
        ldst_def[0] !== 6'd1 || ldst_def[1] !== '0) begin
      $fatal(1, "[partial_valid] got lane0 pc=%h brmask=%h ldst=%0d, lane1=%h ldst=%0d",
             dec_def[0].pc, dec_def[0].brmask, ldst_def[0], dec_def[1], ldst_def[1]);
    end
    checks++;

    // 3. Stall holds dec_valid & dec_uop (even if bubble=1) while still clearing resolve_mask bits
    stall = 1'b1;
    bubble = 1'b1;
    resolve_mask = 8'h04;
    fetchq_valid_def = 2'b11;
    fetchq_def[0] = mk_entry(enc_1_11_rr(3'b001, 5'd7, 5'd8, 5'd9),
                             16'h0600, 16'h0601, 5'd6, 8'hff, 3'd4);
    fetchq_def[1] = mk_entry(enc_1_11_rr(3'b001, 5'd7, 5'd8, 5'd9),
                             16'h0601, 16'h0602, 5'd7, 8'hff, 3'd5);
    tick();
    if (dec_valid_def !== 2'b01 || dec_def[0].pc !== 16'h0500 ||
        dec_def[0].brmask !== 8'h08 || dec_def[1] !== '0 || ldst_def[0] !== 6'd1) begin
      $fatal(1, "[stall_resolve] got valid=%b lane0 pc=%h brmask=%h ldst=%0d lane1=%h",
             dec_valid_def, dec_def[0].pc, dec_def[0].brmask, ldst_def[0], dec_def[1]);
    end
    checks++;

    // 3b. Bubble (stall=0, bubble=1) clears FF outputs even when fetchq_valid='1
    stall = 1'b0;
    bubble = 1'b1;
    resolve_mask = '0;
    tick();
    if (dec_valid_def !== '0 || dec_def[0] !== '0 || dec_def[1] !== '0 ||
        ldst_def[0] !== '0 || ldst_def[1] !== '0) begin
      $fatal(1, "[bubble] expected cleared outputs, got valid=%b ldst=%0d/%0d",
             dec_valid_def, ldst_def[0], ldst_def[1]);
    end
    checks++;
    bubble = 1'b0;

    // 4. Flush overrides stall and clears dec_valid & dec_uop
    tick();  // latch valid entries from fetchq_def
    if (dec_valid_def !== 2'b11) begin
      $fatal(1, "[pre_flush] expected valid=11, got %b", dec_valid_def);
    end
    stall = 1'b1;
    flush = 1'b1;
    resolve_mask = '0;
    tick();
    if (dec_valid_def !== '0 || dec_def[0] !== '0 || dec_def[1] !== '0 ||
        ldst_def[0] !== '0 || ldst_def[1] !== '0) begin
      $fatal(1, "[flush_over_stall] expected cleared outputs, got valid=%b", dec_valid_def);
    end
    checks++;
    flush = 1'b0;
    stall = 1'b0;

    $display("PASS: test_decoder (%0d checks)", checks);
    $finish;
  end
endmodule

`default_nettype wire
