`timescale 1ns / 1ps
`default_nettype none

package uop_types;
  import types::*;
  import ooo_types::*;
  import isa::*;

  // decoder で 18bit 符号拡張済みの即値・オフセット (最大幅: fsw の 18bit)
  typedef logic [17:0] imm_raw_t;

  // ハードコード定数 (hc) の置換対象オペランド
  typedef enum logic [1:0] {
    HC_NONE = 2'b00,  // 置換なし
    HC_RS1  = 2'b01,  // rs1 を定数表(hc_idx)で置換 (fdsqrt2, flhi, fdiv3)
    HC_RS2  = 2'b10   // rs2 を定数表(hc_idx)で置換 (beq2..bge2, fbeq2..fbge2, fadd2, fdiv2, fmul2)
  } hc_sel_t;

  typedef logic [2:0] dest_eu_t;
  typedef logic [1:0] dest_fu_t;  // EU の中の FU

  localparam int       FU_PER_EU = 1 << $bits(dest_fu_t);

  localparam dest_eu_t EU_I      = 3'd0;
  localparam dest_eu_t EU_MEM    = 3'd1;
  localparam dest_eu_t EU_F_1    = 3'd2;
  localparam dest_eu_t EU_F_2    = 3'd3;
  localparam dest_eu_t EU_NONE   = 3'd7;

  // I
  localparam dest_fu_t FU_IBR    = 2'd0;  // beq1..bge2, jal, jalr
  localparam dest_fu_t FU_IARITH = 2'd1;  // add, sub, addi, sra
  // MEM
  localparam dest_fu_t FU_MEM    = 2'd0;  // lw1/2, flw1/2, sw, fsw
  // F1
  localparam dest_fu_t FU_FBR    = 2'd0;  // fbeq1..fbge2
  localparam dest_fu_t FU_FSHORT = 2'd1;  // fmv, flhi, fmul1/2
  localparam dest_fu_t FU_FTOI   = 2'd2;  // ftoi
  // F2
  localparam dest_fu_t FU_ITOF   = 2'd0;  // itof
  localparam dest_fu_t FU_FADD   = 2'd1;  // fadd1/2, fdiv1/2/3, fsqrt, fdsqrt1/2
  // NONE (IQ に入らず ROB のみ)
  localparam dest_fu_t FU_NOP    = 2'd0;
  localparam dest_fu_t FU_HALT   = 2'd1;

  // FU ごとの演算種別 (ISA ビット配置から独立した正規化エンコード、最大 6 種のため 3bit)
  typedef logic [2:0] fu_op_t;

  // FU_IBR: [2]=uncond_jump, [1]=is_lt, [0]=invert(cond) / is_jalr(uncond)
  localparam fu_op_t FU_OP_BEQ       = 3'b000;
  localparam fu_op_t FU_OP_BNE       = 3'b001;
  localparam fu_op_t FU_OP_BLT       = 3'b010;
  localparam fu_op_t FU_OP_BGE       = 3'b011;
  localparam fu_op_t FU_OP_JAL       = 3'b100;
  localparam fu_op_t FU_OP_JALR      = 3'b101;
  // FU_IARITH
  localparam fu_op_t FU_OP_ADD       = 3'b000;
  localparam fu_op_t FU_OP_SUB       = 3'b001;
  localparam fu_op_t FU_OP_ADDI      = 3'b010;
  localparam fu_op_t FU_OP_SRA       = 3'b011;
  // FU_MEM: [0]=1 で rs1+rs2 (lw1/flw1), [0]=0 で rs1+imm (lw2/flw2/sw/fsw)
  localparam fu_op_t FU_OP_LOAD_IMM  = 3'b000;
  localparam fu_op_t FU_OP_LOAD_REG  = 3'b001;
  localparam fu_op_t FU_OP_STORE_IMM = 3'b010;
  // FU_FBR: [1]=is_lt, [0]=invert
  localparam fu_op_t FU_OP_FBEQ      = 3'b000;
  localparam fu_op_t FU_OP_FBNE      = 3'b001;
  localparam fu_op_t FU_OP_FBLT      = 3'b010;
  localparam fu_op_t FU_OP_FBGE      = 3'b011;
  // FU_FSHORT
  localparam fu_op_t FU_OP_FMV       = 3'b000;
  localparam fu_op_t FU_OP_FLHI      = 3'b001;
  localparam fu_op_t FU_OP_FMUL      = 3'b010;
  // FU_FTOI / FU_ITOF
  localparam fu_op_t FU_OP_FTOI      = 3'b000;
  localparam fu_op_t FU_OP_ITOF      = 3'b000;
  // FU_FADD
  localparam fu_op_t FU_OP_FADD      = 3'b000;
  localparam fu_op_t FU_OP_FDIV      = 3'b001;
  localparam fu_op_t FU_OP_FSQRT     = 3'b010;
  localparam fu_op_t FU_OP_FDSQRT    = 3'b011;
  // EU_NONE
  localparam fu_op_t FU_OP_NOP       = 3'b000;
  localparam fu_op_t FU_OP_HALT      = 3'b000;

  // uop ごとの EU, FU
  typedef struct packed {
    dest_eu_t dest_eu;
    dest_fu_t dest_fu;
  } uop_route_t;

  // I
  localparam uop_route_t ROUTE_BEQ    = '{dest_eu: EU_I, dest_fu: FU_IBR};
  localparam uop_route_t ROUTE_BNE    = '{dest_eu: EU_I, dest_fu: FU_IBR};
  localparam uop_route_t ROUTE_BLT    = '{dest_eu: EU_I, dest_fu: FU_IBR};
  localparam uop_route_t ROUTE_BGE    = '{dest_eu: EU_I, dest_fu: FU_IBR};
  localparam uop_route_t ROUTE_JAL    = '{dest_eu: EU_I, dest_fu: FU_IBR};
  localparam uop_route_t ROUTE_JALR   = '{dest_eu: EU_I, dest_fu: FU_IBR};
  localparam uop_route_t ROUTE_ADDI   = '{dest_eu: EU_I, dest_fu: FU_IARITH};
  localparam uop_route_t ROUTE_SRA    = '{dest_eu: EU_I, dest_fu: FU_IARITH};
  localparam uop_route_t ROUTE_ADD    = '{dest_eu: EU_I, dest_fu: FU_IARITH};
  localparam uop_route_t ROUTE_SUB    = '{dest_eu: EU_I, dest_fu: FU_IARITH};
  // MEM
  localparam uop_route_t ROUTE_LW     = '{dest_eu: EU_MEM, dest_fu: FU_MEM};
  localparam uop_route_t ROUTE_FLW    = '{dest_eu: EU_MEM, dest_fu: FU_MEM};
  localparam uop_route_t ROUTE_SW     = '{dest_eu: EU_MEM, dest_fu: FU_MEM};
  localparam uop_route_t ROUTE_FSW    = '{dest_eu: EU_MEM, dest_fu: FU_MEM};
  // F1
  localparam uop_route_t ROUTE_FBEQ   = '{dest_eu: EU_F_1, dest_fu: FU_FBR};
  localparam uop_route_t ROUTE_FBNE   = '{dest_eu: EU_F_1, dest_fu: FU_FBR};
  localparam uop_route_t ROUTE_FBLT   = '{dest_eu: EU_F_1, dest_fu: FU_FBR};
  localparam uop_route_t ROUTE_FBGE   = '{dest_eu: EU_F_1, dest_fu: FU_FBR};
  localparam uop_route_t ROUTE_FMV    = '{dest_eu: EU_F_1, dest_fu: FU_FSHORT};
  localparam uop_route_t ROUTE_FLHI   = '{dest_eu: EU_F_1, dest_fu: FU_FSHORT};
  localparam uop_route_t ROUTE_FMUL   = '{dest_eu: EU_F_1, dest_fu: FU_FSHORT};
  localparam uop_route_t ROUTE_FTOI   = '{dest_eu: EU_F_1, dest_fu: FU_FTOI};
  // F2
  localparam uop_route_t ROUTE_ITOF   = '{dest_eu: EU_F_2, dest_fu: FU_ITOF};
  localparam uop_route_t ROUTE_FADD   = '{dest_eu: EU_F_2, dest_fu: FU_FADD};
  localparam uop_route_t ROUTE_FDIV   = '{dest_eu: EU_F_2, dest_fu: FU_FADD};
  localparam uop_route_t ROUTE_FSQRT  = '{dest_eu: EU_F_2, dest_fu: FU_FADD};
  localparam uop_route_t ROUTE_FDSQRT = '{dest_eu: EU_F_2, dest_fu: FU_FADD};
  // NONE
  localparam uop_route_t ROUTE_NOP    = '{dest_eu: EU_NONE, dest_fu: FU_NOP};
  localparam uop_route_t ROUTE_HALT   = '{dest_eu: EU_NONE, dest_fu: FU_HALT};

  // 使わないレジスタは typ=PREG_TYPE_NONE
  typedef struct packed {
    preg_t     rd;
    preg_t     rs1;
    preg_t     rs2;
    imm_raw_t  imm;
    hc_sel_t   hc_sel;
    hc_idx_t   hc_idx;
    fpu_flag_t flag1;
    fpu_flag_t flag2;
    pc_t       pc;
    pc_t       predict_pc;
    ftq_idx_t  ftq_idx;
    rob_idx_t  rob_idx;
    brmask_t   brmask;
    br_tag_t   br_tag;

    dest_eu_t  dest_eu;
    dest_fu_t  dest_fu;
    fu_op_t    fu_op;

    logic      is_branch;       // brtag を持つ分岐 (beq1..bge2, fbeq1..fbge2, jalr)
    logic      is_cond_branch;  // 条件分岐 (beq1..bge2, fbeq1..fbge2)

    // load: 自分の位置と dispatch 時の STQ tail
    // store: 自分の位置と dispatch 時の LDQ tail
    // flhi は LSU のエントリを使わない
    logic      is_store;
    ldq_idx_t  ldq_idx;
    stq_idx_t  stq_idx;
  } disp_uop_t;

  // subset of uop; generated by decoder.
  typedef struct packed {
    // decoder constructs the following information by fetchq information.
    pc_t       pc;
    pc_t       predict_pc;
    ftq_idx_t  ftq_idx;
    brmask_t   brmask;
    br_tag_t   br_tag;

    // decoder constructs the following information.
    imm_raw_t  imm;
    hc_sel_t   hc_sel;
    hc_idx_t   hc_idx;
    fpu_flag_t flag1;
    fpu_flag_t flag2;
    logic      is_branch;
    logic      is_cond_branch;
    logic      is_store;
    dest_eu_t  dest_eu;
    dest_fu_t  dest_fu;
    fu_op_t    fu_op;
  } dec_uop_t;

endpackage

`default_nettype wire
