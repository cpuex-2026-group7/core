`timescale 1ns / 1ps
`default_nettype none

package isa;
  import types::*;
  // ISA v3.0: x0 = 0, f0 = 0.0 固定、ワードアドレッシング (次 PC = pc + 1)

  // 上位 3bit ([31:29] = {rd_en, typ}) によるグループ分類
  typedef enum logic [2:0] {
    GRP_NONE_II = 3'b0_00,  // rdなし, rs1=I, rs2=I (halt, sw, beq1..bge2)
    GRP_NONE_NN = 3'b0_01,  // rdなし, rs1なし, rs2なし (nop)
    GRP_NONE_IF = 3'b0_10,  // rdなし, rs1=I, rs2=F (fsw)
    GRP_NONE_FF = 3'b0_11,  // rdなし, rs1=F, rs2=F (fbeq1..fbge2)
    GRP_I_II    = 3'b1_00,  // rd=I, rs1=I, rs2=I (add, sub, addi, sra, jalr, jal, lw1, lw2)
    GRP_I_FF    = 3'b1_01,  // rd=I, rs1=F, rs2=F (ftoi)
    GRP_F_II    = 3'b1_10,  // rd=F, rs1=I, rs2=I (itof, flw1, flw2)
    GRP_F_FF    = 3'b1_11   // rd=F, rs1=F, rs2=F (fadd/fdiv/fsqrt/fdsqrt/fmv/flhi/fmul)
  } grp_t;

  // 浮動小数点オペランド符号操作フラグ (flag1 = [18:17], flag2 = [20:19])
  typedef enum logic [1:0] {
    FLAG_POS     = 2'b00,  //  x
    FLAG_NEG     = 2'b01,  // -x
    FLAG_ABS     = 2'b10,  // |x|
    FLAG_NEG_ABS = 2'b11   // -|x|
  } fpu_flag_t;

  // ハードコード定数表インデックス (6bit: 0..63)
  typedef logic [5:0] hc_idx_t;

  // 32bit 固定長命令フォーマット (v3.0 共通フィールド配置)
  typedef struct packed {
    logic [10:0] upper;    // [31:21] 命令ごとの opcode / ofs / imm 上位
    fpu_flag_t   flag2;    // [20:19] rs2 符号操作フラグ (fadd1 のみ)
    fpu_flag_t   flag1;    // [18:17] rs1 符号操作フラグ
    logic        rs2_ext;  // [16]    hc(rs2) 拡張ビット / ofs[6]
    reg_addr_t   rs2;      // [15:11] rs2
    logic        rs1_ext;  // [10]    hc(rs1) 拡張ビット / ofs[5]
    reg_addr_t   rs1;      // [9:5]   rs1
    reg_addr_t   rd;       // [4:0]   rd / ofs[4:0]
  } instr_t;

  // 分岐デコーダ向け上位ビット定数
  localparam logic [3:0] IBR_OP4  = 4'b0_00_1;    // [31:28]: beq1..bge2
  localparam logic [2:0] FBR_OP3  = 3'b0_11;      // [31:29]: fbeq1..fbge2
  localparam logic [5:0] JALR_OP6 = 6'b1_00_100;  // [31:26]: jalr
  localparam logic [5:0] JAL_OP6  = 6'b1_00_101;  // [31:26]: jal

  // 呼び出し規約: x2 = ra
  localparam int RA = 2;

endpackage

`default_nettype wire
