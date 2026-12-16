`timescale 1ns / 1ps
`default_nettype none

module eu_2_top
  import types::*;
  import isa::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import rr_types::*;
  import ex_types::*;
(
  input wire logic clk,
  input wire logic rst,
  input wire logic flush, // loadの順序違反でflush

  // RRから
  input wire rr_ex_f_t rr_ex,
  input wire word_t    imm,    // ex_topで符号拡張したもの

  // EXから
  input wire br_update_t br_update_ff,

  // RFへ(2段目)
  output ex_wb_t to_wb_float,
  output ex_wb_t to_wb_int,    // ftoi

  // RFへ(1段目)
  output ex_wb_t bypass_float,

  // 全体へ
  output br_result_t br_result
);

  localparam int STAGES = 2;

  typedef struct packed {
    logic     valid;
    logic     is_br;
    dest_fu_t dest_fu;
    preg_t    rd;
    brmask_t  brmask;
    br_tag_t  br_tag;
    rob_idx_t rob_idx;
    pc_t      pc;
    ftq_idx_t ftq_idx;
  } meta_t;

  // STAGES段分のmeta
  meta_t meta_ff[STAGES];

  function automatic word_t apply_flag(input word_t val, input fpu_flag_t flag);
    case (flag)
      FLAG_NEG:     return {~val[31], val[30:0]};
      FLAG_ABS:     return {1'b0, val[30:0]};
      FLAG_NEG_ABS: return {1'b1, val[30:0]};
      default:      return val;
    endcase
  endfunction

  word_t rs1_val;
  word_t rs2_val;
  assign rs1_val = apply_flag(rr_ex.common.rs1_val, rr_ex.payload.flag1);
  assign rs2_val = apply_flag(rr_ex.common.rs2_val, rr_ex.payload.flag2);

  logic  fu_0_taken;
  pc_t   fu_0_target;
  logic  fu_0_mispredict;
  word_t fu_1_result;
  word_t fu_2_result;

  eu_2_fu_0_top u_fu_0 (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .fu_op(rr_ex.payload.fu_op),
    .imm(imm),
    .pc(rr_ex.payload.pc),
    .predict_pc(rr_ex.payload.predict_pc),
    .taken(fu_0_taken),
    .target(fu_0_target),
    .mispredict(fu_0_mispredict)
  );

  eu_2_fu_1_top u_fu_1 (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .fu_op(rr_ex.payload.fu_op),
    .result(fu_1_result)
  );

  eu_2_fu_2_top u_fu_2 (
    .clk(clk),
    .rs1_val(rs1_val),
    .rs2_val(rs2_val),
    .fu_op(rr_ex.payload.fu_op),
    .result(fu_2_result)
  );

  // 今FFにあるbr_updateとflushを当てたmeta
  meta_t n_meta[STAGES];

  always_comb begin
    for (int i = 0; i < STAGES; i++) begin
      n_meta[i]        = meta_ff[i];
      n_meta[i].valid  = meta_ff[i].valid & !flush & !br_kill_check(meta_ff[i].brmask, br_update_ff);
      n_meta[i].brmask = apply_br_resolve(meta_ff[i].brmask, br_update_ff);
    end
  end

  // FSHORTの結果を2段目まで遅らせる
  word_t short_result_ff;

  always_ff @(posedge clk) begin
    short_result_ff <= fu_1_result;
  end

  assign bypass_float.valid   = meta_ff[0].valid && meta_ff[0].dest_fu == FU_FSHORT && meta_ff[0].rd.typ == PREG_TYPE_FLOAT;
  assign bypass_float.rd      = meta_ff[0].rd;
  assign bypass_float.value   = fu_1_result;
  assign bypass_float.rob_idx = meta_ff[0].rob_idx;

  // RFでtype check入る
  assign to_wb_float.valid    = n_meta[STAGES-1].valid;
  assign to_wb_float.rd       = n_meta[STAGES-1].rd;
  assign to_wb_float.value    = meta_ff[STAGES-1].dest_fu == FU_FSHORT ? short_result_ff : fu_2_result;
  assign to_wb_float.rob_idx  = n_meta[STAGES-1].rob_idx;

  assign to_wb_int.valid      = n_meta[STAGES-1].valid;
  assign to_wb_int.rd         = n_meta[STAGES-1].rd;
  assign to_wb_int.value      = fu_2_result;
  assign to_wb_int.rob_idx    = n_meta[STAGES-1].rob_idx;

  assign br_result.valid      = n_meta[0].valid & n_meta[0].is_br;
  assign br_result.mispredict = fu_0_mispredict;
  assign br_result.tag        = n_meta[0].br_tag;
  assign br_result.brmask     = n_meta[0].brmask;
  assign br_result.taken      = fu_0_taken;
  assign br_result.pc         = n_meta[0].pc;
  assign br_result.target     = fu_0_target;
  assign br_result.rob_idx    = n_meta[0].rob_idx;
  assign br_result.ftq_idx    = n_meta[0].ftq_idx;

  always_ff @(posedge clk) begin
    meta_ff[0].valid   <= rr_ex.common.valid;
    meta_ff[0].is_br   <= rr_ex.common.dest_fu == FU_FBR;
    meta_ff[0].dest_fu <= rr_ex.common.dest_fu;
    meta_ff[0].rd      <= rr_ex.common.rd;
    meta_ff[0].brmask  <= rr_ex.common.brmask;
    meta_ff[0].br_tag  <= rr_ex.payload.br_tag;
    meta_ff[0].rob_idx <= rr_ex.payload.rob_idx;
    meta_ff[0].pc      <= rr_ex.payload.pc;
    meta_ff[0].ftq_idx <= rr_ex.payload.ftq_idx;
    for (int i = 1; i < STAGES; i++) meta_ff[i] <= n_meta[i-1];
    if (rst) begin
      for (int i = 0; i < STAGES; i++) meta_ff[i].valid <= 1'b0;
    end
  end

endmodule

`default_nettype wire
