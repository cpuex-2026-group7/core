`timescale 1ns / 1ps
`default_nettype none

module iq_f
  import types::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import iq_types::*;
#(
  parameter int SIZE = DEFAULT_IQ_SIZE_F,
  parameter int DISP_W = 1,
  parameter int WAKEUP_W_INT = 3,
  parameter int WAKEUP_W_FLOAT = 2
) (
  input wire logic clk,
  input wire logic rst,
  input wire logic flush, // loadの順序違反でflush

  // dispatch
  input wire logic disp_valid[DISP_W],
  input wire disp_uop_t disp_uop[DISP_W],
  input wire logic disp_rs1_ready[DISP_W],
  input wire logic disp_rs2_ready[DISP_W],
  output logic disp_full_ff,

  // wakeup bus
  input wire wakeup_t coming_wakeup_int[WAKEUP_W_INT],
  input wire wakeup_t coming_wakeup_float[WAKEUP_W_FLOAT],
  output wakeup_t sending_wakeup[1],

  // ex_topのFFから
  input wire br_update_t br_update_ff,

  // to RR
  output iq_rr_t rr_ff[1],
  output f_payload_t rr_payload_ff[1]
);

  localparam int PAYLOAD_W = $bits(f_payload_t);

  wrapper_ff_t disp_entry[DISP_W];
  logic [PAYLOAD_W-1:0] disp_payload[DISP_W];
  always_comb begin
    for (int i = 0; i < DISP_W; i++) begin
      disp_entry[i].rd = disp_uop[i].rd;
      disp_entry[i].rs1.preg = disp_uop[i].rs1;
      disp_entry[i].rs1.ready = disp_rs1_ready[i];
      disp_entry[i].rs2.preg = disp_uop[i].rs2;
      disp_entry[i].rs2.ready = disp_rs2_ready[i];
      disp_entry[i].dest_eu = disp_uop[i].dest_eu;
      disp_entry[i].dest_fu = disp_uop[i].dest_fu;
      disp_entry[i].brmask = disp_uop[i].brmask;

      disp_payload[i] = f_payload_t'{
        fu_op: disp_uop[i].fu_op,
        imm: disp_uop[i].imm,
        hc_sel: disp_uop[i].hc_sel,
        hc_idx: disp_uop[i].hc_idx,
        flag1: disp_uop[i].flag1,
        flag2: disp_uop[i].flag2,
        pc: disp_uop[i].pc,
        predict_pc: disp_uop[i].predict_pc,
        ftq_idx: disp_uop[i].ftq_idx,
        rob_idx: disp_uop[i].rob_idx,
        br_tag: disp_uop[i].br_tag
      };
    end
  end

  logic [PAYLOAD_W-1:0] rr_payload_raw[1];

  assign rr_payload_ff[0] = f_payload_t'(rr_payload_raw[0]);

  localparam wakeup_delay_t [0:0][FU_PER_EU-1:0] WAKEUP_DELAY = '{
    '{2'd0, 2'd1, 2'd0, 2'd0}  // {_, FLONG, FSHORT, FBR}
  };

  delayed_wakeup_t delayed_wakeup[1];

  // killは当てない
  wakeup_t wakeup_ff;
  always_ff @(posedge clk) begin
    // blockするので混ざらない
    wakeup_ff <= '{valid: delayed_wakeup[0].valid && delayed_wakeup[0].delay == 1, preg: delayed_wakeup[0].preg};
    if (rst || flush) wakeup_ff.valid <= 1'b0;
  end

  // 遅らせたwakeupを出すサイクルはFSHORTをissueしない(バスを1本にするため)
  logic [0:0][FU_PER_EU-1:0] dest_fu_blocked;
  always_comb begin
    dest_fu_blocked = '0;
    dest_fu_blocked[0][FU_FSHORT] = wakeup_ff.valid;
  end

  assign sending_wakeup[0] = (delayed_wakeup[0].valid && delayed_wakeup[0].delay == 0) ?
    '{valid: 1'b1, preg: delayed_wakeup[0].preg}
    : wakeup_ff;

  iq_core #(
    .SIZE(SIZE),
    .DISP_W(DISP_W),
    .ISSUE_W(1),
    .EU_BASE(EU_F_1),
    .WAKEUP_DELAY(WAKEUP_DELAY),
    .WAKEUP_W_INT(WAKEUP_W_INT),
    .WAKEUP_W_FLOAT(WAKEUP_W_FLOAT),
    .RS1_INT(1'b1),
    .RS1_FLOAT(1'b1),
    .RS2_INT(1'b0),
    .RS2_FLOAT(1'b1),
    .PAYLOAD_W(PAYLOAD_W)
  ) u_iq_core_f (
    .clk  (clk),
    .rst  (rst),
    .flush(flush),

    .disp_valid(disp_valid),
    .disp_entry(disp_entry),
    .disp_payload(disp_payload),
    .to_issue_part('{default: 2'b11}),
    .disp_full_ff(disp_full_ff),
    .coming_wakeup_int(coming_wakeup_int),
    .coming_wakeup_float(coming_wakeup_float),
    .sending_wakeup(delayed_wakeup),
    .br_update_ff(br_update_ff),
    .dest_fu_blocked(dest_fu_blocked),

    // to RR
    .rr_ff(rr_ff),
    .rr_payload_ff(rr_payload_raw),
    .rr_issue_part_ff()  // 不要
  );

endmodule

`default_nettype wire
