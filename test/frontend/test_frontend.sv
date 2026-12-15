`timescale 1ns / 1ps
`default_nettype none

module tb_i_mem #(
    parameter int FETCH_W = frontend_pkg::FETCH_W
) (
    input wire logic clk,
    input wire logic en,
    input wire types::pc_t addr[FETCH_W],
    output isa::instr_t instr[FETCH_W]
);
  types::word_t mem[1024];

  always_ff @(posedge clk) begin
    if (en) begin
      for (int i = 0; i < FETCH_W; i++) begin
        instr[i] <= isa::instr_t'(mem[addr[i][9:0]]);
      end
    end
  end
endmodule

module test_frontend;
  import types::*;
  import isa::*;
  import ooo_types::*;
  import frontend_pkg::*;

  localparam int FETCH_W = frontend_pkg::FETCH_W;
  localparam int DISPATCH_W = ooo_types::DISPATCH_W;
  localparam int EXP_SEQ_W = (FETCH_W < DISPATCH_W) ? FETCH_W : DISPATCH_W;
  localparam int GHR_SIZE_W = $clog2(FETCH_W + 1);
  localparam int FETCHQ_IDX_W = 2;  // 4 instruction entries for easy full-stall testing

  logic clk = 0;
  logic rst = 1;
  always #5 clk = ~clk;

  // DUT <-> i_mem
  pc_t fetch_pcs[FETCH_W];
  logic fetch_en;
  instr_t instrs[FETCH_W];

  br_update_t br_update = '0;
  logic req_stall = 0;
  fetchq_entry_t fetchq_dout[DISPATCH_W];
  logic fetchq_pop = 1;
  logic [DISPATCH_W-1:0] fetchq_valid;
  logic ftq_pop = 0;
  fetch_lane_t ftq_head_pc_lsb;
  fetch_lane_t ftq_head_last_br_lane;
  ghr_push_t ghr_push_comm = '0;
  logic excp = 0;
  pc_t excp_pc = '0;
  logic [FETCH_W-1:0] gshare_upd_taken = '0;
  logic [FETCH_W-1:0] gshare_upd_valid = '0;

  tb_i_mem #(
      .FETCH_W(FETCH_W)
  ) u_i_mem (
      .clk(clk),
      .en(fetch_en),
      .addr(fetch_pcs),
      .instr(instrs)
  );

  frontend_top #(
      .FETCHQ_IDX_WIDTH(FETCHQ_IDX_W),
      .RESET_PC(16'd0)
  ) dut (
      .clk(clk),
      .rst(rst),
      .fetch_pcs(fetch_pcs),
      .fetch_en(fetch_en),
      .instrs(instrs),
      .br_update(br_update),
      .req_stall(req_stall),
      .fetchq_dout(fetchq_dout),
      .fetchq_pop(fetchq_pop),
      .fetchq_valid(fetchq_valid),
      .ftq_pop(ftq_pop),
      .ftq_head_pc_lsb(ftq_head_pc_lsb),
      .ftq_head_last_br_lane(ftq_head_last_br_lane),
      .ghr_push_comm(ghr_push_comm),
      .excp(excp),
      .excp_pc(excp_pc),
      .gshare_upd_taken(gshare_upd_taken),
      .gshare_upd_valid(gshare_upd_valid)
  );

  // Secondary DUT to verify nonzero RESET_PC
  pc_t reset_fetch_pcs[FETCH_W];
  logic reset_fetch_en;
  instr_t reset_instrs[FETCH_W];
  fetchq_entry_t reset_fetchq_dout[DISPATCH_W];
  logic [DISPATCH_W-1:0] reset_fetchq_valid;

  fetch_lane_t reset_ftq_head_pc_lsb;
  fetch_lane_t reset_ftq_head_last_br_lane;

  tb_i_mem #(
      .FETCH_W(FETCH_W)
  ) u_reset_i_mem (
      .clk(clk),
      .en(reset_fetch_en),
      .addr(reset_fetch_pcs),
      .instr(reset_instrs)
  );

  frontend_top #(
      .FETCHQ_IDX_WIDTH(FETCHQ_IDX_W),
      .RESET_PC(16'd64)
  ) reset_dut (
      .clk(clk),
      .rst(rst),
      .fetch_pcs(reset_fetch_pcs),
      .fetch_en(reset_fetch_en),
      .instrs(reset_instrs),
      .br_update('0),
      .req_stall(1'b0),
      .fetchq_dout(reset_fetchq_dout),
      .fetchq_pop(1'b1),
      .fetchq_valid(reset_fetchq_valid),
      .ftq_pop(1'b0),
      .ftq_head_pc_lsb(reset_ftq_head_pc_lsb),
      .ftq_head_last_br_lane(reset_ftq_head_last_br_lane),
      .ghr_push_comm('0),
      .excp(1'b0),
      .excp_pc('0),
      .gshare_upd_taken('0),
      .gshare_upd_valid('0)
  );

  // Scoreboard queues: individual popped instructions and per-cycle pop counts/cycles
  fetchq_entry_t popped_instrs[$];
  int popped_instr_cycles[$];
  int popped_group_sizes[$];
  int popped_group_cycles[$];
  int cycle = 0;
  int checks = 0;
  bit reset_pc_checked = 0;

  // Instruction constructors (matching ISA v3.0 src/defs/isa.sv)
  function automatic word_t marker(input int pc);
    // Non-branch instruction (GRP_NONE_NN = 3'b0_01, distinct per PC)
    return 32'h2000_0000 | 32'(pc);
  endfunction

  function automatic word_t enc_branch(input int offset, input logic [1:0] cond = 2'b00);
    logic [14:0] imm15;
    imm15 = 15'(offset);
    return {isa::IBR_OP4, cond, 1'b0, imm15[14:6], 5'd3, imm15[5], 5'd2, imm15[4:0]};
  endfunction

  function automatic word_t enc_jal(input int offset, input logic [4:0] rd = 5'd0);
    return {isa::JAL_OP6, 16'(offset), 5'd0, rd};
  endfunction

  function automatic word_t enc_jalr(input logic [4:0] rd, input logic [4:0] rs1);
    return {isa::JALR_OP6, 16'd0, rs1, rd};
  endfunction

  function automatic word_t enc_i_nonbr(input logic [2:0] id3, input logic [4:0] rd, input logic [4:0] rs1);
    return {isa::GRP_I_II, id3, 16'd0, rs1, rd};
  endfunction

  // Capture popped instructions (downstream contract: ignore fetchq_valid on ber/excp)
  always @(posedge clk) begin
    if (rst) begin
      popped_instrs.delete();
      popped_instr_cycles.delete();
      popped_group_sizes.delete();
      popped_group_cycles.delete();
      cycle = 0;
      reset_pc_checked = 0;
    end else begin
      cycle++;
      if (!reset_pc_checked && |reset_fetchq_valid) begin
        logic [DISPATCH_W-1:0] exp_rst_valid;
        exp_rst_valid = (DISPATCH_W'(1) << EXP_SEQ_W) - DISPATCH_W'(1);
        if (reset_fetchq_valid !== exp_rst_valid) begin
          $fatal(1, "Nonzero RESET_PC valid mismatch: got=%b exp=%b",
                 reset_fetchq_valid, exp_rst_valid);
        end
        for (int i = 0; i < EXP_SEQ_W; i++) begin
          if (reset_fetchq_dout[i].pc !== (16'd64 + pc_t'(i)) ||
              reset_fetchq_dout[i].instr !== instr_t'(marker(64 + i))) begin
            $fatal(1, "Nonzero RESET_PC mismatch lane %0d: pc=%0d", i, reset_fetchq_dout[i].pc);
          end
        end
        reset_pc_checked = 1;
        checks++;
      end

      if ((br_update.mispredict || excp) && dut.fire_instr) begin
        $fatal(1, "fire_instr asserted during ber=%b excp=%b at cycle %0d",
               br_update.mispredict, excp, cycle);
      end

      if (!br_update.mispredict && !excp && fetchq_pop && |fetchq_valid) begin
        int grp_cnt;
        grp_cnt = 0;
        for (int i = 0; i < DISPATCH_W; i++) begin
          if (fetchq_valid[i]) begin
            pc_t lane_pc;
            lane_pc = fetchq_dout[i].pc;
            if (fetchq_dout[i].instr !== instr_t'(u_i_mem.mem[lane_pc[9:0]])) begin
              $fatal(1, "PC/instr mismatch at pc=%0d lane=%0d: got=%h exp=%h",
                     lane_pc, i, fetchq_dout[i].instr, u_i_mem.mem[lane_pc[9:0]]);
            end
            popped_instrs.push_back(fetchq_dout[i]);
            popped_instr_cycles.push_back(cycle);
            grp_cnt++;
          end else begin
            // Valid bits must be contiguous from LSB
            for (int j = i + 1; j < DISPATCH_W; j++) begin
              if (fetchq_valid[j])
                $fatal(1, "Non-contiguous fetchq_valid=%b at cycle %0d", fetchq_valid, cycle);
            end
          end
        end
        popped_group_sizes.push_back(grp_cnt);
        popped_group_cycles.push_back(cycle);
        checks++;
      end
    end
  end

  // BRAM 化された GShare PHT は rst でクリアされないため、テストシナリオ間で初期状態 (01) へ戻す
  generate
    for (genvar k = 0; k < FETCH_W; k++) begin : gen_reset_pht
      always @(posedge rst) begin
        for (int j = 0; j < frontend_pkg::GSHARE_ENTRY_SIZE; j++) begin
          dut.u_gshare.gen_pht[k].pht[j] = 2'b01;
        end
      end
    end
  endgenerate

  task automatic tick;
    @(posedge clk);
    #1;
  endtask

  task automatic reset_all;
    @(negedge clk);
    rst = 1;
    br_update = '0;
    req_stall = 0;
    fetchq_pop = 1;
    ftq_pop = 0;
    ghr_push_comm = '0;
    excp = 0;
    excp_pc = '0;
    gshare_upd_taken = '0;
    gshare_upd_valid = '0;
    for (int i = 0; i < 1024; i++) begin
      u_i_mem.mem[i] = marker(i);
      u_reset_i_mem.mem[i] = marker(i);
    end
    repeat (2) tick();
    for (int i = 0; i < FETCH_W; i++) begin
      if (fetch_pcs[i] !== pc_t'(i))
        $fatal(1, "Bad reset state: fetch_pcs[%0d]=%0d", i, fetch_pcs[i]);
    end
    if (dut.valid_F1 !== 1'b0)
      $fatal(1, "Bad reset state: valid_F1=%b", dut.valid_F1);
    @(negedge clk);
    rst = 0;
  endtask

  task automatic check_instr(
      input string label,
      input int idx,
      input pc_t exp_pc
  );
    if (popped_instrs.size() <= idx)
      $fatal(1, "%s: missing instr idx=%0d (have %0d)", label, idx, popped_instrs.size());
    if (popped_instrs[idx].pc !== exp_pc)
      $fatal(1, "%s[%0d]: expected pc=%0d, got pc=%0d",
             label, idx, exp_pc, popped_instrs[idx].pc);
    checks++;
  endtask

  task automatic pulse_ber(
      input br_tag_t tag,
      input ftq_idx_t ftq_idx,
      input logic taken,
      input pc_t target,
      input brmask_t resolve_m = '0
  );
    @(negedge clk);
    br_update = '0;
    br_update.mispredict = 1'b1;
    br_update.kill_mask  = brmask_t'(1) << tag;
    br_update.resolve_mask = resolve_m;
    br_update.tag        = tag;
    br_update.ftq_idx    = ftq_idx;
    br_update.taken      = taken;
    br_update.target     = target;
    tick();
    @(negedge clk);
    br_update = '0;
  endtask

  initial begin
    int base;
    br_tag_t t0, t1, t_jalr;
    ftq_idx_t f0, f_jalr;
    logic [15:0] ghr_before;

    // ------------------------------------------------------------------
    // 1. Reset vectors & sequential fetch (0 bubbles)
    // ------------------------------------------------------------------
    reset_all();
    repeat (10) tick();
    if (!reset_pc_checked) $fatal(1, "Nonzero RESET_PC was not observed");
    if (popped_group_sizes.size() < 5) $fatal(1, "Sequential fetch made too few groups");
    for (int g = 0; g < 5; g++) begin
      if (popped_group_sizes[g] != EXP_SEQ_W)
        $fatal(1, "seq group[%0d]: expected %0d instrs, got %0d",
               g, EXP_SEQ_W, popped_group_sizes[g]);
      for (int k = 0; k < EXP_SEQ_W; k++) begin
        int idx;
        idx = g * EXP_SEQ_W + k;
        check_instr("seq", idx, pc_t'(idx));
        if (popped_instrs[idx].predict_pc !== pc_t'(idx + 1))
          $fatal(1, "seq[%0d]: bad predict_pc", idx);
      end
      if (g > 0 && popped_group_cycles[g] != popped_group_cycles[g - 1] + 1)
        $fatal(1, "seq[%0d]: unexpected bubble (%0d -> %0d)",
               g, popped_group_cycles[g - 1], popped_group_cycles[g]);
    end
    $display("PASS: 1. reset vectors and 0-bubble %0d-way sequential fetch", FETCH_W);

    // ------------------------------------------------------------------
    // 2. Lane 0 & Lane 1 JAL, F0 squash (no wrong-path), cross-packet packing, and no brtag leak
    // ------------------------------------------------------------------
    reset_all();
    u_i_mem.mem[0]   = enc_jal(100);  // PC 0 -> 100
    u_i_mem.mem[101] = enc_jal(50);   // PC 101 -> 151
    // Chain 10 JALs from 151 -> 161 -> ... -> 251 (more than MAX_BR=8!)
    for (int k = 0; k < 10; k++) begin
      u_i_mem.mem[151 + k * 10] = enc_jal(10);
    end
    repeat (45) tick();
    check_instr("jal0", 0, 16'd0);
    if (popped_instrs[0].predict_pc !== 16'd100) $fatal(1, "jal0 predict_pc mismatch");
    check_instr("jal1_0", 1, 16'd100);
    check_instr("jal1_1", 2, 16'd101);
    if (popped_instrs[2].predict_pc !== 16'd151) $fatal(1, "jal1 predict_pc mismatch");
    for (int k = 0; k < 10; k++) begin
      check_instr("jal_chain", 3 + k, pc_t'(151 + k * 10));
    end
    check_instr("jal_after_0", 13, 16'd251);
    check_instr("jal_after_1", 14, 16'd252);
    if (dut.u_brtag_mng.brtag_freelist !== 8'hff)
      $fatal(1, "JAL leaked brtag: freelist=%b", dut.u_brtag_mng.brtag_freelist);

    // Cross-packet packing verification: stall pop while JAL (PC 0) + (PC 100, 101) enqueue
    reset_all();
    u_i_mem.mem[0] = enc_jal(100);
    @(negedge clk);
    fetchq_pop = 0;
    repeat (8) tick();  // PC 0 + PC 100,101 buffered -> >=3 entries in fetchq
    if (fetchq_valid !== 2'b11 || fetchq_dout[0].pc !== 16'd0 || fetchq_dout[1].pc !== 16'd100)
      $fatal(1, "Cross-packet packing failed: valid=%b pc0=%0d pc1=%0d",
             fetchq_valid, fetchq_dout[0].pc, fetchq_dout[1].pc);
    @(negedge clk);
    fetchq_pop = 1;
    repeat (5) tick();
    check_instr("pack_0", 0, 16'd0);
    check_instr("pack_1", 1, 16'd100);
    check_instr("pack_2", 2, 16'd101);
    if (popped_group_sizes[0] !== 2)
      $fatal(1, "Expected first popped group to pack 2 instrs across packets, got %0d",
             popped_group_sizes[0]);
    $display("PASS: 2. lane0/lane1 JAL, F0 squash, cross-packet packing, and zero brtag leak");

    // ------------------------------------------------------------------
    // 3. RAS call/ret (push PC+1), ADDI/LW2 non-trigger, and RAS rollback on ber
    // ------------------------------------------------------------------
    reset_all();
    u_i_mem.mem[0]  = enc_i_nonbr(3'b010, 5'd2, 5'd2);  // ADDI (rd=ra, rs1=ra) -> NOT call/ret
    u_i_mem.mem[1]  = enc_jal(19, 5'd2);                // JAL ra, +19 -> target 20, push return PC=2
    u_i_mem.mem[20] = enc_i_nonbr(3'b111, 5'd0, 5'd2);  // LW2 (rs1=ra) -> NOT ret
    u_i_mem.mem[21] = enc_jalr(5'd0, 5'd2);             // RET -> pops 2
    repeat (16) tick();
    check_instr("ras_call_0", 0, 16'd0);
    check_instr("ras_call_1", 1, 16'd1);
    check_instr("ras_ret_0",  2, 16'd20);
    check_instr("ras_ret_1",  3, 16'd21);
    if (popped_instrs[3].predict_pc !== 16'd2)
      $fatal(1, "RAS ret predicted %0d, expected 2", popped_instrs[3].predict_pc);
    check_instr("ras_returned_0", 4, 16'd2);
    check_instr("ras_returned_1", 5, 16'd3);

    // RAS rollback test: call pushes 1, then BEQ(NT) + JAL call(+39) pushes 22; ber on BEQ restores RAS top=1
    reset_all();
    u_i_mem.mem[0]   = enc_jal(20, 5'd2);            // call -> 20, push 1
    u_i_mem.mem[20]  = enc_branch(80);               // BEQ (predicted NT)
    u_i_mem.mem[21]  = enc_jal(39, 5'd2);            // speculative call -> 60, push 22
    u_i_mem.mem[100] = enc_jalr(5'd0, 5'd2);         // RET -> must predict 1 after rollback!
    repeat (10) tick();
    check_instr("ras_rb_call",   0, 16'd0);
    check_instr("ras_rb_spec_0", 1, 16'd20);
    check_instr("ras_rb_spec_1", 2, 16'd21);
    t0 = popped_instrs[1].brtag;
    f0 = popped_instrs[1].ftq_idx;
    if (dut.ras_target !== 16'd22)
      $fatal(1, "Expected speculative RAS top=22 before ber, got %0d", dut.ras_target);
    base = popped_instrs.size();
    pulse_ber(t0, f0, 1'b1, 16'd100);
    if (dut.ras_target !== 16'd1)
      $fatal(1, "RAS did not roll back to 1 after ber, got %0d", dut.ras_target);
    repeat (10) tick();
    check_instr("ras_rb_ret",     base, 16'd100);
    if (popped_instrs[base].predict_pc !== 16'd1)
      $fatal(1, "Post-rollback RET predicted %0d, expected 1", popped_instrs[base].predict_pc);
    check_instr("ras_rb_after_0", base + 1, 16'd1);
    check_instr("ras_rb_after_1", base + 2, 16'd2);
    $display("PASS: 3. RAS call/ret (PC+1), ADDI/LW guard, and RAS rollback on ber");

    // ------------------------------------------------------------------
    // 4. Conditional branch (trailing NT, 2-branch recovery), GHR recovery, GShare hysteresis via FTQ head
    // ------------------------------------------------------------------
    reset_all();
    u_i_mem.mem[1] = enc_branch(40);  // BEQ at PC 1 (initial GShare 01 -> NT)
    repeat (8) tick();
    check_instr("trail_nt_0", 0, 16'd0);
    check_instr("trail_nt_1", 1, 16'd1);
    if (popped_instrs[1].predict_pc !== 16'd2)
      $fatal(1, "Trailing NT branch predict_pc=%0d, expected 2", popped_instrs[1].predict_pc);
    check_instr("trail_nt_2", 2, 16'd2);  // Must NOT jump to 41!
    check_instr("trail_nt_3", 3, 16'd3);
    if (dut.ghr !== 16'd0) $fatal(1, "GHR after 1 NT branch expected 0, got %h", dut.ghr);

    // Train the lane of PC 1 in FTQ head as TAKEN (01 -> 11)
    @(negedge clk);
    gshare_upd_valid = FETCH_W'(1) << (1 % FETCH_W);
    gshare_upd_taken = FETCH_W'(1) << (1 % FETCH_W);
    ftq_pop = 1'b1;
    tick();
    @(negedge clk);
    gshare_upd_valid = '0;
    gshare_upd_taken = '0;
    ftq_pop = 1'b0;

    // Flush back to PC 0 via excp so GHR resets to ghr_commited=0 (same gshare_idx)
    @(negedge clk);
    excp = 1'b1;
    excp_pc = 16'd0;
    tick();
    @(negedge clk);
    excp = 1'b0;
    base = popped_instrs.size();
    repeat (10) tick();
    check_instr("trained_taken_0", base, 16'd0);
    check_instr("trained_taken_1", base + 1, 16'd1);
    if (popped_instrs[base + 1].predict_pc !== 16'd41)
      $fatal(1, "Trained GShare did not predict taken 41 (got %0d)",
             popped_instrs[base + 1].predict_pc);
    check_instr("trained_taken_2", base + 2, 16'd41);
    check_instr("trained_taken_3", base + 3, 16'd42);
    if (dut.ghr !== 16'h0001)
      $fatal(1, "GHR after 1 taken branch expected 1, got %h", dut.ghr);

    // Two conditional branches (same packet when FETCH_W>=2, consecutive packets when FETCH_W==1)
    reset_all();
    u_i_mem.mem[0] = enc_branch(30);  // BEQ 0 (NT)
    u_i_mem.mem[1] = enc_branch(50);  // BEQ 1 (NT)
    u_i_mem.mem[2] = enc_branch(70);  // BEQ 2 (NT)
    repeat (8) tick();
    check_instr("two_br_0", 0, 16'd0);
    check_instr("two_br_1", 1, 16'd1);
    t0 = popped_instrs[0].brtag;
    t1 = popped_instrs[1].brtag;
    f0 = popped_instrs[1].ftq_idx;
    if (t0 === t1) $fatal(1, "Two branches got identical brtag %0d", t0);
    // Recover branch 1 (taken=1): branch 0 was NT (0), branch 1 actually T (1) -> GHR = ...01
    pulse_ber(t1, f0, 1'b1, 16'd51);
    if (dut.ghr !== 16'h0001)
      $fatal(1, "GHR recovery for 2nd branch expected 0001, got %h", dut.ghr);
    $display("PASS: 4. trailing NT branch, GShare FTQ-head training, and 2-branch GHR recovery");

    // ------------------------------------------------------------------
    // 5. BTB trains ONLY on non-ret JALR (NOT on BEQ or ret)
    // ------------------------------------------------------------------
    reset_all();
    u_i_mem.mem[0]  = enc_branch(10);               // BEQ at PC 0
    u_i_mem.mem[10] = enc_jalr(5'd0, 5'd2);         // ret at PC 10 (rs1=x2=ra)
    u_i_mem.mem[30] = enc_jalr(5'd0, 5'd3);         // non-ret JALR at PC 30
    repeat (7) tick();
    check_instr("btb_beq", 0, 16'd0);
    // Mispredict BEQ -> redirect to PC 10 (ret); BTB[0] MUST stay invalid
    pulse_ber(popped_instrs[0].brtag, popped_instrs[0].ftq_idx, 1'b1, 16'd10);
    if (dut.u_btb.btb_entry_valid[0])
      $fatal(1, "BEQ mispredict polluted BTB[0]");

    base = popped_instrs.size();
    repeat (7) tick();
    check_instr("btb_ret", base, 16'd10);
    // Mispredict ret -> redirect to PC 30 (non-ret JALR); BTB[10] MUST stay invalid
    pulse_ber(popped_instrs[base].brtag, popped_instrs[base].ftq_idx, 1'b1, 16'd30);
    if (dut.u_btb.btb_entry_valid[10])
      $fatal(1, "RET mispredict polluted BTB[10]");

    base = popped_instrs.size();
    repeat (7) tick();
    check_instr("btb_jalr_cold_0", base, 16'd30);  // BTB miss -> sequential fallback
    check_instr("btb_jalr_cold_1", base + 1, 16'd31);
    if (popped_instrs[base].predict_pc !== 16'd31)
      $fatal(1, "Cold non-ret JALR predict_pc=%0d, expected 31", popped_instrs[base].predict_pc);
    t_jalr = popped_instrs[base].brtag;
    f_jalr = popped_instrs[base].ftq_idx;
    // Mispredict non-ret JALR -> redirect to PC 80; BTB[30] MUST be trained to 80!
    pulse_ber(t_jalr, f_jalr, 1'b1, 16'd80);
    if (!dut.u_btb.btb_entry_valid[30] || dut.u_btb.btb_entry[30].target !== 16'd80)
      $fatal(1, "Non-ret JALR did not train BTB[30] -> 80");

    // Re-enter PC 30 via excp and verify warm BTB prediction jumps to 80
    @(negedge clk);
    excp = 1'b1;
    excp_pc = 16'd30;
    tick();
    @(negedge clk);
    excp = 1'b0;
    base = popped_instrs.size();
    repeat (10) tick();
    check_instr("btb_jalr_warm",     base, 16'd30);
    if (popped_instrs[base].predict_pc !== 16'd80)
      $fatal(1, "Warm non-ret JALR predicted %0d, expected 80", popped_instrs[base].predict_pc);
    check_instr("btb_jalr_target_0", base + 1, 16'd80);
    check_instr("btb_jalr_target_1", base + 2, 16'd81);
    $display("PASS: 5. BTB selective training (non-ret JALR only) and warm hit");

    // ------------------------------------------------------------------
    // 6. Stalls: req_stall and brtag exhaustion stall
    // ------------------------------------------------------------------
    reset_all();
    u_i_mem.mem[2] = enc_branch(20);
    u_i_mem.mem[3] = enc_jal(40, 5'd2);  // call at PC 3 (rd=x2=ra)
    repeat ((FETCH_W == 1) ? 3 : 2) tick();  // PC 2 now at pcs_F1[0]
    @(negedge clk);
    req_stall = 1'b1;
    ghr_before = dut.ghr;
    repeat (3) begin
      tick();
      if (dut.pcs_F1[0] !== 16'd2 || !dut.valid_F1 || dut.ghr !== ghr_before ||
          dut.u_brtag_mng.brtag_freelist !== 8'hff || dut.ras_target !== 16'd0)
        $fatal(1, "req_stall mutated frontend state");
    end
    @(negedge clk);
    req_stall = 1'b0;
    repeat (10) tick();
    check_instr("stall_0", 0, 16'd0);
    check_instr("stall_1", 1, 16'd1);
    check_instr("stall_2", 2, 16'd2);
    check_instr("stall_3", 3, 16'd3);
    check_instr("stall_4", 4, 16'd43);
    check_instr("stall_5", 5, 16'd44);
    if (dut.ras_target !== 16'd4)
      $fatal(1, "Call after req_stall pushed %0d, expected 4", dut.ras_target);

    if (FETCH_W >= 2) begin
      // brtag 1-free with 2-branch packet: fill 7 tags (PC 0..6), then PC 8,9 = [BEQ, BEQ]
      reset_all();
      for (int i = 0; i < 7; i++) u_i_mem.mem[i] = enc_branch(100);
      u_i_mem.mem[8] = enc_branch(100);
      u_i_mem.mem[9] = enc_branch(100);
      repeat (10) tick();
      // 7 tags allocated (7 branches in PC 0..6, PC 7 is non-branch) -> 1 tag left; {8,9} must stall!
      if (!dut.frontend_stall || dut.pcs_F1[0] !== 16'd8 || $countones(dut.u_brtag_mng.brtag_freelist) !== 1)
        $fatal(1, "Expected 2-branch packet at PC 8 to stall with 1 free brtag (stall=%b pc=%0d free=%b)",
               dut.frontend_stall, dut.pcs_F1[0], dut.u_brtag_mng.brtag_freelist);
      base = popped_instrs.size();
      // Resolve 1 older tag -> 2 free tags -> {8,9} must now fire!
      @(negedge clk);
      br_update = '0;
      br_update.resolve_mask = 8'b0000_0001;
      tick();
      @(negedge clk);
      br_update = '0;
      repeat (4) tick();
      check_instr("brtag_2br_unblocked_0", base, 16'd8);
      check_instr("brtag_2br_unblocked_1", base + 1, 16'd9);
      if (popped_instrs[base].brtag === popped_instrs[base + 1].brtag)
        $fatal(1, "2-branch packet after unblock got duplicate tags");
    end else begin
      // brtag 0-free with 1-way fetch: fill all 8 tags (PC 0..7), then PC 8 = BEQ must stall!
      reset_all();
      for (int i = 0; i < 9; i++) u_i_mem.mem[i] = enc_branch(100);
      repeat (14) tick();
      if (!dut.frontend_stall || dut.pcs_F1[0] !== 16'd8 || dut.u_brtag_mng.brtag_freelist !== 8'h00)
        $fatal(1, "Expected branch at PC 8 to stall with 0 free brtag (stall=%b pc=%0d free=%b)",
               dut.frontend_stall, dut.pcs_F1[0], dut.u_brtag_mng.brtag_freelist);
      base = popped_instrs.size();
      @(negedge clk);
      br_update = '0;
      br_update.resolve_mask = 8'b0000_0001;
      tick();
      @(negedge clk);
      br_update = '0;
      repeat (4) tick();
      check_instr("brtag_1br_unblocked", base, 16'd8);
    end
    $display("PASS: 6. req_stall hold and brtag exhaustion stall");

    // ------------------------------------------------------------------
    // 7. resolve_mask updates fetchq buffered entries + same-cycle pop + kill_mask younger tag reclaim
    // ------------------------------------------------------------------
    reset_all();
    u_i_mem.mem[0] = enc_branch(50);  // tag 0
    u_i_mem.mem[2] = enc_branch(60);  // tag 1 (depends on tag 0)
    @(negedge clk);
    fetchq_pop = 0;  // hold instructions inside fetchq (4 entries: PC 0,1,2,3)
    repeat (8) tick();
    // Resolve tag 0 while instructions wait in fetchq
    @(negedge clk);
    br_update = '0;
    br_update.resolve_mask = 8'b0000_0001;
    tick();
    @(negedge clk);
    br_update = '0;
    fetchq_pop = 1;
    base = popped_instrs.size();
    repeat (6) tick();
    // Buffered PC 2,3 and subsequent PC 4 must have bit 0 cleared in brmask!
    if ((popped_instrs[base + 2].brmask & 8'b0000_0001) !== 8'b0 ||
        (popped_instrs[base + 3].brmask & 8'b0000_0001) !== 8'b0 ||
        (popped_instrs[base + 4].brmask & 8'b0000_0001) !== 8'b0)
      $fatal(1, "fetchq buffered brmask did not clear resolved bit 0");

    // kill_mask younger tag reclaim: tag 0 (older) killed -> younger tag 1,2 must also be reclaimed!
    reset_all();
    u_i_mem.mem[0] = enc_branch(50);  // tag 0
    u_i_mem.mem[2] = enc_branch(60);  // tag 1 (brmask has bit 0)
    u_i_mem.mem[4] = enc_branch(70);  // tag 2 (brmask has bits 0,1)
    repeat (8) tick();
    if ($countones(dut.u_brtag_mng.brtag_freelist) !== 5)
      $fatal(1, "Expected 3 allocated tags (5 free), got %b", dut.u_brtag_mng.brtag_freelist);
    pulse_ber(popped_instrs[0].brtag, popped_instrs[0].ftq_idx, 1'b1, 16'd50);
    if (dut.u_brtag_mng.brtag_freelist !== 8'hff)
      $fatal(1, "kill_mask did not reclaim younger tags: freelist=%b", dut.u_brtag_mng.brtag_freelist);
    $display("PASS: 7. fetchq resolve_mask update and kill_mask younger brtag reclamation");

    // ------------------------------------------------------------------
    // 8. ber overrides full-fetchq stall & excp > ber priority + full flush
    // ------------------------------------------------------------------
    reset_all();
    u_i_mem.mem[0] = enc_branch(50);
    @(negedge clk);
    fetchq_pop = 0;  // fill fetchq completely (4 instruction entries)
    repeat (10) tick();
    if (!dut.frontend_stall || dut.fetchq_ready)
      $fatal(1, "Expected full fetchq stall");
    base = popped_instrs.size();
    pulse_ber(3'd0, 5'd0, 1'b1, 16'd120);
    if (fetchq_valid !== '0) $fatal(1, "ber did not flush fetchq: valid=%b", fetchq_valid);
    @(negedge clk);
    fetchq_pop = 1;
    repeat (7) tick();
    check_instr("ber_override_0", base, 16'd120);
    check_instr("ber_override_1", base + 1, 16'd121);

    // Simultaneous excp + ber: excp must win (redirect to excp_pc=200, NOT ber=999, flush all, restore comm GHR)
    reset_all();
    u_i_mem.mem[0] = enc_jalr(5'd0, 5'd3);         // non-ret JALR -> tag 0
    // Set committed GHR = 16'h0001
    @(negedge clk);
    ghr_push_comm = '{size: GHR_SIZE_W'(1), taken: FETCH_W'(1)};
    tick();
    @(negedge clk);
    ghr_push_comm = '0;
    repeat (5) tick();
    base = popped_instrs.size();
    @(negedge clk);
    excp = 1'b1;
    excp_pc = 16'd200;
    br_update = '0;
    br_update.mispredict = 1'b1;
    br_update.kill_mask  = 8'b0000_0001;
    br_update.tag        = 3'd0;
    br_update.ftq_idx    = 5'd0;
    br_update.target     = 16'd999;
    tick();
    @(negedge clk);
    excp = 1'b0;
    br_update = '0;
    if (fetchq_valid !== '0 || dut.u_brtag_mng.brtag_freelist !== 8'hff ||
        dut.u_ftq.ptr_head !== 5'd0 || dut.u_ftq.ptr_tail !== 5'd0 ||
        dut.ghr !== 16'h0001 || dut.u_btb.btb_entry_valid[0])
      $fatal(1, "excp > ber flush/restore failed: fq=%b fl=%b ftq=%0d/%0d ghr=%h btb=%b",
             fetchq_valid, dut.u_brtag_mng.brtag_freelist,
             dut.u_ftq.ptr_head, dut.u_ftq.ptr_tail, dut.ghr, dut.u_btb.btb_entry_valid[0]);
    repeat (7) tick();
    check_instr("excp_wins_0", base, 16'd200);
    check_instr("excp_wins_1", base + 1, 16'd201);
    $display("PASS: 8. ber stall override and excp > ber full recovery");

    $display("PASS: frontend_top (%0d checks)", checks);
    $finish;
  end

  initial begin
    #20000;
    $fatal(1, "Timeout");
  end
endmodule

`default_nettype wire
