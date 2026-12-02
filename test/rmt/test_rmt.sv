`timescale 1ns / 1ps
`default_nettype none

module test_rmt;
  import types::*;
  import ooo_types::*;

  localparam int LREG_COUNT = 64;
  localparam int W_DEF      = ooo_types::DISPATCH_W;
  localparam int W_3        = 3;
  localparam preg_t PREG_NONE = '{typ: PREG_TYPE_NONE, idx: '0};

  logic clk;
  initial clk = 1'b0;
  always #5 clk = ~clk;

  logic rst;

  // DUT 1: DISPATCH_W = 2
  logic             mis_2, excp_2, stall_2;
  br_tag_t          mis_tag_2;
  logic             snap_2[W_DEF];
  br_tag_t          ss_tag_2[W_DEF];
  rf_idx_t          rd_r_2[W_DEF], rs1_r_2[W_DEF], rs2_r_2[W_DEF];
  preg_t            rd_o_2[W_DEF], rs1_o_2[W_DEF], rs2_o_2[W_DEF];
  rf_idx_t          wkey_2[W_DEF];
  preg_t            wval_2[W_DEF];
  logic [W_DEF-1:0] wval_en_2;
  rf_idx_t          ckey_2[W_DEF];
  preg_t            cval_2[W_DEF];
  logic [W_DEF-1:0] cval_en_2;

  rmt #(
      .LREG_COUNT(LREG_COUNT),
      .DISPATCH_W(W_DEF),
      .MAX_BR(MAX_BR)
  ) dut_2 (
      .clk(clk),
      .rst(rst),
      .mispredict(mis_2),
      .mis_brtag(mis_tag_2),
      .excp(excp_2),
      .stall(stall_2),
      .snapshot(snap_2),
      .ss_brtag(ss_tag_2),
      .rd_reqr(rd_r_2),
      .rs1_reqr(rs1_r_2),
      .rs2_reqr(rs2_r_2),
      .rd_respr(rd_o_2),
      .rs1_respr(rs1_o_2),
      .rs2_respr(rs2_o_2),
      .key_reqw(wkey_2),
      .value_reqw(wval_2),
      .valid_reqw(wval_en_2),
      .comm_key_reqw(ckey_2),
      .comm_value_reqw(cval_2),
      .comm_valid_reqw(cval_en_2)
  );

  // DUT 2: DISPATCH_W = 3
  logic           mis_3, excp_3, stall_3;
  br_tag_t        mis_tag_3;
  logic           snap_3[W_3];
  br_tag_t        ss_tag_3[W_3];
  rf_idx_t        rd_r_3[W_3], rs1_r_3[W_3], rs2_r_3[W_3];
  preg_t          rd_o_3[W_3], rs1_o_3[W_3], rs2_o_3[W_3];
  rf_idx_t        wkey_3[W_3];
  preg_t          wval_3[W_3];
  logic [W_3-1:0] wval_en_3;
  rf_idx_t        ckey_3[W_3];
  preg_t          cval_3[W_3];
  logic [W_3-1:0] cval_en_3;

  rmt #(
      .LREG_COUNT(LREG_COUNT),
      .DISPATCH_W(W_3),
      .MAX_BR(MAX_BR)
  ) dut_3 (
      .clk(clk),
      .rst(rst),
      .mispredict(mis_3),
      .mis_brtag(mis_tag_3),
      .excp(excp_3),
      .stall(stall_3),
      .snapshot(snap_3),
      .ss_brtag(ss_tag_3),
      .rd_reqr(rd_r_3),
      .rs1_reqr(rs1_r_3),
      .rs2_reqr(rs2_r_3),
      .rd_respr(rd_o_3),
      .rs1_respr(rs1_o_3),
      .rs2_respr(rs2_o_3),
      .key_reqw(wkey_3),
      .value_reqw(wval_3),
      .valid_reqw(wval_en_3),
      .comm_key_reqw(ckey_3),
      .comm_value_reqw(cval_3),
      .comm_valid_reqw(cval_en_3)
  );

  int checks = 0;

  function automatic preg_t mk_preg(input preg_type_t t, input int idx);
    return '{typ: t, idx: preg_idx_t'(idx)};
  endfunction

  task automatic tick();
    @(posedge clk);
    #1;
  endtask

  task automatic idle_2();
    mis_2     = 1'b0;
    mis_tag_2 = '0;
    excp_2    = 1'b0;
    stall_2   = 1'b0;
    wval_en_2 = '0;
    cval_en_2 = '0;
    for (int k = 0; k < W_DEF; k++) begin
      snap_2[k]   = 1'b0;
      ss_tag_2[k] = '0;
      rd_r_2[k]   = '0;
      rs1_r_2[k]  = '0;
      rs2_r_2[k]  = '0;
      wkey_2[k]   = '0;
      wval_2[k]   = PREG_NONE;
      ckey_2[k]   = '0;
      cval_2[k]   = PREG_NONE;
    end
  endtask

  task automatic idle_3();
    mis_3     = 1'b0;
    mis_tag_3 = '0;
    excp_3    = 1'b0;
    stall_3   = 1'b0;
    wval_en_3 = '0;
    cval_en_3 = '0;
    for (int k = 0; k < W_3; k++) begin
      snap_3[k]   = 1'b0;
      ss_tag_3[k] = '0;
      rd_r_3[k]   = '0;
      rs1_r_3[k]  = '0;
      rs2_r_3[k]  = '0;
      wkey_3[k]   = '0;
      wval_3[k]   = PREG_NONE;
      ckey_3[k]   = '0;
      cval_3[k]   = PREG_NONE;
    end
  endtask

  task automatic check_reg_2(input string label, input int lreg, input preg_t exp);
    rd_r_2[0]  = rf_idx_t'(lreg);
    rs1_r_2[0] = rf_idx_t'(lreg);
    rs2_r_2[0] = rf_idx_t'(lreg);
    #1;
    if (rd_o_2[0] !== exp || rs1_o_2[0] !== exp || rs2_o_2[0] !== exp) begin
      $fatal(1, "[%s] lreg=%0d exp=(%0d,%0d) got rd=(%0d,%0d) rs1=(%0d,%0d) rs2=(%0d,%0d)",
             label, lreg, exp.typ, exp.idx,
             rd_o_2[0].typ, rd_o_2[0].idx,
             rs1_o_2[0].typ, rs1_o_2[0].idx,
             rs2_o_2[0].typ, rs2_o_2[0].idx);
    end
    checks++;
  endtask

  task automatic check_reg_3(input string label, input int lreg, input preg_t exp);
    rs1_r_3[0] = rf_idx_t'(lreg);
    #1;
    if (rs1_o_3[0] !== exp) begin
      $fatal(1, "[%s] dut_3 lreg=%0d exp=(%0d,%0d) got=(%0d,%0d)",
             label, lreg, exp.typ, exp.idx, rs1_o_3[0].typ, rs1_o_3[0].idx);
    end
    checks++;
  endtask

  // Golden model for randomized test
  preg_t g_rmt[LREG_COUNT];
  preg_t g_snap[MAX_BR][LREG_COUNT];
  preg_t g_comm[LREG_COUNT];

  int unsigned rng_state = 32'hdead_beef;
  function automatic int unsigned next_rng();
    rng_state = rng_state ^ (rng_state << 13);
    rng_state = rng_state ^ (rng_state >> 17);
    rng_state = rng_state ^ (rng_state << 5);
    return rng_state;
  endfunction

  initial begin
    rst = 1'b1;
    idle_2();
    idle_3();
    tick();
    rst = 1'b0;

    // 1. After reset: all INT (0..31) and FLOAT (32..63) map to PREG_NONE
    for (int r = 0; r < LREG_COUNT; r++) begin
      check_reg_2("reset", r, PREG_NONE);
    end

    // 2. Write distinct INT and FLOAT registers sharing same 5-bit number (x5 and f5 = 37)
    idle_2();
    wval_en_2 = 2'b11;
    wkey_2[0] = 6'd5;
    wval_2[0] = mk_preg(PREG_TYPE_INT, 10);
    wkey_2[1] = 6'd37;
    wval_2[1] = mk_preg(PREG_TYPE_FLOAT, 20);
    tick();
    check_reg_2("int_x5",   5,  mk_preg(PREG_TYPE_INT, 10));
    check_reg_2("float_f5", 37, mk_preg(PREG_TYPE_FLOAT, 20));

    // 3. Same-cycle WAW across lanes: lane1 overwrites lane0
    idle_2();
    wval_en_2 = 2'b11;
    wkey_2[0] = 6'd5;
    wval_2[0] = mk_preg(PREG_TYPE_INT, 11);
    wkey_2[1] = 6'd5;
    wval_2[1] = mk_preg(PREG_TYPE_INT, 12);
    tick();
    check_reg_2("same_cyc_waw", 5, mk_preg(PREG_TYPE_INT, 12));

    // 4. Same-cycle snapshot ordering:
    //    4a: lane0 writes x3 -> p15, lane1 takes snapshot on tag 2 (must include x3=p15)
    idle_2();
    wval_en_2   = 2'b01;
    wkey_2[0]   = 6'd3;
    wval_2[0]   = mk_preg(PREG_TYPE_INT, 15);
    snap_2[1]   = 1'b1;
    ss_tag_2[1] = 3'd2;
    tick();

    // Speculative write after branch tag 2
    idle_2();
    wval_en_2 = 2'b01;
    wkey_2[0] = 6'd3;
    wval_2[0] = mk_preg(PREG_TYPE_INT, 16);
    tick();
    check_reg_2("spec_x3", 3, mk_preg(PREG_TYPE_INT, 16));

    // Mispredict tag 2 -> x3 must recover to p15 (NOT PREG_NONE!)
    idle_2();
    mis_2     = 1'b1;
    mis_tag_2 = 3'd2;
    tick();
    check_reg_2("mis_tag2_x3", 3, mk_preg(PREG_TYPE_INT, 15));

    //    4b: lane0 is jalr (writes x2 -> p21 AND takes snapshot on tag 3),
    //        lane1 writes x4 -> p22 (younger than jalr -> must NOT be in tag 3 snapshot!)
    idle_2();
    wval_en_2   = 2'b11;
    wkey_2[0]   = 6'd2;
    wval_2[0]   = mk_preg(PREG_TYPE_INT, 21);
    snap_2[0]   = 1'b1;
    ss_tag_2[0] = 3'd3;
    wkey_2[1]   = 6'd4;
    wval_2[1]   = mk_preg(PREG_TYPE_INT, 22);
    tick();
    check_reg_2("jalr_x2_pre", 2, mk_preg(PREG_TYPE_INT, 21));
    check_reg_2("jalr_x4_pre", 4, mk_preg(PREG_TYPE_INT, 22));

    // Mispredict tag 3 -> x2 stays p21, x4 reverts to PREG_NONE
    idle_2();
    mis_2     = 1'b1;
    mis_tag_2 = 3'd3;
    tick();
    check_reg_2("jalr_x2_post", 2, mk_preg(PREG_TYPE_INT, 21));
    check_reg_2("jalr_x4_post", 4, PREG_NONE);

    // 5. Stall gating: stall=1 blocks both rmt_entry and rmt_snapshot,
    //    but MUST still allow comm_valid_reqw to update rmt_commited!
    idle_2();
    stall_2     = 1'b1;
    wval_en_2   = 2'b11;
    wkey_2[0]   = 6'd2;
    wval_2[0]   = mk_preg(PREG_TYPE_INT, 60);  // must be blocked
    snap_2[0]   = 1'b1;
    ss_tag_2[0] = 3'd3;                        // must NOT overwrite tag 3 snapshot
    wkey_2[1]   = 6'd4;
    wval_2[1]   = mk_preg(PREG_TYPE_INT, 61);  // must be blocked
    cval_en_2   = 2'b01;
    ckey_2[0]   = 6'd7;
    cval_2[0]   = mk_preg(PREG_TYPE_INT, 30);  // commit MUST succeed during stall
    tick();
    check_reg_2("stall_keep_x2", 2, mk_preg(PREG_TYPE_INT, 21));
    check_reg_2("stall_keep_x4", 4, PREG_NONE);

    // 6. mispredict + simultaneous comm_valid_reqw:
    //    rmt_entry recovers from snapshot, AND rmt_commited records commit!
    idle_2();
    mis_2     = 1'b1;
    mis_tag_2 = 3'd3;
    cval_en_2 = 2'b01;
    ckey_2[0] = 6'd35;
    cval_2[0] = mk_preg(PREG_TYPE_FLOAT, 31);
    tick();
    check_reg_2("mis_with_comm_x2", 2, mk_preg(PREG_TYPE_INT, 21));

    // 7. excp restores rmt_entry from rmt_commited (x7=p30, f3=p31, everything else PREG_NONE)
    idle_2();
    excp_2 = 1'b1;
    tick();
    check_reg_2("excp_x7",  7,  mk_preg(PREG_TYPE_INT, 30));
    check_reg_2("excp_f3",  35, mk_preg(PREG_TYPE_FLOAT, 31));
    check_reg_2("excp_x2",  2,  PREG_NONE);
    check_reg_2("excp_x3",  3,  PREG_NONE);

    // 8. 3-way multi-branch same-cycle snapshot ordering on dut_3
    idle_3();
    wval_en_3   = 3'b111;
    wkey_3[0]   = 6'd1;  wval_3[0] = mk_preg(PREG_TYPE_INT, 1);
    wkey_3[1]   = 6'd2;  wval_3[1] = mk_preg(PREG_TYPE_INT, 2);
    snap_3[1]   = 1'b1;  ss_tag_3[1] = 3'd1;  // sees x1=p1, x2=p2 (not x3)
    wkey_3[2]   = 6'd3;  wval_3[2] = mk_preg(PREG_TYPE_INT, 3);
    snap_3[2]   = 1'b1;  ss_tag_3[2] = 3'd2;  // sees x1=p1, x2=p2, x3=p3
    tick();

    idle_3();
    wval_en_3 = 3'b001;
    wkey_3[0] = 6'd1; wval_3[0] = mk_preg(PREG_TYPE_INT, 9);
    tick();

    idle_3();
    mis_3 = 1'b1; mis_tag_3 = 3'd2;
    tick();
    check_reg_3("w3_tag2_x1", 1, mk_preg(PREG_TYPE_INT, 1));
    check_reg_3("w3_tag2_x2", 2, mk_preg(PREG_TYPE_INT, 2));
    check_reg_3("w3_tag2_x3", 3, mk_preg(PREG_TYPE_INT, 3));

    idle_3();
    mis_3 = 1'b1; mis_tag_3 = 3'd1;
    tick();
    check_reg_3("w3_tag1_x1", 1, mk_preg(PREG_TYPE_INT, 1));
    check_reg_3("w3_tag1_x2", 2, mk_preg(PREG_TYPE_INT, 2));
    check_reg_3("w3_tag1_x3", 3, PREG_NONE);

    // 9. Randomized golden model stress test (200 cycles on dut_2)
    rst = 1'b1;
    idle_2();
    tick();
    rst = 1'b0;
    for (int r = 0; r < LREG_COUNT; r++) begin
      g_rmt[r]  = PREG_NONE;
      g_comm[r] = PREG_NONE;
      for (int t = 0; t < MAX_BR; t++) g_snap[t][r] = PREG_NONE;
    end
    // Prime all snapshot slots before random mispredicts
    for (int t = 0; t < MAX_BR; t++) begin
      idle_2();
      snap_2[0]   = 1'b1;
      ss_tag_2[0] = br_tag_t'(t);
      tick();
    end

    for (int cyc = 0; cyc < 200; cyc++) begin
      preg_t g_next[W_DEF][LREG_COUNT];

      excp_2    = ((next_rng() % 19) == 0);
      mis_2     = ((next_rng() % 9) == 0);
      mis_tag_2 = br_tag_t'(next_rng() % MAX_BR);
      stall_2   = ((next_rng() % 4) == 0);

      for (int k = 0; k < W_DEF; k++) begin
        int lr, clr;
        lr = 1 + int'(next_rng() % 31);
        if ((next_rng() % 2) == 0) begin
          wkey_2[k] = rf_idx_t'(lr);
          wval_2[k] = mk_preg(PREG_TYPE_INT, 1 + int'(next_rng() % 63));
        end else begin
          wkey_2[k] = rf_idx_t'(32 + lr);
          wval_2[k] = mk_preg(PREG_TYPE_FLOAT, 1 + int'(next_rng() % 63));
        end
        wval_en_2[k] = ((next_rng() % 3) != 0);
        snap_2[k]    = ((next_rng() % 6) == 0);
        ss_tag_2[k]  = br_tag_t'(next_rng() % MAX_BR);

        clr = 1 + int'(next_rng() % 31);
        if ((next_rng() % 2) == 0) begin
          ckey_2[k] = rf_idx_t'(clr);
          cval_2[k] = mk_preg(PREG_TYPE_INT, 1 + int'(next_rng() % 63));
        end else begin
          ckey_2[k] = rf_idx_t'(32 + clr);
          cval_2[k] = mk_preg(PREG_TYPE_FLOAT, 1 + int'(next_rng() % 63));
        end
        cval_en_2[k] = ((next_rng() % 4) == 0);
      end

      // Golden next-state update
      for (int k = 0; k < W_DEF; k++) begin
        for (int r = 0; r < LREG_COUNT; r++) begin
          g_next[k][r] = (k == 0) ? g_rmt[r] : g_next[k-1][r];
        end
        if (wval_en_2[k]) g_next[k][wkey_2[k]] = wval_2[k];
      end

      if (excp_2) begin
        for (int r = 0; r < LREG_COUNT; r++) g_rmt[r] = g_comm[r];
      end else if (mis_2) begin
        for (int k = 0; k < W_DEF; k++) begin
          if (cval_en_2[k]) g_comm[ckey_2[k]] = cval_2[k];
        end
        for (int r = 0; r < LREG_COUNT; r++) g_rmt[r] = g_snap[mis_tag_2][r];
      end else begin
        for (int k = 0; k < W_DEF; k++) begin
          if (cval_en_2[k]) g_comm[ckey_2[k]] = cval_2[k];
        end
        if (!stall_2) begin
          for (int k = 0; k < W_DEF; k++) begin
            if (snap_2[k]) begin
              for (int r = 0; r < LREG_COUNT; r++) g_snap[ss_tag_2[k]][r] = g_next[k][r];
            end
          end
          for (int r = 0; r < LREG_COUNT; r++) g_rmt[r] = g_next[W_DEF-1][r];
        end
      end

      tick();

      for (int r = 0; r < LREG_COUNT; r++) begin
        if (dut_2.rmt_entry[r] !== g_rmt[r] || dut_2.rmt_commited[r] !== g_comm[r]) begin
          $fatal(1, "[rand cyc=%0d] r=%0d exp rmt=(%0d,%0d) comm=(%0d,%0d), got rmt=(%0d,%0d) comm=(%0d,%0d)",
                 cyc, r,
                 g_rmt[r].typ, g_rmt[r].idx, g_comm[r].typ, g_comm[r].idx,
                 dut_2.rmt_entry[r].typ, dut_2.rmt_entry[r].idx,
                 dut_2.rmt_commited[r].typ, dut_2.rmt_commited[r].idx);
        end
      end
      checks++;
    end

    $display("PASS: test_rmt (%0d checks)", checks);
    $finish;
  end
endmodule

`default_nettype wire
