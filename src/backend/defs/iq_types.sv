`timescale 1ns / 1ps
`default_nettype none

package iq_types;
  import types::*;
  import ooo_types::*;
  import isa::*;
  import uop_types::*;

  // IQ サイズの既定値 (SSOT)
  localparam int DEFAULT_IQ_SIZE_I   = 16;
  localparam int DEFAULT_IQ_SIZE_MEM = 16;
  localparam int DEFAULT_IQ_SIZE_F   = 8;

  typedef struct packed {
    logic      valid;
    disp_uop_t uop;
  } disp_iq_t;

  typedef struct packed {
    preg_t preg;
    logic  ready;  // wakeupが来た
  } src_reg_t;

  typedef struct packed {
    preg_t    rd;
    src_reg_t rs1;
    src_reg_t rs2;
    dest_eu_t dest_eu;
    dest_fu_t dest_fu;
    brmask_t  brmask;
  } wrapper_ff_t;

  typedef struct packed {
    fu_op_t   fu_op;
    imm_raw_t imm;
    hc_sel_t  hc_sel;
    hc_idx_t  hc_idx;
    pc_t      pc;
    pc_t      predict_pc;
    ftq_idx_t ftq_idx;
    rob_idx_t rob_idx;
    br_tag_t  br_tag;
  } i_payload_t;

  typedef struct packed {
    fu_op_t   fu_op;
    logic     is_store;
    imm_raw_t imm;
    rob_idx_t rob_idx;
    ldq_idx_t ldq_idx;
    stq_idx_t stq_idx;
  } mem_payload_t;

  typedef struct packed {
    fu_op_t    fu_op;
    imm_raw_t  imm;
    hc_sel_t   hc_sel;
    hc_idx_t   hc_idx;
    fpu_flag_t flag1;
    fpu_flag_t flag2;
    pc_t       pc;
    pc_t       predict_pc;
    ftq_idx_t  ftq_idx;
    rob_idx_t  rob_idx;
    br_tag_t   br_tag;
  } f_payload_t;

  // IQとRRの間のFF
  typedef struct packed {
    logic     valid;
    preg_t    rd;
    preg_t    rs1;
    preg_t    rs2;
    dest_fu_t dest_fu;
    brmask_t  brmask;
  } iq_rr_t;

endpackage

`default_nettype wire
