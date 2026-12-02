`timescale 1ns / 1ps
`default_nettype none

module test_freelist;
  import ooo_types::*;

  localparam int TB_NUM_PREG = 16;
  localparam int W_DEF  = ooo_types::DISPATCH_W;
  localparam int W_3    = 3;

  logic clk;
  initial clk = 1'b0;
  always #5 clk = ~clk;

  logic rst;

  // DUT 1: DISPATCH_W = 2, NUM_PREG = 16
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

  // DUT 2: DISPATCH_W = 3, NUM_PREG = 16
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

  function automatic logic [TB_NUM_PREG-1:1] bit_of(input int idx);
    logic [TB_NUM_PREG-1:1] m;
    m = '0;
    if (idx >= 1 && idx < TB_NUM_PREG) m[idx] = 1'b1;
    return m;
  endfunction

  // Golden state for random stress test (DUT 1)
  logic [TB_NUM_PREG-1:1] g_free_I;
  logic [TB_NUM_PREG-1:1] g_free_F;
  logic [TB_NUM_PREG-1:1] g_comm_free_I;
  logic [TB_NUM_PREG-1:1] g_comm_free_F;
  logic [TB_NUM_PREG-1:1] g_alloc_I[MAX_BR];
  logic [TB_NUM_PREG-1:1] g_alloc_F[MAX_BR];

  int unsigned rng_state = 32'hcafe_babe;
  function automatic int unsigned next_rng();
    rng_state = rng_state ^ (rng_state << 13);
    rng_state = rng_state ^ (rng_state >> 17);
    rng_state = rng_state ^ (rng_state << 5);
    return rng_state;
  endfunction

  initial begin
    preg_idx_t p_jalr, p_add, p_f1, p_i2, p_old, p_new;
    preg_idx_t p3_0, p3_1, p3_2;
    logic [TB_NUM_PREG-1:1] snap_free_I, snap_free_F;

    rst = 1'b1;
    idle_2();
    idle_3();
    tick();
    rst = 1'b0;

    // 1. After reset: ready=1, all non-zero pregs free
    if (!ready_2 || dut_2.free_list_I !== '1 || dut_2.free_list_F !== '1) begin
      $fatal(1, "[reset] unexpected ready=%b freeI=%h freeF=%h",
             ready_2, dut_2.free_list_I, dut_2.free_list_F);
    end
    checks++;

    // 2. Per-lane brmask with JALR + younger instruction in same cycle:
    //    lane0 = jalr (alloc INT, snapshot tag 2, br_alive[0] = 0)
    //    lane1 = add  (alloc INT, br_alive[1] = bit 2)
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_INT;
    br_alive_2[0]  = 8'b0000_0000;
    snap_2[0]      = 1'b1;
    ss_tag_2[0]    = 3'd2;
    req_alloc_2[1] = PREG_TYPE_INT;
    br_alive_2[1]  = 8'b0000_0100;
    #1;
    if (resp_valid_2 !== 2'b11 || resp_alloc_2[0].idx == '0 ||
        resp_alloc_2[1].idx == '0 || resp_alloc_2[0].idx == resp_alloc_2[1].idx) begin
      $fatal(1, "[jalr_pair] invalid alloc resp_valid=%b idx0=%0d idx1=%0d",
             resp_valid_2, resp_alloc_2[0].idx, resp_alloc_2[1].idx);
    end
    p_jalr = resp_alloc_2[0].idx;
    p_add  = resp_alloc_2[1].idx;
    checks++;
    tick();

    // Next cycle: allocate 1 FLOAT and 1 INT both under tag 2
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_FLOAT;
    br_alive_2[0]  = 8'b0000_0100;
    req_alloc_2[1] = PREG_TYPE_INT;
    br_alive_2[1]  = 8'b0000_0100;
    #1;
    p_f1 = resp_alloc_2[0].idx;
    p_i2 = resp_alloc_2[1].idx;
    tick();

    // Verify all allocated pregs are currently marked used (0)
    if (dut_2.free_list_I[p_jalr] !== 1'b0 || dut_2.free_list_I[p_add] !== 1'b0 ||
        dut_2.free_list_I[p_i2] !== 1'b0 || dut_2.free_list_F[p_f1] !== 1'b0) begin
      $fatal(1, "[before_mis] expected allocated bits to be 0");
    end
    checks++;

    // Mispredict on tag 2: p_add, p_i2, p_f1 must return; p_jalr must stay allocated!
    idle_2();
    mis_2   = 1'b1;
    brtag_2 = 3'd2;
    tick();
    if (dut_2.free_list_I[p_jalr] !== 1'b0 || dut_2.free_list_I[p_add] !== 1'b1 ||
        dut_2.free_list_I[p_i2] !== 1'b1 || dut_2.free_list_F[p_f1] !== 1'b1) begin
      $fatal(1, "[after_mis] jalr_bit=%b add_bit=%b i2_bit=%b f1_bit=%b",
             dut_2.free_list_I[p_jalr], dut_2.free_list_I[p_add],
             dut_2.free_list_I[p_i2], dut_2.free_list_F[p_f1]);
    end
    checks++;

    // 3. Tag reuse with snapshot clear:
    //    Old branch on tag 4 allocates p_old -> resolves -> tag 4 reused with snapshot
    //    + same-cycle younger lane allocates p_new -> mispredict tag 4 must NOT free p_old!
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_INT;
    br_alive_2[0]  = 8'b0001_0000;  // tag 4
    #1;
    p_old = resp_alloc_2[0].idx;
    tick();

    // Reuse tag 4: lane0 takes snapshot on tag 4, lane1 allocates p_new under tag 4
    idle_2();
    alloc_en_2     = 1'b1;
    snap_2[0]      = 1'b1;
    ss_tag_2[0]    = 3'd4;
    req_alloc_2[1] = PREG_TYPE_INT;
    br_alive_2[1]  = 8'b0001_0000;
    #1;
    p_new = resp_alloc_2[1].idx;
    tick();

    // Mispredict on reused tag 4
    idle_2();
    mis_2   = 1'b1;
    brtag_2 = 3'd4;
    tick();
    if (dut_2.free_list_I[p_old] !== 1'b0 || dut_2.free_list_I[p_new] !== 1'b1) begin
      $fatal(1, "[tag_reuse] expected p_old(%0d)=0 p_new(%0d)=1, got %b %b",
             p_old, p_new, dut_2.free_list_I[p_old], dut_2.free_list_I[p_new]);
    end
    checks++;

    // 4. Stall (!alloc_en) suppresses both freelist alloc and alloclist snapshot/update
    //    First populate tag 5 with an allocation, then attempt stalled snapshot on tag 5.
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_FLOAT;
    br_alive_2[0]  = 8'b0010_0000;  // tag 5
    #1;
    p_f1 = resp_alloc_2[0].idx;
    tick();

    snap_free_I = dut_2.free_list_I;
    snap_free_F = dut_2.free_list_F;

    idle_2();
    alloc_en_2     = 1'b0;  // STALLED
    snap_2[0]      = 1'b1;
    ss_tag_2[0]    = 3'd5;  // must NOT clear tag 5!
    req_alloc_2[0] = PREG_TYPE_INT;
    br_alive_2[0]  = 8'b0010_0000;
    tick();

    if (dut_2.free_list_I !== snap_free_I || dut_2.free_list_F !== snap_free_F) begin
      $fatal(1, "[stall] freelist changed while alloc_en=0");
    end
    // Confirm tag 5 still frees p_f1 on mispredict (snapshot was suppressed during stall)
    idle_2();
    mis_2   = 1'b1;
    brtag_2 = 3'd5;
    tick();
    if (dut_2.free_list_F[p_f1] !== 1'b1) begin
      $fatal(1, "[stall_snap] tag 5 was cleared despite alloc_en=0");
    end
    checks++;

    // 5. Commit return (req_return) frees previously allocated p_jalr and p_old
    idle_2();
    req_return_2[0] = '{typ: PREG_TYPE_INT, idx: p_jalr};
    req_return_2[1] = '{typ: PREG_TYPE_INT, idx: p_old};
    tick();
    if (dut_2.free_list_I[p_jalr] !== 1'b1 || dut_2.free_list_I[p_old] !== 1'b1) begin
      $fatal(1, "[return] expected p_jalr and p_old to be freed");
    end
    checks++;

    // 6. 3-way multi-dispatch nested branches on dut_3:
    //    lane0 = add (under B0), lane1 = jalr(B1, under B0), lane2 = add (under B0, B1)
    idle_3();
    alloc_en_3     = 1'b1;
    req_alloc_3[0] = PREG_TYPE_INT;
    br_alive_3[0]  = 8'b0000_0001;  // B0
    req_alloc_3[1] = PREG_TYPE_INT;
    br_alive_3[1]  = 8'b0000_0001;  // B0
    snap_3[1]      = 1'b1;
    ss_tag_3[1]    = 3'd1;          // B1
    req_alloc_3[2] = PREG_TYPE_INT;
    br_alive_3[2]  = 8'b0000_0011;  // B0, B1
    #1;
    if (resp_valid_3 !== 3'b111) begin
      $fatal(1, "[w3] expected resp_valid=111, got %b", resp_valid_3);
    end
    p3_0 = resp_alloc_3[0].idx;
    p3_1 = resp_alloc_3[1].idx;
    p3_2 = resp_alloc_3[2].idx;
    tick();

    // Mispredict B1 -> only p3_2 freed; p3_0 and p3_1 remain allocated
    idle_3();
    mis_3   = 1'b1;
    brtag_3 = 3'd1;
    tick();
    if (dut_3.free_list_I[p3_0] !== 1'b0 || dut_3.free_list_I[p3_1] !== 1'b0 ||
        dut_3.free_list_I[p3_2] !== 1'b1) begin
      $fatal(1, "[w3_mis_B1] got p3_0=%b p3_1=%b p3_2=%b",
             dut_3.free_list_I[p3_0], dut_3.free_list_I[p3_1], dut_3.free_list_I[p3_2]);
    end
    checks++;

    // Mispredict B0 -> p3_0 and p3_1 are now freed as well
    idle_3();
    mis_3   = 1'b1;
    brtag_3 = 3'd0;
    tick();
    if (dut_3.free_list_I !== '1) begin
      $fatal(1, "[w3_mis_B0] expected all free, got %h", dut_3.free_list_I);
    end
    checks++;

    // 6b. excp recovery: comm_free_list tracking (including same-cycle commit WAW) + alloclist clear
    rst = 1'b1;
    idle_2();
    tick();
    rst = 1'b0;

    // Speculatively allocate 2 INT (p_old, p_new) and 1 FLOAT (p_f1) under tag 3
    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_INT;
    br_alive_2[0]  = 8'b0000_1000;
    req_alloc_2[1] = PREG_TYPE_INT;
    br_alive_2[1]  = 8'b0000_1000;
    #1;
    p_old = resp_alloc_2[0].idx;
    p_new = resp_alloc_2[1].idx;
    tick();

    idle_2();
    alloc_en_2     = 1'b1;
    req_alloc_2[0] = PREG_TYPE_FLOAT;
    br_alive_2[0]  = 8'b0000_1000;
    req_alloc_2[1] = PREG_TYPE_INT;
    br_alive_2[1]  = 8'b0000_1000;
    #1;
    p_f1 = resp_alloc_2[0].idx;
    p_i2 = resp_alloc_2[1].idx;
    tick();

    // Same-cycle commit WAW on INT: lane0 commits p_old (stale=NONE), lane1 commits p_new (stale=p_old)
    // Also p_f1 and p_i2 remain uncommitted (speculative).
    idle_2();
    com_payout_2[0] = '{typ: PREG_TYPE_INT, idx: p_old};
    req_return_2[0] = '{typ: PREG_TYPE_NONE, idx: '0};
    com_payout_2[1] = '{typ: PREG_TYPE_INT, idx: p_new};
    req_return_2[1] = '{typ: PREG_TYPE_INT, idx: p_old};
    tick();

    // Trigger excp: free_list must recover to comm_free_list (only p_new used; p_old, p_i2, p_f1 free)
    // and alloclist must be cleared.
    idle_2();
    excp_2 = 1'b1;
    tick();

    if (dut_2.free_list_I !== (~bit_of(int'(p_new))) || dut_2.free_list_F !== '1) begin
      $fatal(1, "[excp_recov] exp I=%h F=%h, got I=%h F=%h",
             ~bit_of(int'(p_new)), {TB_NUM_PREG-1{1'b1}}, dut_2.free_list_I, dut_2.free_list_F);
    end
    checks++;

    // Verify alloclist was cleared on excp: mispredict on tag 3 must NOT free committed p_new!
    idle_2();
    mis_2   = 1'b1;
    brtag_2 = 3'd3;
    tick();
    if (dut_2.free_list_I !== (~bit_of(int'(p_new)))) begin
      $fatal(1, "[excp_alloclist_clr] p_new was freed after excp! free_list_I=%h", dut_2.free_list_I);
    end
    checks++;

    // 7. Randomized golden model test (200 cycles on dut_2, including exhaustion, mispredict & excp)
    rst = 1'b1;
    idle_2();
    tick();
    rst = 1'b0;
    g_free_I      = '1;
    g_free_F      = '1;
    g_comm_free_I = '1;
    g_comm_free_F = '1;
    for (int t = 0; t < MAX_BR; t++) begin
      g_alloc_I[t] = '0;
      g_alloc_F[t] = '0;
    end

    for (int cyc = 0; cyc < 200; cyc++) begin
      logic g_ready, g_do_alloc;
      int candI[W_DEF], candF[W_DEF];
      int foundI, foundF;
      int idxI, idxF;
      logic [TB_NUM_PREG-1:1] aI[W_DEF], aF[W_DEF], aI_all, aF_all;
      logic [TB_NUM_PREG-1:1] retI, retF, payI, payF;
      brmask_t clr;

      // Drive randomized inputs
      excp_2     = ((next_rng() % 19) == 0);
      mis_2      = ((next_rng() % 9) == 0);
      brtag_2    = br_tag_t'(next_rng() % MAX_BR);
      alloc_en_2 = ((next_rng() % 5) != 0);

      for (int k = 0; k < W_DEF; k++) begin
        int rtyp;
        rtyp = int'(next_rng() % 3);
        req_alloc_2[k] = (rtyp == 0) ? PREG_TYPE_INT :
                         (rtyp == 1) ? PREG_TYPE_FLOAT : PREG_TYPE_NONE;
        br_alive_2[k]  = brmask_t'(next_rng());
        snap_2[k]      = ((next_rng() % 6) == 0);
        ss_tag_2[k]    = br_tag_t'(next_rng() % MAX_BR);

        // Occasionally return a random non-zero preg
        rtyp = int'(next_rng() % 6);
        if (rtyp == 0) begin
          req_return_2[k] = '{typ: PREG_TYPE_INT,
                              idx: preg_idx_t'(1 + int'(next_rng() % (TB_NUM_PREG - 1)))};
        end else if (rtyp == 1) begin
          req_return_2[k] = '{typ: PREG_TYPE_FLOAT,
                              idx: preg_idx_t'(1 + int'(next_rng() % (TB_NUM_PREG - 1)))};
        end else begin
          req_return_2[k] = '{typ: PREG_TYPE_NONE, idx: '0};
        end

        // Occasionally commit-payout a random non-zero preg
        rtyp = int'(next_rng() % 6);
        if (rtyp == 0) begin
          com_payout_2[k] = '{typ: PREG_TYPE_INT,
                              idx: preg_idx_t'(1 + int'(next_rng() % (TB_NUM_PREG - 1)))};
        end else if (rtyp == 1) begin
          com_payout_2[k] = '{typ: PREG_TYPE_FLOAT,
                              idx: preg_idx_t'(1 + int'(next_rng() % (TB_NUM_PREG - 1)))};
        end else begin
          com_payout_2[k] = '{typ: PREG_TYPE_NONE, idx: '0};
        end
      end

      // Compute golden combinational outputs (matches find_empty_slot: low & high for W=2)
      foundI = 0;
      foundF = 0;
      for (int k = 0; k < W_DEF; k++) begin
        candI[k] = 0;
        candF[k] = 0;
      end
      if (W_DEF == 2) begin
        for (int p = 1; p < TB_NUM_PREG; p++) begin
          if (g_free_I[p]) begin
            candI[0] = p;
            foundI++;
            break;
          end
        end
        for (int p = TB_NUM_PREG - 1; p >= 1; p--) begin
          if (g_free_I[p] && (foundI == 1) && (p != candI[0])) begin
            candI[1] = p;
            foundI++;
            break;
          end
        end
        for (int p = 1; p < TB_NUM_PREG; p++) begin
          if (g_free_F[p]) begin
            candF[0] = p;
            foundF++;
            break;
          end
        end
        for (int p = TB_NUM_PREG - 1; p >= 1; p--) begin
          if (g_free_F[p] && (foundF == 1) && (p != candF[0])) begin
            candF[1] = p;
            foundF++;
            break;
          end
        end
      end else begin
        for (int p = 1; p < TB_NUM_PREG; p++) begin
          if (g_free_I[p] && foundI < W_DEF) begin
            candI[foundI] = p;
            foundI++;
          end
          if (g_free_F[p] && foundF < W_DEF) begin
            candF[foundF] = p;
            foundF++;
          end
        end
      end
      g_ready = (foundI >= W_DEF) && (foundF >= W_DEF);
      g_do_alloc = alloc_en_2 && g_ready && !mis_2 && !excp_2;

      #1;
      if (ready_2 !== g_ready) begin
        $fatal(1, "[rand cyc=%0d] ready exp=%b got=%b", cyc, g_ready, ready_2);
      end
      checks++;

      idxI = 0;
      idxF = 0;
      aI_all = '0;
      aF_all = '0;
      for (int k = 0; k < W_DEF; k++) begin
        aI[k] = '0;
        aF[k] = '0;
        if (req_alloc_2[k] == PREG_TYPE_INT) begin
          if (g_ready) begin
            if (resp_valid_2[k] !== 1'b1 || resp_alloc_2[k].idx !== preg_idx_t'(candI[idxI])) begin
              $fatal(1, "[rand cyc=%0d] lane%0d INT exp idx=%0d got v=%b idx=%0d",
                     cyc, k, candI[idxI], resp_valid_2[k], resp_alloc_2[k].idx);
            end
            if (g_do_alloc) aI[k] = bit_of(candI[idxI]);
          end else if (resp_valid_2[k] !== 1'b0) begin
            $fatal(1, "[rand cyc=%0d] lane%0d expected resp_valid=0 when !ready", cyc, k);
          end
          idxI++;
        end else if (req_alloc_2[k] == PREG_TYPE_FLOAT) begin
          if (g_ready) begin
            if (resp_valid_2[k] !== 1'b1 || resp_alloc_2[k].idx !== preg_idx_t'(candF[idxF])) begin
              $fatal(1, "[rand cyc=%0d] lane%0d FLOAT exp idx=%0d got v=%b idx=%0d",
                     cyc, k, candF[idxF], resp_valid_2[k], resp_alloc_2[k].idx);
            end
            if (g_do_alloc) aF[k] = bit_of(candF[idxF]);
          end else if (resp_valid_2[k] !== 1'b0) begin
            $fatal(1, "[rand cyc=%0d] lane%0d expected resp_valid=0 when !ready", cyc, k);
          end
          idxF++;
        end else if (resp_valid_2[k] !== 1'b0) begin
          $fatal(1, "[rand cyc=%0d] lane%0d NONE expected resp_valid=0", cyc, k);
        end
        aI_all |= aI[k];
        aF_all |= aF[k];
      end

      // Golden next-state update
      retI = '0;
      retF = '0;
      payI = '0;
      payF = '0;
      for (int k = 0; k < W_DEF; k++) begin
        if (req_return_2[k].typ == PREG_TYPE_INT)   retI |= bit_of(int'(req_return_2[k].idx));
        if (req_return_2[k].typ == PREG_TYPE_FLOAT) retF |= bit_of(int'(req_return_2[k].idx));
        if (com_payout_2[k].typ == PREG_TYPE_INT)   payI |= bit_of(int'(com_payout_2[k].idx));
        if (com_payout_2[k].typ == PREG_TYPE_FLOAT) payF |= bit_of(int'(com_payout_2[k].idx));
      end

      if (excp_2) begin
        g_free_I = g_comm_free_I;
        g_free_F = g_comm_free_F;
        for (int t = 0; t < MAX_BR; t++) begin
          g_alloc_I[t] = '0;
          g_alloc_F[t] = '0;
        end
      end else begin
        if (mis_2) begin
          g_free_I = g_free_I | g_alloc_I[brtag_2] | retI;
          g_free_F = g_free_F | g_alloc_F[brtag_2] | retF;
        end else begin
          g_free_I = (g_free_I & ~aI_all) | retI;
          g_free_F = (g_free_F & ~aF_all) | retF;
        end
        g_comm_free_I = (g_comm_free_I & ~payI) | retI;
        g_comm_free_F = (g_comm_free_F & ~payF) | retF;

        clr = '0;
        for (int k = 0; k < W_DEF; k++) begin
          if (g_do_alloc && snap_2[k]) clr[ss_tag_2[k]] = 1'b1;
        end
        for (int t = 0; t < MAX_BR; t++) begin
          logic [TB_NUM_PREG-1:1] addI, addF;
          addI = '0;
          addF = '0;
          for (int k = 0; k < W_DEF; k++) begin
            if (br_alive_2[k][t]) begin
              addI |= aI[k];
              addF |= aF[k];
            end
          end
          g_alloc_I[t] = clr[t] ? addI : (g_alloc_I[t] | addI);
          g_alloc_F[t] = clr[t] ? addF : (g_alloc_F[t] | addF);
        end
      end

      tick();

      if (dut_2.free_list_I !== g_free_I || dut_2.free_list_F !== g_free_F ||
          dut_2.comm_free_list_I !== g_comm_free_I || dut_2.comm_free_list_F !== g_comm_free_F) begin
        $fatal(1, "[rand cyc=%0d] free mismatch exp I=%h F=%h cI=%h cF=%h, got I=%h F=%h cI=%h cF=%h",
               cyc, g_free_I, g_free_F, g_comm_free_I, g_comm_free_F,
               dut_2.free_list_I, dut_2.free_list_F, dut_2.comm_free_list_I, dut_2.comm_free_list_F);
      end
      checks++;
    end

    $display("PASS: test_freelist (%0d checks)", checks);
    $finish;
  end
endmodule

`default_nettype wire
