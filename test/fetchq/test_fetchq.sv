`timescale 1ns / 1ps
`default_nettype none

module test_fetchq;
  import types::*;
  import isa::*;
  import ooo_types::*;
  import frontend_pkg::*;

  localparam int FETCH_W = frontend_pkg::FETCH_W;
  localparam int LANE1 = (FETCH_W >= 2) ? 1 : 0;
  localparam int IDX_W = 2;  // 4 entries for tight wrap/full testing

  logic clk = 0;
  always #5 clk = ~clk;

  int checks = 0;

  // ------------------------------------------------------------------
  // DUT 1: DISPATCH_W = 2 (default)
  // ------------------------------------------------------------------
  logic rst2 = 1;
  fetch_packet_t din2 = '0;
  logic push2 = 0;
  brmask_t resolve2 = '0;
  fetchq_entry_t dout2[2];
  logic pop2 = 0;
  logic ready2;
  logic [1:0] valid2;

  fetchq #(
      .IDX_WIDTH(IDX_W),
      .DISPATCH_W(2)
  ) dut2 (
      .clk(clk),
      .rst(rst2),
      .din(din2),
      .push(push2),
      .resolve_mask(resolve2),
      .dout(dout2),
      .pop(pop2),
      .ready(ready2),
      .valid(valid2)
  );

  // ------------------------------------------------------------------
  // DUT 2: DISPATCH_W = 3 (asymmetric: DISPATCH_W > FETCH_W)
  // ------------------------------------------------------------------
  logic rst3 = 1;
  fetch_packet_t din3 = '0;
  logic push3 = 0;
  brmask_t resolve3 = '0;
  fetchq_entry_t dout3[3];
  logic pop3 = 0;
  logic ready3;
  logic [2:0] valid3;

  fetchq #(
      .IDX_WIDTH(3),  // 8 entries
      .DISPATCH_W(3)
  ) dut3 (
      .clk(clk),
      .rst(rst3),
      .din(din3),
      .push(push3),
      .resolve_mask(resolve3),
      .dout(dout3),
      .pop(pop3),
      .ready(ready3),
      .valid(valid3)
  );

  // ------------------------------------------------------------------
  // DUT 3: DISPATCH_W = 1 (asymmetric: DISPATCH_W < FETCH_W)
  // ------------------------------------------------------------------
  logic rst1 = 1;
  fetch_packet_t din1 = '0;
  logic push1 = 0;
  brmask_t resolve1 = '0;
  fetchq_entry_t dout1[1];
  logic pop1 = 0;
  logic ready1;
  logic [0:0] valid1;

  fetchq #(
      .IDX_WIDTH(IDX_W),
      .DISPATCH_W(1)
  ) dut1 (
      .clk(clk),
      .rst(rst1),
      .din(din1),
      .push(push1),
      .resolve_mask(resolve1),
      .dout(dout1),
      .pop(pop1),
      .ready(ready1),
      .valid(valid1)
  );

  function automatic fetch_packet_t make_pkt(
      input pc_t pc_head,
      input logic [FETCH_W-1:0] vmask,
      input ftq_idx_t ftq_idx,
      input brmask_t bm0,
      input brmask_t bm1 = '0,
      input br_tag_t tag0 = '0,
      input br_tag_t tag1 = '0,
      input pc_t pred0 = '0,
      input pc_t pred1 = '0
  );
    fetch_packet_t p;
    p = '0;
    p.pc_head = pc_head;
    p.valid = vmask;
    p.ftq_idx = ftq_idx;
    p.instr[0] = instr_t'(32'h1000_0000 | 32'(pc_head));
    p.brmask[0] = bm0;
    p.brtag[0] = tag0;
    p.predict_pc[0] = pred0;
    if (FETCH_W >= 2) begin
      p.instr[LANE1] = instr_t'(32'h1000_0000 | 32'(pc_head + 16'd1));
      p.brmask[LANE1] = bm1;
      p.brtag[LANE1] = tag1;
      p.predict_pc[LANE1] = pred1;
    end
    return p;
  endfunction

  task automatic tick;
    @(posedge clk);
    #1;
  endtask

  task automatic check_entry(
      input string label,
      input fetchq_entry_t got,
      input pc_t exp_pc,
      input pc_t exp_pred,
      input ftq_idx_t exp_ftq,
      input brmask_t exp_bm,
      input br_tag_t exp_tag
  );
    instr_t exp_instr;
    exp_instr = instr_t'(32'h1000_0000 | 32'(exp_pc));
    if (got.instr !== exp_instr || got.pc !== exp_pc || got.predict_pc !== exp_pred ||
        got.ftq_idx !== exp_ftq || got.brmask !== exp_bm || got.brtag !== exp_tag) begin
      $fatal(1, "%s mismatch: got(pc=%0d pred=%0d ftq=%0d bm=%b tag=%0d instr=%h) exp(pc=%0d pred=%0d ftq=%0d bm=%b tag=%0d instr=%h)",
             label, got.pc, got.predict_pc, got.ftq_idx, got.brmask, got.brtag, got.instr,
             exp_pc, exp_pred, exp_ftq, exp_bm, exp_tag, exp_instr);
    end
    checks++;
  endtask

  // Golden queue for randomized test on dut2
  fetchq_entry_t golden[$];

  initial begin
    int rng;

    // ------------------------------------------------------------------
    // 1. Reset state check
    // ------------------------------------------------------------------
    repeat (2) tick();
    if (!ready2 || valid2 !== 2'b00)
      $fatal(1, "Reset state failed for dut2: ready=%b valid=%b", ready2, valid2);
    if (!ready3 || valid3 !== 3'b000)
      $fatal(1, "Reset state failed for dut3: ready=%b valid=%b", ready3, valid3);
    if (!ready1 || valid1 !== 1'b0)
      $fatal(1, "Reset state failed for dut1: ready=%b valid=%b", ready1, valid1);
    checks += 3;

    @(negedge clk);
    rst2 = 0;
    rst3 = 0;
    rst1 = 0;

    // ------------------------------------------------------------------
    // 2. Compaction + cross-packet packing + full guard
    // ------------------------------------------------------------------
    // Push empty packet (valid='0) -> ignored
    @(negedge clk);
    push2 = 1;
    din2 = make_pkt(16'd10, '0, 5'd1, 8'hff, 8'hff, 3'd1, 3'd2, 16'd11, 16'd12);
    tick();
    if (valid2 !== 2'b00 || !ready2)
      $fatal(1, "valid='0 should not enqueue: valid=%b ready=%b", valid2, ready2);
    checks++;

    // Push lane0 only (pc=20, ftq=3)
    @(negedge clk);
    push2 = 1;
    din2 = make_pkt(16'd20, FETCH_W'(1), 5'd3, 8'b0000_0011, 8'b0000_0100, 3'd2, 3'd3, 16'd100, 16'd22);
    tick();
    if (valid2 !== 2'b01 || !ready2)
      $fatal(1, "After 1-instr push: expected valid=2'b01 ready=1, got valid=%b ready=%b", valid2, ready2);
    check_entry("pack_single", dout2[0], 16'd20, 16'd100, 5'd3, 8'b0000_0011, 3'd2);

    if (FETCH_W >= 2) begin
      // Push lane1 only (valid=2'b10, pc_head=30 -> lane1 pc=31, ftq=4) -> packs next to pc=20!
      @(negedge clk);
      push2 = 1;
      din2 = make_pkt(16'd30, FETCH_W'(2), 5'd4, 8'b0000_0001, 8'b0000_0110, 3'd4, 3'd5, 16'd31, 16'd200);
      tick();
    end else begin
      // Push 1 instr (pc=31, ftq=4) -> packs next to pc=20!
      @(negedge clk);
      push2 = 1;
      din2 = make_pkt(16'd31, FETCH_W'(1), 5'd4, 8'b0000_0110, 8'h00, 3'd5, 3'd0, 16'd200, 16'd0);
      tick();
    end
    if (valid2 !== 2'b11 || !ready2)
      $fatal(1, "After 2nd 1-instr push: expected valid=2'b11 ready=1, got valid=%b ready=%b", valid2, ready2);
    check_entry("cross_pkt_0", dout2[0], 16'd20, 16'd100, 5'd3, 8'b0000_0011, 3'd2);
    check_entry("cross_pkt_1", dout2[1], 16'd31, 16'd200, 5'd4, 8'b0000_0110, 3'd5);

    // Push 2 more instructions (pc=40,41, ftq=5) -> queue now has 4 entries -> ready=0!
    if (FETCH_W >= 2) begin
      @(negedge clk);
      push2 = 1;
      din2 = make_pkt(16'd40, FETCH_W'(3), 5'd5, 8'b0000_1111, 8'b0001_1111, 3'd6, 3'd7, 16'd41, 16'd42);
      tick();
    end else begin
      @(negedge clk);
      push2 = 1;
      din2 = make_pkt(16'd40, FETCH_W'(1), 5'd5, 8'b0000_1111, 8'h00, 3'd6, 3'd0, 16'd41, 16'd0);
      tick();
      if (valid2 !== 2'b11 || !ready2)
        $fatal(1, "At count=3 with FETCH_W=1, expected ready=1, got valid=%b ready=%b", valid2, ready2);
      @(negedge clk);
      push2 = 1;
      din2 = make_pkt(16'd41, FETCH_W'(1), 5'd5, 8'b0001_1111, 8'h00, 3'd7, 3'd0, 16'd42, 16'd0);
      tick();
    end
    if (valid2 !== 2'b11 || ready2 !== 1'b0)
      $fatal(1, "Expected full (count=4, ready=0), got valid=%b ready=%b", valid2, ready2);
    checks++;

    // Attempt push while full (!ready) -> must be ignored
    @(negedge clk);
    push2 = 1;
    din2 = make_pkt(16'd99, {FETCH_W{1'b1}}, 5'd9, 8'hff, 8'hff, 3'd0, 3'd0, 16'd100, 16'd101);
    tick();
    if (valid2 !== 2'b11 || ready2 !== 1'b0)
      $fatal(1, "Full queue state corrupted on blocked push");
    checks++;

    // ------------------------------------------------------------------
    // 3. resolve_mask on combinational dout, buffered entries, and din
    // ------------------------------------------------------------------
    @(negedge clk);
    push2 = 0;
    pop2 = 1;
    resolve2 = 8'b0000_0010;  // clears bit 1 on dout immediately & on buffered pc=40,41
    #1;
    check_entry("resolve_comb_0", dout2[0], 16'd20, 16'd100, 5'd3, 8'b0000_0001, 3'd2);
    check_entry("resolve_comb_1", dout2[1], 16'd31, 16'd200, 5'd4, 8'b0000_0100, 3'd5);
    tick();  // pops pc=20,31; buffered pc=40,41 have bit 1 cleared
    @(negedge clk);
    resolve2 = 8'b0000_0001;  // clears bit 0 on din (pc=50) and on dout (pc=40,41)
    push2 = 1;
    pop2 = 1;
    din2 = make_pkt(16'd50, FETCH_W'(1), 5'd6, 8'b0011_0001, 8'h00, 3'd1, 3'd0, 16'd51, 16'd52);
    #1;
    check_entry("resolve_buf_0", dout2[0], 16'd40, 16'd41, 5'd5, 8'b0000_1100, 3'd6);
    check_entry("resolve_buf_1", dout2[1], 16'd41, 16'd42, 5'd5, 8'b0001_1100, 3'd7);
    tick();  // pops pc=40,41 and pushes pc=50 (with bit 0 cleared)
    @(negedge clk);
    push2 = 0;
    pop2 = 0;
    resolve2 = '0;
    #1;
    if (valid2 !== 2'b01 || !ready2)
      $fatal(1, "After simultaneous pop2+push1: expected valid=2'b01 ready=1, got valid=%b ready=%b", valid2, ready2);
    check_entry("resolve_din", dout2[0], 16'd50, 16'd51, 5'd6, 8'b0011_0000, 3'd1);

    // Conservative ready check: count=1 -> push 2 -> count=3 -> ready=(free_slots >= FETCH_W)
    if (FETCH_W >= 2) begin
      @(negedge clk);
      push2 = 1;
      pop2 = 0;
      din2 = make_pkt(16'd60, FETCH_W'(3), 5'd7, 8'h00, 8'h00, 3'd0, 3'd0, 16'd61, 16'd62);
      tick();
      if (valid2 !== 2'b11 || ready2 !== 1'b0)
        $fatal(1, "Conservative ready check failed at count=3: valid=%b ready=%b", valid2, ready2);
      checks++;
    end

    // Flush via rst
    @(negedge clk);
    push2 = 0;
    rst2 = 1;
    tick();
    @(negedge clk);
    rst2 = 0;
    #1;
    if (valid2 !== 2'b00 || !ready2)
      $fatal(1, "Reset flush failed: valid=%b ready=%b", valid2, ready2);
    checks++;
    $display("PASS: 1-3. compaction, cross-packet packing, conservative ready, resolve_mask, rst");

    // ------------------------------------------------------------------
    // 4. Asymmetric DISPATCH_W=3 (DISPATCH_W > FETCH_W)
    // ------------------------------------------------------------------
    // Push 4 instrs (pc=100..103) -> count=4 -> pop outputs 3 (100,101,102), leaves 1 (103)
    if (FETCH_W >= 2) begin
      @(negedge clk);
      push3 = 1;
      din3 = make_pkt(16'd100, FETCH_W'(3), 5'd1, 8'h01, 8'h02, 3'd0, 3'd1, 16'd101, 16'd102);
      tick();
      if (valid3 !== 3'b011) $fatal(1, "dut3 after 2 instrs: expected valid=3'b011, got %b", valid3);
      @(negedge clk);
      push3 = 1;
      din3 = make_pkt(16'd102, FETCH_W'(3), 5'd2, 8'h03, 8'h04, 3'd2, 3'd3, 16'd103, 16'd104);
      tick();
    end else begin
      @(negedge clk);
      push3 = 1;
      din3 = make_pkt(16'd100, FETCH_W'(1), 5'd1, 8'h01, 8'h00, 3'd0, 3'd0, 16'd101, 16'd0);
      tick();
      @(negedge clk);
      din3 = make_pkt(16'd101, FETCH_W'(1), 5'd1, 8'h02, 8'h00, 3'd1, 3'd0, 16'd102, 16'd0);
      tick();
      if (valid3 !== 3'b011) $fatal(1, "dut3 after 2 instrs: expected valid=3'b011, got %b", valid3);
      @(negedge clk);
      din3 = make_pkt(16'd102, FETCH_W'(1), 5'd2, 8'h03, 8'h00, 3'd2, 3'd0, 16'd103, 16'd0);
      tick();
      @(negedge clk);
      din3 = make_pkt(16'd103, FETCH_W'(1), 5'd2, 8'h04, 8'h00, 3'd3, 3'd0, 16'd104, 16'd0);
      tick();
    end
    if (valid3 !== 3'b111) $fatal(1, "dut3 after 4 instrs: expected valid=3'b111, got %b", valid3);
    check_entry("dut3_0", dout3[0], 16'd100, 16'd101, 5'd1, 8'h01, 3'd0);
    check_entry("dut3_1", dout3[1], 16'd101, 16'd102, 5'd1, 8'h02, 3'd1);
    check_entry("dut3_2", dout3[2], 16'd102, 16'd103, 5'd2, 8'h03, 3'd2);

    @(negedge clk);
    push3 = 0;
    pop3 = 1;
    tick();
    @(negedge clk);
    pop3 = 0;
    #1;
    if (valid3 !== 3'b001) $fatal(1, "dut3 after pop3: expected valid=3'b001, got %b", valid3);
    check_entry("dut3_rem", dout3[0], 16'd103, 16'd104, 5'd2, 8'h04, 3'd3);

    // ------------------------------------------------------------------
    // 5. DISPATCH_W=1 (single-bank when FETCH_W=1, asymmetric when FETCH_W>1)
    // ------------------------------------------------------------------
    if (FETCH_W >= 2) begin
      @(negedge clk);
      push1 = 1;
      din1 = make_pkt(16'd200, FETCH_W'(3), 5'd3, 8'h05, 8'h06, 3'd4, 3'd5, 16'd201, 16'd202);
      tick();
    end else begin
      @(negedge clk);
      push1 = 1;
      din1 = make_pkt(16'd200, FETCH_W'(1), 5'd3, 8'h05, 8'h00, 3'd4, 3'd0, 16'd201, 16'd0);
      tick();
      @(negedge clk);
      din1 = make_pkt(16'd201, FETCH_W'(1), 5'd3, 8'h06, 8'h00, 3'd5, 3'd0, 16'd202, 16'd0);
      tick();
    end
    if (valid1 !== 1'b1) $fatal(1, "dut1 after push2: expected valid=1");
    check_entry("dut1_0", dout1[0], 16'd200, 16'd201, 5'd3, 8'h05, 3'd4);
    @(negedge clk);
    push1 = 0;
    pop1 = 1;
    tick();
    if (valid1 !== 1'b1) $fatal(1, "dut1 after 1st pop: expected valid=1");
    check_entry("dut1_1", dout1[0], 16'd201, 16'd202, 5'd3, 8'h06, 3'd5);
    tick();
    @(negedge clk);
    pop1 = 0;
    #1;
    if (valid1 !== 1'b0) $fatal(1, "dut1 after 2nd pop: expected valid=0");
    checks++;
    $display("PASS: 4-5. asymmetric DISPATCH_W=3 and DISPATCH_W=1");

    // ------------------------------------------------------------------
    // 6. Randomized stress test against golden FIFO model (200 cycles)
    // ------------------------------------------------------------------
    golden.delete();
    rng = 32'h1234_5678;
    for (int cyc = 0; cyc < 200; cyc++) begin
      logic do_p, do_o;
      logic [FETCH_W-1:0] vm;
      brmask_t rm;
      pc_t pc_h;
      ftq_idx_t fi;
      brmask_t bm0, bm1;
      br_tag_t t0, t1;
      fetch_packet_t pkt;

      rng = rng * 32'd1103515245 + 32'd12345;
      do_p = rng[16];
      do_o = rng[17];
      vm   = rng[18 +: FETCH_W];
      rm   = rng[27:20];
      pc_h = 16'(cyc * FETCH_W);
      fi   = 5'(cyc[4:0]);
      bm0  = rng[7:0];
      bm1  = rng[15:8];
      t0   = rng[2:0];
      t1   = rng[5:3];
      pkt  = make_pkt(pc_h, vm, fi, bm0, bm1, t0, t1, pc_h + 16'd1, pc_h + 16'd2);

      @(negedge clk);
      push2 = do_p;
      pop2 = do_o;
      resolve2 = rm;
      din2 = pkt;
      #1;

      // Verify combinational ready, valid, and dout before posedge, then update golden model
      begin
        bit exp_ready;
        logic [1:0] exp_valid;
        int n_pop;
        exp_ready = ((4 - golden.size()) >= FETCH_W);
        exp_valid[0] = (golden.size() > 0);
        exp_valid[1] = (golden.size() > 1);
        if (ready2 !== exp_ready || valid2 !== exp_valid)
          $fatal(1, "Rand cyc %0d: ready=%b(exp %b) valid=%b(exp %b) qsize=%0d",
                 cyc, ready2, exp_ready, valid2, exp_valid, golden.size());
        for (int k = 0; k < 2; k++) begin
          if (exp_valid[k]) begin
            fetchq_entry_t exp_e;
            exp_e = golden[k];
            exp_e.brmask = exp_e.brmask & ~rm;
            if (dout2[k] !== exp_e)
              $fatal(1, "Rand cyc %0d lane %0d mismatch: got(pc=%0d bm=%b) exp(pc=%0d bm=%b)",
                     cyc, k, dout2[k].pc, dout2[k].brmask, exp_e.pc, exp_e.brmask);
          end
        end
        checks++;

        // Update golden model using pre-edge ready
        for (int j = 0; j < golden.size(); j++) begin
          golden[j].brmask = golden[j].brmask & ~rm;
        end
        if (do_o) begin
          n_pop = (golden.size() >= 2) ? 2 : golden.size();
          repeat (n_pop) void'(golden.pop_front());
        end
        if (do_p && exp_ready) begin
          for (int i = 0; i < FETCH_W; i++) begin
            if (pkt.valid[i]) begin
              fetchq_entry_t new_e;
              new_e.instr      = pkt.instr[i];
              new_e.pc         = pkt.pc_head + pc_t'(i);
              new_e.predict_pc = pkt.predict_pc[i];
              new_e.ftq_idx    = pkt.ftq_idx;
              new_e.brmask     = pkt.brmask[i] & ~rm;
              new_e.brtag      = pkt.brtag[i];
              golden.push_back(new_e);
            end
          end
        end
      end

      tick();
    end

    $display("PASS: 6. randomized golden-model stress test (200 cycles)");
    $display("PASS: fetchq (%0d checks)", checks);
    $finish;
  end

  initial begin
    #20000;
    $fatal(1, "Timeout");
  end
endmodule
`default_nettype wire
