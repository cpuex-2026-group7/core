`timescale 1ns / 1ps
`default_nettype none

module decoder #(
    parameter int DISPATCH_W = ooo_types::DISPATCH_W
) (
    input wire logic clk,
    input wire logic rst,
    input wire logic flush,
    input wire logic stall,   // Stage 2 stall: FF保持 (resolve_maskのみ適用)
    input wire logic bubble,  // Stage 1のみstall時: FFにバブル挿入
    input wire ooo_types::brmask_t resolve_mask,

    input wire logic [DISPATCH_W-1:0] fetchq_valid,
    input wire frontend_pkg::fetchq_entry_t fetchq_out[DISPATCH_W],

    // after FF
    output logic [DISPATCH_W-1:0] dec_valid,
    output uop_types::dec_uop_t dec_uop[DISPATCH_W],
    output types::rf_idx_t ldst[DISPATCH_W],

    // before FF
    output types::rf_idx_t rd_reqr[DISPATCH_W],
    output types::rf_idx_t rs1_reqr[DISPATCH_W],
    output types::rf_idx_t rs2_reqr[DISPATCH_W],
    output ooo_types::brmask_t br_alive[DISPATCH_W],
    output logic snapshot[DISPATCH_W],
    output ooo_types::br_tag_t ss_brtag[DISPATCH_W],
    output ooo_types::preg_type_t req_alloc[DISPATCH_W]
);

  // disp_uopの情報生成の責務

  // fetchq_outの情報からdecoderが引き継ぐ情報
  // - pc
  // - predict_pc
  // - ftq_idx
  // - brmask
  // - br_tag

  // decoderが構成する情報
  // - imm_type
  // - imm
  // - is_store
  // - dest_eu
  // - dest_fu
  // - fu_op

  // 別の場所で構成される情報
  // - rd (on rename)
  // - rs1 (on rename)
  // - rs2 (on rename)
  // - rob_idx (on dispatch)
  // - ldq_idx (assigned in LSU and applied in dispatch)
  // - stq_idx (assigned in LSU and applied in dispatch)

  uop_types::dec_uop_t dec_uop_comb[DISPATCH_W];

  for (genvar i = 0; i < DISPATCH_W; i++) begin : gen_lane
    always_comb begin : decode_lane
      isa::instr_t                 instr;
      logic                  [6:0] op_bits;
      uop_types::uop_route_t       route;
      logic                        is_snapshot;
      ooo_types::preg_type_t       rd_type;
      ooo_types::preg_type_t       rs1_type;
      ooo_types::preg_type_t       rs2_type;

      dec_uop_comb[i]            = '0;
      instr                      = fetchq_out[i].instr;
      op_bits                    = instr.op;

      // fetchqからの引き継ぎ情報
      dec_uop_comb[i].pc         = fetchq_out[i].pc;
      dec_uop_comb[i].predict_pc = fetchq_out[i].predict_pc;
      dec_uop_comb[i].ftq_idx    = fetchq_out[i].ftq_idx;
      dec_uop_comb[i].brmask     = fetchq_out[i].brmask & ~resolve_mask;
      dec_uop_comb[i].br_tag     = fetchq_out[i].brtag;

      // 即値
      dec_uop_comb[i].imm_type   = instr.op.imm;
      case (instr.op.imm)
        isa::IMM_A,
        isa::IMM_B: dec_uop_comb[i].imm = {instr.rs1, instr.rs2, instr.rest};
        isa::IMM_C: dec_uop_comb[i].imm = {5'd0, instr.rs2, instr.rest};
        isa::IMM_D: dec_uop_comb[i].imm = {5'd0, instr.rd, instr.rest};
        default:    dec_uop_comb[i].imm = '0;
      endcase

      // store判定 (haltのeff == EFF_MEMを除外するためunit == UNIT_ALUも確認)
      dec_uop_comb[i].is_store = (instr.op.unit == isa::UNIT_ALU) && (instr.op.eff == isa::EFF_MEM);

      // FU内演算種別 (op[28:25])
      dec_uop_comb[i].fu_op = {instr.op.imm, instr.op.id};

      // EU / FUルーティングおよびレジスタオペランド種別 (INT / FLOAT / NONE)
      is_snapshot = 1'b0;
      rd_type = ooo_types::PREG_TYPE_NONE;
      rs1_type = ooo_types::PREG_TYPE_NONE;
      rs2_type = ooo_types::PREG_TYPE_NONE;
      case (op_bits)
        // I
        7'b0_00_11_00: begin  // beq rs1(I), rs2(I), ofs
          route       = uop_types::ROUTE_BEQ;
          is_snapshot = 1'b1;
          rs1_type    = ooo_types::PREG_TYPE_INT;
          rs2_type    = ooo_types::PREG_TYPE_INT;
        end
        7'b0_00_11_01: begin  // bne rs1(I), rs2(I), ofs
          route       = uop_types::ROUTE_BNE;
          is_snapshot = 1'b1;
          rs1_type    = ooo_types::PREG_TYPE_INT;
          rs2_type    = ooo_types::PREG_TYPE_INT;
        end
        7'b0_00_11_10: begin  // blt rs1(I), rs2(I), ofs
          route       = uop_types::ROUTE_BLT;
          is_snapshot = 1'b1;
          rs1_type    = ooo_types::PREG_TYPE_INT;
          rs2_type    = ooo_types::PREG_TYPE_INT;
        end
        7'b0_00_11_11: begin  // bge rs1(I), rs2(I), ofs
          route       = uop_types::ROUTE_BGE;
          is_snapshot = 1'b1;
          rs1_type    = ooo_types::PREG_TYPE_INT;
          rs2_type    = ooo_types::PREG_TYPE_INT;
        end
        7'b0_01_01_00: begin  // jal rd(I), ofs
          route   = uop_types::ROUTE_JAL;
          rd_type = ooo_types::PREG_TYPE_INT;
        end
        7'b0_01_10_00: begin  // jalr rd(I), rs1(I), ofs
          route       = uop_types::ROUTE_JALR;
          is_snapshot = 1'b1;
          rd_type     = ooo_types::PREG_TYPE_INT;
          rs1_type    = ooo_types::PREG_TYPE_INT;
        end
        7'b0_01_10_01: begin  // addi rd(I), rs1(I), imm
          route    = uop_types::ROUTE_ADDI;
          rd_type  = ooo_types::PREG_TYPE_INT;
          rs1_type = ooo_types::PREG_TYPE_INT;
        end
        7'b0_01_10_11: begin  // sra rd(I), rs1(I), shift
          route    = uop_types::ROUTE_SRA;
          rd_type  = ooo_types::PREG_TYPE_INT;
          rs1_type = ooo_types::PREG_TYPE_INT;
        end
        7'b0_01_11_00: begin  // add rd(I), rs1(I), rs2(I)
          route    = uop_types::ROUTE_ADD;
          rd_type  = ooo_types::PREG_TYPE_INT;
          rs1_type = ooo_types::PREG_TYPE_INT;
          rs2_type = ooo_types::PREG_TYPE_INT;
        end
        7'b0_01_11_01: begin  // sub rd(I), rs1(I), rs2(I)
          route    = uop_types::ROUTE_SUB;
          rd_type  = ooo_types::PREG_TYPE_INT;
          rs1_type = ooo_types::PREG_TYPE_INT;
          rs2_type = ooo_types::PREG_TYPE_INT;
        end
        // MEM
        7'b0_01_10_10: begin  // lw rd(I), ofs(rs1(I))
          route    = uop_types::ROUTE_LW;
          rd_type  = ooo_types::PREG_TYPE_INT;
          rs1_type = ooo_types::PREG_TYPE_INT;
        end
        7'b0_10_10_00: begin  // flw rd(F), ofs(rs1(I))
          route    = uop_types::ROUTE_FLW;
          rd_type  = ooo_types::PREG_TYPE_FLOAT;
          rs1_type = ooo_types::PREG_TYPE_INT;
        end
        7'b0_11_11_00: begin  // sw rs2(I), ofs(rs1(I))
          route    = uop_types::ROUTE_SW;
          rs1_type = ooo_types::PREG_TYPE_INT;
          rs2_type = ooo_types::PREG_TYPE_INT;
        end
        7'b0_11_11_01: begin  // fsw rs2(F), ofs(rs1(I))
          route    = uop_types::ROUTE_FSW;
          rs1_type = ooo_types::PREG_TYPE_INT;
          rs2_type = ooo_types::PREG_TYPE_FLOAT;
        end
        // F1
        7'b1_00_11_00: begin  // fbeq rs1(F), rs2(F), ofs
          route       = uop_types::ROUTE_FBEQ;
          is_snapshot = 1'b1;
          rs1_type    = ooo_types::PREG_TYPE_FLOAT;
          rs2_type    = ooo_types::PREG_TYPE_FLOAT;
        end
        7'b1_00_11_01: begin  // fbne rs1(F), rs2(F), ofs
          route       = uop_types::ROUTE_FBNE;
          is_snapshot = 1'b1;
          rs1_type    = ooo_types::PREG_TYPE_FLOAT;
          rs2_type    = ooo_types::PREG_TYPE_FLOAT;
        end
        7'b1_00_11_10: begin  // fblt rs1(F), rs2(F), ofs
          route       = uop_types::ROUTE_FBLT;
          is_snapshot = 1'b1;
          rs1_type    = ooo_types::PREG_TYPE_FLOAT;
          rs2_type    = ooo_types::PREG_TYPE_FLOAT;
        end
        7'b1_00_11_11: begin  // fbge rs1(F), rs2(F), ofs
          route       = uop_types::ROUTE_FBGE;
          is_snapshot = 1'b1;
          rs1_type    = ooo_types::PREG_TYPE_FLOAT;
          rs2_type    = ooo_types::PREG_TYPE_FLOAT;
        end
        7'b1_10_00_00: begin  // fli rd(F), imm
          route   = uop_types::ROUTE_FLI;
          rd_type = ooo_types::PREG_TYPE_FLOAT;
        end
        7'b1_10_01_00: begin  // flhi rd(F), ind
          route   = uop_types::ROUTE_FLHI;
          rd_type = ooo_types::PREG_TYPE_FLOAT;
        end
        7'b1_10_10_01: begin  // fcsign rd(F), rs1(F), flag
          route    = uop_types::ROUTE_FCSIGN;
          rd_type  = ooo_types::PREG_TYPE_FLOAT;
          rs1_type = ooo_types::PREG_TYPE_FLOAT;
        end
        7'b1_10_11_10: begin  // fmul rd(F), rs1(F), rs2(F)
          route    = uop_types::ROUTE_FMUL;
          rd_type  = ooo_types::PREG_TYPE_FLOAT;
          rs1_type = ooo_types::PREG_TYPE_FLOAT;
          rs2_type = ooo_types::PREG_TYPE_FLOAT;
        end
        7'b1_01_10_00: begin  // ftoi rd(I), rs1(F)
          route    = uop_types::ROUTE_FTOI;
          rd_type  = ooo_types::PREG_TYPE_INT;
          rs1_type = ooo_types::PREG_TYPE_FLOAT;
        end
        // F2
        7'b1_10_10_00: begin  // itof rd(F), rs1(I)
          route    = uop_types::ROUTE_ITOF;
          rd_type  = ooo_types::PREG_TYPE_FLOAT;
          rs1_type = ooo_types::PREG_TYPE_INT;
        end
        7'b1_10_10_10: begin  // fsqrt rd(F), rs1(F)
          route    = uop_types::ROUTE_FSQRT;
          rd_type  = ooo_types::PREG_TYPE_FLOAT;
          rs1_type = ooo_types::PREG_TYPE_FLOAT;
        end
        7'b1_10_11_00: begin  // fadd rd(F), rs1(F), rs2(F)
          route    = uop_types::ROUTE_FADD;
          rd_type  = ooo_types::PREG_TYPE_FLOAT;
          rs1_type = ooo_types::PREG_TYPE_FLOAT;
          rs2_type = ooo_types::PREG_TYPE_FLOAT;
        end
        7'b1_10_11_01: begin  // fsub rd(F), rs1(F), rs2(F)
          route    = uop_types::ROUTE_FSUB;
          rd_type  = ooo_types::PREG_TYPE_FLOAT;
          rs1_type = ooo_types::PREG_TYPE_FLOAT;
          rs2_type = ooo_types::PREG_TYPE_FLOAT;
        end
        // F3
        7'b1_10_11_11: begin  // fdiv rd(F), rs1(F), rs2(F)
          route    = uop_types::ROUTE_FDIV;
          rd_type  = ooo_types::PREG_TYPE_FLOAT;
          rs1_type = ooo_types::PREG_TYPE_FLOAT;
          rs2_type = ooo_types::PREG_TYPE_FLOAT;
        end
        // nop / halt / 未定義命令 (IQ に入れず ROB のみ)
        7'b0_00_00_00: route = uop_types::ROUTE_NOP;
        7'b1_11_11_11: route = uop_types::ROUTE_HALT;
        default:       route = uop_types::ROUTE_NOP;
      endcase

      dec_uop_comb[i].dest_eu = route.dest_eu;
      dec_uop_comb[i].dest_fu = route.dest_fu;
      // jal は ROUTE_BEQ 等と同じ {EU_I, FU_IBR} を持つため、route 比較ではなく opcode 単位の is_snapshot を使用する
      snapshot[i] = fetchq_valid[i] && is_snapshot;

      // 無効レーンまたはゼロレジスタ (x0 / f0) は PREG_TYPE_NONE / rf_idx=0 とする
      if (!fetchq_valid[i] || (instr.rd == 5'd0)) rd_type = ooo_types::PREG_TYPE_NONE;
      if (!fetchq_valid[i] || (instr.rs1 == 5'd0)) rs1_type = ooo_types::PREG_TYPE_NONE;
      if (!fetchq_valid[i] || (instr.rs2 == 5'd0)) rs2_type = ooo_types::PREG_TYPE_NONE;

      req_alloc[i] = rd_type;
      rd_reqr[i]   = (rd_type == ooo_types::PREG_TYPE_NONE) ? '0
                   : {(rd_type == ooo_types::PREG_TYPE_FLOAT), instr.rd};
      rs1_reqr[i]  = (rs1_type == ooo_types::PREG_TYPE_NONE) ? '0
                   : {(rs1_type == ooo_types::PREG_TYPE_FLOAT), instr.rs1};
      rs2_reqr[i]  = (rs2_type == ooo_types::PREG_TYPE_NONE) ? '0
                   : {(rs2_type == ooo_types::PREG_TYPE_FLOAT), instr.rs2};
    end
  end

  always_comb begin : assign_br_alive
    for (int i = 0; i < DISPATCH_W; i++) begin
      br_alive[i] = fetchq_valid[i] ? dec_uop_comb[i].brmask : '0;
    end
  end

  always_comb begin : assign_ss_brtag
    for (int i = 0; i < DISPATCH_W; i++) begin
      ss_brtag[i] = fetchq_out[i].brtag;
    end
  end

  always_ff @(posedge clk) begin : update_dec_ff
    if (rst || flush) begin
      dec_valid <= '0;
      for (int i = 0; i < DISPATCH_W; i++) begin
        dec_uop[i] <= '0;
        ldst[i] <= '0;
      end
    end else if (stall) begin
      for (int i = 0; i < DISPATCH_W; i++) begin
        dec_uop[i].brmask <= dec_uop[i].brmask & ~resolve_mask;
      end
    end else if (bubble) begin
      dec_valid <= '0;
      for (int i = 0; i < DISPATCH_W; i++) begin
        dec_uop[i] <= '0;
        ldst[i] <= '0;
      end
    end else begin
      dec_valid <= fetchq_valid;
      for (int i = 0; i < DISPATCH_W; i++) begin
        dec_uop[i] <= fetchq_valid[i] ? dec_uop_comb[i] : '0;
        ldst[i] <= rd_reqr[i];
      end
    end
  end

endmodule

`default_nettype wire
