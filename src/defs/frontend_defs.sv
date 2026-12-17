`timescale 1ns / 1ps
`default_nettype none

package frontend_pkg;

  localparam int FETCH_W = 4;
  localparam int FETCH_LANE_W = (FETCH_W > 1) ? $clog2(FETCH_W) : 1;
`ifdef CFG_BTB_ENTRY_SIZE
  localparam int BTB_ENTRY_SIZE = `CFG_BTB_ENTRY_SIZE;
`else
  localparam int BTB_ENTRY_SIZE = 128;
`endif
`ifdef CFG_BTB_TAG_WIDTH
  localparam int BTB_TAG_WIDTH = `CFG_BTB_TAG_WIDTH;
`else
  localparam int BTB_TAG_WIDTH = $bits(types::pc_t) - $clog2(BTB_ENTRY_SIZE);
`endif
`ifdef CFG_GSHARE_ENTRY_SIZE
  localparam int GSHARE_ENTRY_SIZE = `CFG_GSHARE_ENTRY_SIZE;
`else
  localparam int GSHARE_ENTRY_SIZE = 128;
`endif

  // 変更可能なモジュールパラメータの既定値 (SSOT)
  localparam int DEFAULT_RAS_SIZE = 8;
  localparam int DEFAULT_GHR_ENTRY = 16;
  localparam int DEFAULT_FETCHQ_IDX_WIDTH = 5;
  localparam types::pc_t DEFAULT_RESET_PC = 16'd128;

  typedef logic [FETCH_LANE_W-1:0] fetch_lane_t;
  typedef logic [BTB_TAG_WIDTH-1:0] btb_tag_t;
  typedef logic [$clog2(BTB_ENTRY_SIZE)-1:0] btb_idx_t;
  typedef logic [$clog2(GSHARE_ENTRY_SIZE)-1:0] gshare_idx_t;

  typedef enum logic [1:0] {
    BR_NONE,
    BR_BRANCH,
    BR_JAL,
    BR_JALR
  } branch_type_t;

  typedef struct packed {
    gshare_idx_t gshare_idx;
    logic [FETCH_W-1:0] p;
    logic [FETCH_W-1:0] h;
  } ftq_bp_data_t;

  typedef struct packed {
    types::pc_t   pc;
    fetch_lane_t  last_br_lane;
    ftq_bp_data_t bp_data;
  } ftq_data_t;

  typedef struct packed {
    types::pc_t   pc;
    ftq_bp_data_t bp_data;
  } ftq_data_imm_t;

  typedef isa::instr_t [FETCH_W-1:0] instr_array_t;
  typedef ooo_types::brmask_t [FETCH_W-1:0] brmask_array_t;
  typedef ooo_types::br_tag_t [FETCH_W-1:0] brtag_array_t;
  typedef types::pc_t [FETCH_W-1:0] pc_array_t;
  typedef logic [FETCH_W-1:0] valid_array_t;

  typedef struct packed {
    instr_array_t instr;
    ooo_types::ftq_idx_t ftq_idx;
    brmask_array_t brmask;
    brtag_array_t brtag;
    types::pc_t pc_head;
    pc_array_t predict_pc;
    valid_array_t valid;
  } fetch_packet_t;

  typedef struct packed {
    isa::instr_t         instr;
    types::pc_t          pc;
    types::pc_t          predict_pc;
    ooo_types::ftq_idx_t ftq_idx;
    ooo_types::brmask_t  brmask;
    ooo_types::br_tag_t  brtag;
  } fetchq_entry_t;

  typedef struct packed {
    btb_tag_t   tag;
    types::pc_t target;
  } btb_entry_t;

  typedef struct packed {
    types::pc_t pc;  // head pc of the fetch packet
    logic valid;     // validity of the entry, not update enable
    types::pc_t target;
  } btb_update_t;

  typedef struct packed {
    logic hit;
    btb_entry_t content;
  } btb_resp_t;

  typedef struct packed {
    logic [FETCH_W-1:0] taken;
    logic [FETCH_W-1:0] h;
    gshare_idx_t gshare_idx;
  } bpd_resp_t;

  typedef struct packed {
    logic [$clog2(FETCH_W+1)-1:0] size;
    logic [FETCH_W-1:0] taken;
  } ghr_push_t;

  typedef branch_type_t [FETCH_W-1:0] branch_types_t;
  typedef types::pc_t [FETCH_W-1:0] pcs_t;

  typedef struct packed {
    branch_types_t branch_types;
    pcs_t target_pcs;
    logic [FETCH_W-1:0] call;
    logic [FETCH_W-1:0] ret;
  } brdec_resp_t;

endpackage

`default_nettype wire
