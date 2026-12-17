`timescale 1ns / 1ps
`default_nettype none

package ex_types;
  import types::*;
  import ooo_types::*;

  // EXとWBの間のFF
  typedef struct packed {
    logic     valid;
    preg_t    rd;
    word_t    value;
    rob_idx_t rob_idx;
  } ex_wb_t;

  // AGUからLSUへ(load)
  typedef struct packed {
    logic     valid;
    addr_t    addr;
    ldq_idx_t ldq_idx;
  } ex_ld_t;

  // AGUからLSUへ(store)。STAとSTDはsplit可
  typedef struct packed {
    logic     addr_valid;  // STA
    logic     data_valid;  // STD
    addr_t    addr;
    word_t    data;
    stq_idx_t stq_idx;
  } ex_st_t;

endpackage

`default_nettype wire
