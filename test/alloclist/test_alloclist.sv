`timescale 1ns / 1ps
`default_nettype none

module test_alloclist;
  import ooo_types::*;

  localparam int TB_NUM_PREG = 16;
  localparam int W_DEF  = ooo_types::DISPATCH_W;
  localparam int W_3    = 3;

  logic clk;
  initial clk = 1'b0;
  always #5 clk = ~clk;

  logic rst;

  // DUT 1: default DISPATCH_W (2)
  brmask_t              br_alive_2[W_DEF];
  logic [TB_NUM_PREG-1:1] alloc_I_2[W_DEF];
  logic [TB_NUM_PREG-1:1] alloc_F_2[W_DEF];
  logic                 snap_2[W_DEF];
  br_tag_t              ss_tag_2[W_DEF];
  br_tag_t              get_br_2;
  logic [TB_NUM_PREG-1:1] out_I_2;
  logic [TB_NUM_PREG-1:1] out_F_2;

  alloclist #(
      .NUM_PREG(TB_NUM_PREG),
      .DISPATCH_W(W_DEF)
  ) dut_2 (
      .clk(clk),
      .rst(rst),
      .br_alive(br_alive_2),
      .alloc_preg_I(alloc_I_2),
      .alloc_preg_F(alloc_F_2),
      .snapshot(snap_2),
      .ss_brtag(ss_tag_2),
      .get_br(get_br_2),
      .out_alloclist_I(out_I_2),
      .out_alloclist_F(out_F_2)
  );

  // DUT 2: DISPATCH_W = 3
  brmask_t              br_alive_3[W_3];
  logic [TB_NUM_PREG-1:1] alloc_I_3[W_3];
  logic [TB_NUM_PREG-1:1] alloc_F_3[W_3];
  logic                 snap_3[W_3];
  br_tag_t              ss_tag_3[W_3];
  br_tag_t              get_br_3;
  logic [TB_NUM_PREG-1:1] out_I_3;
  logic [TB_NUM_PREG-1:1] out_F_3;

  alloclist #(
      .NUM_PREG(TB_NUM_PREG),
      .DISPATCH_W(W_3)
  ) dut_3 (
      .clk(clk),
      .rst(rst),
      .br_alive(br_alive_3),
      .alloc_preg_I(alloc_I_3),
      .alloc_preg_F(alloc_F_3),
      .snapshot(snap_3),
      .ss_brtag(ss_tag_3),
      .get_br(get_br_3),
      .out_alloclist_I(out_I_3),
      .out_alloclist_F(out_F_3)
  );

  int checks = 0;

  task automatic tick();
    @(posedge clk);
    #1;
  endtask

  task automatic clear_inputs_2();
    for (int k = 0; k < W_DEF; k++) begin
      br_alive_2[k] = '0;
      alloc_I_2[k]  = '0;
      alloc_F_2[k]  = '0;
      snap_2[k]     = 1'b0;
      ss_tag_2[k]   = '0;
    end
  endtask

  task automatic clear_inputs_3();
    for (int k = 0; k < W_3; k++) begin
      br_alive_3[k] = '0;
      alloc_I_3[k]  = '0;
      alloc_F_3[k]  = '0;
      snap_3[k]     = 1'b0;
      ss_tag_3[k]   = '0;
    end
  endtask

  task automatic check_tag_2(
      input string                label,
      input br_tag_t              tag,
      input logic [TB_NUM_PREG-1:1] exp_I,
      input logic [TB_NUM_PREG-1:1] exp_F
  );
    get_br_2 = tag;
    #1;
    if (out_I_2 !== exp_I || out_F_2 !== exp_F) begin
      $fatal(1, "[%s] dut_2 tag=%0d exp I=%h F=%h, got I=%h F=%h",
             label, tag, exp_I, exp_F, out_I_2, out_F_2);
    end
    checks++;
  endtask

  task automatic check_tag_3(
      input string                label,
      input br_tag_t              tag,
      input logic [TB_NUM_PREG-1:1] exp_I,
      input logic [TB_NUM_PREG-1:1] exp_F
  );
    get_br_3 = tag;
    #1;
    if (out_I_3 !== exp_I || out_F_3 !== exp_F) begin
      $fatal(1, "[%s] dut_3 tag=%0d exp I=%h F=%h, got I=%h F=%h",
             label, tag, exp_I, exp_F, out_I_3, out_F_3);
    end
    checks++;
  endtask

  function automatic logic [TB_NUM_PREG-1:1] bit_of(input int idx);
    logic [TB_NUM_PREG-1:1] m;
    m = '0;
    if (idx >= 1 && idx < TB_NUM_PREG) m[idx] = 1'b1;
    return m;
  endfunction

  // Golden models for randomized stress test
  logic [TB_NUM_PREG-1:1] gold_I_2[MAX_BR];
  logic [TB_NUM_PREG-1:1] gold_F_2[MAX_BR];
  logic [TB_NUM_PREG-1:1] gold_I_3[MAX_BR];
  logic [TB_NUM_PREG-1:1] gold_F_3[MAX_BR];

  int unsigned rng_state = 32'h1357_2468;
  function automatic int unsigned next_rng();
    rng_state = rng_state ^ (rng_state << 13);
    rng_state = rng_state ^ (rng_state >> 17);
    rng_state = rng_state ^ (rng_state << 5);
    return rng_state;
  endfunction

  initial begin
    rst = 1'b1;
    get_br_2 = '0;
    get_br_3 = '0;
    clear_inputs_2();
    clear_inputs_3();
    tick();
    rst = 1'b0;

    // 1. Reset clears all entries
    for (int t = 0; t < MAX_BR; t++) begin
      check_tag_2("reset", br_tag_t'(t), '0, '0);
      check_tag_3("reset", br_tag_t'(t), '0, '0);
    end

    // 2. Same-cycle multi-lane OR accumulation on the same branch tag (tag 1)
    clear_inputs_2();
    br_alive_2[0] = 8'b0000_0010;
    alloc_I_2[0]  = bit_of(2);
    alloc_F_2[0]  = bit_of(3);
    br_alive_2[1] = 8'b0000_0010;
    alloc_I_2[1]  = bit_of(5);
    alloc_F_2[1]  = bit_of(7);
    tick();
    check_tag_2("same_br_or", 3'd1, bit_of(2) | bit_of(5), bit_of(3) | bit_of(7));
    check_tag_2("same_br_other", 3'd0, '0, '0);

    // 3. Per-lane distinct brmask (lane0: jalr tag 2 under tag 1, lane1: younger under tags 1 & 2)
    clear_inputs_2();
    br_alive_2[0] = 8'b0000_0010;  // older tag 1 only (not self tag 2)
    alloc_I_2[0]  = bit_of(4);
    snap_2[0]     = 1'b1;
    ss_tag_2[0]   = 3'd2;
    br_alive_2[1] = 8'b0000_0110;  // tags 1 and 2
    alloc_I_2[1]  = bit_of(6);
    alloc_F_2[1]  = bit_of(8);
    tick();
    check_tag_2("jalr_parent", 3'd1, bit_of(2) | bit_of(5) | bit_of(4) | bit_of(6),
                bit_of(3) | bit_of(7) | bit_of(8));
    check_tag_2("jalr_self",   3'd2, bit_of(6), bit_of(8));

    // 4. Snapshot clears stale entry while preserving other tags
    clear_inputs_2();
    snap_2[0]   = 1'b1;
    ss_tag_2[0] = 3'd1;
    tick();
    check_tag_2("snap_clear_1", 3'd1, '0, '0);
    check_tag_2("snap_keep_2",  3'd2, bit_of(6), bit_of(8));

    // 5. Same-cycle snapshot clear + younger lane allocation on the reused tag (tag 2)
    clear_inputs_2();
    snap_2[0]     = 1'b1;
    ss_tag_2[0]   = 3'd2;
    br_alive_2[0] = 8'b0000_0000;
    alloc_I_2[0]  = bit_of(9);     // branch's own rd -> must NOT enter tag 2
    br_alive_2[1] = 8'b0000_0100;  // younger lane depends on newly snapped tag 2
    alloc_I_2[1]  = bit_of(10);
    alloc_F_2[1]  = bit_of(11);
    tick();
    check_tag_2("reuse_same_cyc", 3'd2, bit_of(10), bit_of(11));

    // 6. 3-way scenario: [lane0=add under B0, lane1=beq(B1), lane2=jalr(B2)]
    // First put stale bits into B1 and B2 to verify both clear in the same cycle.
    clear_inputs_3();
    br_alive_3[0] = 8'b0000_0111;  // B0, B1, B2
    alloc_I_3[0]  = bit_of(1);
    alloc_F_3[0]  = bit_of(12);
    tick();

    clear_inputs_3();
    // lane0: add under B0
    br_alive_3[0] = 8'b0000_0001;
    alloc_I_3[0]  = bit_of(2);
    // lane1: beq taking B1 (under B0)
    br_alive_3[1] = 8'b0000_0001;
    snap_3[1]     = 1'b1;
    ss_tag_3[1]   = 3'd1;
    // lane2: jalr taking B2 (under B0, B1) with link rd = preg 3
    br_alive_3[2] = 8'b0000_0011;
    alloc_I_3[2]  = bit_of(3);
    snap_3[2]     = 1'b1;
    ss_tag_3[2]   = 3'd2;
    tick();
    check_tag_3("w3_B0", 3'd0, bit_of(1) | bit_of(2) | bit_of(3), bit_of(12));
    check_tag_3("w3_B1", 3'd1, bit_of(3), '0);
    check_tag_3("w3_B2", 3'd2, '0, '0);

    // 7. Randomized golden model verification (200 cycles on both W=2 and W=3)
    rst = 1'b1;
    clear_inputs_2();
    clear_inputs_3();
    tick();
    rst = 1'b0;
    for (int t = 0; t < MAX_BR; t++) begin
      gold_I_2[t] = '0;
      gold_F_2[t] = '0;
      gold_I_3[t] = '0;
      gold_F_3[t] = '0;
    end

    for (int cyc = 0; cyc < 200; cyc++) begin
      brmask_t clr2, clr3;
      logic [TB_NUM_PREG-1:1] addI2[MAX_BR], addF2[MAX_BR];
      logic [TB_NUM_PREG-1:1] addI3[MAX_BR], addF3[MAX_BR];

      clr2 = '0;
      for (int k = 0; k < W_DEF; k++) begin
        br_alive_2[k] = brmask_t'(next_rng());
        alloc_I_2[k]  = (next_rng() % 2 == 0) ? bit_of(1 + int'(next_rng() % (TB_NUM_PREG - 1))) : '0;
        alloc_F_2[k]  = (next_rng() % 2 == 0) ? bit_of(1 + int'(next_rng() % (TB_NUM_PREG - 1))) : '0;
        snap_2[k]     = ((next_rng() % 5) == 0);
        ss_tag_2[k]   = br_tag_t'(next_rng() % MAX_BR);
        if (snap_2[k]) clr2[ss_tag_2[k]] = 1'b1;
      end

      clr3 = '0;
      for (int k = 0; k < W_3; k++) begin
        br_alive_3[k] = brmask_t'(next_rng());
        alloc_I_3[k]  = (next_rng() % 2 == 0) ? bit_of(1 + int'(next_rng() % (TB_NUM_PREG - 1))) : '0;
        alloc_F_3[k]  = (next_rng() % 2 == 0) ? bit_of(1 + int'(next_rng() % (TB_NUM_PREG - 1))) : '0;
        snap_3[k]     = ((next_rng() % 5) == 0);
        ss_tag_3[k]   = br_tag_t'(next_rng() % MAX_BR);
        if (snap_3[k]) clr3[ss_tag_3[k]] = 1'b1;
      end

      for (int t = 0; t < MAX_BR; t++) begin
        addI2[t] = '0;
        addF2[t] = '0;
        for (int k = 0; k < W_DEF; k++) begin
          if (br_alive_2[k][t]) begin
            addI2[t] |= alloc_I_2[k];
            addF2[t] |= alloc_F_2[k];
          end
        end
        gold_I_2[t] = clr2[t] ? addI2[t] : (gold_I_2[t] | addI2[t]);
        gold_F_2[t] = clr2[t] ? addF2[t] : (gold_F_2[t] | addF2[t]);

        addI3[t] = '0;
        addF3[t] = '0;
        for (int k = 0; k < W_3; k++) begin
          if (br_alive_3[k][t]) begin
            addI3[t] |= alloc_I_3[k];
            addF3[t] |= alloc_F_3[k];
          end
        end
        gold_I_3[t] = clr3[t] ? addI3[t] : (gold_I_3[t] | addI3[t]);
        gold_F_3[t] = clr3[t] ? addF3[t] : (gold_F_3[t] | addF3[t]);
      end

      tick();

      for (int t = 0; t < MAX_BR; t++) begin
        check_tag_2("rand2", br_tag_t'(t), gold_I_2[t], gold_F_2[t]);
        check_tag_3("rand3", br_tag_t'(t), gold_I_3[t], gold_F_3[t]);
      end
    end

    $display("PASS: test_alloclist (%0d checks)", checks);
    $finish;
  end
endmodule

`default_nettype wire
