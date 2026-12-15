`timescale 1ns / 1ps
`default_nettype none

module test_rename_top;
  import types::*;
  import isa::*;
  import ooo_types::*;
  import frontend_pkg::*;
  import uop_types::*;
  import lsu_types::*;

  localparam int DW = ooo_types::DISPATCH_W;
  localparam int TB_NUM_PREG = 8;  // Small enough to easily test freelist exhaustion
  localparam preg_t PREG_NONE = '{typ: PREG_TYPE_NONE, idx: '0};

  logic clk;
  initial clk = 1'b0;
  always #5 clk = ~clk;

  logic rst;
  logic mispredict;
  br_tag_t mis_brtag;
  logic excp;
  brmask_t resolve_mask;

  // FetchQ -> Decoder
  logic [DW-1:0] fetchq_valid;
  fetchq_entry_t fetchq_out[DW];

  // Decoder <-> Rename
  logic [DW-1:0] dec_valid;
  dec_uop_t      dec_uop[DW];
  rf_idx_t       dec_ldst[DW];
  rf_idx_t       rd_reqr[DW];
  rf_idx_t       rs1_reqr[DW];
  rf_idx_t       rs2_reqr[DW];
  logic          snapshot[DW];
  br_tag_t       ss_brtag[DW];
  preg_type_t    req_alloc[DW];

  logic dispatch_stall;
  logic freelist_stall;
  logic rename_stall;

  // IQ
  logic      disp_valid_i[DW];
  disp_uop_t disp_uop_i[DW];
  logic      disp_full_i;
  logic      disp_valid_mem[DW];
  disp_uop_t disp_uop_mem[DW];
  logic      disp_full_mem;
  logic      disp_valid_f[DW];
  disp_uop_t disp_uop_f[DW];
  logic      disp_full_f;

  // LSU
  disp_ldq_t disp_ld[DW];
  ldq_idx_t  disp_ldq_idx[DW];
  logic      disp_ld_full;
  disp_stq_t disp_st[DW];
  stq_idx_t  disp_stq_idx[DW];
  logic      disp_st_full;
  logic      disp_br_valid[DW];
  br_tag_t   disp_br_tag[DW];

  // ROB
  logic          rob_ready;
  rob_row_t      rob_tail;
  preg_t         disp_stale[DW];
  disp_uop_t     disp_uops[DW];
  logic [DW-1:0] disp_valid;
  rf_idx_t       disp_ldst[DW];

  // Commit
  preg_t         req_return[DW];
  rf_idx_t       rmt_comm_key_reqw[DW];
  preg_t         rmt_comm_value_reqw[DW];
  logic [DW-1:0] rmt_comm_valid_reqw;

  decoder #(
      .DISPATCH_W(DW)
  ) u_decoder (
      .clk(clk),
      .rst(rst),
      .flush(mispredict || excp),
      .stall(dispatch_stall),
      .bubble(freelist_stall),
      .resolve_mask(resolve_mask),
      .fetchq_valid(fetchq_valid),
      .fetchq_out(fetchq_out),
      .dec_valid(dec_valid),
      .dec_uop(dec_uop),
      .ldst(dec_ldst),
      .rd_reqr(rd_reqr),
      .rs1_reqr(rs1_reqr),
      .rs2_reqr(rs2_reqr),
      .snapshot(snapshot),
      .ss_brtag(ss_brtag),
      .req_alloc(req_alloc)
  );

  rename_top #(
      .NUM_PHYS_REGS(TB_NUM_PREG),
      .NUM_LOGIC_REGS(64),
      .DISPATCH_W(DW)
  ) dut (
      .clk(clk),
      .rst(rst),
      .mispredict(mispredict),
      .mis_brtag(mis_brtag),
      .excp(excp),
      .rd_reqr(rd_reqr),
      .rs1_reqr(rs1_reqr),
      .rs2_reqr(rs2_reqr),
      .snapshot(snapshot),
      .ss_brtag(ss_brtag),
      .req_alloc(req_alloc),
      .dec_valid_after_FF(dec_valid),
      .dec_uop_after_FF(dec_uop),
      .ldst_after_FF(dec_ldst),
      .dispatch_stall(dispatch_stall),
      .freelist_stall(freelist_stall),
      .rename_stall(rename_stall),
      .disp_valid_i(disp_valid_i),
      .disp_uop_i(disp_uop_i),
      .disp_full_i(disp_full_i),
      .disp_valid_mem(disp_valid_mem),
      .disp_uop_mem(disp_uop_mem),
      .disp_full_mem(disp_full_mem),
      .disp_valid_f(disp_valid_f),
      .disp_uop_f(disp_uop_f),
      .disp_full_f(disp_full_f),
      .disp_ld(disp_ld),
      .disp_ldq_idx(disp_ldq_idx),
      .disp_ld_full(disp_ld_full),
      .disp_st(disp_st),
      .disp_stq_idx(disp_stq_idx),
      .disp_st_full(disp_st_full),
      .disp_br_valid(disp_br_valid),
      .disp_br_tag(disp_br_tag),
      .rob_ready(rob_ready),
      .rob_tail(rob_tail),
      .disp_stale(disp_stale),
      .disp_uops(disp_uops),
      .disp_valid(disp_valid),
      .disp_ldst(disp_ldst),
      .req_return(req_return),
      .rmt_comm_key_reqw(rmt_comm_key_reqw),
      .rmt_comm_value_reqw(rmt_comm_value_reqw),
      .rmt_comm_valid_reqw(rmt_comm_valid_reqw)
  );

  int checks = 0;

  // ISA v3.0 instruction encoders
  function automatic instr_t enc_addi(input logic [4:0] rd, input logic [4:0] rs1, input logic signed [15:0] imm);
    return instr_t'({3'b1_00, 3'b010, imm, rs1, rd});
  endfunction

  function automatic instr_t enc_add(input logic [4:0] rd, input logic [4:0] rs1, input logic [4:0] rs2);
    return instr_t'({3'b1_00, 3'b000, 10'd0, rs2, 1'b0, rs1, rd});
  endfunction

  function automatic instr_t enc_lw1(input logic [4:0] rd, input logic [4:0] rs1, input logic [4:0] rs2);
    return instr_t'({3'b1_00, 3'b110, 10'd0, rs2, 1'b0, rs1, rd});
  endfunction

  function automatic instr_t enc_lw2(input logic [4:0] rd, input logic [4:0] rs1, input logic signed [15:0] ofs);
    return instr_t'({3'b1_00, 3'b111, ofs, rs1, rd});
  endfunction

  function automatic instr_t enc_flw2(input logic [4:0] rd, input logic [4:0] rs1, input logic signed [16:0] ofs);
    return instr_t'({3'b1_10, 2'b11, ofs, rs1, rd});
  endfunction

  function automatic instr_t enc_fsw(input logic [4:0] rs1, input logic [4:0] rs2, input logic signed [17:0] ofs);
    return instr_t'({3'b0_10, 1'b0, ofs[17:6], rs2, ofs[5], rs1, ofs[4:0]});
  endfunction

  function automatic instr_t enc_ftoi(input logic [4:0] rd, input logic [4:0] rs1);
    return instr_t'({3'b1_01, 1'b0, 18'd0, rs1, rd});
  endfunction

  function automatic instr_t enc_itof(input logic [4:0] rd, input logic [4:0] rs1);
    return instr_t'({3'b1_10, 2'b00, 17'd0, rs1, rd});
  endfunction

  function automatic instr_t enc_jal(input logic [4:0] rd, input logic signed [15:0] ofs);
    return instr_t'({3'b1_00, 3'b101, ofs, 5'd0, rd});
  endfunction

  function automatic instr_t enc_jalr(input logic [4:0] rd, input logic [4:0] rs1, input logic signed [15:0] ofs);
    return instr_t'({3'b1_00, 3'b100, ofs, rs1, rd});
  endfunction

  function automatic instr_t enc_fbeq1(input logic [4:0] rs1, input logic [4:0] rs2, input logic signed [13:0] ofs, input fpu_flag_t f1 = FLAG_POS);
    return instr_t'({3'b0_11, 2'b00, 1'b0, ofs[13:7], f1, ofs[6], rs2, ofs[5], rs1, ofs[4:0]});
  endfunction

  function automatic instr_t enc_fadd2(input logic [4:0] rd, input logic [4:0] rs1, input hc_idx_t hc, input fpu_flag_t f1 = FLAG_POS);
    return instr_t'({3'b1_11, 3'b000, 1'b1, 6'd0, f1, hc, 1'b0, rs1, rd});
  endfunction

  function automatic instr_t enc_nop();
    return instr_t'(32'h2000_0000);
  endfunction

  function automatic instr_t enc_halt();
    return instr_t'(32'h0000_0000);
  endfunction

  function automatic fetchq_entry_t mk_entry(
      input instr_t  ins,
      input pc_t     pc_v,
      input brmask_t bm = '0,
      input br_tag_t tag = '0
  );
    fetchq_entry_t e;
    e.instr      = ins;
    e.pc         = pc_v;
    e.predict_pc = pc_v + 16'd1;
    e.ftq_idx    = 5'd1;
    e.brmask     = bm;
    e.brtag      = tag;
    return e;
  endfunction

  task automatic tick();
    @(posedge clk);
    #1;
  endtask

  task automatic clear_ctrl();
    mispredict          = 1'b0;
    mis_brtag           = '0;
    excp                = 1'b0;
    resolve_mask        = '0;
    fetchq_valid        = '0;
    disp_full_i         = 1'b0;
    disp_full_mem       = 1'b0;
    disp_full_f         = 1'b0;
    disp_ld_full        = 1'b0;
    disp_st_full        = 1'b0;
    rob_ready           = 1'b1;
    rob_tail            = 5'd0;
    rmt_comm_valid_reqw = '0;
    for (int i = 0; i < DW; i++) begin
      fetchq_out[i]          = '0;
      disp_ldq_idx[i]        = ldq_idx_t'(i);
      disp_stq_idx[i]        = stq_idx_t'(i + 2);
      req_return[i]          = PREG_NONE;
      rmt_comm_key_reqw[i]   = '0;
      rmt_comm_value_reqw[i] = PREG_NONE;
    end
  endtask

  initial begin
    preg_t p_x3_a, p_x3_b, p_f3, p_x4, p_f4, p_jalr, p_spec;
    logic [$clog2(TB_NUM_PREG):0] snap_head_I, snap_head_F;

    rst = 1'b1;
    clear_ctrl();
    tick();
    rst = 1'b0;

    // 1. After reset: no valid dispatch, pipeline regs = PREG_NONE
    if (disp_valid !== '0 || disp_valid_i[0] || disp_valid_i[1] ||
        disp_valid_mem[0] || disp_valid_f[0] || disp_ld[0].valid || disp_st[0].valid) begin
      $fatal(1, "[reset] unexpected valid dispatch after reset");
    end
    checks++;

    // 2. Intra-packet RAW & WAW bypass on x3:
    //    lane0: addi x3, x0, 14 (imm bits overlap rs2 -> must be PREG_NONE!)
    //    lane1: add  x3, x3, x0 (rs1=x3 -> bypassed p_x3_a, stale=x3 -> bypassed p_x3_a)
    clear_ctrl();
    rob_tail      = 5'd4;
    fetchq_valid  = 2'b11;
    fetchq_out[0] = mk_entry(enc_addi(5'd3, 5'd0, 16'h00fe), 16'h0010);
    fetchq_out[1] = mk_entry(enc_add(5'd3, 5'd3, 5'd0),      16'h0011);
    tick();

    if (disp_valid !== 2'b11 || !disp_valid_i[0] || !disp_valid_i[1] ||
        disp_valid_mem[0] || disp_valid_f[0]) begin
      $fatal(1, "[raw_waw] unexpected disp_valid=%b i=%b%b", disp_valid, disp_valid_i[1], disp_valid_i[0]);
    end
    p_x3_a = disp_uop_i[0].rd;
    p_x3_b = disp_uop_i[1].rd;
    if (p_x3_a.typ !== PREG_TYPE_INT ||
        p_x3_b.typ !== PREG_TYPE_INT || p_x3_a == p_x3_b ||
        disp_uop_i[0].rs1 !== PREG_NONE || disp_uop_i[0].rs2 !== PREG_NONE ||
        disp_stale[0] !== PREG_NONE || disp_ldst[0] !== 6'd3 ||
        disp_uop_i[1].rs1 !== p_x3_a || disp_uop_i[1].rs2 !== PREG_NONE ||
        disp_stale[1] !== p_x3_a || disp_ldst[1] !== 6'd3 ||
        disp_uop_i[0].rob_idx !== '{row: 5'd4, bank: 1'b0} ||
        disp_uop_i[1].rob_idx !== '{row: 5'd4, bank: 1'b1}) begin
      $fatal(1, "[raw_waw] rename/bypass/rob_idx mismatch");
    end
    checks++;

    // 3. Mixed INT/FLOAT (flw2 + fsw) + LSU disp_ld / disp_st / ldq_idx / stq_idx
    clear_ctrl();
    rob_tail        = 5'd5;
    disp_ldq_idx[0] = ldq_idx_t'(2); disp_stq_idx[0] = stq_idx_t'(6);
    disp_ldq_idx[1] = ldq_idx_t'(3); disp_stq_idx[1] = stq_idx_t'(6);
    fetchq_valid    = 2'b11;
    // lane0: flw2 f3, 4(x3) -> rd=f3(F), rs1=x3(I)=p_x3_b, rs2=NONE
    fetchq_out[0]   = mk_entry(enc_flw2(5'd3, 5'd3, 17'sd4), 16'h0012);
    // lane1: fsw f3, 8(x3)  -> rd=NONE(ofs[4:0]=8!), rs1=x3(I)=p_x3_b, rs2=f3(F) bypassed!
    fetchq_out[1]   = mk_entry(enc_fsw(5'd3, 5'd3, 18'sd8),  16'h0013);
    tick();

    p_f3 = disp_uop_mem[0].rd;
    if (!disp_valid_mem[0] || !disp_valid_mem[1] ||
        p_f3.typ !== PREG_TYPE_FLOAT ||
        disp_uop_mem[0].rs1 !== p_x3_b || disp_uop_mem[0].rs2 !== PREG_NONE ||
        disp_ldst[0] !== 6'd35 ||
        !disp_ld[0].valid || disp_st[0].valid ||
        disp_ld[0].rd !== p_f3 || disp_ld[0].rob_idx !== '{row: 5'd5, bank: 1'b0} ||
        disp_uop_mem[0].ldq_idx !== ldq_idx_t'(2) || disp_uop_mem[0].stq_idx !== stq_idx_t'(6) ||
        disp_uop_mem[1].rd !== PREG_NONE || disp_stale[1] !== PREG_NONE ||
        disp_uop_mem[1].rs1 !== p_x3_b || disp_uop_mem[1].rs2 !== p_f3 ||
        disp_ld[1].valid || !disp_st[1].valid ||
        disp_st[1].rob_idx !== '{row: 5'd5, bank: 1'b1} ||
        disp_uop_mem[1].ldq_idx !== ldq_idx_t'(3) || disp_uop_mem[1].stq_idx !== stq_idx_t'(6)) begin
      $fatal(1, "[flw_fsw] mixed INT/FLOAT or LSU dispatch mismatch");
    end
    checks++;

    // 4. ftoi + itof cross-bank bypass, bank isolation, and hc / lw1 v3.0 operand propagation
    clear_ctrl();
    fetchq_valid  = 2'b11;
    // lane0: ftoi x4, f3 -> rd=x4(I), rs1=f3(F)=p_f3
    fetchq_out[0] = mk_entry(enc_ftoi(5'd4, 5'd3), 16'h0014);
    // lane1: itof f4, x4 -> rd=f4(F), rs1=x4(I) bypassed!
    fetchq_out[1] = mk_entry(enc_itof(5'd4, 5'd4), 16'h0015);
    tick();

    p_x4 = disp_uop_f[0].rd;
    p_f4 = disp_uop_f[1].rd;
    if (!disp_valid_f[0] || !disp_valid_f[1] ||
        p_x4.typ !== PREG_TYPE_INT || disp_uop_f[0].rs1 !== p_f3 || disp_ldst[0] !== 6'd4 ||
        p_f4.typ !== PREG_TYPE_FLOAT || disp_uop_f[1].rs1 !== p_x4 || disp_ldst[1] !== 6'd36) begin
      $fatal(1, "[ftoi_itof] cross-bank rename/bypass mismatch");
    end
    checks++;

    // Same 5-bit reg num (5) in FLOAT vs INT: flw2 f5, 0(x0) + add x6, x5, x0 -> NO false bypass!
    clear_ctrl();
    fetchq_valid  = 2'b11;
    fetchq_out[0] = mk_entry(enc_flw2(5'd5, 5'd0, 17'sd0), 16'h0016);
    fetchq_out[1] = mk_entry(enc_add(5'd6, 5'd5, 5'd0),    16'h0017);
    tick();
    if (disp_uop_i[1].rs1 !== PREG_NONE) begin
      $fatal(1, "[bank_iso] false bypass from f5 to x5! got=(%0d,%0d)",
             disp_uop_i[1].rs1.typ, disp_uop_i[1].rs1.idx);
    end
    checks++;

    // v3.0 specific: fadd2 (hc_idx=35 -> lower 5 bits = 3 = f3, must NOT read f3!) + lw1 (rs1=x3, rs2=x4)
    clear_ctrl();
    fetchq_valid  = 2'b11;
    fetchq_out[0] = mk_entry(enc_fadd2(5'd6, 5'd4, 6'd35, FLAG_NEG), 16'h0018);
    fetchq_out[1] = mk_entry(enc_lw1(5'd7, 5'd3, 5'd4),              16'h0019);
    tick();
    if (!disp_valid_f[0] || disp_uop_f[0].rs1 !== p_f4 || disp_uop_f[0].rs2 !== PREG_NONE ||
        disp_uop_f[0].hc_sel !== HC_RS2 || disp_uop_f[0].hc_idx !== 6'd35 ||
        disp_uop_f[0].flag1 !== FLAG_NEG || disp_uop_f[0].flag2 !== FLAG_POS ||
        !disp_valid_mem[1] || disp_uop_mem[1].rs1 !== p_x3_b || disp_uop_mem[1].rs2 !== p_x4 ||
        disp_uop_mem[1].fu_op !== FU_OP_LOAD_REG || !disp_ld[1].valid || disp_st[1].valid) begin
      $fatal(1, "[v3_hc_lw1] fadd2/lw1 dispatch field mismatch");
    end
    checks++;

    // 5. nop / halt (EU_NONE -> ROB only, no IQ, no LSU, no preg alloc) + relaxed stall
    rst = 1'b1;
    clear_ctrl();
    tick();
    rst = 1'b0;

    snap_head_I = dut.u_freelist.head_ptr_I;
    snap_head_F = dut.u_freelist.head_ptr_F;
    clear_ctrl();
    fetchq_valid  = 2'b11;
    fetchq_out[0] = mk_entry(enc_nop(),  16'h0020);
    fetchq_out[1] = mk_entry(enc_halt(), 16'h0021);
    tick();

    // Even if all IQs and LSU are full, nop/halt only need rob_ready!
    disp_full_i   = 1'b1;
    disp_full_mem = 1'b1;
    disp_full_f   = 1'b1;
    disp_ld_full  = 1'b1;
    disp_st_full  = 1'b1;
    #1;
    if (dispatch_stall !== 1'b0 || disp_valid !== 2'b11 ||
        disp_valid_i[0] || disp_valid_i[1] || disp_valid_mem[0] || disp_valid_f[0] ||
        disp_uops[0].dest_eu !== EU_NONE || disp_uops[0].dest_fu !== FU_NOP ||
        disp_uops[1].dest_eu !== EU_NONE || disp_uops[1].dest_fu !== FU_HALT ||
        disp_uops[0].rd !== PREG_NONE || disp_stale[0] !== PREG_NONE ||
        dut.u_freelist.head_ptr_I !== snap_head_I ||
        dut.u_freelist.head_ptr_F !== snap_head_F) begin
      $fatal(1, "[nop_halt] unexpected routing/stall/alloc");
    end
    // With rob_ready=0, nop/halt MUST stall!
    rob_ready = 1'b0;
    #1;
    if (dispatch_stall !== 1'b1 || disp_valid !== 2'b00) begin
      $fatal(1, "[nop_halt_rob_full] expected stall when !rob_ready");
    end
    checks++;

    // 6. Per-resource dispatch_stall relaxation & disp_br_valid (JAL vs FBEQ1/JALR)
    clear_ctrl();
    fetchq_valid  = 2'b11;
    // lane0: jal x0, +8 (NO brtag -> disp_br_valid=0, rd=x0 -> no alloc)
    fetchq_out[0] = mk_entry(enc_jal(5'd0, 16'sd8), 16'h0030, 8'h00, 3'd0);
    // lane1: fbeq1 f1, f2, +16 (has brtag 4 -> disp_br_valid=1, tag=4, no alloc)
    fetchq_out[1] = mk_entry(enc_fbeq1(5'd1, 5'd2, 14'sd16, FLAG_ABS), 16'h0031, 8'h00, 3'd4);
    tick();

    // LDQ/STQ/IQ_MEM full must NOT stall [JAL(I), FBEQ1(F)]!
    disp_ld_full  = 1'b1;
    disp_st_full  = 1'b1;
    disp_full_mem = 1'b1;
    #1;
    if (dispatch_stall !== 1'b0 || disp_valid !== 2'b11 ||
        disp_br_valid[0] !== 1'b0 || disp_br_valid[1] !== 1'b1 || disp_br_tag[1] !== 3'd4 ||
        disp_uops[0].is_branch !== 1'b0 || disp_uops[1].is_branch !== 1'b1 ||
        disp_uops[1].is_cond_branch !== 1'b1 || disp_uops[1].flag1 !== FLAG_ABS ||
        disp_uops[0].rd !== PREG_NONE || disp_uops[1].rd !== PREG_NONE) begin
      $fatal(1, "[relax_and_br] got stall=%b br=%b%b tag1=%0d",
             dispatch_stall, disp_br_valid[1], disp_br_valid[0], disp_br_tag[1]);
    end
    checks++;

    // Load-only packet: STQ full must NOT stall, LDQ full MUST stall & resolve_mask applies while held
    clear_ctrl();
    fetchq_valid  = 2'b01;
    fetchq_out[0] = mk_entry(enc_lw2(5'd1, 5'd0, 16'sd0), 16'h0040, 8'h03, 3'd0);
    tick();

    disp_st_full = 1'b1;
    disp_full_i  = 1'b1;
    disp_full_f  = 1'b1;
    #1;
    if (dispatch_stall !== 1'b0 || !disp_ld[0].valid || disp_st[0].valid) begin
      $fatal(1, "[ld_relax] load unnecessarily stalled by st/i/f full");
    end
    disp_ld_full = 1'b1;
    resolve_mask = 8'h01;
    #1;
    if (dispatch_stall !== 1'b1 || rename_stall !== 1'b1 || disp_valid !== 2'b00 || disp_ld[0].valid) begin
      $fatal(1, "[ld_stall] load failed to stall on disp_ld_full");
    end
    tick();  // held in Stage 2, brmask bit 0 cleared
    disp_ld_full = 1'b0;
    resolve_mask = '0;
    #1;
    if (disp_valid !== 2'b01 || disp_uop_mem[0].pc !== 16'h0040 || disp_uop_mem[0].brmask !== 8'h02) begin
      $fatal(1, "[ld_held_resolve] got valid=%b pc=%h brmask=%h",
             disp_valid, disp_uop_mem[0].pc, disp_uop_mem[0].brmask);
    end
    checks++;

    // 7. Stage 1 / Stage 2 stall separation (freelist_stall=1 while dispatch_stall=0):
    rst = 1'b1;
    clear_ctrl();
    tick();
    rst = 1'b0;

    for (int c = 0; c < 4; c++) begin
      clear_ctrl();
      fetchq_valid  = 2'b11;
      fetchq_out[0] = mk_entry(enc_addi(5'(1 + c * 2), 5'd0, 16'sd1), 16'h0100 + pc_t'(c * 2));
      fetchq_out[1] = mk_entry(enc_addi(5'(2 + c * 2), 5'd0, 16'sd1), 16'h0101 + pc_t'(c * 2));
      tick();
    end

    fetchq_valid  = 2'b11;
    fetchq_out[0] = mk_entry(enc_addi(5'd10, 5'd0, 16'sd1), 16'h0108);
    fetchq_out[1] = mk_entry(enc_addi(5'd11, 5'd0, 16'sd1), 16'h0109);
    #1;
    if (dispatch_stall !== 1'b0 || freelist_stall !== 1'b1 || rename_stall !== 1'b1 ||
        disp_valid !== 2'b11 || disp_uop_i[0].pc !== 16'h0106 || disp_uop_i[1].pc !== 16'h0107) begin
      $fatal(1, "[s1_s2_sep] expected Stage 2 to drain during freelist_stall! dstall=%b fstall=%b rstall=%b valid=%b",
             dispatch_stall, freelist_stall, rename_stall, disp_valid);
    end
    checks++;

    tick();
    if (dec_valid !== 2'b00 || disp_valid !== 2'b00 || dut.u_rmt.rmt_entry[10] !== PREG_NONE) begin
      $fatal(1, "[s1_bubble] expected bubble in Stage 2 and frozen RMT, got dec_valid=%b", dec_valid);
    end
    checks++;

    // 8. Mispredict recovery: jalr (tag 1) own rd stays, younger lane's rd freed & RMT restored
    rst = 1'b1;
    clear_ctrl();
    tick();
    rst = 1'b0;

    clear_ctrl();
    fetchq_valid  = 2'b11;
    fetchq_out[0] = mk_entry(enc_jalr(5'd2, 5'd0, 16'sd0), 16'h0200, 8'h00, 3'd1);
    fetchq_out[1] = mk_entry(enc_addi(5'd5, 5'd0, 16'sd9), 16'h0201, 8'h02, 3'd0);
    tick();
    p_jalr = disp_uop_i[0].rd;
    p_spec = disp_uop_i[1].rd;
    if (!disp_br_valid[0] || disp_br_tag[0] !== 3'd1 || disp_br_valid[1] ||
        disp_uop_i[0].is_branch !== 1'b1 || disp_uop_i[0].is_cond_branch !== 1'b0) begin
      $fatal(1, "[jalr_br] expected disp_br_valid[0]=1 tag=1");
    end

    clear_ctrl();
    mispredict = 1'b1;
    mis_brtag  = 3'd1;
    #1;
    if (disp_valid !== 2'b00 || disp_valid_i[0] || disp_valid_i[1]) begin
      $fatal(1, "[mis_suppress] disp_valid must be 0 during mispredict");
    end
    tick();

    if (dut.u_rmt.rmt_entry[2] !== p_jalr || dut.u_rmt.rmt_entry[5] !== PREG_NONE ||
        dut.u_freelist.head_ptr_I !== 4'd1 ||
        dut.u_freelist.count_I !== 4'd7) begin
      $fatal(1, "[mis_recov] jalr/spec recovery mismatch (head_I=%0d count_I=%0d)",
             dut.u_freelist.head_ptr_I, dut.u_freelist.count_I);
    end
    checks++;

    // 9. excp recovery: commit x2=p_jalr, allocate speculative x6 (reuses p_spec), then excp -> only p_jalr remains
    clear_ctrl();
    rmt_comm_valid_reqw    = 2'b01;
    rmt_comm_key_reqw[0]   = 6'd2;
    rmt_comm_value_reqw[0] = p_jalr;
    fetchq_valid           = 2'b01;
    fetchq_out[0]          = mk_entry(enc_addi(5'd6, 5'd0, 16'sd1), 16'h0202);
    tick();
    if (disp_uop_i[0].rd !== p_spec) begin
      $fatal(1, "[mis_reuse] expected p_spec (%0d) to be re-allocated after mispredict, got %0d",
             p_spec.idx, disp_uop_i[0].rd.idx);
    end

    clear_ctrl();
    excp = 1'b1;
    tick();
    if (dec_valid !== 2'b00 || disp_valid !== 2'b00 ||
        dut.u_rmt.rmt_entry[2] !== p_jalr || dut.u_rmt.rmt_entry[6] !== PREG_NONE ||
        dut.u_freelist.head_ptr_I !== 4'd1 ||
        dut.u_freelist.count_I !== 4'd7) begin
      $fatal(1, "[excp_recov] excp recovery mismatch (head_I=%0d count_I=%0d)",
             dut.u_freelist.head_ptr_I, dut.u_freelist.count_I);
    end
    checks++;

    $display("PASS: test_rename_top (%0d checks)", checks);
    $finish;
  end
endmodule

`default_nettype wire
