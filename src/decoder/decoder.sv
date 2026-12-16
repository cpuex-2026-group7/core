`timescale 1ns / 1ps
`default_nettype none

module decoder #(
    parameter int DISPATCH_W = ooo_types::DISPATCH_W
) (
    input wire logic clk,
    input wire logic rst,
    input wire logic flush,
    input wire logic stall,  // Stage 2 stall: FF保持 (resolve_maskのみ適用)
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

  // decoderが構成する情報 (ISA v3.0)
  // - imm (18bit 符号拡張済み)
  // - hc_sel, hc_idx
  // - flag1, flag2
  // - is_branch, is_cond_branch
  // - is_store
  // - dest_eu, dest_fu, fu_op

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
      isa::instr_t           instr;
      types::word_t          raw;
      uop_types::uop_route_t route;
      uop_types::fu_op_t     fu_op;
      uop_types::imm_raw_t   imm;
      uop_types::hc_sel_t    hc_sel;
      isa::hc_idx_t          hc_idx;
      isa::fpu_flag_t        flag1;
      isa::fpu_flag_t        flag2;
      logic                  is_branch;
      logic                  is_cond_branch;
      logic                  is_store;
      ooo_types::preg_type_t rd_type;
      ooo_types::preg_type_t rs1_type;
      ooo_types::preg_type_t rs2_type;

      dec_uop_comb[i]            = '0;
      instr                      = fetchq_out[i].instr;
      raw                        = types::word_t'(instr);

      // fetchqからの引き継ぎ情報
      dec_uop_comb[i].pc         = fetchq_out[i].pc;
      dec_uop_comb[i].predict_pc = fetchq_out[i].predict_pc;
      dec_uop_comb[i].ftq_idx    = fetchq_out[i].ftq_idx;
      dec_uop_comb[i].brmask     = fetchq_out[i].brmask & ~resolve_mask;
      dec_uop_comb[i].br_tag     = fetchq_out[i].brtag;

      route          = uop_types::ROUTE_NOP;
      fu_op          = uop_types::FU_OP_NOP;
      imm            = '0;
      hc_sel         = uop_types::HC_NONE;
      hc_idx         = '0;
      flag1          = isa::FLAG_POS;
      flag2          = isa::FLAG_POS;
      is_branch      = 1'b0;
      is_cond_branch = 1'b0;
      is_store       = 1'b0;
      rd_type        = ooo_types::PREG_TYPE_NONE;
      rs1_type       = ooo_types::PREG_TYPE_NONE;
      rs2_type       = ooo_types::PREG_TYPE_NONE;

      case (isa::grp_t'(raw[31:29]))
        // -----------------------------------------------------------------
        // 0_00: rdなし, rs1=I, rs2=I (ID=[28:26], hc=[25])
        // -----------------------------------------------------------------
        isa::GRP_NONE_II: begin
          case (raw[28:25])
            4'b000_0: begin  // halt
              route = uop_types::ROUTE_HALT;
              fu_op = uop_types::FU_OP_HALT;
            end
            4'b001_0: begin  // sw rs2(I), ofs(rs1(I)) (15bit signed)
              route    = uop_types::ROUTE_SW;
              fu_op    = uop_types::FU_OP_STORE_IMM;
              is_store = 1'b1;
              rs1_type = ooo_types::PREG_TYPE_INT;
              rs2_type = ooo_types::PREG_TYPE_INT;
              imm      = {{3{raw[24]}}, raw[24:16], raw[10], raw[4:0]};
            end
            4'b100_0, 4'b101_0, 4'b110_0, 4'b111_0: begin  // beq1..bge1 (15bit signed)
              route          = uop_types::ROUTE_BEQ;  // 全分岐とも {EU_I, FU_IBR}
              fu_op          = {1'b0, raw[27:26]};
              is_branch      = 1'b1;
              is_cond_branch = 1'b1;
              rs1_type       = ooo_types::PREG_TYPE_INT;
              rs2_type       = ooo_types::PREG_TYPE_INT;
              imm            = {{3{raw[24]}}, raw[24:16], raw[10], raw[4:0]};
            end
            4'b100_1, 4'b101_1, 4'b110_1, 4'b111_1: begin  // beq2..bge2 (14bit signed, hc=rs2)
              route          = uop_types::ROUTE_BEQ;
              fu_op          = {1'b0, raw[27:26]};
              is_branch      = 1'b1;
              is_cond_branch = 1'b1;
              rs1_type       = ooo_types::PREG_TYPE_INT;
              hc_sel         = uop_types::HC_RS2;
              hc_idx         = raw[16:11];
              imm            = {{4{raw[24]}}, raw[24:17], raw[10], raw[4:0]};
            end
            default: begin
              route = uop_types::ROUTE_NOP;
            end
          endcase
        end

        // -----------------------------------------------------------------
        // 0_01: rdなし, rs1なし, rs2なし (ID=[28:27])
        // -----------------------------------------------------------------
        isa::GRP_NONE_NN: begin
          route = uop_types::ROUTE_NOP;
          fu_op = uop_types::FU_OP_NOP;
        end

        // -----------------------------------------------------------------
        // 0_10: rdなし, rs1=I, rs2=F (ID=[28])
        // -----------------------------------------------------------------
        isa::GRP_NONE_IF: begin
          if (raw[28] == 1'b0) begin  // fsw rs2(F), ofs(rs1(I)) (18bit signed)
            route    = uop_types::ROUTE_FSW;
            fu_op    = uop_types::FU_OP_STORE_IMM;
            is_store = 1'b1;
            rs1_type = ooo_types::PREG_TYPE_INT;
            rs2_type = ooo_types::PREG_TYPE_FLOAT;
            imm      = {raw[27:16], raw[10], raw[4:0]};
          end
        end

        // -----------------------------------------------------------------
        // 0_11: rdなし, rs1=F, rs2=F (ID=[28:27], hc=[26])
        // -----------------------------------------------------------------
        isa::GRP_NONE_FF: begin
          route          = uop_types::ROUTE_FBEQ;  // 全浮動分岐とも {EU_F_1, FU_FBR}
          fu_op          = {1'b0, raw[28:27]};
          is_branch      = 1'b1;
          is_cond_branch = 1'b1;
          rs1_type       = ooo_types::PREG_TYPE_FLOAT;
          flag1          = instr.flag1;
          if (raw[26] == 1'b0) begin  // fbeq1..fbge1 (14bit signed)
            rs2_type = ooo_types::PREG_TYPE_FLOAT;
            imm      = {{4{raw[25]}}, raw[25:19], raw[16], raw[10], raw[4:0]};
          end else begin  // fbeq2..fbge2 (13bit signed, hc=rs2)
            hc_sel = uop_types::HC_RS2;
            hc_idx = raw[16:11];
            imm    = {{5{raw[25]}}, raw[25:19], raw[10], raw[4:0]};
          end
        end

        // -----------------------------------------------------------------
        // 1_00: rd=I, rs1=I, rs2=I (ID=[28:26])
        // -----------------------------------------------------------------
        isa::GRP_I_II: begin
          case (raw[28:26])
            3'b000: begin  // add rd(I), rs1(I), rs2(I)
              route    = uop_types::ROUTE_ADD;
              fu_op    = uop_types::FU_OP_ADD;
              rd_type  = ooo_types::PREG_TYPE_INT;
              rs1_type = ooo_types::PREG_TYPE_INT;
              rs2_type = ooo_types::PREG_TYPE_INT;
            end
            3'b001: begin  // sub rd(I), rs1(I), rs2(I)
              route    = uop_types::ROUTE_SUB;
              fu_op    = uop_types::FU_OP_SUB;
              rd_type  = ooo_types::PREG_TYPE_INT;
              rs1_type = ooo_types::PREG_TYPE_INT;
              rs2_type = ooo_types::PREG_TYPE_INT;
            end
            3'b010: begin  // addi rd(I), rs1(I), imm (16bit signed)
              route    = uop_types::ROUTE_ADDI;
              fu_op    = uop_types::FU_OP_ADDI;
              rd_type  = ooo_types::PREG_TYPE_INT;
              rs1_type = ooo_types::PREG_TYPE_INT;
              imm      = {{2{raw[25]}}, raw[25:10]};
            end
            3'b011: begin  // sra rd(I), rs1(I), shift (6bit signed: -32..31)
              route    = uop_types::ROUTE_SRA;
              fu_op    = uop_types::FU_OP_SRA;
              rd_type  = ooo_types::PREG_TYPE_INT;
              rs1_type = ooo_types::PREG_TYPE_INT;
              imm      = {{12{raw[15]}}, raw[15:10]};
            end
            3'b100: begin  // jalr rd(I), rs1(I), ofs (16bit signed)
              route     = uop_types::ROUTE_JALR;
              fu_op     = uop_types::FU_OP_JALR;
              is_branch = 1'b1;
              rd_type   = ooo_types::PREG_TYPE_INT;
              rs1_type  = ooo_types::PREG_TYPE_INT;
              imm       = {{2{raw[25]}}, raw[25:10]};
            end
            3'b101: begin  // jal rd(I), ofs (16bit signed)
              route   = uop_types::ROUTE_JAL;
              fu_op   = uop_types::FU_OP_JAL;
              rd_type = ooo_types::PREG_TYPE_INT;
              imm     = {{2{raw[25]}}, raw[25:10]};
            end
            3'b110: begin  // lw1 rd(I), rs1(I), rs2(I) (addr = rs1 + rs2)
              route    = uop_types::ROUTE_LW;
              fu_op    = uop_types::FU_OP_LOAD_REG;
              rd_type  = ooo_types::PREG_TYPE_INT;
              rs1_type = ooo_types::PREG_TYPE_INT;
              rs2_type = ooo_types::PREG_TYPE_INT;
            end
            3'b111: begin  // lw2 rd(I), ofs(rs1(I)) (16bit signed)
              route    = uop_types::ROUTE_LW;
              fu_op    = uop_types::FU_OP_LOAD_IMM;
              rd_type  = ooo_types::PREG_TYPE_INT;
              rs1_type = ooo_types::PREG_TYPE_INT;
              imm      = {{2{raw[25]}}, raw[25:10]};
            end
            default: begin
              route = uop_types::ROUTE_NOP;
            end
          endcase
        end

        // -----------------------------------------------------------------
        // 1_01: rd=I, rs1=F, rs2=F (ID=[28])
        // -----------------------------------------------------------------
        isa::GRP_I_FF: begin
          if (raw[28] == 1'b0) begin  // ftoi rd(I), rs1(F)
            route    = uop_types::ROUTE_FTOI;
            fu_op    = uop_types::FU_OP_FTOI;
            rd_type  = ooo_types::PREG_TYPE_INT;
            rs1_type = ooo_types::PREG_TYPE_FLOAT;
          end
        end

        // -----------------------------------------------------------------
        // 1_10: rd=F, rs1=I, rs2=I (ID=[28:27])
        // -----------------------------------------------------------------
        isa::GRP_F_II: begin
          case (raw[28:27])
            2'b00: begin  // itof rd(F), rs1(I)
              route    = uop_types::ROUTE_ITOF;
              fu_op    = uop_types::FU_OP_ITOF;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs1_type = ooo_types::PREG_TYPE_INT;
            end
            2'b10: begin  // flw1 rd(F), rs1(I), rs2(I) (addr = rs1 + rs2)
              route    = uop_types::ROUTE_FLW;
              fu_op    = uop_types::FU_OP_LOAD_REG;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs1_type = ooo_types::PREG_TYPE_INT;
              rs2_type = ooo_types::PREG_TYPE_INT;
            end
            2'b11: begin  // flw2 rd(F), ofs(rs1(I)) (17bit signed)
              route    = uop_types::ROUTE_FLW;
              fu_op    = uop_types::FU_OP_LOAD_IMM;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs1_type = ooo_types::PREG_TYPE_INT;
              imm      = {raw[26], raw[26:10]};
            end
            default: begin
              route = uop_types::ROUTE_NOP;
            end
          endcase
        end

        // -----------------------------------------------------------------
        // 1_11: rd=F, rs1=F, rs2=F (ID=[28:26], hc=[25])
        // -----------------------------------------------------------------
        isa::GRP_F_FF: begin
          case (raw[28:25])
            4'b000_0: begin  // fadd1 rd(F), rs1(F), rs2(F), flag1, flag2
              route    = uop_types::ROUTE_FADD;
              fu_op    = uop_types::FU_OP_FADD;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs1_type = ooo_types::PREG_TYPE_FLOAT;
              rs2_type = ooo_types::PREG_TYPE_FLOAT;
              flag1    = instr.flag1;
              flag2    = instr.flag2;
            end
            4'b000_1: begin  // fadd2 rd(F), rs1(F), hc(F), flag1
              route    = uop_types::ROUTE_FADD;
              fu_op    = uop_types::FU_OP_FADD;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs1_type = ooo_types::PREG_TYPE_FLOAT;
              hc_sel   = uop_types::HC_RS2;
              hc_idx   = raw[16:11];
              flag1    = instr.flag1;
            end
            4'b001_0: begin  // fdiv1 rd(F), rs1(F), rs2(F), flag1
              route    = uop_types::ROUTE_FDIV;
              fu_op    = uop_types::FU_OP_FDIV;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs1_type = ooo_types::PREG_TYPE_FLOAT;
              rs2_type = ooo_types::PREG_TYPE_FLOAT;
              flag1    = instr.flag1;
            end
            4'b001_1: begin  // fdiv2 rd(F), rs1(F), hc(F), flag1 (rs1 / hc)
              route    = uop_types::ROUTE_FDIV;
              fu_op    = uop_types::FU_OP_FDIV;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs1_type = ooo_types::PREG_TYPE_FLOAT;
              hc_sel   = uop_types::HC_RS2;
              hc_idx   = raw[16:11];
              flag1    = instr.flag1;
            end
            4'b010_0: begin  // fsqrt rd(F), rs1(F)
              route    = uop_types::ROUTE_FSQRT;
              fu_op    = uop_types::FU_OP_FSQRT;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs1_type = ooo_types::PREG_TYPE_FLOAT;
            end
            4'b011_0: begin  // fdsqrt1 rd(F), rs1(F), rs2(F) (rs1 / sqrt(rs2))
              route    = uop_types::ROUTE_FDSQRT;
              fu_op    = uop_types::FU_OP_FDSQRT;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs1_type = ooo_types::PREG_TYPE_FLOAT;
              rs2_type = ooo_types::PREG_TYPE_FLOAT;
            end
            4'b011_1: begin  // fdsqrt2 rd(F), hc(F), rs2(F) (hc / sqrt(rs2))
              route    = uop_types::ROUTE_FDSQRT;
              fu_op    = uop_types::FU_OP_FDSQRT;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs2_type = ooo_types::PREG_TYPE_FLOAT;
              hc_sel   = uop_types::HC_RS1;
              hc_idx   = raw[10:5];
            end
            4'b101_0: begin  // fmv rd(F), rs1(F), flag1 (旧 fcsign)
              route    = uop_types::ROUTE_FMV;
              fu_op    = uop_types::FU_OP_FMV;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs1_type = ooo_types::PREG_TYPE_FLOAT;
              flag1    = instr.flag1;
            end
            4'b101_1: begin  // flhi rd(F), hc(F)
              route   = uop_types::ROUTE_FLHI;
              fu_op   = uop_types::FU_OP_FLHI;
              rd_type = ooo_types::PREG_TYPE_FLOAT;
              hc_sel  = uop_types::HC_RS1;
              hc_idx  = raw[10:5];
            end
            4'b110_0: begin  // fmul1 rd(F), rs1(F), rs2(F), flag1
              route    = uop_types::ROUTE_FMUL;
              fu_op    = uop_types::FU_OP_FMUL;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs1_type = ooo_types::PREG_TYPE_FLOAT;
              rs2_type = ooo_types::PREG_TYPE_FLOAT;
              flag1    = instr.flag1;
            end
            4'b110_1: begin  // fmul2 rd(F), rs1(F), hc(F), flag1
              route    = uop_types::ROUTE_FMUL;
              fu_op    = uop_types::FU_OP_FMUL;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs1_type = ooo_types::PREG_TYPE_FLOAT;
              hc_sel   = uop_types::HC_RS2;
              hc_idx   = raw[16:11];
              flag1    = instr.flag1;
            end
            4'b111_1: begin  // fdiv3 rd(F), hc(F), rs2(F) (hc / rs2)
              route    = uop_types::ROUTE_FDIV;
              fu_op    = uop_types::FU_OP_FDIV;
              rd_type  = ooo_types::PREG_TYPE_FLOAT;
              rs2_type = ooo_types::PREG_TYPE_FLOAT;
              hc_sel   = uop_types::HC_RS1;
              hc_idx   = raw[10:5];
            end
            default: begin
              route = uop_types::ROUTE_NOP;
            end
          endcase
        end

        default: begin
          route = uop_types::ROUTE_NOP;
        end
      endcase

      dec_uop_comb[i].imm            = imm;
      dec_uop_comb[i].hc_sel         = hc_sel;
      dec_uop_comb[i].hc_idx         = hc_idx;
      dec_uop_comb[i].flag1          = flag1;
      dec_uop_comb[i].flag2          = flag2;
      dec_uop_comb[i].is_branch      = is_branch;
      dec_uop_comb[i].is_cond_branch = is_cond_branch;
      dec_uop_comb[i].is_store       = is_store;
      dec_uop_comb[i].dest_eu        = route.dest_eu;
      dec_uop_comb[i].dest_fu        = route.dest_fu;
      dec_uop_comb[i].fu_op          = fu_op;

      // brtag を持つ分岐 (beq1..bge2, fbeq1..fbge2, jalr) のみスナップショット取得 (jal は対象外)
      snapshot[i] = fetchq_valid[i] && is_branch;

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
