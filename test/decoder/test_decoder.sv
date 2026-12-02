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
  brmask_t          br_alive_def[W_DEF];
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
  brmask_t          br_alive_3[W_3];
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
      .br_alive(br_alive_def),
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
      .br_alive(br_alive_3),
      .snapshot(snapshot_3),
      .ss_brtag(ss_brtag_3),
      .req_alloc(req_alloc_3)
  );

  task automatic tick();
    @(posedge clk);
    #1;
  endtask

  // Matches ex_top.sv extend_imm
  function automatic word_t extend_imm(input imm_t imm_type, input imm_raw_t imm);
    case (imm_type)
      IMM_A:   return {imm[19:0], 12'b0};
      IMM_B:   return {{12{imm[19]}}, imm[19:0]};
      default: return {{17{imm[14]}}, imm[14:0]};  // C, D
    endcase
  endfunction

  function automatic instr_t mk_instr(
      input logic [6:0] op,
      input logic [4:0] rd,
      input logic [4:0] rs1,
      input logic [4:0] rs2,
      input logic [9:0] rest
  );
    return instr_t'({op, rd, rs1, rs2, rest});
  endfunction

  function automatic fetchq_entry_t mk_entry(
      input instr_t   instr_v,
      input pc_t      pc_v,
      input pc_t      pred_pc_v,
      input ftq_idx_t ftq_idx_v,
      input brmask_t  brmask_v,
      input br_tag_t  brtag_v
  );
    fetchq_entry_t e;
    e.instr      = instr_v;
    e.pc         = pc_v;
    e.predict_pc = pred_pc_v;
    e.ftq_idx    = ftq_idx_v;
    e.brmask     = brmask_v;
    e.brtag      = brtag_v;
    return e;
  endfunction

  task automatic check_uop(
      input string         label,
      input fetchq_entry_t in_e,
      input dec_uop_t      got,
      input imm_t          exp_imm_type,
      input imm_raw_t      exp_imm,
      input word_t         exp_ext_imm,
      input logic          exp_is_store,
      input uop_route_t    exp_route,
      input fu_op_t        exp_fu_op
  );
    word_t got_ext_imm;
    got_ext_imm = extend_imm(got.imm_type, got.imm);

    if (got.pc         !== in_e.pc         ||
        got.predict_pc !== in_e.predict_pc ||
        got.ftq_idx    !== in_e.ftq_idx    ||
        got.brmask     !== in_e.brmask     ||
        got.br_tag     !== in_e.brtag      ||
        got.imm_type   !== exp_imm_type    ||
        got.imm        !== exp_imm         ||
        got_ext_imm    !== exp_ext_imm     ||
        got.is_store   !== exp_is_store    ||
        got.dest_eu    !== exp_route.dest_eu ||
        got.dest_fu    !== exp_route.dest_fu ||
        got.fu_op      !== exp_fu_op) begin
      $fatal(
          1,
          "[%s] instr=%h mismatch:\n  got: pc=%h pred=%h ftq=%h mask=%h tag=%h imm_t=%b imm=%h ext=%h st=%b eu=%0d fu=%0d fu_op=%b\n  exp: pc=%h pred=%h ftq=%h mask=%h tag=%h imm_t=%b imm=%h ext=%h st=%b eu=%0d fu=%0d fu_op=%b",
          label,
          in_e.instr,
          got.pc, got.predict_pc, got.ftq_idx, got.brmask, got.br_tag,
          got.imm_type, got.imm, got_ext_imm, got.is_store, got.dest_eu, got.dest_fu, got.fu_op,
          in_e.pc, in_e.predict_pc, in_e.ftq_idx, in_e.brmask, in_e.brtag,
          exp_imm_type, exp_imm, exp_ext_imm, exp_is_store, exp_route.dest_eu, exp_route.dest_fu, exp_fu_op
      );
    end
    checks++;
  endtask

  function automatic rf_idx_t mk_rf_idx(input preg_type_t typ, input logic [4:0] reg_num);
    if (typ == PREG_TYPE_NONE || reg_num == 5'd0) return '0;
    return {(typ == PREG_TYPE_FLOAT), reg_num};
  endfunction

  task automatic test_instr_all_lanes(
      input string      name,
      input logic [6:0] op,
      input logic [4:0] rd,
      input logic [4:0] rs1,
      input logic [4:0] rs2,
      input logic [9:0] rest,
      input imm_raw_t   exp_imm,
      input word_t      exp_ext_imm,
      input logic       exp_is_store,
      input uop_route_t exp_route,
      input preg_type_t exp_rd_type,
      input preg_type_t exp_rs1_type,
      input preg_type_t exp_rs2_type
  );
    instr_t        ins;
    imm_t          exp_imm_type;
    fu_op_t        exp_fu_op;
    preg_type_t    exp_req_alloc;
    rf_idx_t       exp_rd_idx;
    rf_idx_t       exp_rs1_idx;
    rf_idx_t       exp_rs2_idx;
    fetchq_entry_t e;

    ins           = mk_instr(op, rd, rs1, rs2, rest);
    exp_imm_type  = imm_t'(op[3:2]);
    exp_fu_op     = op[3:0];
    exp_req_alloc = (rd == 5'd0) ? PREG_TYPE_NONE : exp_rd_type;
    exp_rd_idx    = mk_rf_idx(exp_rd_type, rd);
    exp_rs1_idx   = mk_rf_idx(exp_rs1_type, rs1);
    exp_rs2_idx   = mk_rf_idx(exp_rs2_type, rs2);

    for (int lane = 0; lane < W_DEF; lane++) begin
      // Fill non-target lanes with different instructions to catch cross-lane bugs.
      for (int k = 0; k < W_DEF; k++) begin
        fetchq_def[k] = mk_entry(
            mk_instr(7'b1_10_11_11, 5'd31, 5'd30, 5'd29, 10'h3ff),
            16'h9000 + pc_t'(k),
            16'h9100 + pc_t'(k),
            ftq_idx_t'(5'd10 + k[4:0]),
            brmask_t'(8'h80 >> k),
            br_tag_t'(3'd7 - k[2:0])
        );
      end

      e = mk_entry(
          ins,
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
          rs2_reqr_def[lane]  !== exp_rs2_idx) begin
        $fatal(1, "[%s lane%0d comb] got alloc=%0d rd=%0d rs1=%0d rs2=%0d, exp alloc=%0d rd=%0d rs1=%0d rs2=%0d",
               name, lane,
               req_alloc_def[lane], rd_reqr_def[lane], rs1_reqr_def[lane], rs2_reqr_def[lane],
               exp_req_alloc, exp_rd_idx, exp_rs1_idx, exp_rs2_idx);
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
          e,
          dec_def[lane],
          exp_imm_type,
          exp_imm,
          exp_ext_imm,
          exp_is_store,
          exp_route,
          exp_fu_op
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

    // -------------------------------------------------------------------------
    // Exhaustive check of all 30 ISA v2.3 instructions on all lanes
    // -------------------------------------------------------------------------

    // I: branches (IMM_D: {rd[4:0], rest[9:0]}, 15-bit signed)
    test_instr_all_lanes("beq_pos", 7'b0_00_11_00, 5'b00101, 5'd1, 5'd2, 10'h123,
                         20'h01523, 32'h0000_1523, 1'b0, ROUTE_BEQ,
                         PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("bne_neg", 7'b0_00_11_01, 5'b11111, 5'd3, 5'd4, 10'h3ff,
                         20'h07fff, 32'hffff_ffff, 1'b0, ROUTE_BNE,
                         PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("blt_min", 7'b0_00_11_10, 5'b10000, 5'd5, 5'd6, 10'h000,
                         20'h04000, 32'hffff_c000, 1'b0, ROUTE_BLT,
                         PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("bge_max", 7'b0_00_11_11, 5'b01111, 5'd7, 5'd8, 10'h3ff,
                         20'h03fff, 32'h0000_3fff, 1'b0, ROUTE_BGE,
                         PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_INT);

    // I: jal (IMM_B: 20-bit signed), jalr (IMM_C: 15-bit signed)
    test_instr_all_lanes("jal_pos",  7'b0_01_01_00, 5'd2, 5'b01010, 5'b10101, 10'h2aa,
                         20'h556aa, 32'h0005_56aa, 1'b0, ROUTE_JAL,
                         PREG_TYPE_INT, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("jal_neg",  7'b0_01_01_00, 5'd2, 5'b10000, 5'b00000, 10'h001,
                         20'h80001, 32'hfff8_0001, 1'b0, ROUTE_JAL,
                         PREG_TYPE_INT, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("jalr_neg", 7'b0_01_10_00, 5'd2, 5'd3, 5'b11111, 10'h3fe,
                         20'h07ffe, 32'hffff_fffe, 1'b0, ROUTE_JALR,
                         PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_NONE);

    // I: arithmetic
    test_instr_all_lanes("addi_pos", 7'b0_01_10_01, 5'd3, 5'd4, 5'b00010, 10'h005,
                         20'h00805, 32'h0000_0805, 1'b0, ROUTE_ADDI,
                         PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("addi_neg", 7'b0_01_10_01, 5'd3, 5'd4, 5'b10000, 10'h001,
                         20'h04001, 32'hffff_c001, 1'b0, ROUTE_ADDI,
                         PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("sra",      7'b0_01_10_11, 5'd5, 5'd6, 5'b11111, 10'h3e0,
                         20'h07fe0, 32'hffff_ffe0, 1'b0, ROUTE_SRA,
                         PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("add",      7'b0_01_11_00, 5'd7, 5'd8, 5'd9, 10'h000,
                         20'h01c00, 32'h0000_1c00, 1'b0, ROUTE_ADD,
                         PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("sub",      7'b0_01_11_01, 5'd10, 5'd11, 5'd12, 10'h000,
                         20'h02800, 32'h0000_2800, 1'b0, ROUTE_SUB,
                         PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_INT);

    // MEM: loads and stores
    test_instr_all_lanes("lw",  7'b0_01_10_10, 5'd3, 5'd1, 5'b00000, 10'h010,
                         20'h00010, 32'h0000_0010, 1'b0, ROUTE_LW,
                         PREG_TYPE_INT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("flw", 7'b0_10_10_00, 5'd4, 5'd1, 5'b11111, 10'h3f0,
                         20'h07ff0, 32'hffff_fff0, 1'b0, ROUTE_FLW,
                         PREG_TYPE_FLOAT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("sw",  7'b0_11_11_00, 5'b00011, 5'd1, 5'd5, 10'h020,
                         20'h00c20, 32'h0000_0c20, 1'b1, ROUTE_SW,
                         PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_INT);
    test_instr_all_lanes("fsw", 7'b0_11_11_01, 5'b11110, 5'd1, 5'd6, 10'h3ff,
                         20'h07bff, 32'hffff_fbff, 1'b1, ROUTE_FSW,
                         PREG_TYPE_NONE, PREG_TYPE_INT, PREG_TYPE_FLOAT);

    // F1: float branches, short ops, fmul, ftoi
    test_instr_all_lanes("fbeq",   7'b1_00_11_00, 5'b00001, 5'd1, 5'd2, 10'h004,
                         20'h00404, 32'h0000_0404, 1'b0, ROUTE_FBEQ,
                         PREG_TYPE_NONE, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fbne",   7'b1_00_11_01, 5'b11111, 5'd1, 5'd2, 10'h3fc,
                         20'h07ffc, 32'hffff_fffc, 1'b0, ROUTE_FBNE,
                         PREG_TYPE_NONE, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fblt",   7'b1_00_11_10, 5'b00000, 5'd1, 5'd2, 10'h008,
                         20'h00008, 32'h0000_0008, 1'b0, ROUTE_FBLT,
                         PREG_TYPE_NONE, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fbge",   7'b1_00_11_11, 5'b10000, 5'd1, 5'd2, 10'h000,
                         20'h04000, 32'hffff_c000, 1'b0, ROUTE_FBGE,
                         PREG_TYPE_NONE, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    // fli uses IMM_A: {imm[19:0], 12'b0} (e.g., 0x3f800 -> 1.0f = 0x3f80_0000)
    test_instr_all_lanes("fli",    7'b1_10_00_00, 5'd1, 5'b00111, 5'b11110, 10'h000,
                         20'h3f800, 32'h3f80_0000, 1'b0, ROUTE_FLI,
                         PREG_TYPE_FLOAT, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("flhi",   7'b1_10_01_00, 5'd2, 5'b00000, 5'b00000, 10'd11,
                         20'h0000b, 32'h0000_000b, 1'b0, ROUTE_FLHI,
                         PREG_TYPE_FLOAT, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("fcsign", 7'b1_10_10_01, 5'd3, 5'd4, 5'b00000, 10'd2,
                         20'h00002, 32'h0000_0002, 1'b0, ROUTE_FCSIGN,
                         PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_NONE);
    test_instr_all_lanes("fmul",   7'b1_10_11_10, 5'd5, 5'd6, 5'd7, 10'h000,
                         20'h01400, 32'h0000_1400, 1'b0, ROUTE_FMUL,
                         PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("ftoi",   7'b1_01_10_00, 5'd3, 5'd4, 5'd5, 10'h000,
                         20'h01400, 32'h0000_1400, 1'b0, ROUTE_FTOI,
                         PREG_TYPE_INT, PREG_TYPE_FLOAT, PREG_TYPE_NONE);

    // F2: itof, fsqrt, fadd, fsub
    test_instr_all_lanes("itof",  7'b1_10_10_00, 5'd3, 5'd4, 5'd5, 10'h000,
                         20'h01400, 32'h0000_1400, 1'b0, ROUTE_ITOF,
                         PREG_TYPE_FLOAT, PREG_TYPE_INT, PREG_TYPE_NONE);
    test_instr_all_lanes("fsqrt", 7'b1_10_10_10, 5'd5, 5'd6, 5'd7, 10'h000,
                         20'h01c00, 32'h0000_1c00, 1'b0, ROUTE_FSQRT,
                         PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_NONE);
    test_instr_all_lanes("fadd",  7'b1_10_11_00, 5'd7, 5'd8, 5'd9, 10'h000,
                         20'h01c00, 32'h0000_1c00, 1'b0, ROUTE_FADD,
                         PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);
    test_instr_all_lanes("fsub",  7'b1_10_11_01, 5'd10, 5'd11, 5'd12, 10'h000,
                         20'h02800, 32'h0000_2800, 1'b0, ROUTE_FSUB,
                         PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);

    // F3: fdiv
    test_instr_all_lanes("fdiv",  7'b1_10_11_11, 5'd13, 5'd14, 5'd15, 10'h000,
                         20'h03400, 32'h0000_3400, 1'b0, ROUTE_FDIV,
                         PREG_TYPE_FLOAT, PREG_TYPE_FLOAT, PREG_TYPE_FLOAT);

    // nop / halt (routed to EU_NONE so they bypass IQ and enter ROB only; is_store = 0 even for halt!)
    test_instr_all_lanes("nop",   7'b0_00_00_00, 5'd1, 5'd2, 5'd3, 10'h000,
                         20'h10c00, 32'h10c0_0000, 1'b0, ROUTE_NOP,
                         PREG_TYPE_NONE, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("halt",  7'b1_11_11_11, 5'd1, 5'd2, 5'd3, 10'h000,
                         20'h00400, 32'h0000_0400, 1'b0, ROUTE_HALT,
                         PREG_TYPE_NONE, PREG_TYPE_NONE, PREG_TYPE_NONE);

    // Zero register (x0 / f0) checks for rd, rs1, rs2
    test_instr_all_lanes("jal_x0",    7'b0_01_01_00, 5'd0, 5'b00001, 5'b00010, 10'h003,
                         20'h08803, 32'h0000_8803, 1'b0, ROUTE_JAL,
                         PREG_TYPE_NONE, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("add_x0",    7'b0_01_11_00, 5'd0, 5'd0, 5'd0, 10'h000,
                         20'h00000, 32'h0000_0000, 1'b0, ROUTE_ADD,
                         PREG_TYPE_NONE, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("fadd_f0",   7'b1_10_11_00, 5'd0, 5'd0, 5'd0, 10'h000,
                         20'h00000, 32'h0000_0000, 1'b0, ROUTE_FADD,
                         PREG_TYPE_NONE, PREG_TYPE_NONE, PREG_TYPE_NONE);
    test_instr_all_lanes("flw_f0_x0", 7'b0_10_10_00, 5'd0, 5'd0, 5'b00001, 10'h004,
                         20'h00404, 32'h0000_0404, 1'b0, ROUTE_FLW,
                         PREG_TYPE_NONE, PREG_TYPE_NONE, PREG_TYPE_NONE);

    // -------------------------------------------------------------------------
    // Simultaneous multi-lane decode with non-default DISPATCH_W = 3
    // -------------------------------------------------------------------------
    fetchq_valid_3 = 3'b111;
    fetchq_3[0] = mk_entry(mk_instr(7'b0_01_10_01, 5'd3, 5'd4, 5'b00000, 10'd42),
                           16'h0100, 16'h0101, 5'd1, 8'h01, 3'd0);  // addi
    fetchq_3[1] = mk_entry(mk_instr(7'b0_11_11_01, 5'b00010, 5'd1, 5'd5, 10'd7),
                           16'h0101, 16'h0102, 5'd2, 8'h03, 3'd1);  // fsw
    fetchq_3[2] = mk_entry(mk_instr(7'b1_10_10_10, 5'd8, 5'd9, 5'd0, 10'd0),
                           16'h0102, 16'h0103, 5'd3, 8'h07, 3'd2);  // fsqrt
    #1;
    if (br_alive_3[0] !== 8'h01 || br_alive_3[1] !== 8'h03 || br_alive_3[2] !== 8'h07) begin
      $fatal(1, "[w3 br_alive] got %h %h %h", br_alive_3[0], br_alive_3[1], br_alive_3[2]);
    end
    checks++;
    tick();

    if (dec_valid_3 !== 3'b111) begin
      $fatal(1, "[w3] expected dec_valid_3=3'b111, got=%b", dec_valid_3);
    end
    check_uop("w3 lane0 addi", fetchq_3[0], dec_3[0],
              IMM_C, 20'h0002a, 32'h0000_002a, 1'b0, ROUTE_ADDI, 4'b1001);
    check_uop("w3 lane1 fsw",  fetchq_3[1], dec_3[1],
              IMM_D, 20'h00807, 32'h0000_0807, 1'b1, ROUTE_FSW,  4'b1101);
    check_uop("w3 lane2 fsqrt", fetchq_3[2], dec_3[2],
              IMM_C, 20'h00000, 32'h0000_0000, 1'b0, ROUTE_FSQRT, 4'b1010);

    // -------------------------------------------------------------------------
    // FF stage control checks: registered timing, valid mask, stall, resolve, flush
    // -------------------------------------------------------------------------

    // 1. Registered output: changing inputs before posedge must not change outputs
    for (int i = 0; i < W_DEF; i++) prev_def[i] = dec_def[i];
    fetchq_valid_def = 2'b01;
    fetchq_def[0] = mk_entry(mk_instr(7'b0_01_10_01, 5'd1, 5'd2, 5'b00000, 10'd99),
                             16'h0500, 16'h0501, 5'd4, 8'h0f, 3'd2);
    fetchq_def[1] = mk_entry(mk_instr(7'b0_01_11_00, 5'd3, 5'd4, 5'd5, 10'd0),
                             16'h0501, 16'h0502, 5'd5, 8'h1f, 3'd3);
    #1;
    for (int i = 0; i < W_DEF; i++) begin
      if (dec_def[i] !== prev_def[i]) begin
        $fatal(1, "[ff_timing] dec_def[%0d] changed before posedge clk", i);
      end
    end
    checks++;

    // 2. Partial valid + resolve_mask on latch (and comb br_alive / req_alloc before posedge)
    resolve_mask = 8'h03;
    #1;
    if (br_alive_def[0] !== 8'h0c || br_alive_def[1] !== 8'h00) begin
      $fatal(1, "[partial_valid br_alive] expected 0c/00, got %h/%h",
             br_alive_def[0], br_alive_def[1]);
    end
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
    fetchq_def[0] = mk_entry(mk_instr(7'b1_10_11_11, 5'd7, 5'd8, 5'd9, 10'd0),
                             16'h0600, 16'h0601, 5'd6, 8'hff, 3'd4);
    fetchq_def[1] = mk_entry(mk_instr(7'b1_10_11_11, 5'd7, 5'd8, 5'd9, 10'd0),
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
