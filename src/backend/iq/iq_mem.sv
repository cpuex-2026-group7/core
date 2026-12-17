`timescale 1ns / 1ps
`default_nettype none

module iq_mem
  import types::*;
  import isa::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import iq_types::*;
#(
  parameter int SIZE = DEFAULT_IQ_SIZE_MEM,
  parameter int DISP_W = 1,
  parameter int WAKEUP_W_INT = 3,
  parameter int WAKEUP_W_FLOAT = 4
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
  output wakeup_t sending_wakeup[2],

  // ex_topのFFから
  input wire br_update_t br_update_ff,

  // to RR
  output iq_rr_t rr_ff[2],
  output mem_payload_t rr_payload_ff[2],
  output logic [1:0] rr_issue_part_ff[2]
);

  localparam int PAYLOAD_W = $bits(mem_payload_t);

  wrapper_ff_t disp_entry[DISP_W];
  logic [PAYLOAD_W-1:0] disp_payload[DISP_W];
  logic [1:0] to_issue_part[DISP_W];
  always_comb begin
    for (int i = 0; i < DISP_W; i++) begin
      to_issue_part[i] = disp_uop[i].is_store ? 2'b11 : 2'b01;
      disp_entry[i].rd = disp_uop[i].rd;
      disp_entry[i].rs1.preg = disp_uop[i].rs1;
      disp_entry[i].rs1.ready = disp_rs1_ready[i];
      disp_entry[i].rs2.preg = disp_uop[i].rs2;
      disp_entry[i].rs2.ready = disp_rs2_ready[i];
      disp_entry[i].dest_eu = EU_MEM + dest_eu_t'(disp_uop[i].is_store);
      disp_entry[i].dest_fu = disp_uop[i].dest_fu;
      disp_entry[i].brmask = disp_uop[i].brmask;

      disp_payload[i] = mem_payload_t'{
        fu_op: disp_uop[i].fu_op,
        is_store: disp_uop[i].is_store,
        imm: disp_uop[i].imm,
        rob_idx: disp_uop[i].rob_idx,
        ldq_idx: disp_uop[i].ldq_idx,
        stq_idx: disp_uop[i].stq_idx
      };
    end
  end

  logic [PAYLOAD_W-1:0] rr_payload_raw[2];
  assign rr_payload_ff[0] = mem_payload_t'(rr_payload_raw[0]);
  assign rr_payload_ff[1] = mem_payload_t'(rr_payload_raw[1]);

  // delayは全部0
  delayed_wakeup_t core_wakeup[2];
  assign sending_wakeup[0] = '{valid: core_wakeup[0].valid, preg: core_wakeup[0].preg};
  assign sending_wakeup[1] = '{valid: core_wakeup[1].valid, preg: core_wakeup[1].preg};

  iq_core #(
    .SIZE(SIZE),
    .DISP_W(DISP_W),
    .ISSUE_W(2),
    .EU_BASE(EU_MEM),
    .SLOW_WAKEUP_FU('1),
    .WAKEUP_W_INT(WAKEUP_W_INT),
    .WAKEUP_W_FLOAT(WAKEUP_W_FLOAT),
    .RS1_INT(1'b1),
    .RS1_FLOAT(1'b0),
    .RS2_INT(1'b1),
    .RS2_FLOAT(1'b1),
    .PAYLOAD_W(PAYLOAD_W),
    .ALLOW_SPLIT_ISSUE(1'b1)
  ) u_iq_core_mem (
    .clk  (clk),
    .rst  (rst),
    .flush(flush),

    .disp_valid(disp_valid),
    .disp_entry(disp_entry),
    .disp_payload(disp_payload),
    .to_issue_part(to_issue_part),
    .disp_full_ff(disp_full_ff),
    .coming_wakeup_int(coming_wakeup_int),
    .coming_wakeup_float(coming_wakeup_float),
    .sending_wakeup(core_wakeup),
    .br_update_ff(br_update_ff),
    .dest_fu_blocked('0),

    // to RR
    .rr_ff(rr_ff),
    .rr_payload_ff(rr_payload_raw),
    .rr_issue_part_ff(rr_issue_part_ff)
  );

endmodule

`default_nettype wire
