`timescale 1ns / 1ps
`default_nettype none

package rob_types;
  import types::*;
  import ooo_types::*;
  import uop_types::*;
  import isa::*;

  // 完了通知ポート数 (EU_I, EU_MEM(load), EU_F_1, EU_F_2, EU_F_3 + store)
  localparam int COMPLETE_EU_W = 5;
  localparam int COMPLETE_W    = COMPLETE_EU_W + 1;

  // WBからROBへの完了通知
  typedef struct packed {
    logic     valid;
    rob_idx_t rob_idx;
  } complete_t;

  // LSUからROBへ
  typedef struct packed {
    logic     valid;
    rob_idx_t rob_idx;
  } load_violation_t;

  typedef struct packed {
    logic    valid;
    logic    busy;
    pc_t     pc;
    preg_t   rd;
    rf_idx_t ldst;
    preg_t   stale_pdst;
    brmask_t brmask;
    logic    is_load;
    logic    is_store;
    logic    is_branch;
    logic    is_cond_branch;
    logic    br_taken;
    logic    is_halt;
  } rob_entry_t;
endpackage

`default_nettype wire
