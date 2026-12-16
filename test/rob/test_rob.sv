`timescale 1ns / 1ps
`default_nettype none

module test_rob;
  import types::*;
  import isa::*;
  import ooo_types::*;
  import frontend_pkg::*;
  import uop_types::*;
  import rob_types::*;

  localparam int WB_W = 6;
  localparam int ROB_BANK_W = (DISPATCH_W > 1) ? $clog2(DISPATCH_W) : 1;
  localparam int GHR_SIZE_W = $clog2(FETCH_W + 1);
  localparam preg_t PREG_NONE = '{typ: PREG_TYPE_NONE, idx: '0};

  logic clk;
  logic rst = 1'b1;
  initial clk = 1'b0;
  always #5 clk = ~clk;

  br_update_t br_update = '0;
  logic excp;
  pc_t excp_pc;
  logic ready;
  logic valid;
  rob_row_t rob_tail_o;

  logic [DISPATCH_W-1:0] dis_mask = '0;
  disp_uop_t dis_uops[DISPATCH_W];
  rf_idx_t dis_ldst[DISPATCH_W];
  preg_t dis_stale_pdst[DISPATCH_W];

  complete_t wb_comp[WB_W];
  load_violation_t load_violation[DISPATCH_W];
  logic stq_store_done = 1'b1;
  logic commit_ld[DISPATCH_W];
  logic commit_st[DISPATCH_W];

  logic [DISPATCH_W-1:0] com_mask;
  rf_idx_t com_ldst[DISPATCH_W];
  preg_t com_rd[DISPATCH_W];
  logic [DISPATCH_W-1:0] com_rd_valid;
  preg_t com_stale_pdst[DISPATCH_W];

  fetch_lane_t ftq_head_pc_lsb;
  fetch_lane_t ftq_head_last_br_lane;
  logic ftq_pop;
  ghr_push_t ghr_push_comm;
  logic [FETCH_W-1:0] gshare_upd_taken;
  logic [FETCH_W-1:0] gshare_upd_valid;

  logic halted;
  pc_t com_pc[DISPATCH_W];

  // Real FTQ instance for end-to-end FTQ + ROB verification
  ftq_data_t ftq_din = '0;
  logic ftq_push = 1'b0;
  ftq_idx_t ftq_next_idx;
  ftq_data_t ftq_resp_redirect;
  ftq_data_t ftq_head_dout;
  logic ftq_full;

  ftq u_ftq (
      .clk(clk),
      .rst(rst || excp),
      .din(ftq_din),
      .push(ftq_push),
      .next_ftq_idx(ftq_next_idx),
      .ftq_idx_req_redirect(br_update.ftq_idx),
      .ftq_resp_redirect(ftq_resp_redirect),
      .ftq_head_dout(ftq_head_dout),
      .pop(ftq_pop),
      .full(ftq_full),
      .restore_en(!excp && br_update.mispredict),
      .restore_pc_lsb(br_update.pc[FETCH_LANE_W-1:0])
  );

  assign ftq_head_pc_lsb       = ftq_head_dout.pc[FETCH_LANE_W-1:0];
  assign ftq_head_last_br_lane = ftq_head_dout.last_br_lane;

  rob #(
      .DISPATCH_W(DISPATCH_W),
      .WB_W(WB_W)
  ) dut (
      .clk(clk),
      .rst(rst),
      .br_update(br_update),
      .excp(excp),
      .excp_pc(excp_pc),
      .ready(ready),
      .valid(valid),
      .rob_tail_o(rob_tail_o),
      .dis_mask(dis_mask),
      .dis_uops(dis_uops),
      .dis_ldst(dis_ldst),
      .dis_stale_pdst(dis_stale_pdst),
      .wb_comp(wb_comp),
      .load_violation(load_violation),
      .stq_store_done(stq_store_done),
      .commit_ld(commit_ld),
      .commit_st(commit_st),
      .com_mask(com_mask),
      .com_ldst(com_ldst),
      .com_rd(com_rd),
      .com_rd_valid(com_rd_valid),
      .com_stale_pdst(com_stale_pdst),
      .ftq_head_pc_lsb(ftq_head_pc_lsb),
      .ftq_head_last_br_lane(ftq_head_last_br_lane),
      .ftq_pop(ftq_pop),
      .ghr_push_comm(ghr_push_comm),
      .gshare_upd_taken(gshare_upd_taken),
      .gshare_upd_valid(gshare_upd_valid),
      .halted(halted),
      .com_pc(com_pc)
  );

  int checks = 0;

  task automatic check_cond(input bit cond, input string msg);
    checks++;
    if (!cond) begin
      $fatal(1, "[FAIL] %s", msg);
    end
  endtask

  task automatic clear_inputs();
    br_update = '0;
    dis_mask  = '0;
    ftq_push  = 1'b0;
    ftq_din   = '0;
    for (int i = 0; i < DISPATCH_W; i++) begin
      dis_uops[i]       = '0;
      dis_ldst[i]       = '0;
      dis_stale_pdst[i] = PREG_NONE;
      load_violation[i] = '0;
    end
    for (int i = 0; i < WB_W; i++) begin
      wb_comp[i] = '0;
    end
    #1;
  endtask

  task automatic tick();
    @(posedge clk);
    #1;
  endtask

  task automatic do_reset();
    clear_inputs();
    stq_store_done = 1'b1;
    rst = 1'b1;
    tick();
    tick();
    rst = 1'b0;
    #1;
  endtask

  function automatic preg_t mk_preg(input preg_type_t typ, input int idx);
    return '{typ: typ, idx: preg_idx_t'(idx)};
  endfunction

  function automatic disp_uop_t mk_alu(
      input pc_t pc,
      input preg_t rd,
      input brmask_t brmask = '0
  );
    disp_uop_t u;
    u         = '0;
    u.pc      = pc;
    u.rd      = rd;
    u.brmask  = brmask;
    u.dest_eu = EU_I;
    u.dest_fu = FU_IARITH;
    return u;
  endfunction

  function automatic disp_uop_t mk_falu(
      input pc_t pc,
      input preg_t rd,
      input brmask_t brmask = '0
  );
    disp_uop_t u;
    u         = '0;
    u.pc      = pc;
    u.rd      = rd;
    u.brmask  = brmask;
    u.dest_eu = EU_F_2;
    u.dest_fu = FU_FADD;
    return u;
  endfunction

  function automatic disp_uop_t mk_load(
      input pc_t pc,
      input preg_t rd,
      input brmask_t brmask = '0
  );
    disp_uop_t u;
    u          = '0;
    u.pc       = pc;
    u.rd       = rd;
    u.brmask   = brmask;
    u.dest_eu  = EU_MEM;
    u.dest_fu  = FU_MEM;
    u.is_store = 1'b0;
    return u;
  endfunction

  function automatic disp_uop_t mk_store(
      input pc_t pc,
      input brmask_t brmask = '0
  );
    disp_uop_t u;
    u          = '0;
    u.pc       = pc;
    u.rd       = PREG_NONE;
    u.brmask   = brmask;
    u.dest_eu  = EU_MEM;
    u.dest_fu  = FU_MEM;
    u.is_store = 1'b1;
    return u;
  endfunction

  function automatic disp_uop_t mk_beq(
      input pc_t pc,
      input bit pred_taken,
      input brmask_t brmask = '0
  );
    disp_uop_t u;
    u                = '0;
    u.pc             = pc;
    u.predict_pc     = pred_taken ? (pc + pc_t'(16'h0010)) : (pc + pc_t'(1));
    u.rd             = PREG_NONE;
    u.brmask         = brmask;
    u.dest_eu        = EU_I;
    u.dest_fu        = FU_IBR;
    u.fu_op          = FU_OP_BEQ;
    u.is_branch      = 1'b1;
    u.is_cond_branch = 1'b1;
    return u;
  endfunction

  function automatic disp_uop_t mk_fbeq(
      input pc_t pc,
      input bit pred_taken,
      input brmask_t brmask = '0
  );
    disp_uop_t u;
    u                = '0;
    u.pc             = pc;
    u.predict_pc     = pred_taken ? (pc + pc_t'(16'h0020)) : (pc + pc_t'(1));
    u.rd             = PREG_NONE;
    u.brmask         = brmask;
    u.dest_eu        = EU_F_1;
    u.dest_fu        = FU_FBR;
    u.fu_op          = FU_OP_FBEQ;
    u.is_branch      = 1'b1;
    u.is_cond_branch = 1'b1;
    return u;
  endfunction

  function automatic disp_uop_t mk_jalr(
      input pc_t pc,
      input preg_t rd,
      input brmask_t brmask = '0
  );
    disp_uop_t u;
    u                = '0;
    u.pc             = pc;
    u.predict_pc     = pc + pc_t'(16'h0030);
    u.rd             = rd;
    u.brmask         = brmask;
    u.dest_eu        = EU_I;
    u.dest_fu        = FU_IBR;
    u.fu_op          = FU_OP_JALR;
    u.is_branch      = 1'b1;
    u.is_cond_branch = 1'b0;
    return u;
  endfunction

  function automatic disp_uop_t mk_jal(
      input pc_t pc,
      input preg_t rd,
      input brmask_t brmask = '0
  );
    disp_uop_t u;
    u                = '0;
    u.pc             = pc;
    u.predict_pc     = pc + pc_t'(16'h0040);
    u.rd             = rd;
    u.brmask         = brmask;
    u.dest_eu        = EU_I;
    u.dest_fu        = FU_IBR;
    u.fu_op          = FU_OP_JAL;
    u.is_branch      = 1'b0;
    u.is_cond_branch = 1'b0;
    return u;
  endfunction

  function automatic disp_uop_t mk_nop(input pc_t pc, input brmask_t brmask = '0);
    disp_uop_t u;
    u         = '0;
    u.pc      = pc;
    u.rd      = PREG_NONE;
    u.brmask  = brmask;
    u.dest_eu = EU_NONE;
    u.dest_fu = FU_NOP;
    return u;
  endfunction

  function automatic disp_uop_t mk_halt(input pc_t pc, input brmask_t brmask = '0);
    disp_uop_t u;
    u         = '0;
    u.pc      = pc;
    u.rd      = PREG_NONE;
    u.brmask  = brmask;
    u.dest_eu = EU_NONE;
    u.dest_fu = FU_HALT;
    return u;
  endfunction

  function automatic rob_idx_t mk_ridx(input int row, input int bank);
    return '{row: rob_row_t'(row), bank: ROB_BANK_W'(bank)};
  endfunction

  // =========================================================================
  // 1. Reset & idle state
  // =========================================================================
  task automatic test_reset_state();
    do_reset();
    check_cond(valid === 1'b0, "reset: valid==0");
    check_cond(ready === 1'b1, "reset: ready==1");
    check_cond(excp === 1'b0, "reset: excp==0");
    check_cond(excp_pc === 16'd0, "reset: excp_pc==0");
    check_cond(halted === 1'b0, "reset: halted==0");
    check_cond(rob_tail_o === rob_row_t'(0), "reset: rob_tail==0");
    check_cond(com_mask === 2'b00, "reset: com_mask==0");
    check_cond(com_rd_valid === 2'b00, "reset: com_rd_valid==0");
    check_cond(com_rd[0] === PREG_NONE && com_rd[1] === PREG_NONE, "reset: com_rd==NONE");
    check_cond(com_stale_pdst[0] === PREG_NONE && com_stale_pdst[1] === PREG_NONE,
               "reset: com_stale_pdst==NONE");
    check_cond(ftq_pop === 1'b0, "reset: ftq_pop==0");
    check_cond(gshare_upd_valid === '0, "reset: gshare_upd_valid==0");
    check_cond(ghr_push_comm.size === '0 && ghr_push_comm.taken === '0, "reset: ghr_push_comm==0");
    $display("PASS: 1. reset & idle state");
  endtask

  // =========================================================================
  // 2. Basic dispatch, OOO WB, in-order/partial commit, gating, NOP, LSU
  // =========================================================================
  task automatic test_basic_commit();
    do_reset();

    // Row 0: [ADD(pc=0x10), FADD(pc=0x11)]
    dis_mask = 2'b11;
    dis_uops[0] = mk_alu(16'h0010, mk_preg(PREG_TYPE_INT, 5));
    dis_ldst[0] = 6'd1;
    dis_stale_pdst[0] = mk_preg(PREG_TYPE_INT, 1);
    dis_uops[1] = mk_falu(16'h0011, mk_preg(PREG_TYPE_FLOAT, 7));
    dis_ldst[1] = 6'd34;
    dis_stale_pdst[1] = mk_preg(PREG_TYPE_FLOAT, 2);
    tick();
    clear_inputs();

    check_cond(valid === 1'b1, "basic: valid==1 after disp");
    check_cond(rob_tail_o === rob_row_t'(1), "basic: rob_tail==1");
    check_cond(com_mask === 2'b00, "basic: busy blocks commit");
    check_cond(com_stale_pdst[0] === PREG_NONE && com_stale_pdst[1] === PREG_NONE,
               "basic: stale_pdst gated while busy");
    check_cond(com_rd_valid === 2'b00, "basic: com_rd_valid gated while busy");

    // Complete bank 1 first -> must not commit out-of-order
    wb_comp[3] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
    tick();
    clear_inputs();
    check_cond(com_mask === 2'b00, "basic: bank1 done alone cannot commit before bank0");

    // Complete bank 0 -> next cycle both commit together
    wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
    tick();
    clear_inputs();
    check_cond(com_mask === 2'b11, "basic: both lanes commit together");
    check_cond(com_rd_valid === 2'b11, "basic: com_rd_valid==11");
    check_cond(com_rd[0] === mk_preg(PREG_TYPE_INT, 5), "basic: com_rd[0]");
    check_cond(com_rd[1] === mk_preg(PREG_TYPE_FLOAT, 7), "basic: com_rd[1]");
    check_cond(com_ldst[0] === 6'd1 && com_ldst[1] === 6'd34, "basic: com_ldst");
    check_cond(com_stale_pdst[0] === mk_preg(PREG_TYPE_INT, 1), "basic: com_stale[0]");
    check_cond(com_stale_pdst[1] === mk_preg(PREG_TYPE_FLOAT, 2), "basic: com_stale[1]");
    check_cond(com_pc[0] === 16'h0010 && com_pc[1] === 16'h0011, "basic: com_pc");
    check_cond(!commit_ld[0] && !commit_ld[1] && !commit_st[0] && !commit_st[1],
               "basic: non-mem commit_ld/st==0");
    tick();
    check_cond(valid === 1'b0, "basic: empty after commit");

    // Partial commit: Row 1 = [LW, SW]
    dis_mask = 2'b11;
    dis_uops[0] = mk_load(16'h0020, mk_preg(PREG_TYPE_INT, 9));
    dis_ldst[0] = 6'd3;
    dis_stale_pdst[0] = mk_preg(PREG_TYPE_INT, 4);
    dis_uops[1] = mk_store(16'h0021);
    dis_ldst[1] = 6'd0;
    dis_stale_pdst[1] = PREG_NONE;
    tick();
    clear_inputs();

    // Complete LW only
    wb_comp[1] = '{valid: 1'b1, rob_idx: mk_ridx(1, 0)};
    tick();
    clear_inputs();
    check_cond(com_mask === 2'b01, "partial: only bank0 commits");
    check_cond(commit_ld[0] === 1'b1 && commit_ld[1] === 1'b0, "partial: commit_ld");
    check_cond(commit_st[0] === 1'b0 && commit_st[1] === 1'b0, "partial: commit_st==0");
    check_cond(com_stale_pdst[0] === mk_preg(PREG_TYPE_INT, 4) && com_stale_pdst[1] === PREG_NONE,
               "partial: bank1 stale masked");
    tick();
    check_cond(valid === 1'b1, "partial: row1 still valid waiting for bank1");
    check_cond(com_mask === 2'b00, "partial: bank1 still busy");

    // Complete SW via port 5 (complete_st)
    wb_comp[5] = '{valid: 1'b1, rob_idx: mk_ridx(1, 1)};
    tick();
    clear_inputs();
    check_cond(com_mask === 2'b10, "partial: bank1 commits alone");
    check_cond(commit_st[1] === 1'b1 && commit_st[0] === 1'b0, "partial: commit_st[1]");
    check_cond(com_rd_valid === 2'b00, "partial: SW has rd_valid==0");
    tick();
    check_cond(valid === 1'b0, "partial: row1 popped cleanly");

    // NOP commits immediately without WB
    dis_mask = 2'b01;
    dis_uops[0] = mk_nop(16'h0030);
    tick();
    clear_inputs();
    check_cond(com_mask === 2'b01, "nop: commits immediately");
    check_cond(com_rd_valid === 2'b00, "nop: rd_valid==0");
    tick();
    check_cond(valid === 1'b0, "nop: empty after commit");

    $display("PASS: 2. basic dispatch, OOO WB, partial commit, gating, NOP, LSU");
  endtask

  // =========================================================================
  // 3. Full boundary, ready guard, and wrap-around
  // =========================================================================
  task automatic test_full_and_wrap();
    do_reset();

    // Fill ROB_SIZE-1 = 31 rows
    for (int r = 0; r < ROB_SIZE - 1; r++) begin
      check_cond(ready === 1'b1, $sformatf("full: ready before row %0d", r));
      dis_mask = 2'b11;
      dis_uops[0] = mk_alu(pc_t'(32'h0100 + r * 2), mk_preg(PREG_TYPE_INT, 1));
      dis_uops[1] = mk_alu(pc_t'(32'h0101 + r * 2), mk_preg(PREG_TYPE_INT, 2));
      tick();
    end
    clear_inputs();

    check_cond(ready === 1'b0, "full: ready==0 at 31 rows");
    check_cond(valid === 1'b1, "full: valid==1 at 31 rows");
    check_cond(rob_tail_o === rob_row_t'(ROB_SIZE - 1), "full: tail==31");

    // Attempt illegal dispatch while !ready -> must be ignored by ready guard
    dis_mask = 2'b11;
    dis_uops[0] = mk_alu(16'hDEAD, mk_preg(PREG_TYPE_INT, 3));
    dis_uops[1] = mk_alu(16'hBEEF, mk_preg(PREG_TYPE_INT, 4));
    tick();
    clear_inputs();
    check_cond(ready === 1'b0, "full guard: still ready==0");
    check_cond(valid === 1'b1, "full guard: still valid==1 (not wrapped into empty)");
    check_cond(rob_tail_o === rob_row_t'(ROB_SIZE - 1), "full guard: tail unchanged");
    check_cond(com_pc[0] === 16'h0100, "full guard: head entry intact");

    // Drain all 31 rows
    for (int r = 0; r < ROB_SIZE - 1; r++) begin
      wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(r, 0)};
      wb_comp[1] = '{valid: 1'b1, rob_idx: mk_ridx(r, 1)};
      tick();
      clear_inputs();
      check_cond(com_mask === 2'b11, $sformatf("drain: row %0d commit", r));
      check_cond(com_pc[0] === pc_t'(32'h0100 + r * 2), $sformatf("drain: row %0d pc0", r));
      tick();
    end
    check_cond(valid === 1'b0 && ready === 1'b1, "drain: empty & ready");

    // Wrap-around across row 31 -> 0 -> 1
    for (int k = 0; k < 4; k++) begin
      int exp_row = (ROB_SIZE - 1 + k) % ROB_SIZE;
      check_cond(rob_tail_o === rob_row_t'(exp_row), $sformatf("wrap: tail==%0d", exp_row));
      dis_mask = 2'b01;
      dis_uops[0] = mk_nop(pc_t'(32'h0200 + k));
      tick();
      clear_inputs();
      check_cond(com_mask === 2'b01 && com_pc[0] === pc_t'(32'h0200 + k), "wrap: commit");
      tick();
    end
    check_cond(valid === 1'b0, "wrap: empty after wrap commits");
    $display("PASS: 3. full boundary, ready guard, and wrap-around");
  endtask

  // =========================================================================
  // 4. Branch resolve & mispredict kill, tail rewind, br_taken override
  // =========================================================================
  task automatic test_branch_resolve_and_mispredict();
    do_reset();

    // Push FTQ entry for Row 0 bank 0 (BEQ at pc=0x40, lane 0)
    ftq_push = 1'b1;
    ftq_din  = '{pc: 16'h0040, last_br_lane: 1'b0, bp_data: '{gshare_idx: 7'd5, default: '0}};
    // Row 0: [BEQ(pc=0x40, pred NT, brmask=bit2), ADD(pc=0x41, brmask=bit2|bit0)]
    // Resolve bit2 simultaneously on dispatch!
    br_update.resolve_mask = 8'b0000_0100;
    dis_mask = 2'b11;
    dis_uops[0] = mk_beq(16'h0040, 1'b0, 8'b0000_0100);
    dis_uops[1] = mk_alu(16'h0041, mk_preg(PREG_TYPE_INT, 10), 8'b0000_0101);
    tick();
    clear_inputs();

    // Row 1: [ADD(brmask=bit0), LW(brmask=bit0)]
    dis_mask = 2'b11;
    dis_uops[0] = mk_alu(16'h0042, mk_preg(PREG_TYPE_INT, 11), 8'b0000_0001);
    dis_uops[1] = mk_load(16'h0043, mk_preg(PREG_TYPE_INT, 12), 8'b0000_0001);
    tick();
    clear_inputs();
    check_cond(rob_tail_o === rob_row_t'(2), "br: tail==2 before mispredict");

    // Mispredict BEQ at (0, 0): kill bit0 (and bit2 which was already resolved on Row 0!),
    // actual taken=1, AND WB completes BEQ in the same cycle.
    br_update.mispredict = 1'b1;
    br_update.kill_mask  = 8'b0000_0101;  // bit2 would kill Row 0 bank 0 if resolve failed!
    br_update.taken      = 1'b1;
    br_update.pc         = 16'h0040;
    br_update.rob_idx    = mk_ridx(0, 0);
    br_update.ftq_idx    = 5'd0;
    wb_comp[0]           = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
    #1;
    check_cond(com_mask === 2'b00, "br: com_mask suppressed during mispredict cycle");
    tick();
    clear_inputs();

    // Tail rewound to row 0 + 1 = 1; bank 1 of row 0 killed; bank 0 survived with br_taken=1
    check_cond(rob_tail_o === rob_row_t'(1), "br: tail rewound to 1");
    check_cond(valid === 1'b1, "br: ROB non-empty (mispredicted branch remains)");
    check_cond(com_mask === 2'b01, "br: only bank0 (BEQ) commits; bank1 was killed");
    check_cond(gshare_upd_valid === FETCH_W'(1) && gshare_upd_taken === FETCH_W'(1),
               "br: gshare trained with overridden br_taken=1");
    check_cond(ghr_push_comm.size === GHR_SIZE_W'(1) && ghr_push_comm.taken === FETCH_W'(1),
               "br: ghr_push_comm has overridden br_taken=1");
    check_cond(ftq_pop === 1'b1, "br: ftq_pop on BEQ commit");
    tick();
    check_cond(valid === 1'b0, "br: empty after BEQ commits");
    check_cond(u_ftq.ptr_head === u_ftq.ptr_tail, "br: FTQ empty after pop");
    $display("PASS: 4. branch resolve & mispredict kill, tail rewind, br_taken override");
  endtask

  // =========================================================================
  // 5. Load violation combinational check & 1-cycle FF excp/excp_pc pulse
  // =========================================================================
  task automatic test_load_violation();
    // --- 5a: Violating load at bank 0 ---
    do_reset();
    dis_mask = 2'b11;
    dis_uops[0] = mk_load(16'h0100, mk_preg(PREG_TYPE_INT, 5));
    dis_uops[1] = mk_alu(16'h0101, mk_preg(PREG_TYPE_INT, 6));
    tick();
    clear_inputs();

    wb_comp[1] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
    wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
    tick();
    clear_inputs();

    // Assert load_violation[0] in the very cycle bank 0 is ready to commit
    load_violation[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
    #1;
    check_cond(com_mask === 2'b00, "lv5a: bank0 commit suppressed immediately");
    check_cond(excp === 1'b0, "lv5a: excp is FF (still 0 during detection cycle)");
    tick();
    // Next cycle: excp FF pulse == 1
    check_cond(excp === 1'b1, "lv5a: excp==1 (FF pulse)");
    check_cond(excp_pc === 16'h0100, "lv5a: excp_pc==0x0100");
    check_cond(com_mask === 2'b00, "lv5a: com_mask==0 during excp cycle");
    clear_inputs();
    tick();
    // Following cycle: 1-cycle pulse cleared & ROB flushed
    check_cond(excp === 1'b0 && excp_pc === 16'd0, "lv5a: excp cleared after 1 cycle");
    check_cond(valid === 1'b0 && ready === 1'b1 && rob_tail_o === '0, "lv5a: ROB flushed");

    // --- 5b: Same row: bank0 store commits, bank1 load violated (via load_violation[1]) ---
    do_reset();
    dis_mask = 2'b11;
    dis_uops[0] = mk_store(16'h0200);
    dis_uops[1] = mk_load(16'h0201, mk_preg(PREG_TYPE_INT, 8));
    tick();
    clear_inputs();

    wb_comp[5] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
    wb_comp[1] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
    tick();
    clear_inputs();

    load_violation[1] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
    #1;
    check_cond(com_mask === 2'b01, "lv5b: bank0 commits while bank1 blocked");
    check_cond(commit_st[0] === 1'b1 && commit_ld[1] === 1'b0, "lv5b: store commits, load blocked");
    check_cond(excp === 1'b0, "lv5b: excp still 0 in commit cycle");
    tick();
    check_cond(excp === 1'b1 && excp_pc === 16'h0201, "lv5b: excp==1, excp_pc==0x0201 next cycle");
    check_cond(com_mask === 2'b00, "lv5b: com_mask==0 during excp");
    clear_inputs();
    tick();
    check_cond(excp === 1'b0 && valid === 1'b0, "lv5b: pulse ends & ROB empty");

    // --- 5c: 2 older loads commit in Row 0 -> Row 1 load appears in load_violation[0] immediately ---
    do_reset();
    dis_mask = 2'b11;
    dis_uops[0] = mk_load(16'h0300, mk_preg(PREG_TYPE_INT, 1));
    dis_uops[1] = mk_load(16'h0301, mk_preg(PREG_TYPE_INT, 2));
    tick();
    dis_mask = 2'b01;
    dis_uops[0] = mk_load(16'h0302, mk_preg(PREG_TYPE_INT, 3));
    tick();
    clear_inputs();

    // Complete all 3 loads
    wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
    wb_comp[1] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
    wb_comp[2] = '{valid: 1'b1, rob_idx: mk_ridx(1, 0)};
    tick();
    clear_inputs();

    // Cycle T: Row 0 commits both loads; Row 1 load not visible in load_violation yet
    check_cond(com_mask === 2'b11 && commit_ld[0] && commit_ld[1], "lv5c: row0 loads commit");
    tick();
    // Cycle T+1: Row 1 is now rob_head AND load_violation[0] asserts for Row 1 bank 0
    load_violation[0] = '{valid: 1'b1, rob_idx: mk_ridx(1, 0)};
    #1;
    check_cond(com_mask === 2'b00, "lv5c: row1 violated load NOT mis-committed on arrival cycle");
    check_cond(excp === 1'b0, "lv5c: excp FF pending");
    tick();
    check_cond(excp === 1'b1 && excp_pc === 16'h0302, "lv5c: excp==1, excp_pc==0x0302");
    clear_inputs();
    tick();
    check_cond(excp === 1'b0 && valid === 1'b0, "lv5c: flushed cleanly");

    // --- 5d: Older bank0 still busy -> bank1 violation must wait ---
    do_reset();
    dis_mask = 2'b11;
    dis_uops[0] = mk_alu(16'h0400, mk_preg(PREG_TYPE_INT, 1));
    dis_uops[1] = mk_load(16'h0401, mk_preg(PREG_TYPE_INT, 2));
    tick();
    clear_inputs();

    wb_comp[1] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
    tick();
    clear_inputs();

    load_violation[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
    #1;
    check_cond(com_mask === 2'b00, "lv5d: blocked while bank0 busy");
    tick();
    check_cond(excp === 1'b0, "lv5d: excp MUST NOT fire while older bank0 is busy");

    // Now bank0 completes -> bank0 commits, next cycle excp fires for bank1
    wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
    tick();
    wb_comp[0] = '0;
    #1;
    check_cond(com_mask === 2'b01, "lv5d: bank0 commits once done");
    tick();
    check_cond(excp === 1'b1 && excp_pc === 16'h0401, "lv5d: excp fires for bank1 after bank0");
    clear_inputs();
    tick();
    check_cond(excp === 1'b0 && valid === 1'b0, "lv5d: flushed");

    $display("PASS: 5. load_violation combinational check & 1-cycle FF excp pulse");
  endtask

  // =========================================================================
  // 6. FTQ + ROB integration (last_br_lane, split rows, diff FTQ, JALR, restore)
  // =========================================================================
  task automatic test_ftq_gshare_ghr();
    if (FETCH_W >= 2) begin
      // --- 6a: Same FTQ entry, 2 cond branches in same ROB row (lane0 NT, lane1 T) ---
      do_reset();
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0040, last_br_lane: fetch_lane_t'(1), bp_data: '{gshare_idx: 7'd10, default: '0}};
      dis_mask = 2'b11;
      dis_uops[0] = mk_beq(16'h0040, 1'b0);   // lane 0, NT
      dis_uops[1] = mk_fbeq(16'h0041, 1'b1);  // lane 1, T
      tick();
      clear_inputs();

      wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
      wb_comp[2] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
      tick();
      clear_inputs();

      check_cond(com_mask === 2'b11, "ftq6a: both same-FTQ branches commit together");
      check_cond(ftq_pop === 1'b1, "ftq6a: ftq_pop==1");
      check_cond(gshare_upd_valid === FETCH_W'(3), "ftq6a: gshare_upd_valid==11");
      check_cond(gshare_upd_taken === FETCH_W'(2), "ftq6a: gshare_upd_taken=={lane1:1, lane0:0}");
      check_cond(ghr_push_comm.size === GHR_SIZE_W'(2) && ghr_push_comm.taken === FETCH_W'(1),
                 "ftq6a: ghr_push_comm=={size:2, taken:{older:0, younger:1}}");
      tick();
      check_cond(u_ftq.ptr_head === u_ftq.ptr_tail, "ftq6a: FTQ popped to empty");

      // --- 6b: Same FTQ entry (odd head PC=0x51!), 2 branches split across 2 ROB rows ---
      do_reset();
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0051, last_br_lane: fetch_lane_t'(1), bp_data: '{gshare_idx: 7'd11, default: '0}};
      // Row 0: [ADD(0x50), BEQ(0x51 -> lane0, NT)]
      dis_mask = 2'b11;
      dis_uops[0] = mk_alu(16'h0050, mk_preg(PREG_TYPE_INT, 1));
      dis_uops[1] = mk_beq(16'h0051, 1'b0);
      tick();
      clear_inputs();
      // Row 1: [BEQ(0x52 -> lane1, T), ADD(0x53)]
      dis_mask = 2'b11;
      dis_uops[0] = mk_beq(16'h0052, 1'b1);
      dis_uops[1] = mk_alu(16'h0053, mk_preg(PREG_TYPE_INT, 2));
      tick();
      clear_inputs();

      wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
      wb_comp[1] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
      wb_comp[2] = '{valid: 1'b1, rob_idx: mk_ridx(1, 0)};
      wb_comp[3] = '{valid: 1'b1, rob_idx: mk_ridx(1, 1)};
      tick();
      clear_inputs();

      // Row 0 commits: lane0 branch must NOT pop FTQ yet!
      check_cond(com_mask === 2'b11, "ftq6b: row0 commits");
      check_cond(ftq_pop === 1'b0, "ftq6b: lane0 does not pop FTQ");
      check_cond(gshare_upd_valid === FETCH_W'(1) && gshare_upd_taken === '0,
                 "ftq6b: row0 trains lane0 NT");
      check_cond(ghr_push_comm.size === GHR_SIZE_W'(1) && ghr_push_comm.taken === '0,
                 "ftq6b: row0 ghr size=1 NT");
      tick();

      // Row 1 commits: lane1 branch (in bank 0!) pops FTQ + bank 1 non-branch commits same cycle!
      check_cond(com_mask === 2'b11, "ftq6b: row1 branch + trailing ALU commit together");
      check_cond(ftq_pop === 1'b1, "ftq6b: lane1 pops FTQ");
      check_cond(gshare_upd_valid === FETCH_W'(2) && gshare_upd_taken === FETCH_W'(2),
                 "ftq6b: row1 trains lane1 T");
      check_cond(ghr_push_comm.size === GHR_SIZE_W'(1) && ghr_push_comm.taken === FETCH_W'(1),
                 "ftq6b: row1 ghr size=1 T");
      tick();
      check_cond(u_ftq.ptr_head === u_ftq.ptr_tail, "ftq6b: FTQ empty");

      // --- 6c: Two branches from DIFFERENT FTQ entries in the same ROB row ---
      do_reset();
      // FTQ#0: pc=0x60, last_br_lane=1 (branch at 0x61)
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0060, last_br_lane: fetch_lane_t'(1), bp_data: '{gshare_idx: 7'd20, default: '0}};
      tick();
      // FTQ#1: pc=0x62, last_br_lane=0 (branch at 0x62)
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0062, last_br_lane: fetch_lane_t'(0), bp_data: '{gshare_idx: 7'd21, default: '0}};
      // Dispatch both into Row 0!
      dis_mask = 2'b11;
      dis_uops[0] = mk_beq(16'h0061, 1'b0);  // FTQ#0, lane 1 (pops FTQ#0)
      dis_uops[1] = mk_beq(16'h0062, 1'b1);  // FTQ#1, lane 0 (must wait next cycle)
      tick();
      clear_inputs();

      wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
      wb_comp[1] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
      tick();
      clear_inputs();

      // Cycle T: only bank0 commits and pops FTQ#0
      check_cond(com_mask === 2'b01, "ftq6c: bank1 deferred because bank0 popped FTQ#0");
      check_cond(ftq_pop === 1'b1, "ftq6c: FTQ#0 popped");
      check_cond(gshare_upd_valid === FETCH_W'(2) && gshare_upd_taken === '0,
                 "ftq6c: FTQ#0 lane1 NT trained");
      tick();

      // Cycle T+1: ftq_head is now FTQ#1 -> bank1 commits and pops FTQ#1
      check_cond(com_mask === 2'b10, "ftq6c: bank1 commits on next cycle");
      check_cond(ftq_pop === 1'b1, "ftq6c: FTQ#1 popped");
      check_cond(gshare_upd_valid === FETCH_W'(1) && gshare_upd_taken === FETCH_W'(1),
                 "ftq6c: FTQ#1 lane0 T trained");
      tick();
      check_cond(valid === 1'b0 && u_ftq.ptr_head === u_ftq.ptr_tail, "ftq6c: ROB & FTQ empty");

      // --- 6d: JALR (pops FTQ, no GShare/GHR) & JAL (no FTQ/GShare/GHR) ---
      do_reset();
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0070, last_br_lane: fetch_lane_t'(0), bp_data: '{gshare_idx: 7'd30, default: '0}};
      dis_mask = 2'b11;
      dis_uops[0] = mk_jalr(16'h0070, mk_preg(PREG_TYPE_INT, 2));
      dis_uops[1] = mk_jal(16'h0080, mk_preg(PREG_TYPE_INT, 3));
      tick();
      clear_inputs();

      wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
      wb_comp[1] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
      tick();
      clear_inputs();

      check_cond(com_mask === 2'b11, "ftq6d: JALR + JAL commit together");
      check_cond(ftq_pop === 1'b1, "ftq6d: JALR pops FTQ");
      check_cond(gshare_upd_valid === '0, "ftq6d: JALR/JAL do not train GShare");
      check_cond(ghr_push_comm.size === '0, "ftq6d: JALR/JAL do not push GHR");
      tick();
      check_cond(u_ftq.ptr_head === u_ftq.ptr_tail, "ftq6d: FTQ empty");

      // --- 6e: 2-branch packet (last_br_lane=1), lane 0 mispredicts -> FTQ last_br_lane updated to 0 ---
      do_reset();
      // FTQ#0: pc=0x90, last_br_lane=1 (lane0=BEQ at 0x90, lane1=BEQ at 0x91)
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0090, last_br_lane: fetch_lane_t'(1), bp_data: '{gshare_idx: 7'd40, default: '0}};
      dis_mask = 2'b11;
      dis_uops[0] = mk_beq(16'h0090, 1'b0, 8'b0000_0000);  // tag 0, pred NT
      dis_uops[1] = mk_beq(16'h0091, 1'b0, 8'b0000_0001);  // depends on tag 0
      tick();
      // Younger FTQ#1 pushed speculatively
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0092, last_br_lane: fetch_lane_t'(0), bp_data: '{gshare_idx: 7'd41, default: '0}};
      dis_mask = 2'b01;
      dis_uops[0] = mk_beq(16'h0092, 1'b0, 8'b0000_0001);
      tick();
      clear_inputs();

      check_cond(ftq_head_last_br_lane === fetch_lane_t'(1), "ftq6e: last_br_lane initially 1");

      // Lane 0 (0x90) mispredicts (actual taken=1)
      br_update.mispredict = 1'b1;
      br_update.kill_mask  = 8'b0000_0001;
      br_update.taken      = 1'b1;
      br_update.pc         = 16'h0090;
      br_update.rob_idx    = mk_ridx(0, 0);
      br_update.ftq_idx    = 5'd0;
      wb_comp[0]           = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
      tick();
      clear_inputs();

      // FTQ#0.last_br_lane must now be 0 (0x90 - 0x90), and ptr_tail rewound to 1
      check_cond(ftq_head_last_br_lane === fetch_lane_t'(0), "ftq6e: FTQ last_br_lane updated to 0 on restore");
      check_cond(u_ftq.ptr_tail === 5'd1, "ftq6e: FTQ ptr_tail rewound to 1");
      check_cond(com_mask === 2'b01, "ftq6e: only lane0 BEQ commits");
      check_cond(ftq_pop === 1'b1, "ftq6e: lane0 now pops FTQ#0 cleanly");
      check_cond(gshare_upd_valid === FETCH_W'(1) && gshare_upd_taken === FETCH_W'(1),
                 "ftq6e: lane0 trained T after mispredict");
      tick();
      check_cond(valid === 1'b0 && u_ftq.ptr_head === u_ftq.ptr_tail,
                 "ftq6e: ROB & FTQ both empty with no leak");
    end else begin
      // --- 6a (FETCH_W==1): Two branches from DIFFERENT FTQ entries in same ROB row ---
      do_reset();
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0061, last_br_lane: '0, bp_data: '{gshare_idx: 7'd20, default: '0}};
      tick();
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0062, last_br_lane: '0, bp_data: '{gshare_idx: 7'd21, default: '0}};
      dis_mask = 2'b11;
      dis_uops[0] = mk_beq(16'h0061, 1'b0);   // FTQ#0 (odd PC), NT
      dis_uops[1] = mk_fbeq(16'h0062, 1'b1);  // FTQ#1 (even PC), T (deferred to next cycle)
      tick();
      clear_inputs();

      wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
      wb_comp[2] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
      tick();
      clear_inputs();

      check_cond(com_mask === 2'b01, "ftq6a_1w: bank1 deferred because bank0 popped FTQ#0");
      check_cond(ftq_pop === 1'b1, "ftq6a_1w: FTQ#0 popped");
      check_cond(gshare_upd_valid === FETCH_W'(1) && gshare_upd_taken === '0,
                 "ftq6a_1w: FTQ#0 lane0 NT trained");
      check_cond(ghr_push_comm.size === GHR_SIZE_W'(1) && ghr_push_comm.taken === '0,
                 "ftq6a_1w: FTQ#0 ghr NT");
      tick();

      check_cond(com_mask === 2'b10, "ftq6a_1w: bank1 commits on next cycle");
      check_cond(ftq_pop === 1'b1, "ftq6a_1w: FTQ#1 popped");
      check_cond(gshare_upd_valid === FETCH_W'(1) && gshare_upd_taken === FETCH_W'(1),
                 "ftq6a_1w: FTQ#1 lane0 T trained");
      check_cond(ghr_push_comm.size === GHR_SIZE_W'(1) && ghr_push_comm.taken === FETCH_W'(1),
                 "ftq6a_1w: FTQ#1 ghr T");
      tick();
      check_cond(valid === 1'b0 && u_ftq.ptr_head === u_ftq.ptr_tail, "ftq6a_1w: ROB & FTQ empty");

      // --- 6b (FETCH_W==1): Branch + trailing non-branch commit together ---
      do_reset();
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0051, last_br_lane: '0, bp_data: '{gshare_idx: 7'd11, default: '0}};
      dis_mask = 2'b11;
      dis_uops[0] = mk_beq(16'h0051, 1'b1);
      dis_uops[1] = mk_alu(16'h0052, mk_preg(PREG_TYPE_INT, 2));
      tick();
      clear_inputs();

      wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
      wb_comp[1] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
      tick();
      clear_inputs();

      check_cond(com_mask === 2'b11, "ftq6b_1w: branch + trailing ALU commit together");
      check_cond(ftq_pop === 1'b1, "ftq6b_1w: FTQ popped");
      check_cond(gshare_upd_valid === FETCH_W'(1) && gshare_upd_taken === FETCH_W'(1),
                 "ftq6b_1w: lane0 T trained");
      tick();
      check_cond(u_ftq.ptr_head === u_ftq.ptr_tail, "ftq6b_1w: FTQ empty");

      // --- 6c (FETCH_W==1): JALR (pops FTQ, no GShare/GHR) & JAL (no FTQ/GShare/GHR) ---
      do_reset();
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0071, last_br_lane: '0, bp_data: '{gshare_idx: 7'd30, default: '0}};
      dis_mask = 2'b11;
      dis_uops[0] = mk_jalr(16'h0071, mk_preg(PREG_TYPE_INT, 2));
      dis_uops[1] = mk_jal(16'h0080, mk_preg(PREG_TYPE_INT, 3));
      tick();
      clear_inputs();

      wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
      wb_comp[1] = '{valid: 1'b1, rob_idx: mk_ridx(0, 1)};
      tick();
      clear_inputs();

      check_cond(com_mask === 2'b11, "ftq6c_1w: JALR + JAL commit together");
      check_cond(ftq_pop === 1'b1, "ftq6c_1w: JALR pops FTQ");
      check_cond(gshare_upd_valid === '0, "ftq6c_1w: JALR/JAL do not train GShare");
      check_cond(ghr_push_comm.size === '0, "ftq6c_1w: JALR/JAL do not push GHR");
      tick();
      check_cond(u_ftq.ptr_head === u_ftq.ptr_tail, "ftq6c_1w: FTQ empty");

      // --- 6d (FETCH_W==1): Odd-PC mispredict restore keeps last_br_lane==0 and rewinds FTQ ---
      do_reset();
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0091, last_br_lane: '0, bp_data: '{gshare_idx: 7'd40, default: '0}};
      dis_mask = 2'b11;
      dis_uops[0] = mk_beq(16'h0091, 1'b0, 8'b0000_0000);
      dis_uops[1] = mk_alu(16'h0092, mk_preg(PREG_TYPE_INT, 5), 8'b0000_0001);
      tick();
      ftq_push = 1'b1;
      ftq_din  = '{pc: 16'h0093, last_br_lane: '0, bp_data: '{gshare_idx: 7'd41, default: '0}};
      dis_mask = 2'b01;
      dis_uops[0] = mk_beq(16'h0093, 1'b0, 8'b0000_0001);
      tick();
      clear_inputs();

      br_update.mispredict = 1'b1;
      br_update.kill_mask  = 8'b0000_0001;
      br_update.taken      = 1'b1;
      br_update.pc         = 16'h0091;
      br_update.rob_idx    = mk_ridx(0, 0);
      br_update.ftq_idx    = 5'd0;
      wb_comp[0]           = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
      tick();
      clear_inputs();

      check_cond(ftq_head_last_br_lane === '0, "ftq6d_1w: FTQ last_br_lane stays 0 on restore");
      check_cond(u_ftq.ptr_tail === 5'd1, "ftq6d_1w: FTQ ptr_tail rewound to 1");
      check_cond(com_mask === 2'b01, "ftq6d_1w: only BEQ commits");
      check_cond(ftq_pop === 1'b1, "ftq6d_1w: BEQ pops FTQ#0 cleanly");
      check_cond(gshare_upd_valid === FETCH_W'(1) && gshare_upd_taken === FETCH_W'(1),
                 "ftq6d_1w: lane0 trained T after mispredict");
      tick();
      check_cond(valid === 1'b0 && u_ftq.ptr_head === u_ftq.ptr_tail,
                 "ftq6d_1w: ROB & FTQ both empty with no leak");
    end

    $display("PASS: 6. FTQ + ROB integration (last_br_lane, split rows, diff FTQ, JALR, restore)");
  endtask

  // =========================================================================
  // 7. HALT + stq_store_done gating & halted latch
  // =========================================================================
  task automatic test_halt_and_stq_store_done();
    do_reset();
    stq_store_done = 1'b1;

    // Row 0: [SW, HALT]
    dis_mask = 2'b11;
    dis_uops[0] = mk_store(16'h0500);
    dis_uops[1] = mk_halt(16'h0501);
    tick();
    // Row 1: [ADD] (speculative younger instruction after halt)
    dis_mask = 2'b01;
    dis_uops[0] = mk_alu(16'h0502, mk_preg(PREG_TYPE_INT, 9));
    tick();
    clear_inputs();

    // Complete SW (and younger ADD)
    wb_comp[5] = '{valid: 1'b1, rob_idx: mk_ridx(0, 0)};
    wb_comp[0] = '{valid: 1'b1, rob_idx: mk_ridx(1, 0)};
    tick();
    clear_inputs();

    // Even with stq_store_done==1, HALT must NOT commit in the same cycle as preceding SW!
    check_cond(com_mask === 2'b01 && commit_st[0] === 1'b1,
               "halt: SW commits alone, HALT deferred");
    check_cond(halted === 1'b0, "halt: halted==0 while SW commits");
    tick();

    // Now STQ is draining the committed store (stq_store_done==0) -> HALT waits
    stq_store_done = 1'b0;
    #1;
    check_cond(com_mask === 2'b00, "halt: waits while !stq_store_done");
    tick();
    check_cond(halted === 1'b0, "halt: halted still 0 while !stq_store_done");

    // STQ becomes empty -> HALT commits alone
    stq_store_done = 1'b1;
    #1;
    check_cond(com_mask === 2'b10, "halt: commits once oldest & stq_store_done==1");
    tick();
    check_cond(halted === 1'b1, "halt: halted latched to 1");
    check_cond(ready === 1'b0, "halt: ready==0 while halted");
    check_cond(com_mask === 2'b00, "halt: younger row1 ADD never commits after halt");
    tick();
    check_cond(halted === 1'b1 && com_mask === 2'b00, "halt: stays halted");

    // Also verify [HALT, NOP] in same row does not commit trailing NOP
    do_reset();
    stq_store_done = 1'b1;
    dis_mask = 2'b11;
    dis_uops[0] = mk_halt(16'h0600);
    dis_uops[1] = mk_nop(16'h0601);
    tick();
    clear_inputs();
    check_cond(com_mask === 2'b01, "halt: trailing NOP in same row blocked");
    tick();
    check_cond(halted === 1'b1 && com_mask === 2'b00 && ready === 1'b0,
               "halt: halted=1 and trailing NOP never commits");

    $display("PASS: 7. HALT + stq_store_done gating & halted latch");
  endtask

  initial begin
    test_reset_state();
    test_basic_commit();
    test_full_and_wrap();
    test_branch_resolve_and_mispredict();
    test_load_violation();
    test_ftq_gshare_ghr();
    test_halt_and_stq_store_done();

    $display("PASS: test_rob (%0d checks)", checks);
    $finish;
  end

endmodule

`default_nettype wire
