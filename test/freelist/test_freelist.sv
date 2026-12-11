`timescale 1ns / 1ps
`default_nettype none

module test_freelist;
  import ooo_types::*;

  localparam int TB_NUM_PREG = 16;
  localparam int TB_IDX_W    = $clog2(TB_NUM_PREG);
  localparam int TB_EXTIDX_W = TB_IDX_W + 1;
  localparam int W_1         = 1;
  localparam int W_DEF       = ooo_types::DISPATCH_W;
  localparam int W_3         = 3;

  logic clk;
  initial clk = 1'b0;
  always #5 clk = ~clk;

  logic rst;

  // DUT 1: DISPATCH_W = 2 (default), NUM_PREG = 16
  logic                   mis_2;
  br_tag_t                brtag_2;
  logic                   excp_2;
  brmask_t                br_alive_2[W_DEF];
  logic                   snap_2[W_DEF];
  br_tag_t                ss_tag_2[W_DEF];
  logic                   alloc_en_2;
  preg_type_t             req_alloc_2[W_DEF];
  preg_t                  resp_alloc_2[W_DEF];
  logic [W_DEF-1:0]       resp_valid_2;
  preg_t                  req_return_2[W_DEF];
  preg_t                  com_payout_2[W_DEF];
  logic                   ready_2;

  freelist #(
      .NUM_PREG(TB_NUM_PREG),
      .DISPATCH_W(W_DEF)
  ) dut_2 (
      .rst(rst),
      .clk(clk),
      .mispredict(mis_2),
      .brtag(brtag_2),
      .excp(excp_2),
      .br_alive(br_alive_2),
      .snapshot(snap_2),
      .ss_brtag(ss_tag_2),
      .alloc_en(alloc_en_2),
      .req_alloc(req_alloc_2),
      .resp_alloc(resp_alloc_2),
      .resp_valid(resp_valid_2),
      .req_return(req_return_2),
      .com_payout(com_payout_2),
      .ready(ready_2)
  );

  // DUT 2: DISPATCH_W = 3 (non-power-of-2), NUM_PREG = 16
  logic                   mis_3;
  br_tag_t                brtag_3;
  logic                   excp_3;
  brmask_t                br_alive_3[W_3];
  logic                   snap_3[W_3];
  br_tag_t                ss_tag_3[W_3];
  logic                   alloc_en_3;
  preg_type_t             req_alloc_3[W_3];
  preg_t                  resp_alloc_3[W_3];
  logic [W_3-1:0]         resp_valid_3;
  preg_t                  req_return_3[W_3];
  preg_t                  com_payout_3[W_3];
  logic                   ready_3;

  freelist #(
      .NUM_PREG(TB_NUM_PREG),
      .DISPATCH_W(W_3)
  ) dut_3 (
      .rst(rst),
      .clk(clk),
      .mispredict(mis_3),
      .brtag(brtag_3),
      .excp(excp_3),
      .br_alive(br_alive_3),
      .snapshot(snap_3),
      .ss_brtag(ss_tag_3),
      .alloc_en(alloc_en_3),
      .req_alloc(req_alloc_3),
      .resp_alloc(resp_alloc_3),
      .resp_valid(resp_valid_3),
      .req_return(req_return_3),
      .com_payout(com_payout_3),
      .ready(ready_3)
  );

  // DUT 3: DISPATCH_W = 1 (single-bank), NUM_PREG = 16
  logic                   mis_1;
  br_tag_t                brtag_1;
  logic                   excp_1;
  brmask_t                br_alive_1[W_1];
  logic                   snap_1[W_1];
  br_tag_t                ss_tag_1[W_1];
  logic                   alloc_en_1;
  preg_type_t             req_alloc_1[W_1];
  preg_t                  resp_alloc_1[W_1];
  logic [W_1-1:0]         resp_valid_1;
  preg_t                  req_return_1[W_1];
  preg_t                  com_payout_1[W_1];
  logic                   ready_1;

  freelist #(
      .NUM_PREG(TB_NUM_PREG),
      .DISPATCH_W(W_1)
  ) dut_1 (
      .rst(rst),
      .clk(clk),
      .mispredict(mis_1),
      .brtag(brtag_1),
      .excp(excp_1),
      .br_alive(br_alive_1),
      .snapshot(snap_1),
      .ss_brtag(ss_tag_1),
      .alloc_en(alloc_en_1),
      .req_alloc(req_alloc_1),
      .resp_alloc(resp_alloc_1),
      .resp_valid(resp_valid_1),
      .req_return(req_return_1),
      .com_payout(com_payout_1),
      .ready(ready_1)
  );

  int checks = 0;

  task automatic tick();
    @(posedge clk);
    #1;
  endtask

  task automatic idle_2();
    mis_2      = 1'b0;
    brtag_2    = '0;
    excp_2     = 1'b0;
    alloc_en_2 = 1'b0;
    for (int k = 0; k < W_DEF; k++) begin
      br_alive_2[k]   = '0;
      snap_2[k]       = 1'b0;
      ss_tag_2[k]     = '0;
      req_alloc_2[k]  = PREG_TYPE_NONE;
      req_return_2[k] = '{typ: PREG_TYPE_NONE, idx: '0};
      com_payout_2[k] = '{typ: PREG_TYPE_NONE, idx: '0};
    end
  endtask

  task automatic idle_3();
    mis_3      = 1'b0;
    brtag_3    = '0;
    excp_3     = 1'b0;
    alloc_en_3 = 1'b0;
    for (int k = 0; k < W_3; k++) begin
      br_alive_3[k]   = '0;
      snap_3[k]       = 1'b0;
      ss_tag_3[k]     = '0;
      req_alloc_3[k]  = PREG_TYPE_NONE;
      req_return_3[k] = '{typ: PREG_TYPE_NONE, idx: '0};
      com_payout_3[k] = '{typ: PREG_TYPE_NONE, idx: '0};
    end
  endtask

  task automatic idle_1();
    mis_1      = 1'b0;
    brtag_1    = '0;
    excp_1     = 1'b0;
    alloc_en_1 = 1'b0;
    br_alive_1[0]   = '0;
    snap_1[0]       = 1'b0;
    ss_tag_1[0]     = '0;
    req_alloc_1[0]  = PREG_TYPE_NONE;
    req_return_1[0] = '{typ: PREG_TYPE_NONE, idx: '0};
    com_payout_1[0] = '{typ: PREG_TYPE_NONE, idx: '0};
  endtask

  task automatic reset_all();
    rst = 1'b1;
    idle_1();
    idle_2();
    idle_3();
    tick();
    rst = 1'b0;
  endtask

  // Golden FIFO model for randomized stress test (DUT 1)
  preg_idx_t g_fifo_I[TB_NUM_PREG];
  preg_idx_t g_fifo_F[TB_NUM_PREG];
  logic [TB_EXTIDX_W-1:0] g_head_I, g_tail_I, g_com_I;
  logic [TB_EXTIDX_W-1:0] g_head_F, g_tail_F, g_com_F;
  logic [TB_EXTIDX_W-1:0] g_ss_I[MAX_BR];
  logic [TB_EXTIDX_W-1:0] g_ss_F[MAX_BR];

  // Track in-order allocated pregs & branch checkpoints for realistic commit/return/mispredict
  preg_idx_t inflight_I[$];
  preg_idx_t inflight_F[$];
  preg_idx_t committed_I[$];
  preg_idx_t committed_F[$];
  bit        tag_active[MAX_BR];
  int        tag_inflight_I[MAX_BR];
  int        tag_inflight_F[MAX_BR];

  int unsigned rng_state = 32'hcafe_babe;
  function automatic int unsigned next_rng();
    rng_state = rng_state ^ (rng_state << 13);
    rng_state = rng_state ^ (rng_state >> 17);
    rng_state = rng_state ^ (rng_state << 5);
    return rng_state;
  endfunction

  initial begin
    preg_idx_t p0, p1, p_jalr, p_add, p_f0, p_f1, p_old, p_new;
    preg_idx_t p3_0, p3_1, p3_2;
    logic [TB_EXTIDX_W-1:0] snap_hI, snap_hF;

    // -------------------------------------------------------------------------
    // 1. Reset & initial allocation includes physical register 0 (0 .. NUM_PREG-1)
    // -------------------------------------------------------------------------
    reset_all();
    if (!ready_2 || !ready_3 || !ready_1 ||
        dut_2.count_I !== TB_EXTIDX_W'(TB_NUM_PREG) ||
        dut_2.count_F !== TB_EXTIDX_W'(TB_NUM_PREG)) begin
      $fatal(1, "[reset] unexpected ready=%b/%b/%b countI=%0d countF=%0d",
             ready_1, ready_2, ready_3, dut_2.count_I, dut_2.count_F);
    end
    checks++;

    // Allocate all 16 INT pregs (8 cycles x 2): must yield 0..15, then !ready & resp_valid==0
    for (int c = 0; c < TB_NUM_PREG / 2; c++) begin
      idle_2();
      alloc_en_2     = 1'b1;
      req_alloc_2[0] = PREG_TYPE_INT;
      req_alloc_2[1] = PREG_TYPE_INT;
      #1;
      if (!ready_2 || resp_valid_2 !== 2'b11 ||
          resp_alloc_2[0].idx !== preg_idx_t'(c * 2) ||
          resp_alloc_2[1].idx !== preg_idx_t'(c * 2 + 1)) begin
        $fatal(1, "[init_seq c=%0d] ready=%b v=%b idx=%0d,%0d",
               c, ready_2, resp_valid_2, resp_alloc_2[0].idx, resp_alloc_2[1].idx);
      end
      checks++;
      tick();
    end

    // Now INT has 0 free, FLOAT has 16 free -> ready_2 MUST be 0 (not !(emptyI && emptyF)!)
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_INT;
    req_alloc_2[1] = PREG_TYPE_FLOAT;
    #1;
    if (ready_2 !== 1'b0 || resp_valid_2 !== 2'b00) begin
      $fatal(1, "[empty_I] expected ready=0 resp_valid=00, got ready=%b v=%b",
             ready_2, resp_valid_2);
    end
    checks++;

    // Return 1 INT -> count_I=1 (< DISPATCH_W=2) -> still !ready
    idle_2();
    req_return_2[0] = '{typ: PREG_TYPE_INT, idx: preg_idx_t'(0)};
    tick();
    if (ready_2 !== 1'b0 || dut_2.count_I !== TB_EXTIDX_W'(1)) begin
      $fatal(1, "[count_1] expected ready=0 count=1, got ready=%b count=%0d",
             ready_2, dut_2.count_I);
    end
    // Return 1 more INT -> count_I=2 (== DISPATCH_W=2) -> MUST be ready!
    idle_2();
    req_return_2[1] = '{typ: PREG_TYPE_INT, idx: preg_idx_t'(7)};
    tick();
    if (ready_2 !== 1'b1 || dut_2.count_I !== TB_EXTIDX_W'(2)) begin
      $fatal(1, "[count_2] expected ready=1 count=2, got ready=%b count=%0d",
             ready_2, dut_2.count_I);
    end
    checks++;

    // Allocate the 2 returned INT pregs -> must get 0 and 7 back in FIFO order!
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_INT;
    req_alloc_2[1] = PREG_TYPE_INT;
    #1;
    if (resp_valid_2 !== 2'b11 ||
        resp_alloc_2[0].idx !== preg_idx_t'(0) ||
        resp_alloc_2[1].idx !== preg_idx_t'(7)) begin
      $fatal(1, "[fifo_order] expected 0,7 got %0d,%0d",
             resp_alloc_2[0].idx, resp_alloc_2[1].idx);
    end
    checks++;
    tick();

    // -------------------------------------------------------------------------
    // 2. JALR + younger ADD snapshot & mispredict, plus NONE-alloc branch (BEQ) snapshot
    // -------------------------------------------------------------------------
    reset_all();

    // Cycle 0: lane0 = jalr (alloc INT p0=0, snapshot tag 2), lane1 = add (alloc INT p1=1)
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_INT;
    snap_2[0]      = 1'b1;
    ss_tag_2[0]    = 3'd2;
    req_alloc_2[1] = PREG_TYPE_INT;
    #1;
    p_jalr = resp_alloc_2[0].idx;
    p_add  = resp_alloc_2[1].idx;
    if (p_jalr !== preg_idx_t'(0) || p_add !== preg_idx_t'(1)) begin
      $fatal(1, "[jalr_pair] expected 0,1 got %0d,%0d", p_jalr, p_add);
    end
    tick();

    // Cycle 1: lane0 = FADD (alloc FLOAT p_f0=0), lane1 = BEQ (req_alloc=NONE, snapshot tag 3)
    //          Tag 3 snapshot MUST capture head_I=2 (after p_add) AND head_F=1 (after p_f0)!
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_FLOAT;
    req_alloc_2[1] = PREG_TYPE_NONE;
    snap_2[1]      = 1'b1;
    ss_tag_2[1]    = 3'd3;
    #1;
    p_f0 = resp_alloc_2[0].idx;
    tick();

    // Cycle 2: speculative INT + FLOAT under tag 3
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_FLOAT;
    req_alloc_2[1] = PREG_TYPE_INT;
    #1;
    p_f1 = resp_alloc_2[0].idx;
    p0   = resp_alloc_2[1].idx;
    tick();

    // Mispredict on tag 3 (BEQ): must keep p_jalr, p_add, p_f0 and rewind only p_f1, p0!
    idle_2();
    mis_2   = 1'b1;
    brtag_2 = 3'd3;
    tick();
    if (dut_2.head_ptr_I !== TB_EXTIDX_W'(2) || dut_2.head_ptr_F !== TB_EXTIDX_W'(1)) begin
      $fatal(1, "[beq_mis] expected headI=2 headF=1, got %0d %0d",
             dut_2.head_ptr_I, dut_2.head_ptr_F);
    end
    checks++;

    // Mispredict on tag 2 (JALR) WITH simultaneous commit return of an INT preg (idx=15):
    // head_I must rewind to 1, head_F to 0, AND tail_I must advance by 1!
    idle_2();
    mis_2           = 1'b1;
    brtag_2         = 3'd2;
    req_return_2[1] = '{typ: PREG_TYPE_INT, idx: preg_idx_t'(15)};
    tick();
    if (dut_2.head_ptr_I !== TB_EXTIDX_W'(1) || dut_2.head_ptr_F !== TB_EXTIDX_W'(0) ||
        dut_2.tail_ptr_I !== TB_EXTIDX_W'(TB_NUM_PREG + 1)) begin
      $fatal(1, "[mis_plus_ret] headI=%0d headF=%0d tailI=%0d",
             dut_2.head_ptr_I, dut_2.head_ptr_F, dut_2.tail_ptr_I);
    end
    checks++;

    // -------------------------------------------------------------------------
    // 3. Stall (!alloc_en) suppresses both head advance and snapshot overwrite
    // -------------------------------------------------------------------------
    snap_hI = dut_2.head_ptr_I;
    snap_hF = dut_2.head_ptr_F;
    idle_2();
    alloc_en_2     = 1'b0;
    snap_2[0]      = 1'b1;
    ss_tag_2[0]    = 3'd2;
    req_alloc_2[0] = PREG_TYPE_INT;
    req_alloc_2[1] = PREG_TYPE_FLOAT;
    tick();
    if (dut_2.head_ptr_I !== snap_hI || dut_2.head_ptr_F !== snap_hF) begin
      $fatal(1, "[stall] pointers changed during stall");
    end
    checks++;

    // -------------------------------------------------------------------------
    // 4. Mixed INT/FLOAT return compaction + wrap-around past NUM_PREG returns
    // -------------------------------------------------------------------------
    reset_all();
    // Allocate 14 mixed INT+FLOAT (0..13), then final 2 INT (14,15) and 2 FLOAT (14,15)
    for (int k = 0; k < TB_NUM_PREG - 2; k++) begin
      idle_2();
      alloc_en_2 = 1'b1;
      if ((k % 2) == 0) begin
        req_alloc_2[0] = PREG_TYPE_INT;
        req_alloc_2[1] = PREG_TYPE_FLOAT;
      end else begin
        req_alloc_2[0] = PREG_TYPE_FLOAT;
        req_alloc_2[1] = PREG_TYPE_INT;
      end
      #1;
      if (resp_alloc_2[0].idx !== preg_idx_t'(k) || resp_alloc_2[1].idx !== preg_idx_t'(k))
        $fatal(1, "[mixed_alloc k=%0d] got %0d,%0d", k, resp_alloc_2[0].idx, resp_alloc_2[1].idx);
      tick();
    end
    // Last 2 INT (14, 15) while FLOAT still has 2 -> ready=1
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_INT;
    req_alloc_2[1] = PREG_TYPE_INT;
    #1;
    if (resp_alloc_2[0].idx !== preg_idx_t'(14) || resp_alloc_2[1].idx !== preg_idx_t'(15))
      $fatal(1, "[mixed_alloc tailI] got %0d,%0d", resp_alloc_2[0].idx, resp_alloc_2[1].idx);
    tick();
    // Return 16 INT & 14 FLOAT in reverse order (alternating lanes), saturating return_count_I at 16!
    for (int k = TB_NUM_PREG - 1; k >= 0; k--) begin
      idle_2();
      if ((k % 2) == 0) begin
        if (k < TB_NUM_PREG - 2) req_return_2[0] = '{typ: PREG_TYPE_FLOAT, idx: preg_idx_t'(k)};
        req_return_2[1] = '{typ: PREG_TYPE_INT, idx: preg_idx_t'(k)};
      end else begin
        req_return_2[0] = '{typ: PREG_TYPE_INT, idx: preg_idx_t'(k)};
        if (k < TB_NUM_PREG - 2) req_return_2[1] = '{typ: PREG_TYPE_FLOAT, idx: preg_idx_t'(k)};
      end
      tick();
    end
    // Now return_count_I saturated at 16 (LUTRAM holds 15..0); FLOAT has [14,15] initial + [13..0] in LUTRAM!
    for (int k = 0; k < TB_NUM_PREG - 2; k++) begin
      preg_idx_t exp_I, exp_F;
      exp_I = preg_idx_t'(TB_NUM_PREG - 1 - k);  // 15, 14, ..., 2
      exp_F = (k < 2) ? preg_idx_t'(14 + k) : preg_idx_t'(TB_NUM_PREG - 1 - k);  // 14, 15, 13, 12, ..., 2
      idle_2();
      alloc_en_2     = 1'b1;
      req_alloc_2[0] = PREG_TYPE_INT;
      req_alloc_2[1] = PREG_TYPE_FLOAT;
      #1;
      if (resp_alloc_2[0].idx !== exp_I || resp_alloc_2[1].idx !== exp_F) begin
        $fatal(1, "[wrap_read k=%0d] exp %0d,%0d got %0d,%0d",
               k, exp_I, exp_F, resp_alloc_2[0].idx, resp_alloc_2[1].idx);
      end
      checks++;
      tick();
    end
    // Final 2 INT (1, 0) from LUTRAM
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_INT;
    req_alloc_2[1] = PREG_TYPE_INT;
    #1;
    if (resp_alloc_2[0].idx !== preg_idx_t'(1) || resp_alloc_2[1].idx !== preg_idx_t'(0)) begin
      $fatal(1, "[wrap_read tailI] exp 1,0 got %0d,%0d", resp_alloc_2[0].idx, resp_alloc_2[1].idx);
    end
    checks++;
    tick();

    // -------------------------------------------------------------------------
    // 5. DISPATCH_W = 3 (non-power-of-2, 4 banks) nested branch rollback
    // -------------------------------------------------------------------------
    reset_all();
    // Pre-snapshot B0 at head=0 via dummy NONE branch
    idle_3();
    alloc_en_3   = 1'b1;
    snap_3[0]    = 1'b1;
    ss_tag_3[0]  = 3'd0;
    tick();

    // lane0 = add (under B0), lane1 = jalr(B1, under B0), lane2 = add (under B0, B1)
    idle_3();
    alloc_en_3     = 1'b1;
    req_alloc_3[0] = PREG_TYPE_INT;
    req_alloc_3[1] = PREG_TYPE_INT;
    snap_3[1]      = 1'b1;
    ss_tag_3[1]    = 3'd1;
    req_alloc_3[2] = PREG_TYPE_INT;
    #1;
    if (resp_valid_3 !== 3'b111) $fatal(1, "[w3] expected resp_valid=111, got %b", resp_valid_3);
    p3_0 = resp_alloc_3[0].idx;
    p3_1 = resp_alloc_3[1].idx;
    p3_2 = resp_alloc_3[2].idx;
    if (p3_0 !== preg_idx_t'(0) || p3_1 !== preg_idx_t'(1) || p3_2 !== preg_idx_t'(2))
      $fatal(1, "[w3] expected 0,1,2 got %0d,%0d,%0d", p3_0, p3_1, p3_2);
    tick();

    // Mispredict B1 -> rewind to 2 (only p3_2 freed)
    idle_3();
    mis_3   = 1'b1;
    brtag_3 = 3'd1;
    tick();
    if (dut_3.head_ptr_I !== TB_EXTIDX_W'(2))
      $fatal(1, "[w3_mis_B1] exp head=2 got %0d", dut_3.head_ptr_I);
    checks++;

    // Mispredict B0 -> rewind to 0 (all freed)
    idle_3();
    mis_3   = 1'b1;
    brtag_3 = 3'd0;
    tick();
    if (dut_3.head_ptr_I !== TB_EXTIDX_W'(0) || dut_3.count_I !== TB_EXTIDX_W'(TB_NUM_PREG))
      $fatal(1, "[w3_mis_B0] exp head=0 count=16 got %0d %0d", dut_3.head_ptr_I, dut_3.count_I);
    checks++;

    // -------------------------------------------------------------------------
    // 6. DISPATCH_W = 1 (single-bank) alloc, return, wrap, snapshot & rollback
    // -------------------------------------------------------------------------
    reset_all();
    idle_1();
    alloc_en_1     = 1'b1;
    req_alloc_1[0] = PREG_TYPE_INT;
    snap_1[0]      = 1'b1;
    ss_tag_1[0]    = 3'd5;
    #1;
    if (!ready_1 || resp_valid_1 !== 1'b1 || resp_alloc_1[0].idx !== preg_idx_t'(0))
      $fatal(1, "[w1_a0] ready=%b v=%b idx=%0d", ready_1, resp_valid_1, resp_alloc_1[0].idx);
    tick();

    idle_1();
    alloc_en_1     = 1'b1;
    req_alloc_1[0] = PREG_TYPE_INT;
    #1;
    if (resp_alloc_1[0].idx !== preg_idx_t'(1))
      $fatal(1, "[w1_a1] exp 1 got %0d", resp_alloc_1[0].idx);
    tick();

    idle_1();
    mis_1   = 1'b1;
    brtag_1 = 3'd5;
    tick();
    if (dut_1.head_ptr_I !== TB_EXTIDX_W'(1))
      $fatal(1, "[w1_mis] exp head=1 got %0d", dut_1.head_ptr_I);
    checks++;

    // -------------------------------------------------------------------------
    // 7. excp recovery: committed stays allocated, speculative freed, old snapshots reset
    // -------------------------------------------------------------------------
    reset_all();
    // Speculatively allocate 2 INT (p_old=0, p_new=1) and 1 FLOAT (p_f0=0), 1 INT (p1=2)
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_INT;
    req_alloc_2[1] = PREG_TYPE_INT;
    #1;
    p_old = resp_alloc_2[0].idx;
    p_new = resp_alloc_2[1].idx;
    tick();

    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_FLOAT;
    req_alloc_2[1] = PREG_TYPE_INT;
    #1;
    p_f0 = resp_alloc_2[0].idx;
    p1   = resp_alloc_2[1].idx;
    tick();

    // Commit p_old (stale=NONE) and p_new (stale=p_old) in same cycle
    idle_2();
    com_payout_2[0] = '{typ: PREG_TYPE_INT, idx: p_old};
    req_return_2[0] = '{typ: PREG_TYPE_NONE, idx: '0};
    com_payout_2[1] = '{typ: PREG_TYPE_INT, idx: p_new};
    req_return_2[1] = '{typ: PREG_TYPE_INT, idx: p_old};
    tick();

    // Trigger excp: head_I -> 2, tail_I = 17 (count_I = 15: only p_new used); head_F -> 0 (count_F = 16)
    idle_2();
    excp_2 = 1'b1;
    tick();
    if (dut_2.head_ptr_I !== TB_EXTIDX_W'(2) || dut_2.count_I !== TB_EXTIDX_W'(TB_NUM_PREG - 1) ||
        dut_2.head_ptr_F !== TB_EXTIDX_W'(0) || dut_2.count_F !== TB_EXTIDX_W'(TB_NUM_PREG)) begin
      $fatal(1, "[excp_recov] headI=%0d cntI=%0d headF=%0d cntF=%0d",
             dut_2.head_ptr_I, dut_2.count_I, dut_2.head_ptr_F, dut_2.count_F);
    end
    checks++;

    // Mispredict on old tag 3 after excp must NOT free committed p_new
    idle_2();
    mis_2   = 1'b1;
    brtag_2 = 3'd3;
    tick();
    if (dut_2.head_ptr_I !== TB_EXTIDX_W'(2)) begin
      $fatal(1, "[excp_ss_clr] head_I moved after excp! got %0d", dut_2.head_ptr_I);
    end
    checks++;

    // -------------------------------------------------------------------------
    // 8. 500-cycle randomized golden FIFO + invariant stress test (DUT 1)
    // -------------------------------------------------------------------------
    reset_all();
    for (int p = 0; p < TB_NUM_PREG; p++) begin
      g_fifo_I[p] = preg_idx_t'(p);
      g_fifo_F[p] = preg_idx_t'(p);
    end
    g_head_I = '0;
    g_tail_I = TB_EXTIDX_W'(TB_NUM_PREG);
    g_com_I  = '0;
    g_head_F = '0;
    g_tail_F = TB_EXTIDX_W'(TB_NUM_PREG);
    g_com_F  = '0;
    for (int t = 0; t < MAX_BR; t++) begin
      g_ss_I[t]         = '0;
      g_ss_F[t]         = '0;
      tag_active[t]     = 1'b0;
      tag_inflight_I[t] = 0;
      tag_inflight_F[t] = 0;
    end
    inflight_I.delete();
    inflight_F.delete();
    committed_I.delete();
    committed_F.delete();

    for (int cyc = 0; cyc < 500; cyc++) begin
      logic [TB_EXTIDX_W-1:0] g_cnt_I, g_cnt_F;
      logic g_ready, g_do_alloc;
      int aI_cnt, aF_cnt;
      int aI_after[W_DEF], aF_after[W_DEF];
      int chosen_tag;
      bit has_active_tag;
      logic [TB_NUM_PREG-1:0] seen_I, seen_F;

      idle_2();

      // Decide event: excp (rare), mispredict (on an active tag), or normal alloc/stall
      has_active_tag = 1'b0;
      chosen_tag = 0;
      for (int t = 0; t < MAX_BR; t++) begin
        if (tag_active[t]) begin
          has_active_tag = 1'b1;
          chosen_tag = t;
          break;
        end
      end

      if ((next_rng() % 37) == 0) begin
        excp_2 = 1'b1;
      end else if (has_active_tag && ((next_rng() % 11) == 0)) begin
        mis_2   = 1'b1;
        brtag_2 = br_tag_t'(chosen_tag);
      end else begin
        alloc_en_2 = ((next_rng() % 5) != 0);
        for (int k = 0; k < W_DEF; k++) begin
          int rtyp;
          rtyp = int'(next_rng() % 3);
          req_alloc_2[k] = (rtyp == 0) ? PREG_TYPE_INT :
                           (rtyp == 1) ? PREG_TYPE_FLOAT : PREG_TYPE_NONE;
          // Occasionally take snapshot on a free tag
          if ((next_rng() % 5) == 0) begin
            for (int t = 0; t < MAX_BR; t++) begin
              if (!tag_active[t] && !(k == 1 && snap_2[0] && ss_tag_2[0] == br_tag_t'(t))) begin
                snap_2[k]   = 1'b1;
                ss_tag_2[k] = br_tag_t'(t);
                break;
              end
            end
          end
        end
      end

      // Generate realistic in-order commits (com_payout) and returns (req_return) when !excp
      // Only commit items older than ALL active speculative branches
      if (!excp_2) begin
        int max_com_I, max_com_F;
        max_com_I = inflight_I.size();
        max_com_F = inflight_F.size();
        for (int t = 0; t < MAX_BR; t++) begin
          if (tag_active[t]) begin
            if (tag_inflight_I[t] < max_com_I) max_com_I = tag_inflight_I[t];
            if (tag_inflight_F[t] < max_com_F) max_com_F = tag_inflight_F[t];
          end
        end
        for (int k = 0; k < W_DEF; k++) begin
          int rcom;
          rcom = int'(next_rng() % 3);
          if (rcom == 0 && max_com_I > 0) begin
            com_payout_2[k] = '{typ: PREG_TYPE_INT, idx: inflight_I[0]};
            max_com_I--;
            // When committed pool gets > 4, return oldest committed preg as stale_pdst
            if (committed_I.size() > 4) begin
              req_return_2[k] = '{typ: PREG_TYPE_INT, idx: committed_I[0]};
              void'(committed_I.pop_front());
            end
            committed_I.push_back(inflight_I.pop_front());
            for (int t = 0; t < MAX_BR; t++) if (tag_active[t]) tag_inflight_I[t]--;
          end else if (rcom == 1 && max_com_F > 0) begin
            com_payout_2[k] = '{typ: PREG_TYPE_FLOAT, idx: inflight_F[0]};
            max_com_F--;
            if (committed_F.size() > 4) begin
              req_return_2[k] = '{typ: PREG_TYPE_FLOAT, idx: committed_F[0]};
              void'(committed_F.pop_front());
            end
            committed_F.push_back(inflight_F.pop_front());
            for (int t = 0; t < MAX_BR; t++) if (tag_active[t]) tag_inflight_F[t]--;
          end
        end
      end

      // Golden combinational check
      g_cnt_I    = g_tail_I - g_head_I;
      g_cnt_F    = g_tail_F - g_head_F;
      g_ready    = (g_cnt_I >= TB_EXTIDX_W'(W_DEF)) && (g_cnt_F >= TB_EXTIDX_W'(W_DEF));
      g_do_alloc = alloc_en_2 && g_ready && !mis_2 && !excp_2;

      #1;
      if (ready_2 !== g_ready) begin
        $fatal(1, "[rand cyc=%0d] ready exp=%b got=%b (cntI=%0d cntF=%0d)",
               cyc, g_ready, ready_2, g_cnt_I, g_cnt_F);
      end
      checks++;

      aI_cnt = 0;
      aF_cnt = 0;
      for (int k = 0; k < W_DEF; k++) begin
        if (g_ready && req_alloc_2[k] == PREG_TYPE_INT) begin
          preg_idx_t exp_p;
          exp_p = g_fifo_I[(int'(g_head_I) + aI_cnt) % TB_NUM_PREG];
          if (resp_valid_2[k] !== 1'b1 || resp_alloc_2[k].typ !== PREG_TYPE_INT ||
              resp_alloc_2[k].idx !== exp_p) begin
            $fatal(1, "[rand cyc=%0d] lane%0d INT exp=%0d got v=%b typ=%0d idx=%0d",
                   cyc, k, exp_p, resp_valid_2[k], resp_alloc_2[k].typ, resp_alloc_2[k].idx);
          end
          aI_cnt++;
        end else if (g_ready && req_alloc_2[k] == PREG_TYPE_FLOAT) begin
          preg_idx_t exp_p;
          exp_p = g_fifo_F[(int'(g_head_F) + aF_cnt) % TB_NUM_PREG];
          if (resp_valid_2[k] !== 1'b1 || resp_alloc_2[k].typ !== PREG_TYPE_FLOAT ||
              resp_alloc_2[k].idx !== exp_p) begin
            $fatal(1, "[rand cyc=%0d] lane%0d FLOAT exp=%0d got v=%b typ=%0d idx=%0d",
                   cyc, k, exp_p, resp_valid_2[k], resp_alloc_2[k].typ, resp_alloc_2[k].idx);
          end
          aF_cnt++;
        end else if (resp_valid_2[k] !== 1'b0) begin
          $fatal(1, "[rand cyc=%0d] lane%0d expected resp_valid=0, got 1", cyc, k);
        end
        aI_after[k] = aI_cnt;
        aF_after[k] = aF_cnt;
      end

      // Update golden state
      if (excp_2) begin
        g_head_I = g_com_I;
        g_head_F = g_com_F;
        for (int t = 0; t < MAX_BR; t++) begin
          g_ss_I[t]     = g_com_I;
          g_ss_F[t]     = g_com_F;
          tag_active[t] = 1'b0;
        end
        inflight_I.delete();
        inflight_F.delete();
      end else begin
        for (int k = 0; k < W_DEF; k++) begin
          if (req_return_2[k].typ == PREG_TYPE_INT) begin
            g_fifo_I[int'(g_tail_I) % TB_NUM_PREG] = req_return_2[k].idx;
            g_tail_I = g_tail_I + TB_EXTIDX_W'(1);
          end else if (req_return_2[k].typ == PREG_TYPE_FLOAT) begin
            g_fifo_F[int'(g_tail_F) % TB_NUM_PREG] = req_return_2[k].idx;
            g_tail_F = g_tail_F + TB_EXTIDX_W'(1);
          end
          if (com_payout_2[k].typ == PREG_TYPE_INT)   g_com_I = g_com_I + TB_EXTIDX_W'(1);
          if (com_payout_2[k].typ == PREG_TYPE_FLOAT) g_com_F = g_com_F + TB_EXTIDX_W'(1);
        end

        if (mis_2) begin
          int keep_I, keep_F;
          keep_I = tag_inflight_I[chosen_tag];
          keep_F = tag_inflight_F[chosen_tag];
          g_head_I = g_ss_I[chosen_tag];
          g_head_F = g_ss_F[chosen_tag];
          while (inflight_I.size() > keep_I) void'(inflight_I.pop_back());
          while (inflight_F.size() > keep_F) void'(inflight_F.pop_back());
          // Squash chosen_tag and any younger tags
          for (int t = 0; t < MAX_BR; t++) begin
            if (tag_active[t] &&
                (tag_inflight_I[t] >= keep_I && tag_inflight_F[t] >= keep_F)) begin
              tag_active[t] = 1'b0;
            end
          end
        end else if (g_do_alloc) begin
          int curI, curF;
          curI = 0;
          curF = 0;
          for (int k = 0; k < W_DEF; k++) begin
            if (req_alloc_2[k] == PREG_TYPE_INT) begin
              inflight_I.push_back(g_fifo_I[(int'(g_head_I) + curI) % TB_NUM_PREG]);
              curI++;
            end else if (req_alloc_2[k] == PREG_TYPE_FLOAT) begin
              inflight_F.push_back(g_fifo_F[(int'(g_head_F) + curF) % TB_NUM_PREG]);
              curF++;
            end
            if (snap_2[k]) begin
              int t;
              t = int'(ss_tag_2[k]);
              g_ss_I[t]         = g_head_I + TB_EXTIDX_W'(aI_after[k]);
              g_ss_F[t]         = g_head_F + TB_EXTIDX_W'(aF_after[k]);
              tag_active[t]     = 1'b1;
              tag_inflight_I[t] = inflight_I.size();
              tag_inflight_F[t] = inflight_F.size();
            end
          end
          g_head_I = g_head_I + TB_EXTIDX_W'(aI_cnt);
          g_head_F = g_head_F + TB_EXTIDX_W'(aF_cnt);
        end
      end

      tick();

      // Check pointer equality & full partition invariant (no leak, no duplicate!)
      if (dut_2.head_ptr_I !== g_head_I || dut_2.tail_ptr_I !== g_tail_I ||
          dut_2.head_ptr_F !== g_head_F || dut_2.tail_ptr_F !== g_tail_F) begin
        $fatal(1, "[rand cyc=%0d] ptr mismatch exp hI=%0d tI=%0d hF=%0d tF=%0d got %0d %0d %0d %0d",
               cyc, g_head_I, g_tail_I, g_head_F, g_tail_F,
               dut_2.head_ptr_I, dut_2.tail_ptr_I, dut_2.head_ptr_F, dut_2.tail_ptr_F);
      end

      seen_I = '0;
      seen_F = '0;
      g_cnt_I = g_tail_I - g_head_I;
      g_cnt_F = g_tail_F - g_head_F;
      for (int idx = 0; idx < int'(g_cnt_I); idx++)
        seen_I[g_fifo_I[(int'(g_head_I) + idx) % TB_NUM_PREG][TB_IDX_W-1:0]] = 1'b1;
      foreach (inflight_I[m])  seen_I[inflight_I[m][TB_IDX_W-1:0]]  = 1'b1;
      foreach (committed_I[m]) seen_I[committed_I[m][TB_IDX_W-1:0]] = 1'b1;

      for (int idx = 0; idx < int'(g_cnt_F); idx++)
        seen_F[g_fifo_F[(int'(g_head_F) + idx) % TB_NUM_PREG][TB_IDX_W-1:0]] = 1'b1;
      foreach (inflight_F[m])  seen_F[inflight_F[m][TB_IDX_W-1:0]]  = 1'b1;
      foreach (committed_F[m]) seen_F[committed_F[m][TB_IDX_W-1:0]] = 1'b1;

      if (seen_I !== '1 || seen_F !== '1 ||
          (int'(g_cnt_I) + inflight_I.size() + committed_I.size()) != TB_NUM_PREG ||
          (int'(g_cnt_F) + inflight_F.size() + committed_F.size()) != TB_NUM_PREG) begin
        $fatal(1, "[rand cyc=%0d] partition invariant broken! seenI=%h seenF=%h",
               cyc, seen_I, seen_F);
      end
      checks++;
    end

    $display("PASS: test_freelist (%0d checks)", checks);
    $finish;
  end
endmodule

`default_nettype wire
