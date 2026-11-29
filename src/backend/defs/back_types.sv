`timescale 1ns / 1ps
`default_nettype none

package back_types;
  import types::*;
  import ooo_types::*;
  import uop_types::*;

  // 来た次のサイクルからissueしてよい
  typedef struct packed {
    logic  valid;
    preg_t preg;
  } wakeup_t;

  // issueしてからwakeupを出すまでのサイクル数
  typedef logic [1:0] wakeup_delay_t;

  typedef struct packed {
    logic          valid;
    preg_t         preg;
    wakeup_delay_t delay;
  } delayed_wakeup_t;

  // mispredictした分岐に依存していたら消す
  function automatic logic br_kill_check(input brmask_t brmask, input br_update_t upd);
    return |(brmask & upd.kill_mask);
  endfunction

  // 当たった分岐のビットを落とす
  function automatic brmask_t apply_br_resolve(input brmask_t brmask, input br_update_t upd);
    return brmask & ~upd.resolve_mask;
  endfunction

endpackage

`default_nettype wire
