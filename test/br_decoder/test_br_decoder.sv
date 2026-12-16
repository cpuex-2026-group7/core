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

  // ISA v3.0 instruction encoders
  function automatic types::word_t enc_ibr1(
      input logic [1:0] cond,
      input logic [4:0] rs1,
      input logic [4:0] rs2,
      input logic signed [14:0] ofs
  );
    return {4'b0_00_1, cond, 1'b0, ofs[14:6], rs2, ofs[5], rs1, ofs[4:0]};
  endfunction

  function automatic types::word_t enc_ibr2(
      input logic [1:0] cond,
      input logic [4:0] rs1,
      input logic [5:0] hc,
      input logic signed [13:0] ofs
  );
    return {4'b0_00_1, cond, 1'b1, ofs[13:6], hc, ofs[5], rs1, ofs[4:0]};
  endfunction

  function automatic types::word_t enc_fbr1(
      input logic [1:0] cond,
      input logic [4:0] rs1,
      input logic [4:0] rs2,
      input logic [1:0] flag1,
      input logic signed [13:0] ofs
  );
    return {3'b0_11, cond, 1'b0, ofs[13:7], flag1, ofs[6], rs2, ofs[5], rs1, ofs[4:0]};
  endfunction

  function automatic types::word_t enc_fbr2(
      input logic [1:0] cond,
      input logic [4:0] rs1,
      input logic [5:0] hc,
      input logic [1:0] flag1,
      input logic signed [12:0] ofs
  );
    return {3'b0_11, cond, 1'b1, ofs[12:6], flag1, hc, ofs[5], rs1, ofs[4:0]};
  endfunction

  function automatic types::word_t enc_jal(
      input logic [4:0] rd,
      input logic signed [15:0] ofs
  );
    return {6'b1_00_101, ofs, 5'd0, rd};
  endfunction

  function automatic types::word_t enc_jalr(
      input logic [4:0] rd,
      input logic [4:0] rs1,
      input logic signed [15:0] ofs
  );
    return {6'b1_00_100, ofs, rs1, rd};
  endfunction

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
      // 1. Int conditional branches (beq1..bge1: 15-bit signed ofs)
      for (int cond = 0; cond < 4; cond++) begin
        check_lane(lane, enc_ibr1(2'(cond), 5'd31, 5'd31, 15'sd1024),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h1400, 1'b0, 1'b0);
        check_lane(lane, enc_ibr1(2'(cond), 5'd31, 5'd31, -15'sd16384),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'hd000, 1'b0, 1'b0);
        check_lane(lane, enc_ibr1(2'(cond), 5'd2, 5'd2, -15'sd1),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h0fff, 1'b0, 1'b0);
        check_lane(lane, enc_ibr1(2'(cond), 5'd1, 5'd2, 15'sd33),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h1021, 1'b0, 1'b0);  // ofs[5]=1, ofs[0]=1
      end

      // 2. Int conditional branches with hc (beq2..bge2: 14-bit signed ofs, hc in [16:11])
      for (int cond = 0; cond < 4; cond++) begin
        check_lane(lane, enc_ibr2(2'(cond), 5'd2, 6'b111111, 14'sd1024),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h1400, 1'b0, 1'b0);
        check_lane(lane, enc_ibr2(2'(cond), 5'd2, 6'b101010, -14'sd8192),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'hf000, 1'b0, 1'b0);
        check_lane(lane, enc_ibr2(2'(cond), 5'd2, 6'b111111, -14'sd1),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h0fff, 1'b0, 1'b0);
      end

      // 3. FP conditional branches (fbeq1..fbge1: 14-bit signed ofs, flag1 in [18:17])
      for (int cond = 0; cond < 4; cond++) begin
        check_lane(lane, enc_fbr1(2'(cond), 5'd31, 5'd31, 2'b11, 14'sd1024),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h1400, 1'b0, 1'b0);
        check_lane(lane, enc_fbr1(2'(cond), 5'd31, 5'd31, 2'b10, 14'sd97),  // ofs[6]=1, ofs[5]=1, ofs[0]=1
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h1061, 1'b0, 1'b0);
        check_lane(lane, enc_fbr1(2'(cond), 5'd2, 5'd2, 2'b01, -14'sd8192),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'hf000, 1'b0, 1'b0);
        check_lane(lane, enc_fbr1(2'(cond), 5'd0, 5'd0, 2'b11, -14'sd1),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h0fff, 1'b0, 1'b0);
      end

      // 4. FP conditional branches with hc (fbeq2..fbge2: 13-bit signed ofs, flag1 + hc)
      for (int cond = 0; cond < 4; cond++) begin
        check_lane(lane, enc_fbr2(2'(cond), 5'd2, 6'b111111, 2'b11, 13'sd1024),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h1400, 1'b0, 1'b0);
        check_lane(lane, enc_fbr2(2'(cond), 5'd2, 6'b101010, 2'b01, -13'sd4096),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h0000, 1'b0, 1'b0);
        check_lane(lane, enc_fbr2(2'(cond), 5'd2, 6'b111111, 2'b10, -13'sd1),
                   16'h1000, frontend_pkg::BR_BRANCH, 16'h0fff, 1'b0, 1'b0);
      end

      // 5. JAL (16-bit signed ofs = [25:10], rd = [4:0])
      check_lane(lane, enc_jal(5'd0, 16'sd16),
                 16'h1000, frontend_pkg::BR_JAL, 16'h1010, 1'b0, 1'b0);
      check_lane(lane, enc_jal(5'd1, 16'sd16),
                 16'h1000, frontend_pkg::BR_JAL, 16'h1010, 1'b0, 1'b0);  // x1=sp is not RA
      check_lane(lane, enc_jal(5'd2, -16'sd1),
                 16'h0000, frontend_pkg::BR_JAL, 16'hffff, 1'b1, 1'b0);  // x2=ra -> call

      // 6. JALR (rd = [4:0], rs1 = [9:5])
      check_lane(lane, enc_jalr(5'd2, 5'd3, 16'sd0),
                 16'h1000, frontend_pkg::BR_JALR, 16'h1001, 1'b1, 1'b0);
      check_lane(lane, enc_jalr(5'd0, 5'd2, 16'sd0),
                 16'h1000, frontend_pkg::BR_JALR, 16'h1001, 1'b0, 1'b1);
      check_lane(lane, enc_jalr(5'd2, 5'd2, 16'sd0),
                 16'h1000, frontend_pkg::BR_JALR, 16'h1001, 1'b1, 1'b0);
      check_lane(lane, enc_jalr(5'd1, 5'd3, 16'sd0),
                 16'h1000, frontend_pkg::BR_JALR, 16'h1001, 1'b0, 1'b0);

      // 7. Non-branch instructions in GRP_I_II with rd=ra / rs1=ra must NOT trigger call/ret
      for (int id3 = 0; id3 < 8; id3++) begin
        if (id3 != 4 && id3 != 5) begin
          check_lane(lane, {3'b1_00, 3'(id3), 16'h0000, 5'd2, 5'd2},
                     16'h1000, frontend_pkg::BR_NONE, 16'h1001, 1'b0, 1'b0);
          check_lane(lane, {3'b1_00, 3'(id3), 16'h0000, 5'd2, 5'd0},
                     16'h1000, frontend_pkg::BR_NONE, 16'h1001, 1'b0, 1'b0);
        end
      end

      // 8. Other non-branches (halt, nop, sw, fsw, fadd1)
      check_lane(lane, 32'h0000_0000, 16'h1000, frontend_pkg::BR_NONE, 16'h1001, 1'b0, 1'b0);  // halt
      check_lane(lane, 32'h2000_0000, 16'h1000, frontend_pkg::BR_NONE, 16'h1001, 1'b0, 1'b0);  // nop
      check_lane(lane, {7'b0_00_001_0, 25'd0}, 16'h1000, frontend_pkg::BR_NONE, 16'h1001, 1'b0, 1'b0);  // sw
      check_lane(lane, {4'b0_10_0, 28'd0}, 16'h1000, frontend_pkg::BR_NONE, 16'h1001, 1'b0, 1'b0);  // fsw
      check_lane(lane, {7'b1_11_000_0, 25'd0}, 16'h1000, frontend_pkg::BR_NONE, 16'h1001, 1'b0, 1'b0);  // fadd1
    end

    // Simultaneous decode across both lanes (when FETCH_W >= 2).
    if (FETCH_W >= 2) begin
      instr[0]     = isa::instr_t'(enc_jal(5'd2, 16'sd16));       // JAL call (+16, rd=x2=ra)
      pcs[0]       = 16'h0100;
      instr[LANE1] = isa::instr_t'(enc_jalr(5'd0, 5'd2, 16'sd0)); // JALR ret (rs1=x2=ra)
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
