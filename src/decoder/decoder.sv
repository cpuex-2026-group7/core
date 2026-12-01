`timescale 1ns / 1ps
`default_nettype none

// NOP, HALTのことを考えた実装はしていない。問題があれば直す。
module decoder #(
    parameter int DISPATCH_W = ooo_types::DISPATCH_W
) (
    input wire logic clk,
    input wire logic rst,
    input wire logic flush,
    input wire logic stall,
    input wire ooo_types::brmask_t resolve_mask,

    input wire logic [DISPATCH_W-1:0] fetchq_valid,
    input wire frontend_pkg::fetchq_entry_t fetchq_out[DISPATCH_W],

    output logic [DISPATCH_W-1:0] dec_valid,
    output uop_types::dec_uop_t dec_uop[DISPATCH_W]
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
      isa::instr_t           instr;
      logic [6:0]            op_bits;
      uop_types::uop_route_t route;

      dec_uop_comb[i] = '0;
      instr           = fetchq_out[i].instr;
      op_bits         = instr.op;

      // fetchqからの引き継ぎ情報
      dec_uop_comb[i].pc         = fetchq_out[i].pc;
      dec_uop_comb[i].predict_pc = fetchq_out[i].predict_pc;
      dec_uop_comb[i].ftq_idx    = fetchq_out[i].ftq_idx;
      dec_uop_comb[i].brmask     = fetchq_out[i].brmask & ~resolve_mask;
      dec_uop_comb[i].br_tag     = fetchq_out[i].brtag;

      // 即値
      dec_uop_comb[i].imm_type = instr.op.imm;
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

      // EU / FUルーティング
      case (op_bits)
        // I
        7'b0_00_11_00: route = uop_types::ROUTE_BEQ;
        7'b0_00_11_01: route = uop_types::ROUTE_BNE;
        7'b0_00_11_10: route = uop_types::ROUTE_BLT;
        7'b0_00_11_11: route = uop_types::ROUTE_BGE;
        7'b0_01_01_00: route = uop_types::ROUTE_JAL;
        7'b0_01_10_00: route = uop_types::ROUTE_JALR;
        7'b0_01_10_01: route = uop_types::ROUTE_ADDI;
        7'b0_01_10_11: route = uop_types::ROUTE_SRA;
        7'b0_01_11_00: route = uop_types::ROUTE_ADD;
        7'b0_01_11_01: route = uop_types::ROUTE_SUB;
        // MEM
        7'b0_01_10_10: route = uop_types::ROUTE_LW;
        7'b0_10_10_00: route = uop_types::ROUTE_FLW;
        7'b0_11_11_00: route = uop_types::ROUTE_SW;
        7'b0_11_11_01: route = uop_types::ROUTE_FSW;
        // F1
        7'b1_00_11_00: route = uop_types::ROUTE_FBEQ;
        7'b1_00_11_01: route = uop_types::ROUTE_FBNE;
        7'b1_00_11_10: route = uop_types::ROUTE_FBLT;
        7'b1_00_11_11: route = uop_types::ROUTE_FBGE;
        7'b1_10_00_00: route = uop_types::ROUTE_FLI;
        7'b1_10_01_00: route = uop_types::ROUTE_FLHI;
        7'b1_10_10_01: route = uop_types::ROUTE_FCSIGN;
        7'b1_10_11_10: route = uop_types::ROUTE_FMUL;
        7'b1_01_10_00: route = uop_types::ROUTE_FTOI;
        // F2
        7'b1_10_10_00: route = uop_types::ROUTE_ITOF;
        7'b1_10_10_10: route = uop_types::ROUTE_FSQRT;
        7'b1_10_11_00: route = uop_types::ROUTE_FADD;
        7'b1_10_11_01: route = uop_types::ROUTE_FSUB;
        // F3
        7'b1_10_11_11: route = uop_types::ROUTE_FDIV;
        // nop / halt / 未定義命令
        default:       route = '0;
      endcase

      dec_uop_comb[i].dest_eu = route.dest_eu;
      dec_uop_comb[i].dest_fu = route.dest_fu;
    end
  end

  always_ff @(posedge clk) begin : update_dec_ff
    if (rst || flush) begin
      dec_valid <= '0;
      for (int i = 0; i < DISPATCH_W; i++) begin
        dec_uop[i] <= '0;
      end
    end else if (stall) begin
      for (int i = 0; i < DISPATCH_W; i++) begin
        dec_uop[i].brmask <= dec_uop[i].brmask & ~resolve_mask;
      end
    end else begin
      dec_valid <= fetchq_valid;
      for (int i = 0; i < DISPATCH_W; i++) begin
        dec_uop[i] <= fetchq_valid[i] ? dec_uop_comb[i] : '0;
      end
    end
  end

endmodule

`default_nettype wire
