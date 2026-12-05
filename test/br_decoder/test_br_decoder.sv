`timescale 1ns / 1ps
`default_nettype none

module test_br_decoder;
  localparam int FETCH_W = frontend_pkg::FETCH_W;
  localparam int LANE1 = (FETCH_W >= 2) ? 1 : 0;

  isa::instr_t instr[FETCH_W];
  types::pc_t pcs[FETCH_W];
  frontend_pkg::brdec_resp_t brdec_resp;
  int checks = 0;

  br_decoder dut (
      .instr(instr),
      .pcs(pcs),
      .brdec_resp(brdec_resp)
  );

  task automatic check_lane(
      input int lane,
      input types::word_t bits_value,
      input types::pc_t pc_value,
      input frontend_pkg::branch_type_t expected_type,
      input types::pc_t expected_target,
      input logic expected_call,
      input logic expected_ret
  );
    instr[lane] = isa::instr_t'(bits_value);
    pcs[lane]   = pc_value;
    #1;
    if (brdec_resp.branch_types[lane] !== expected_type ||
        brdec_resp.target_pcs[lane]   !== expected_target ||
        brdec_resp.call[lane]         !== expected_call ||
        brdec_resp.ret[lane]          !== expected_ret) begin
      $fatal(
          1,
          "lane=%0d instr=%h pc=%h: expected type=%0d target=%h call=%b ret=%b, got type=%0d target=%h call=%b ret=%b",
          lane,
          instr[lane],
          pcs[lane],
          expected_type,
          expected_target,
          expected_call,
          expected_ret,
          brdec_resp.branch_types[lane],
          brdec_resp.target_pcs[lane],
          brdec_resp.call[lane],
          brdec_resp.ret[lane]
      );
    end
    checks++;
  endtask

  initial begin
    for (int i = 0; i < FETCH_W; i++) begin
      instr[i] = '0;
      pcs[i]   = '0;
    end

    for (int lane = 0; lane < FETCH_W; lane++) begin
      // Conditional branch immediates combine rd[4:0] and rest[9:0] (15-bit signed).
      for (int id = 0; id < 4; id++) begin
        check_lane(lane, {5'b00011, 2'(id), 5'd1, 5'd31, 5'd31, 10'd0},
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h1400, 1'b0, 1'b0);
        check_lane(lane, {5'b00011, 2'(id), 5'd16, 5'd31, 5'd31, 10'd0},
                   16'h1000, frontend_pkg::BR_BRANCH, 16'hd000, 1'b0, 1'b0);
        check_lane(lane, {5'b00011, 2'(id), 5'd31, 5'd0, 5'd0, 10'd1023},
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h0fff, 1'b0, 1'b0);
      end

      // JAL immediates combine rs1, rs2 and rest (20-bit signed truncated to 16-bit pc_t).
      check_lane(lane, {5'b00101, 2'b00, 5'd0, 20'h00010},
                 16'h1000, frontend_pkg::BR_JAL, 16'h1010, 1'b0, 1'b0);
      check_lane(lane, {5'b00101, 2'b00, 5'd1, 20'h00010},
                 16'h1000, frontend_pkg::BR_JAL, 16'h1010, 1'b0, 1'b0);  // x1=sp is not RA
      check_lane(lane, {5'b00101, 2'b00, 5'd2, 20'hfffff},
                 16'h0000, frontend_pkg::BR_JAL, 16'hffff, 1'b1, 1'b0);  // x2=ra -> call

      // JALR: only id=00 is BR_JALR; id!=00 (ADDI/LW) must NOT set call/ret.
      check_lane(lane, {5'b00110, 2'b00, 5'd2, 5'd3, 15'd0},
                 16'h1000, frontend_pkg::BR_JALR, 16'h1001, 1'b1, 1'b0);
      check_lane(lane, {5'b00110, 2'b00, 5'd0, 5'd2, 15'd0},
                 16'h1000, frontend_pkg::BR_JALR, 16'h1001, 1'b0, 1'b1);
      check_lane(lane, {5'b00110, 2'b00, 5'd2, 5'd2, 15'd0},
                 16'h1000, frontend_pkg::BR_JALR, 16'h1001, 1'b1, 1'b0);
      check_lane(lane, {5'b00110, 2'b00, 5'd1, 5'd3, 15'd0},
                 16'h1000, frontend_pkg::BR_JALR, 16'h1001, 1'b0, 1'b0);

      for (int id = 1; id < 4; id++) begin
        check_lane(lane, {5'b00110, 2'(id), 5'd2, 5'd3, 15'd0},
                   16'h1000, frontend_pkg::BR_NONE, 16'h1001, 1'b0, 1'b0);
        check_lane(lane, {5'b00110, 2'(id), 5'd0, 5'd2, 15'd0},
                   16'h1000, frontend_pkg::BR_NONE, 16'h1001, 1'b0, 1'b0);
      end

      // FP conditional branches (fbeq/fbne/fblt/fbge: 5'b1_00_11, IMM_D).
      for (int id = 0; id < 4; id++) begin
        check_lane(lane, {5'b10011, 2'(id), 5'd1, 5'd31, 5'd31, 10'd0},
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h1400, 1'b0, 1'b0);
        check_lane(lane, {5'b10011, 2'(id), 5'd16, 5'd31, 5'd31, 10'd0},
                   16'h1000, frontend_pkg::BR_BRANCH, 16'hd000, 1'b0, 1'b0);
        check_lane(lane, {5'b10011, 2'(id), 5'd31, 5'd0, 5'd0, 10'd1023},
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h0fff, 1'b0, 1'b0);
      end

      // Non-branches (nop, FPU arith, halt).
      check_lane(lane, 32'h0, 16'h1000, frontend_pkg::BR_NONE, 16'h1001, 1'b0, 1'b0);
      check_lane(lane, {7'b1_10_11_00, 25'b0}, 16'h1000, frontend_pkg::BR_NONE, 16'h1001, 1'b0, 1'b0);
      check_lane(lane, {7'b1_11_11_11, 25'b0}, 16'h1000, frontend_pkg::BR_NONE, 16'h1001, 1'b0, 1'b0);
    end

    // Simultaneous decode across both lanes (when FETCH_W >= 2).
    if (FETCH_W >= 2) begin
      instr[0]     = isa::instr_t'({5'b00101, 2'b00, 5'd2, 20'd16});  // JAL call (+16, rd=x2=ra)
      pcs[0]       = 16'h0100;
      instr[LANE1] = isa::instr_t'({5'b00110, 2'b00, 5'd0, 5'd2, 15'd0});  // JALR ret (rs1=x2=ra)
      pcs[LANE1]   = 16'h0101;
      #1;
      if (brdec_resp.branch_types[0] !== frontend_pkg::BR_JAL ||
          brdec_resp.target_pcs[0] !== 16'h0110 || !brdec_resp.call[0] || brdec_resp.ret[0] ||
          brdec_resp.branch_types[LANE1] !== frontend_pkg::BR_JALR ||
          brdec_resp.target_pcs[LANE1] !== 16'h0102 || brdec_resp.call[LANE1] || !brdec_resp.ret[LANE1]) begin
        $fatal(1, "Multi-lane simultaneous decode mismatch");
      end
      checks++;
    end

    $display("PASS: %0d branch decoder checks", checks);
    $finish;
  end
endmodule

`default_nettype wire
