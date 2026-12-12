`timescale 1ns / 1ps
`default_nettype none

// core_top（backend_top と memory）のテストベンチ（Verilator の --binary --timing で動かす）
//
// 実行時オプション
//   +cycles=N  ランダムテストのサイクル数（既定 100000）
//   +seed=N    乱数の種（既定 1）
//   +trace=N   N サイクル目まで load / store の動きを表示する
//
// 1. boot（SIM_MODE=1 の memory）。テストベンチがホスト（server.py）の役をする
//    memory の 0x99 → プログラムのバイト数とプログラム → memory の 0xaa → データ（どれも little-endian）
//    boot の後に IMEM と DRAM の中身と、コアのリセットが解けたことを確かめる
// 2. backend に命令を入れる（test/backend_top と同じ）。D$ はモデルではなく memory の本物
//    - models/backend_top_shim.sv の backend_top が本物（Makefile が backend_top_real に名前を変えたもの）を包み、
//      dispatch / ROB のポートをこのテストベンチの信号に繋ぐ。clk / rst / D$ のポートは core_top が繋いだものがそのまま通る。
//      core_top の frontend / rename / ROB は、shim が dispatch を満杯のままにして止めておく
//    - テストベンチは rename / dispatch / ROB の代わりをし、値は commit の時点で確かめる（test/backend_top と同じ）
//    - load の期待値は「commit 順に書いたメモリ」に生きている古い store を重ねたもの。メモリの初期値は boot 直後の DRAM
//    - D$ が accept した store は commit したものと一致すること、load の返事は accept した順に書いたメモリの値であること、
//      返事が accept の順に来て tag が要求の tag と同じであること、kill される load を accept しないこと、
//      accept した後に kill された load の返事が（kill のサイクルより後に）来ないことを毎サイクル見る
//    - TX の store は accept の順番と中身が commit 順と一致し、UART から下位 1 バイトが出ること（memory の send_loader の
//      BYTES_PER_WORD = 1。2026-11-29 の memory 2490da4 で 4 から変わった）
//    - 最後に STQ が空になってから、D$（valid なライン）と DRAM の中身を「commit 順に書いたメモリ」と比べる
//
// アドレスは 0〜1023（と TX）だけ使う。sim の DRAM は 256 ライン（1024 ワード）で上のビットを見ないので、
// それより上を使うと D$ では別のライン、DRAM では同じラインになって比べられない。
// D$ は 2-way × 2048 セット（16384 ワード）なので、追い出し（write back）はこのテストでは起きない。
//
// FPU 担当の演算器（fmul / ftoi / itof / fadd / fsqrt / fdiv）は test/eu_2_top/models/、test/eu_3_top/models/
// の代わり（段数は本物と同じ）を使う。
// negedge で次のサイクルの入力を入れ、1ns 待ってから出力を見る。
// テストの前提にしている仕様（WB のポートや定型テストの間隔など）は test/backend_top/tb_backend_top.sv の頭を参照。

`define BE dut.u_backend_top.u_real

module tb_core_top_backend_only
  import types::*;
  import isa::*;
  import ooo_types::*;
  import uop_types::*;
  import back_types::*;
  import iq_types::*;
  import rr_types::*;
  import ex_types::*;
  import rob_types::*;
  import lsu_types::*;
  import eu_2_model_pkg::*;
  import eu_3_model_pkg::*;
();

  localparam int MAX_ERRORS = 30;
  localparam int LSU_DISP_W = tb_core_top_backend_only_pkg::LSU_DISP_W;
  localparam int COMMIT_W = tb_core_top_backend_only_pkg::COMMIT_W;
  localparam int DW = DISPATCH_W;  // 1 つの IQ に 1 サイクルに入れる数（backend_top の既定と同じ）
  localparam int NPREG = 64;
  localparam int FREE_TARGET = 16;  // 空きの物理レジスタがこれより少なければ空ける
  localparam int STUCK_LIMIT = 3000;
  localparam int FLUSH_RATE = 600;
  localparam int TX_RATE = 60;  // x0 + 小さい即値の store のうち TX にする割合（1/TX_RATE）。UART は 1 ワード 640 サイクルかかる

  // memory の SIM_MODE はデータ受信のタイムアウトが 200 クロックなので、1 バイト（10 bit）をそれより短くする
  localparam int BAUD = 115200;
  localparam int CLK_PER_BIT = 16;
  localparam int CLK_HZ = BAUD * CLK_PER_BIT;

  localparam int N_PROG = 8;  // プログラムのワード数
  localparam int N_DATA = 30;  // データのワード数（4 の倍数でなくして 0 埋めの経路も通す）
  localparam int MEM_WORDS = 1024;  // sim の DRAM の大きさ

  // IQ
  localparam int Q_INT = 0;
  localparam int Q_MEM = 1;
  localparam int Q_FPU = 2;

  // レーン（= EU。complete_idx の番号）
  localparam int L_ALU = 0;
  localparam int L_MEM = 1;
  localparam int L_FS  = 2;  // F1
  localparam int L_FL  = 3;  // F2（fdiv も）

  // fu_op（命令の [28:25]）
  localparam fu_op_t OP_ADD    = 4'b1100;
  localparam fu_op_t OP_ADDI   = 4'b1001;
  localparam fu_op_t OP_SUB    = 4'b1101;
  localparam fu_op_t OP_SRA    = 4'b1011;
  localparam fu_op_t OP_JAL    = 4'b0100;
  localparam fu_op_t OP_JALR   = 4'b1000;
  localparam fu_op_t OP_BEQ    = 4'b1100;  // 条件分岐は 11xx（bne 1101、blt 1110、bge 1111。fb* も同じ）
  localparam fu_op_t OP_FLI    = 4'b0000;
  localparam fu_op_t OP_FLHI   = 4'b0100;
  localparam fu_op_t OP_FCSIGN = 4'b1001;
  localparam fu_op_t OP_FMUL   = 4'b1110;
  localparam fu_op_t OP_FTOI   = 4'b1000;
  localparam fu_op_t OP_ITOF   = 4'b1000;
  localparam fu_op_t OP_FSQRT  = 4'b1010;
  localparam fu_op_t OP_FADD   = 4'b1100;
  localparam fu_op_t OP_FSUB   = 4'b1101;
  localparam fu_op_t OP_FDIV   = 4'b1111;
  localparam fu_op_t OP_LW     = 4'b1010;
  localparam fu_op_t OP_SW     = 4'b1100;

  // 命令の種類
  localparam int K_ADD    = 0;
  localparam int K_ADDI   = 1;
  localparam int K_SUB    = 2;
  localparam int K_SRA    = 3;
  localparam int K_JAL    = 4;
  localparam int K_JALR   = 5;
  localparam int K_BR     = 6;
  localparam int K_FLI    = 7;
  localparam int K_FLHI   = 8;
  localparam int K_FCSIGN = 9;
  localparam int K_FBR    = 10;
  localparam int K_FMUL   = 11;
  localparam int K_ITOF   = 12;
  localparam int K_FTOI   = 13;
  localparam int K_FADD   = 14;
  localparam int K_FSUB   = 15;
  localparam int K_FSQRT  = 16;
  localparam int K_FDIV   = 17;
  localparam int K_LW     = 18;
  localparam int K_SW     = 19;
  localparam int NK       = 20;

  // ランダムテストでの出やすさ
  int weight[NK] = '{6, 8, 4, 4, 2, 2, 8, 5, 3, 4, 5, 6, 3, 3, 5, 3, 1, 1, 8, 7};

  // 物理レジスタの状態
  localparam int P_FREE  = 0;
  localparam int P_PEND  = 1;  // 生きている命令が書く予定
  localparam int P_KNOWN = 2;  // 書き込み済み

  // 定型テストで見るイベント
  localparam int EV_WB   = 0;
  localparam int EV_ADDR = 1;
  localparam int EV_DATA = 2;

  // 生成のモード
  localparam int M_IDLE   = 0;
  localparam int M_RANDOM = 1;
  localparam int M_DIR    = 2;

  logic clk = 1'b0;
  always #5 clk = ~clk;

  // ---------------- DUT ----------------

  logic resetn = 1'b0;
  logic host_tx = 1'b1;  // ホスト → FPGA（UART_TXD_IN）
  logic host_rx;  // FPGA → ホスト（UART_RXD_OUT）

  wire [12:0] ddr2_addr;
  wire [2:0] ddr2_ba;
  wire ddr2_cas_n;
  wire [0:0] ddr2_ck_n;
  wire [0:0] ddr2_ck_p;
  wire [0:0] ddr2_cke;
  wire ddr2_ras_n;
  wire ddr2_we_n;
  wire [15:0] ddr2_dq;
  wire [1:0] ddr2_dqs_n;
  wire [1:0] ddr2_dqs_p;
  wire [0:0] ddr2_cs_n;
  wire [1:0] ddr2_dm;
  wire [0:0] ddr2_odt;

  core_top #(
    .CLK_HZ(CLK_HZ),
    .SIM_MODE(1'b1)
  ) dut (
    .CLK100MHZ(clk),
    .CPU_RESETN(resetn),
    .UART_TXD_IN(host_tx),
    .UART_RXD_OUT(host_rx),
    .AN(),
    .CA(),
    .CB(),
    .CC(),
    .CD(),
    .CE(),
    .CF(),
    .CG(),
    .DP(),
    .ddr2_addr(ddr2_addr),
    .ddr2_ba(ddr2_ba),
    .ddr2_cas_n(ddr2_cas_n),
    .ddr2_ck_n(ddr2_ck_n),
    .ddr2_ck_p(ddr2_ck_p),
    .ddr2_cke(ddr2_cke),
    .ddr2_ras_n(ddr2_ras_n),
    .ddr2_we_n(ddr2_we_n),
    .ddr2_dq(ddr2_dq),
    .ddr2_dqs_n(ddr2_dqs_n),
    .ddr2_dqs_p(ddr2_dqs_p),
    .ddr2_cs_n(ddr2_cs_n),
    .ddr2_dm(ddr2_dm),
    .ddr2_odt(ddr2_odt)
  );

  // 以下は models/backend_top_shim.sv が backend_top_real のポートに繋ぐ（名前を変えないこと）
  logic flush;

  logic      disp_valid_int[DW];
  disp_uop_t disp_uop_int[DW];
  logic      disp_full_int;
  logic      disp_valid_mem[DW];
  disp_uop_t disp_uop_mem[DW];
  logic      disp_full_mem;
  logic      disp_valid_fpu[DW];
  disp_uop_t disp_uop_fpu[DW];
  logic      disp_full_fpu;

  // unpacked 配列の要素に always から直接書くと DUT の中の組合せ回路が評価し直されないので、packed の信号から入れる
  disp_uop_t [DW-1:0] in_uop_int;
  disp_uop_t [DW-1:0] in_uop_mem;
  disp_uop_t [DW-1:0] in_uop_fpu;
  logic      [DW-1:0] in_valid_int;
  logic      [DW-1:0] in_valid_mem;
  logic      [DW-1:0] in_valid_fpu;
  for (genvar g = 0; g < DW; g++) begin : g_iq_disp
    assign disp_valid_int[g] = in_valid_int[g];
    assign disp_valid_mem[g] = in_valid_mem[g];
    assign disp_valid_fpu[g] = in_valid_fpu[g];
    assign disp_uop_int[g]   = in_uop_int[g];
    assign disp_uop_mem[g]   = in_uop_mem[g];
    assign disp_uop_fpu[g]   = in_uop_fpu[g];
  end

  disp_ldq_t disp_ld[LSU_DISP_W];
  ldq_idx_t  disp_ldq_idx[LSU_DISP_W];
  logic      disp_ld_full[LSU_DISP_W];
  disp_stq_t disp_st[LSU_DISP_W];
  stq_idx_t  disp_stq_idx[LSU_DISP_W];
  logic      disp_st_full[LSU_DISP_W];
  logic      disp_br_valid[LSU_DISP_W];
  br_tag_t   disp_br_tag[LSU_DISP_W];
  disp_ldq_t [LSU_DISP_W-1:0] in_ld;
  disp_stq_t [LSU_DISP_W-1:0] in_st;
  logic      [LSU_DISP_W-1:0] in_br_valid;
  br_tag_t   [LSU_DISP_W-1:0] in_br_tag;
  for (genvar g = 0; g < LSU_DISP_W; g++) begin : g_lsu_disp
    assign disp_ld[g]       = in_ld[g];
    assign disp_st[g]       = in_st[g];
    assign disp_br_valid[g] = in_br_valid[g];
    assign disp_br_tag[g]   = in_br_tag[g];
  end

  br_update_t      br_update_ff;
  complete_t       complete_idx[4];
  complete_t       complete_st;
  logic            stq_store_done;
  load_violation_t load_violation[COMMIT_W];
  logic            commit_ld[COMMIT_W];
  logic            commit_st[COMMIT_W];
  logic [COMMIT_W-1:0] in_commit_ld;
  logic [COMMIT_W-1:0] in_commit_st;
  for (genvar g = 0; g < COMMIT_W; g++) begin : g_commit
    assign commit_ld[g] = in_commit_ld[g];
    assign commit_st[g] = in_commit_st[g];
  end

  // ---------------- 乱数 ----------------

  function automatic int unsigned rnd(int unsigned n);
    return $urandom_range(n - 1, 0);
  endfunction

  function automatic pc_t rnd_pc();
    case (rnd(6))
      0: return 16'h0000;
      1: return 16'hffff;
      default: return pc_t'($urandom());
    endcase
  endfunction

  // load / store のアドレス。0〜5 に集めて load と store をぶつけ、ときどき boot のデータの端や DRAM 全体を使う
  function automatic int rnd_addr();
    case (rnd(10))
      0, 1:    return int'(rnd(N_DATA + 8));
      2:       return int'(rnd(MEM_WORDS));
      default: return int'(rnd(6));
    endcase
  endfunction

  function automatic imm_raw_t rnd_imm_raw();
    imm_raw_t r;
    r = imm_raw_t'($urandom());
    case (rnd(6))
      0: r[14:0] = 15'h0000;
      1: r[14:0] = 15'h7fff;
      2: r[14:0] = 15'h4000;
      3: r[14:0] = 15'(rnd(64)) - 15'd32;
      default: ;
    endcase
    return r;
  endfunction

  // ---------------- 参照モデル（DUT とは別の書き方で計算する） ----------------

  function automatic word_t ref_ext(imm_t typ, imm_raw_t raw);
    int v;
    case (typ)
      IMM_A: return word_t'(raw) * 32'd4096;
      IMM_B: begin
        v = int'(raw);
        if (raw[19]) v -= (1 << 20);
        return word_t'(v);
      end
      default: begin
        v = int'(raw[14:0]);
        if (raw[14]) v -= (1 << 15);
        return word_t'(v);
      end
    endcase
  endfunction

  function automatic word_t ref_sra(word_t x, logic [5:0] sh);
    word_t r;
    int    s;
    s = sh[5] ? int'(sh) - 64 : int'(sh);
    for (int i = 0; i < 32; i++) begin
      if (s >= 0) r[i] = (i + s > 31) ? x[31] : x[i+s];
      else r[i] = (i + s < 0) ? 1'b0 : x[i+s];
    end
    return r;
  endfunction

  function automatic logic is_zero(word_t a);
    return a[30:0] == 31'd0;
  endfunction

  function automatic logic ref_feq(word_t a, word_t b);
    if (is_zero(a) && is_zero(b)) return 1'b1;
    return a == b;
  endfunction

  function automatic logic ref_flt(word_t a, word_t b);
    if (is_zero(a) && is_zero(b)) return 1'b0;
    if (a[31] != b[31]) return a[31];
    if (!a[31]) return a[30:0] < b[30:0];
    return a[30:0] > b[30:0];
  endfunction

  // 条件分岐の fu_op は 11xx：1100 beq、1101 bne、1110 blt、1111 bge
  function automatic logic alu_taken(fu_op_t op, word_t a, word_t b);
    case (op)
      4'b1100: return a == b;
      4'b1101: return a != b;
      4'b1110: return $signed(a) < $signed(b);
      default: return $signed(a) >= $signed(b);
    endcase
  endfunction

  function automatic logic fs_taken(fu_op_t op, word_t a, word_t b);
    case (op)
      4'b1100: return ref_feq(a, b);
      4'b1101: return !ref_feq(a, b);
      4'b1110: return ref_flt(a, b);
      default: return !ref_flt(a, b);
    endcase
  endfunction

  // .claude/isa.md の flhi の定数表
  function automatic word_t ref_flhi(logic [4:0] ind);
    case (ind)
      5'd0:    return 32'hbe4ccccd;
      5'd1:    return 32'hbdcccccd;
      5'd2:    return 32'h38d1b717;
      5'd3:    return 32'h3c23d70a;
      5'd4:    return 32'h3c8efa35;
      5'd5:    return 32'h3d4ccccd;
      5'd6:    return 32'h3dcccccd;
      5'd7:    return 32'h3e19999a;
      5'd8:    return 32'h3e4ccccd;
      5'd9:    return 32'h3e99999a;
      5'd10:   return 32'h3f666666;
      5'd11:   return 32'h40490fdb;
      5'd12:   return 32'h4cbebc20;
      5'd13:   return 32'h4e6e6b28;
      default: return 32'h0;
    endcase
  endfunction

  function automatic word_t ref_fcsign(word_t a, logic [1:0] flag);
    case (flag)
      2'b00:   return a;
      2'b01:   return a ^ 32'h8000_0000;
      2'b10:   return a & 32'h7fff_ffff;
      default: return a | 32'h8000_0000;
    endcase
  endfunction

  function automatic int q_of(int k);
    if (k <= K_BR) return Q_INT;
    if (k >= K_LW) return Q_MEM;
    return Q_FPU;
  endfunction

  function automatic int lane_of(int k);
    case (k)
      K_ADD, K_ADDI, K_SUB, K_SRA, K_JAL, K_JALR, K_BR: return L_ALU;
      K_LW, K_SW: return L_MEM;
      K_FLI, K_FLHI, K_FCSIGN, K_FBR, K_FMUL, K_FTOI: return L_FS;
      default: return L_FL;  // K_ITOF, K_FADD, K_FSUB, K_FSQRT, K_FDIV
    endcase
  endfunction

  function automatic string kind_name(int k);
    case (k)
      K_ADD:    return "add";
      K_ADDI:   return "addi";
      K_SUB:    return "sub";
      K_SRA:    return "sra";
      K_JAL:    return "jal";
      K_JALR:   return "jalr";
      K_BR:     return "b*";
      K_FLI:    return "fli";
      K_FLHI:   return "flhi";
      K_FCSIGN: return "fcsign";
      K_FBR:    return "fb*";
      K_FMUL:   return "fmul";
      K_ITOF:   return "itof";
      K_FTOI:   return "ftoi";
      K_FADD:   return "fadd";
      K_FSUB:   return "fsub";
      K_FSQRT:  return "fsqrt";
      K_FDIV:   return "fdiv";
      K_LW:     return "lw";
      default:  return "sw";
    endcase
  endfunction

  // ---------------- 命令の記録 ----------------

  typedef struct packed {
    int        id;     // プログラム順の番号（大きいほど若い）
    int        kind;
    int        lane;
    int        t_disp;
    int        t_wb;
    logic      done;   // WB 済み
    logic      cpl;    // complete（WB、分岐は resolve、store は complete_st）
    int        t_cpl;
    word_t     wb_val;  // WB に出た値
    preg_t     rd;
    preg_t     rs1;
    preg_t     rs2;
    word_t     value;
    rob_idx_t  rob;
    // 分岐
    logic      is_br;
    br_tag_t   tag;
    logic      mis;
    logic      taken;
    pc_t       pc;
    pc_t       target;
    ftq_idx_t  ftq;
    // MEM
    logic      is_store;
    logic      seen_addr;
    logic      seen_data;
    addr_t     addr;
    word_t     data;
    ldq_idx_t  ldq;
    stq_idx_t  stq;
    logic      tx;  // TX への store
  } ins_t;

  ins_t tbl[int];  // 生きている命令

  int pst[2][NPREG];
  word_t pval[2][NPREG];
  int preaders[2][NPREG];
  int pwriter[2][NPREG];
  int pfree_at[2][NPREG];
  int recent[2][8];
  int recent_pos[2];

  int rob_owner[ROB_SIZE];
  int rob_free_at[ROB_SIZE];
  int tag_owner[MAX_BR];
  int tag_free_at[MAX_BR];
  int ldq_owner[LDQ_SIZE];
  int stq_owner[STQ_SIZE];

  // 値が違ったもの（commit まで来たら NG にする）
  string bad_msg[int];
  // このサイクルに消えた命令（rob_idx から種類）
  int killed_now[int];
  logic flush_pending;  // 順序違反の load を見つけたので次のサイクルに flush する

  // メモリ
  word_t mem_init[MEM_WORDS];  // boot 直後の DRAM
  word_t arch_mem[addr_t];  // commit 順に書いたもの
  word_t dc_mem[addr_t];  // D$ が accept した順に store を書いたもの
  word_t tx_exp[$];  // commit した TX の store のデータ（まだ D$ が accept していないもの）
  logic [7:0] uart_exp[$];  // UART から出るはずのバイト（boot の 0x99 / 0xaa の後）
  // commit して D$ に書く前の store（STQ の番号ごと）
  logic  cst_valid[STQ_SIZE];
  addr_t cst_addr[STQ_SIZE];
  word_t cst_data[STQ_SIZE];

  int commit_rate;

  // LSU が dispatch に返すもの（このサイクルの頭に読む）
  logic     g_ld_full, g_st_full;
  ldq_idx_t g_ldq_idx;
  stq_idx_t g_stq_idx;
  int       g_n_ld, g_n_st;  // このサイクルに入れた load / store の数

  // このサイクルに n 個入れた後の LDQ / STQ が満杯か。n=0 は DUT の disp_*_full[0]
  function automatic logic ld_full_at(int n);
    ldq_ptr_t p;
    if (n == 0) return g_ld_full;
    p = `BE.u_lsu_top.u_ldq.ldq_tail;
    for (int i = 0; i < n; i++) p = ldq_ptr_inc(p);
    return ldq_ptr_full(`BE.u_lsu_top.u_ldq.ldq_head, p);
  endfunction

  function automatic logic st_full_at(int n);
    stq_ptr_t p;
    if (n == 0) return g_st_full;
    p = `BE.u_lsu_top.u_stq.stq_tail;
    for (int i = 0; i < n; i++) p = stq_ptr_inc(p);
    return stq_ptr_full(`BE.u_lsu_top.u_stq.stq_head, p);
  endfunction

  int next_id;
  int mode;
  int rate;        // ランダムテストで 1 命令ごとに dispatch する確率（%）
  logic flush_en;
  logic rec_ev;    // 定型テストのイベントのサイクルを記録する

  // 定型テスト
  localparam int DIR_MAX = 32;
  int       dir_kind[DIR_MAX];
  int       dir_s1[DIR_MAX];
  int       dir_s2[DIR_MAX];
  fu_op_t   dir_op[DIR_MAX];
  imm_raw_t dir_imm[DIR_MAX];
  int       dir_id[DIR_MAX];
  preg_t    dir_rd[DIR_MAX];
  int       dir_n;
  int       dir_pos;
  int       ev_wb[int];
  int       ev_addr[int];
  int       ev_data[int];

  int unsigned cycles;
  int unsigned seed;
  int trace_to;  // +trace=N：N サイクル目まで load / store の動きを表示する
  int          cyc;
  int          errors;
  logic        stuck;

  // 何を確かめたかの数
  int n_disp[NK];
  int n_done[NK];
  int n_killed;
  int n_br;
  int n_mis;
  int n_two_mis;      // 同じサイクルに mispredict が 2 本
  int n_flush;
  int n_same_cycle;   // 同じサイクルに dispatch した命令の rd を読む
  int n_dual[3];      // 同じサイクルに同じ IQ に 2 つ以上入れた（IQ ごと）
  int n_dual_lsu;     // 同じサイクルに LSU に load / store を 2 つ以上入れた
  int n_dir;
  int n_commit;
  int n_viol_flush;   // 順序違反の flush
  int n_bad_killed;   // 値が違ったが commit せずに消えた
  int n_tx;
  int n_tx_out;
  int n_wb_killed;    // 消えたサイクルに WB に出た load
  int n_dc_ld, n_dc_st, n_dc_drop, n_dc_miss, n_dc_far, n_dc_kill, n_dc_late, n_dc_lat_max;
  int n_ld_fwd_like;  // D$ の返事と別のサイクルに WB に出た load（forward）

  task automatic fail(string msg);
    errors++;
    if (errors <= MAX_ERRORS) begin
      $display("[cycle %0d] NG: %s", cyc, msg);
      $fflush();
    end
  endtask

  function automatic string ins_str(ins_t e);
    if (e.kind == K_LW || e.kind == K_SW)
      return $sformatf("id=%0d %s rd=%h rs1=%h rs2=%h rob=%0d t_disp=%0d addr=%h ldq=%0d stq=%0d", e.id, kind_name(e.kind),
                       e.rd, e.rs1, e.rs2, e.rob, e.t_disp, e.addr, e.ldq, e.stq);
    return $sformatf("id=%0d %s rd=%h rs1=%h rs2=%h rob=%0d t_disp=%0d", e.id, kind_name(e.kind), e.rd, e.rs1, e.rs2,
                     e.rob, e.t_disp);
  endfunction

  function automatic logic tr();
    return cyc <= trace_to;
  endfunction

  task automatic note_bad(int id, string msg);
    if (!bad_msg.exists(id)) bad_msg[id] = msg;
  endtask

  function automatic word_t init_val(addr_t a);
    if (a >= addr_t'(MEM_WORDS)) return 32'hdeadbeef;
    return mem_init[a];
  endfunction

  function automatic word_t arch_get(addr_t a);
    if (arch_mem.exists(a)) return arch_mem[a];
    return init_val(a);
  endfunction

  function automatic word_t dc_get(addr_t a);
    if (dc_mem.exists(a)) return dc_mem[a];
    return init_val(a);
  endfunction

  // dispatch の時点の load の値（生きている命令は全部自分より古い）
  function automatic word_t spec_load(addr_t a);
    word_t v;
    v = arch_get(a);
    foreach (tbl[k]) if (tbl[k].kind == K_SW && tbl[k].addr == a) v = tbl[k].data;
    return v;
  endfunction

  function automatic int typ_i(preg_t p);
    return (p.typ == PREG_TYPE_FLOAT) ? 1 : 0;
  endfunction

  function automatic word_t val_of(preg_t p);
    if (p.typ == PREG_TYPE_NONE) return 32'h0;
    return pval[typ_i(p)][p.idx];
  endfunction

  localparam preg_t PNONE = '{typ: PREG_TYPE_NONE, idx: '0};

  // ---------------- 割り当て ----------------

  function automatic int pick_free_preg(int t);
    int c, k, n;
    c = 0;
    for (int i = 0; i < NPREG; i++) if (pst[t][i] == P_FREE && pfree_at[t][i] <= cyc) c++;
    if (c == 0) return -1;
    k = int'(rnd(c));
    n = 0;
    for (int i = 0; i < NPREG; i++) begin
      if (pst[t][i] == P_FREE && pfree_at[t][i] <= cyc) begin
        if (n == k) return i;
        n++;
      end
    end
    return -1;
  endfunction

  function automatic int pick_free(int sz, int kind);
    int c, k, n;
    logic ok;
    c = 0;
    for (int i = 0; i < sz; i++) begin
      case (kind)
        0: ok = rob_owner[i] < 0 && rob_free_at[i] <= cyc;
        default: ok = tag_owner[i] < 0 && tag_free_at[i] <= cyc;
      endcase
      if (ok) c++;
    end
    if (c == 0) return -1;
    k = int'(rnd(c));
    n = 0;
    for (int i = 0; i < sz; i++) begin
      case (kind)
        0: ok = rob_owner[i] < 0 && rob_free_at[i] <= cyc;
        default: ok = tag_owner[i] < 0 && tag_free_at[i] <= cyc;
      endcase
      if (ok) begin
        if (n == k) return i;
        n++;
      end
    end
    return -1;
  endfunction

  function automatic logic readable(int t, int i);
    return pst[t][i] == P_PEND || pst[t][i] == P_KNOWN;
  endfunction

  // ソースを選ぶ。最近 rd にしたものを多めに選んで依存を作る
  function automatic preg_t pick_src(preg_type_t typ);
    int t, c, k, n, r;
    t = (typ == PREG_TYPE_FLOAT) ? 1 : 0;
    if (rnd(20) == 0) return PNONE;
    if (rnd(10) < 6) begin
      r = recent[t][rnd(8)];
      if (r >= 0 && readable(t, r)) return '{typ: typ, idx: preg_idx_t'(r)};
    end
    c = 0;
    for (int i = 0; i < NPREG; i++) if (readable(t, i)) c++;
    if (c == 0) return PNONE;
    k = int'(rnd(c));
    n = 0;
    for (int i = 0; i < NPREG; i++) begin
      if (readable(t, i)) begin
        if (n == k) return '{typ: typ, idx: preg_idx_t'(i)};
        n++;
      end
    end
    return PNONE;
  endfunction

  int addr_cand[$];

  // load / store のアドレスの元を選ぶ
  //   small：x0 と小さい即値（すぐ計算できる）
  //   near ：値が即値で rnd_addr() に届く I レジスタ。書き込み前のもの（遅い命令の結果）を多めにして、順序違反を起こす
  //   でたらめなレジスタは使わない（アドレスを DRAM の大きさに収めるため）
  function automatic void pick_mem_base(output preg_t base, output logic is_small, output logic is_near, output int off);
    int t, n_pend, idx;
    longint d;
    base = PNONE;
    is_small = 1'b0;
    is_near = 1'b0;
    off = 0;
    if (rnd(10) < 3) begin
      is_small = 1'b1;
      return;
    end
    t = rnd_addr();
    addr_cand.delete();
    for (int i = 0; i < NPREG; i++) begin
      d = longint'(t) - longint'($signed(pval[0][i]));
      if (pst[0][i] == P_PEND && d >= -16384 && d <= 16383) addr_cand.push_back(i);
    end
    n_pend = addr_cand.size();
    for (int i = 0; i < NPREG; i++) begin
      d = longint'(t) - longint'($signed(pval[0][i]));
      if (pst[0][i] == P_KNOWN && d >= -16384 && d <= 16383) addr_cand.push_back(i);
    end
    if (addr_cand.size() == 0) begin
      is_small = 1'b1;
      return;
    end
    if (n_pend > 0 && rnd(10) < 7) idx = addr_cand[rnd(n_pend)];
    else idx = addr_cand[rnd(addr_cand.size())];
    base = '{typ: PREG_TYPE_INT, idx: preg_idx_t'(idx)};
    is_near = 1'b1;
    off = t - int'($signed(pval[0][idx]));
  endfunction

  function automatic brmask_t cur_brmask();
    brmask_t m;
    m = '0;
    for (int i = 0; i < MAX_BR; i++) if (tag_owner[i] >= 0) m[i] = 1'b1;
    return m;
  endfunction

  // 書き込み済みで読み手のいない物理レジスタを空ける
  task automatic free_pregs();
    int c, cand, k, n;
    for (int t = 0; t < 2; t++) begin
      for (int rep = 0; rep < 4; rep++) begin
        c = 0;
        cand = 0;
        for (int i = 0; i < NPREG; i++) begin
          if (pst[t][i] == P_FREE) c++;
          if (pst[t][i] == P_KNOWN && preaders[t][i] == 0) cand++;
        end
        if (c >= FREE_TARGET || cand == 0) break;
        k = int'(rnd(cand));
        n = 0;
        for (int i = 0; i < NPREG; i++) begin
          if (pst[t][i] == P_KNOWN && preaders[t][i] == 0) begin
            if (n == k) begin
              pst[t][i] = P_FREE;
              pfree_at[t][i] = cyc + 1;
            end
            n++;
          end
        end
      end
    end
  endtask

  task automatic release_srcs(ins_t e);
    if (e.rs1.typ != PREG_TYPE_NONE) preaders[typ_i(e.rs1)][e.rs1.idx]--;
    if (e.rs2.typ != PREG_TYPE_NONE) preaders[typ_i(e.rs2)][e.rs2.idx]--;
  endtask

  // 消える命令の後始末
  // mispredict で消した命令の物理レジスタは k+3 から使う（test/backend_top と同じ。実機の前提に合わせる）
  int kill_preg_delay = 1;

  task automatic kill_ins(int id);
    ins_t e;
    e = tbl[id];
    // 書き込み済みでも空ける。順序違反の load に依存した命令は間違った値を書いているので、残すと後の命令が読む
    if (e.rd.typ != PREG_TYPE_NONE && pst[typ_i(e.rd)][e.rd.idx] != P_FREE && pwriter[typ_i(e.rd)][e.rd.idx] == id) begin
      pst[typ_i(e.rd)][e.rd.idx] = P_FREE;
      pfree_at[typ_i(e.rd)][e.rd.idx] = cyc + kill_preg_delay;
    end
    release_srcs(e);
    rob_owner[e.rob] = -1;
    rob_free_at[e.rob] = cyc + 1;
    if (e.is_br && tag_owner[e.tag] == id) begin
      tag_owner[e.tag] = -1;
      tag_free_at[e.tag] = cyc + 1;
    end
    if (e.kind == K_LW) ldq_owner[e.ldq] = -1;
    if (e.kind == K_SW) stq_owner[e.stq] = -1;
    if (bad_msg.exists(id)) begin
      bad_msg.delete(id);
      n_bad_killed++;
    end
    killed_now[int'(e.rob)] = e.kind;
    if (tr() && (e.kind == K_LW || e.kind == K_SW)) $display("  [%0d] kill: %s", cyc, ins_str(e));
    tbl.delete(id);
    n_killed++;
  endtask

  int kill_q[$];

  // id が a より大きい（若い）命令を全部消す
  task automatic kill_younger(int a);
    kill_q.delete();
    foreach (tbl[k]) if (k > a) kill_q.push_back(k);
    kill_preg_delay = 3;
    foreach (kill_q[i]) kill_ins(kill_q[i]);
    kill_preg_delay = 1;
  endtask

  // commit する。値はここで確かめる
  task automatic commit_ins(int id);
    ins_t e;
    e = tbl[id];
    if (bad_msg.exists(id)) begin
      fail($sformatf("途中で値が違った命令が commit した: %s", bad_msg[id]));
      bad_msg.delete(id);
    end
    if (e.rd.typ != PREG_TYPE_NONE && e.wb_val !== e.value)
      fail($sformatf("commit した命令の WB の値 %h、期待 %h: %s", e.wb_val, e.value, ins_str(e)));
    release_srcs(e);
    rob_owner[e.rob] = -1;
    rob_free_at[e.rob] = cyc + 1;
    if (e.kind == K_LW) begin
      ldq_owner[e.ldq] = -1;
    end
    if (e.kind == K_SW) begin
      stq_owner[e.stq] = -1;
      if (e.tx) begin
        tx_exp.push_back(e.data);
        n_tx++;
      end else arch_mem[e.addr] = e.data;
      if (cst_valid[e.stq]) fail($sformatf("STQ %0d に D$ に書いていない store がまだある: %s", e.stq, ins_str(e)));
      cst_valid[e.stq] = 1'b1;
      cst_addr[e.stq] = e.addr;
      cst_data[e.stq] = e.data;
    end
    n_done[e.kind]++;
    n_commit++;
    tbl.delete(id);
  endtask

  // ---------------- 命令を作る ----------------

  function automatic int pick_kind();
    int sum, r;
    sum = 0;
    for (int k = 0; k < NK; k++) sum += weight[k];
    r = int'(rnd(sum));
    for (int k = 0; k < NK; k++) begin
      if (r < weight[k]) return k;
      r -= weight[k];
    end
    return K_ADDI;
  endfunction

  disp_uop_t new_uop;

  // 種類 k の命令を作って割り当てまでする。資源が足りなければ 0 を返して何もしない
  // dir >= 0 なら定型テストの dir 番目
  function automatic logic make_ins(int k, int dir);
    disp_uop_t u;
    ins_t      e;
    preg_type_t rd_typ;
    int rob_i, tag_i, lq_i, sq_i, rd_i;
    word_t a, b;
    pc_t next_pc;
    preg_type_t s2_typ;
    logic mem_small, mem_near;
    int mem_off;

    case (k)
      K_BR, K_FBR, K_SW: rd_typ = PREG_TYPE_NONE;
      K_LW: rd_typ = (dir < 0 && rnd(2) == 0) ? PREG_TYPE_FLOAT : PREG_TYPE_INT;
      K_JALR: rd_typ = (dir < 0 && rnd(3) == 0) ? PREG_TYPE_NONE : PREG_TYPE_INT;
      K_ADD, K_ADDI, K_SUB, K_SRA, K_JAL, K_FTOI: rd_typ = PREG_TYPE_INT;
      default: rd_typ = PREG_TYPE_FLOAT;
    endcase

    rob_i = pick_free(ROB_SIZE, 0);
    if (rob_i < 0) return 1'b0;
    rd_i = 0;
    if (rd_typ != PREG_TYPE_NONE) begin
      rd_i = pick_free_preg(rd_typ == PREG_TYPE_FLOAT ? 1 : 0);
      if (rd_i < 0) return 1'b0;
    end
    tag_i = 0;
    if (k == K_BR || k == K_FBR || k == K_JALR) begin
      tag_i = pick_free(MAX_BR, 1);
      if (tag_i < 0) return 1'b0;
    end
    lq_i = 0;
    if (k == K_LW) begin
      if (ld_full_at(g_n_ld)) return 1'b0;
      lq_i = (int'(g_ldq_idx) + g_n_ld) % LDQ_SIZE;
      if (ldq_owner[lq_i] >= 0) begin
        fail($sformatf("disp_ldq_idx=%0d は生きている load が使っている", lq_i));
        return 1'b0;
      end
    end
    sq_i = 0;
    if (k == K_SW) begin
      if (st_full_at(g_n_st)) return 1'b0;
      sq_i = (int'(g_stq_idx) + g_n_st) % STQ_SIZE;
      if (stq_owner[sq_i] >= 0 || cst_valid[sq_i]) begin
        fail($sformatf("disp_stq_idx=%0d は生きている store か D$ に書く前の store が使っている", sq_i));
        return 1'b0;
      end
    end

    u = '0;
    e = '0;
    e.id = next_id;
    e.kind = k;
    e.lane = lane_of(k);
    e.t_disp = cyc;
    e.rob = rob_idx_t'(rob_i);
    e.rd = (rd_typ == PREG_TYPE_NONE) ? PNONE : '{typ: rd_typ, idx: preg_idx_t'(rd_i)};
    e.rs1 = PNONE;
    e.rs2 = PNONE;
    e.pc = rnd_pc();
    mem_small = 1'b0;
    mem_near = 1'b0;
    mem_off = 0;

    // ソース
    if (dir >= 0) begin
      if (dir_s1[dir] >= 0) e.rs1 = dir_rd[dir_s1[dir]];
      if (dir_s2[dir] >= 0) e.rs2 = dir_rd[dir_s2[dir]];
      u.imm = dir_imm[dir];
    end else begin
      case (k)
        K_ADD, K_SUB, K_BR: begin
          e.rs1 = pick_src(PREG_TYPE_INT);
          e.rs2 = pick_src(PREG_TYPE_INT);
        end
        K_ADDI, K_SRA, K_JALR, K_ITOF: e.rs1 = pick_src(PREG_TYPE_INT);
        // アドレスは x0 + 小さい即値を多めにして、load と store をぶつける
        K_LW: pick_mem_base(e.rs1, mem_small, mem_near, mem_off);
        K_FCSIGN, K_FTOI, K_FSQRT: e.rs1 = pick_src(PREG_TYPE_FLOAT);
        K_FBR, K_FMUL, K_FADD, K_FSUB, K_FDIV: begin
          e.rs1 = pick_src(PREG_TYPE_FLOAT);
          e.rs2 = pick_src(PREG_TYPE_FLOAT);
        end
        K_SW: begin
          pick_mem_base(e.rs1, mem_small, mem_near, mem_off);
          s2_typ = rnd(2) ? PREG_TYPE_FLOAT : PREG_TYPE_INT;
          e.rs2 = pick_src(s2_typ);
        end
        default: ;
      endcase
      u.imm = rnd_imm_raw();
      if (mem_small) begin
        u.imm = '0;
        // TX（x0 - 1）への store
        if (k == K_SW && rnd(TX_RATE) == 0) u.imm[14:0] = 15'h7fff;
        else u.imm[14:0] = 15'(rnd_addr());
      end else if (mem_near) begin
        u.imm = '0;
        u.imm[14:0] = 15'(mem_off);
      end
    end
    a = val_of(e.rs1);
    b = val_of(e.rs2);

    // 演算の中身
    u.dest_fu = 2'd0;
    case (k)
      K_ADD: begin
        u.imm_type = IMM_D;
        u.dest_fu = FU_IARITH;
        u.fu_op = OP_ADD;
        e.value = a + b;
      end
      K_ADDI: begin
        u.imm_type = IMM_C;
        u.dest_fu = FU_IARITH;
        u.fu_op = OP_ADDI;
        e.value = a + ref_ext(IMM_C, u.imm);
      end
      K_SUB: begin
        u.imm_type = IMM_D;
        u.dest_fu = FU_IARITH;
        u.fu_op = OP_SUB;
        e.value = a - b;
      end
      K_SRA: begin
        u.imm_type = IMM_C;
        u.dest_fu = FU_IARITH;
        u.fu_op = OP_SRA;
        e.value = ref_sra(a, u.imm[5:0]);
      end
      K_JAL: begin
        u.imm_type = IMM_B;
        u.dest_fu = FU_IBR;
        u.fu_op = OP_JAL;
        e.value = word_t'(pc_t'(e.pc + 16'd1));
      end
      K_JALR: begin
        u.imm_type = IMM_C;
        u.dest_fu = FU_IBR;
        u.fu_op = OP_JALR;
        e.value = word_t'(pc_t'(e.pc + 16'd1));
        e.is_br = 1'b1;
        e.taken = 1'b1;
        e.target = pc_t'(a + ref_ext(IMM_C, u.imm));
      end
      K_BR: begin
        u.imm_type = IMM_D;
        u.dest_fu = FU_IBR;
        u.fu_op = (dir >= 0) ? dir_op[dir] : {2'b11, 2'(rnd(4))};
        e.is_br = 1'b1;
        e.taken = alu_taken(u.fu_op, a, b);
        e.target = e.taken ? pc_t'(word_t'(e.pc) + ref_ext(IMM_D, u.imm)) : pc_t'(e.pc + 16'd1);
      end
      K_FLI: begin
        u.imm_type = IMM_A;
        u.dest_fu = FU_FSHORT;
        u.fu_op = OP_FLI;
        e.value = ref_ext(IMM_A, u.imm);
      end
      K_FLHI: begin
        u.imm_type = IMM_B;
        u.dest_fu = FU_FSHORT;
        u.fu_op = OP_FLHI;
        e.value = ref_flhi(u.imm[4:0]);
      end
      K_FCSIGN: begin
        u.imm_type = IMM_C;
        u.dest_fu = FU_FSHORT;
        u.fu_op = OP_FCSIGN;
        e.value = ref_fcsign(a, u.imm[1:0]);
      end
      K_FBR: begin
        u.imm_type = IMM_D;
        u.dest_fu = FU_FBR;
        u.fu_op = (dir >= 0) ? dir_op[dir] : {2'b11, 2'(rnd(4))};
        e.is_br = 1'b1;
        e.taken = fs_taken(u.fu_op, a, b);
        e.target = e.taken ? pc_t'(word_t'(e.pc) + ref_ext(IMM_D, u.imm)) : pc_t'(e.pc + 16'd1);
      end
      K_FMUL: begin
        u.imm_type = IMM_D;
        u.dest_fu = FU_FSHORT;
        u.fu_op = OP_FMUL;
        e.value = m_fmul(a, b);
      end
      K_FTOI: begin
        u.imm_type = IMM_C;
        u.dest_fu = FU_FTOI;
        u.fu_op = OP_FTOI;
        e.value = m_ftoi(a);
      end
      K_ITOF: begin
        u.imm_type = IMM_C;
        u.dest_fu = FU_ITOF;
        u.fu_op = OP_ITOF;
        e.value = m_itof(a);
      end
      K_FADD: begin
        u.imm_type = IMM_D;
        u.dest_fu = FU_FADD;
        u.fu_op = OP_FADD;
        e.value = m_fadd(a, b, 1'b0);
      end
      K_FSUB: begin
        u.imm_type = IMM_D;
        u.dest_fu = FU_FADD;
        u.fu_op = OP_FSUB;
        e.value = m_fadd(a, b, 1'b1);
      end
      K_FSQRT: begin
        u.imm_type = IMM_C;
        u.dest_fu = FU_FADD;
        u.fu_op = OP_FSQRT;
        e.value = m_fsqrt(a);
      end
      K_FDIV: begin
        u.imm_type = IMM_D;
        u.dest_fu = FU_FADD;
        u.fu_op = OP_FDIV;
        e.value = m_fdiv(a, b);
      end
      K_LW: begin
        u.imm_type = IMM_C;
        u.dest_fu = FU_MEM;
        u.fu_op = OP_LW;
        e.addr = a + ref_ext(IMM_C, u.imm);
        // TX は書くだけなので load しない
        if (e.addr == MMIO_TX_ADDR) begin
          e.rs1 = PNONE;
          u.imm = '0;
          e.addr = '0;
        end
        e.ldq = ldq_idx_t'(lq_i);
        e.value = spec_load(e.addr);
      end
      default: begin  // K_SW
        u.imm_type = IMM_D;
        u.dest_fu = FU_MEM;
        u.fu_op = OP_SW;
        u.is_store = 1'b1;
        e.is_store = 1'b1;
        e.addr = a + ref_ext(IMM_D, u.imm);
        e.tx = e.addr == MMIO_TX_ADDR;
        e.data = b;
        e.stq = stq_idx_t'(sq_i);
      end
    endcase

    case (lane_of(k))
      L_ALU: u.dest_eu = EU_I;
      L_MEM: u.dest_eu = EU_MEM;
      L_FS:  u.dest_eu = EU_F_1;
      default: u.dest_eu = EU_F_2;  // L_FL
    endcase

    // 分岐の予測
    if (e.is_br) begin
      next_pc = e.target;
      e.tag = br_tag_t'(tag_i);
      if (dir < 0 && rnd(100) < 15) begin
        e.mis = 1'b1;
        u.predict_pc = next_pc + pc_t'(rnd(16'hfffe) + 1);
      end else begin
        u.predict_pc = next_pc;
      end
    end else begin
      u.predict_pc = rnd_pc();
    end

    u.rd = e.rd;
    u.rs1 = e.rs1;
    u.rs2 = e.rs2;
    u.pc = e.pc;
    u.ftq_idx = ftq_idx_t'(rnd(32));
    e.ftq = u.ftq_idx;
    u.rob_idx = e.rob;
    u.brmask = cur_brmask();
    u.br_tag = e.tag;
    u.ldq_idx = e.ldq;
    u.stq_idx = e.stq;

    // 割り当てる
    if (e.rs1.typ != PREG_TYPE_NONE) begin
      preaders[typ_i(e.rs1)][e.rs1.idx]++;
      // && の右でも連想配列を読むとエントリを作るので if を分ける
      if (pst[typ_i(e.rs1)][e.rs1.idx] == P_PEND && tbl.exists(pwriter[typ_i(e.rs1)][e.rs1.idx]))
        if (tbl[pwriter[typ_i(e.rs1)][e.rs1.idx]].t_disp == cyc) n_same_cycle++;
    end
    if (e.rs2.typ != PREG_TYPE_NONE) preaders[typ_i(e.rs2)][e.rs2.idx]++;
    if (e.rd.typ != PREG_TYPE_NONE) begin
      pst[typ_i(e.rd)][e.rd.idx] = P_PEND;
      pval[typ_i(e.rd)][e.rd.idx] = e.value;
      pwriter[typ_i(e.rd)][e.rd.idx] = e.id;
      recent[typ_i(e.rd)][recent_pos[typ_i(e.rd)]] = int'(e.rd.idx);
      recent_pos[typ_i(e.rd)] = (recent_pos[typ_i(e.rd)] + 1) % 8;
    end
    rob_owner[rob_i] = e.id;
    if (e.is_br) tag_owner[tag_i] = e.id;
    if (k == K_LW) ldq_owner[lq_i] = e.id;
    if (k == K_SW) stq_owner[sq_i] = e.id;
    if (dir >= 0) begin
      dir_id[dir] = e.id;
      dir_rd[dir] = e.rd;
    end

    tbl[e.id] = e;
    next_id++;
    n_disp[k]++;
    new_uop = u;
    return 1'b1;
  endfunction

  // このサイクルの dispatch を決めて入れる
  task automatic gen_dispatch();
    int   cnt[3];  // IQ ごとにこのサイクルに入れた数（= 次のレーン）
    logic full[3];
    int k, q, dir;
    ins_t e;
    cnt = '{0, 0, 0};
    g_n_ld = 0;
    g_n_st = 0;
    full = '{disp_full_int, disp_full_mem, disp_full_fpu};
    g_ld_full = disp_ld_full[0];
    g_st_full = disp_st_full[0];
    g_ldq_idx = disp_ldq_idx[0];
    g_stq_idx = disp_stq_idx[0];
    in_valid_int = '0;
    in_valid_mem = '0;
    in_valid_fpu = '0;
    in_uop_int = '0;
    in_uop_mem = '0;
    in_uop_fpu = '0;
    in_ld = '0;
    in_st = '0;
    in_br_valid = '0;
    in_br_tag = '0;
    if (mode == M_IDLE || flush || br_update_ff.mispredict) return;
    for (int slot = 0; slot < LSU_DISP_W; slot++) begin
      if (mode == M_DIR) begin
        if (dir_pos >= dir_n) break;
        dir = dir_pos;
        k = dir_kind[dir];
      end else begin
        if (int'(rnd(100)) >= rate) break;
        dir = -1;
        k = pick_kind();
      end
      q = q_of(k);
      if (cnt[q] >= DW || full[q]) break;
      if (!make_ins(k, dir)) break;
      if (k == K_LW) g_n_ld++;
      if (k == K_SW) g_n_st++;
      if (mode == M_DIR) dir_pos++;
      // LSU にも同じスロットで出す（ldq_idx / stq_idx は前のスロットの load / store の分だけ tail から進んだもの）
      e = tbl[next_id - 1];
      if (tr() && (k == K_LW || k == K_SW || e.is_br))
        $display("  [%0d] dispatch slot %0d: %s brmask=%b 期待値 %h", cyc, slot, ins_str(e), new_uop.brmask,
                 k == K_SW ? e.data : e.value);
      if (k == K_LW) in_ld[slot] = '{valid: 1'b1, rd: e.rd, rob_idx: e.rob, brmask: new_uop.brmask};
      if (k == K_SW) in_st[slot] = '{valid: 1'b1, rob_idx: e.rob};
      if (e.is_br) begin
        in_br_valid[slot] = 1'b1;
        in_br_tag[slot] = e.tag;
      end
      case (q)
        Q_INT: begin
          in_valid_int[cnt[q]] = 1'b1;
          in_uop_int[cnt[q]] = new_uop;
        end
        Q_MEM: begin
          in_valid_mem[cnt[q]] = 1'b1;
          in_uop_mem[cnt[q]] = new_uop;
        end
        default: begin
          in_valid_fpu[cnt[q]] = 1'b1;
          in_uop_fpu[cnt[q]] = new_uop;
        end
      endcase
      cnt[q]++;
    end
    for (int i = 0; i < 3; i++)
      if (cnt[i] >= 2) n_dual[i]++;
    if (g_n_ld + g_n_st >= 2) n_dual_lsu++;
  endtask

  // ---------------- 照合 ----------------

  int res_q[$];

  task automatic check_br_update();
    br_update_t u;
    ins_t e;
    int oldest, nmis, id;
    u = br_update_ff;
    if (u.mispredict !== (|u.kill_mask))
      fail($sformatf("br_update_ff.mispredict=%b なのに kill_mask=%b", u.mispredict, u.kill_mask));
    oldest = -1;
    nmis = 0;
    res_q.delete();
    for (int t = 0; t < MAX_BR; t++) begin
      if (!(u.resolve_mask[t] || u.kill_mask[t])) continue;
      if (u.resolve_mask[t] && u.kill_mask[t]) fail($sformatf("tag %0d が resolve_mask と kill_mask の両方にある", t));
      id = tag_owner[t];
      if (id < 0 || !tbl.exists(id)) begin
        fail($sformatf("br_update_ff の tag %0d（resolve=%b kill=%b）に生きている分岐が無い", t, u.resolve_mask[t],
                       u.kill_mask[t]));
        continue;
      end
      e = tbl[id];
      if (!e.done || e.t_wb != cyc - 1)
        fail($sformatf("tag %0d の分岐が WB の次のサイクル以外で resolve された（WB 済み=%b t_wb=%0d）: %s", t, e.done,
                       e.t_wb, ins_str(e)));
      if (u.kill_mask[t] !== e.mis)
        note_bad(id, $sformatf("tag %0d の分岐の mispredict=%b、期待 %b: %s taken=%b target=%h", t, u.kill_mask[t], e.mis,
                               ins_str(e), e.taken, e.target));
      if (u.kill_mask[t]) begin
        nmis++;
        if (oldest < 0 || id < oldest) oldest = id;
      end
      res_q.push_back(id);
    end
    if (oldest >= 0) begin
      e = tbl[oldest];
      if (u.tag !== e.tag || u.taken !== e.taken || u.pc !== e.pc || u.target !== e.target || u.rob_idx !== e.rob
          || u.ftq_idx !== e.ftq)
        note_bad(oldest, $sformatf("br_update_ff 復帰用 tag=%0d taken=%b pc=%h target=%h rob=%0d ftq=%0d 期待 %0d %b %h %h %0d %0d",
                       u.tag, u.taken, u.pc, u.target, u.rob_idx, u.ftq_idx, e.tag, e.taken, e.pc, e.target, e.rob, e.ftq));
      n_mis++;
      if (nmis > 1) n_two_mis++;
    end
    foreach (res_q[i]) begin
      if (tbl.exists(res_q[i])) begin
        n_br++;
        resolve_br(res_q[i]);
      end
    end
    if (oldest >= 0) kill_younger(oldest);

    // WB したのに resolve されない分岐
    res_q.delete();
    foreach (tbl[k]) if (tbl[k].is_br && tbl[k].done && !tbl[k].cpl && tbl[k].t_wb < cyc) res_q.push_back(k);
    foreach (res_q[i]) begin
      fail($sformatf("WB の次のサイクルに resolve されなかった: %s", ins_str(tbl[res_q[i]])));
      resolve_br(res_q[i]);
    end
  endtask

  // 分岐が解決した。tag はここで空け、commit は後で
  task automatic resolve_br(int id);
    ins_t e;
    e = tbl[id];
    e.cpl = 1'b1;
    e.t_cpl = cyc;
    tbl[id] = e;
    if (tag_owner[e.tag] == id) begin
      tag_owner[e.tag] = -1;
      tag_free_at[e.tag] = cyc + 1;
    end
  endtask

  task automatic do_flush();
    if (tr()) $display("  [%0d] flush", cyc);
    kill_q.delete();
    foreach (tbl[k]) kill_q.push_back(k);
    foreach (kill_q[i]) kill_ins(kill_q[i]);
    n_flush++;
  endtask

  task automatic check_wb_lane(int lane, complete_t c, ex_wb_t w);
    ins_t e;
    int id;
    lsu_tag_t rtag;
    if (c.valid !== w.valid || (w.valid && c.rob_idx !== w.rob_idx))
      fail($sformatf("complete_idx[%0d]={%b,%0d} が WB {%b,%0d} と違う", lane, c.valid, c.rob_idx, w.valid, w.rob_idx));
    if (w.valid !== 1'b1) return;
    id = rob_owner[w.rob_idx];
    if (id < 0 || !tbl.exists(id)) begin
      if (lane == L_MEM && killed_now.exists(int'(w.rob_idx))) begin
        if (killed_now[int'(w.rob_idx)] == K_LW) begin
          n_wb_killed++;
          return;
        end
      end
      fail($sformatf("レーン %0d の WB rd=%h value=%h rob=%0d は生きている命令のものではない", lane, w.rd, w.value, w.rob_idx));
      if (tr()) begin
        $display("    D$ の返事 valid=%b tag=%h ack=%b", dut.dc_resp_valid_ff, dut.dc_resp_tag_ff, dut.dc_resp_ack_ff);
        foreach (ldq_owner[i]) $display("    ldq_owner[%0d]=%0d", i, ldq_owner[i]);
      end
      return;
    end
    e = tbl[id];
    if (e.lane != lane || e.done) begin
      fail($sformatf("レーン %0d の WB（rob=%0d）が違うレーンか 2 回目: %s", lane, w.rob_idx, ins_str(e)));
      return;
    end
    if (w.rd !== e.rd) fail($sformatf("レーン %0d の WB rd=%h 期待 %h: %s", lane, w.rd, e.rd, ins_str(e)));
    else if (e.rd.typ != PREG_TYPE_NONE && w.value !== e.value)
      note_bad(id, $sformatf("レーン %0d の WB value=%h 期待 %h: %s", lane, w.value, e.value, ins_str(e)));
    if (e.rd.typ != PREG_TYPE_NONE && pwriter[typ_i(e.rd)][e.rd.idx] == id) pst[typ_i(e.rd)][e.rd.idx] = P_KNOWN;
    if (rec_ev) ev_wb[id] = cyc;
    if (lane == L_MEM) begin
      rtag = lsu_tag_t'(dut.dc_resp_tag_ff);
      if (!(dut.dc_resp_valid_ff && dut.dc_resp_ack_ff && !rtag.is_store && rtag.ldq_idx == e.ldq)) n_ld_fwd_like++;
    end
    e.done = 1'b1;
    e.t_wb = cyc;
    e.wb_val = w.value;
    if (tr() && lane == L_MEM) $display("  [%0d] WB: %s 値 %h 期待 %h", cyc, ins_str(e), w.value, e.value);
    if (!e.is_br) begin
      e.cpl = 1'b1;
      e.t_cpl = cyc;
    end
    tbl[id] = e;
  endtask

  task automatic check_lsu();
    ex_lsu_t x;
    ins_t e;
    int id;
    logic exp_cpl;
    x = `BE.ex_lsu[0];
    exp_cpl = 1'b0;
    if (x.addr_valid || x.data_valid) begin
      id = x.is_store ? stq_owner[x.stq_idx] : ldq_owner[x.ldq_idx];
      if (id < 0 || !tbl.exists(id)) begin
        fail($sformatf("ex_lsu is_store=%b addr_valid=%b data_valid=%b ldq=%0d stq=%0d は生きている命令のものではない",
                       x.is_store, x.addr_valid, x.data_valid, x.ldq_idx, x.stq_idx));
      end else begin
        e = tbl[id];
        if (!x.is_store && x.data_valid) fail($sformatf("load なのに data_valid: %s", ins_str(e)));
        if (x.is_store) exp_cpl = (x.addr_valid || e.seen_addr) && (x.data_valid || e.seen_data);
        if (x.addr_valid) begin
          if (e.seen_addr) fail($sformatf("アドレスが 2 回出た: %s", ins_str(e)));
          else if (x.addr !== e.addr) note_bad(id, $sformatf("ex_lsu addr=%h 期待 %h: %s", x.addr, e.addr, ins_str(e)));
          e.seen_addr = 1'b1;
          if (rec_ev) ev_addr[id] = cyc;
          if (tr()) $display("  [%0d] AGU addr %h: %s", cyc, x.addr, ins_str(e));
        end
        if (x.data_valid && x.is_store) begin
          if (e.seen_data) fail($sformatf("データが 2 回出た: %s", ins_str(e)));
          else if (x.data !== e.data) note_bad(id, $sformatf("ex_lsu data=%h 期待 %h: %s", x.data, e.data, ins_str(e)));
          e.seen_data = 1'b1;
          if (rec_ev) ev_data[id] = cyc;
          if (tr()) $display("  [%0d] AGU data %h: %s", cyc, x.data, ins_str(e));
        end
        if (exp_cpl) begin
          e.cpl = 1'b1;
          e.t_cpl = cyc;
          if (complete_st.rob_idx !== e.rob)
            fail($sformatf("complete_st.rob_idx=%0d 期待 %0d: %s", complete_st.rob_idx, e.rob, ins_str(e)));
        end
        tbl[id] = e;
      end
    end
    if (complete_st.valid !== exp_cpl) fail($sformatf("complete_st.valid=%b 期待 %b", complete_st.valid, exp_cpl));
  endtask

  // ---------------- commit ----------------

  int cm_ids[$];

  task automatic do_commit();
    ins_t e;
    logic viol;
    in_commit_ld = '0;
    in_commit_st = '0;
    if (flush) return;
    cm_ids.delete();
    foreach (tbl[k]) begin
      if (cm_ids.size() >= COMMIT_W) break;
      cm_ids.push_back(k);
    end
    for (int i = 0; i < cm_ids.size(); i++) begin
      e = tbl[cm_ids[i]];
      if (!e.cpl || e.t_cpl >= cyc || int'(rnd(100)) >= commit_rate) break;
      if (e.kind == K_LW) begin
        viol = 1'b0;
        for (int j = 0; j < COMMIT_W; j++) begin
          if (load_violation[j].valid && load_violation[j].rob_idx == e.rob) viol = 1'b1;
        end
        if (viol) begin
          flush_pending = 1'b1;
          if (tr()) $display("  [%0d] 順序違反で commit しない: %s", cyc, ins_str(e));
          n_viol_flush++;
          break;
        end
        in_commit_ld[i] = 1'b1;
      end
      if (e.kind == K_SW) in_commit_st[i] = 1'b1;
      if (tr() && (e.kind == K_LW || e.kind == K_SW))
        $display("  [%0d] commit slot %0d: %s WB の値 %h", cyc, i, ins_str(e), e.wb_val);
      commit_ins(cm_ids[i]);
    end
  endtask

  // ---------------- D$ の監視 ----------------

  // memory は accept を組合せで出し、返事は accept の順に FF から出す（hit は 2 サイクル後、miss は DRAM を待ってから、
  // TX は次のサイクル）。kill される load は accept せず、accept した後に kill された load は返事を出さない。
  // ただし kill のサイクルに FF から出てくる返事（前のサイクルに s2 にいた load）は出る。
  // accept した要求を順に並べておき、返事はその先頭と tag・値を比べる
  logic                o_load[$];
  logic                o_cmp[$];
  logic [DC_TAG_W-1:0] o_tag[$];
  word_t               o_rdata[$];
  addr_t               o_addr[$];
  brmask_t             o_brmask[$];
  int                  o_cyc[$];

  task automatic o_del(int j);
    o_load.delete(j);
    o_cmp.delete(j);
    o_tag.delete(j);
    o_rdata.delete(j);
    o_addr.delete(j);
    o_brmask.delete(j);
    o_cyc.delete(j);
  endtask

  task automatic dc_monitor();
    lsu_tag_t tg;
    logic acc, dkill, cmp;
    int idx, id;
    // 返事
    if (dut.dc_resp_valid_ff) begin
      if (o_tag.size() == 0) fail($sformatf("返事を待っている要求が無いのに D$ の返事（tag %h）が来た", dut.dc_resp_tag_ff));
      else begin
        if (dut.dc_resp_ack_ff !== 1'b1) fail("D$ が nack した");
        if (dut.dc_resp_tag_ff !== o_tag[0])
          fail($sformatf("D$ の返事の tag %h、一番古い要求（cycle %0d に accept）の tag %h", dut.dc_resp_tag_ff, o_cyc[0],
                         o_tag[0]));
        else if (o_load[0] && o_cmp[0] && dut.dc_resp_rdata_ff !== o_rdata[0])
          fail($sformatf("D$ の load addr=%h の返事 %h、accept までに accept した store から %h", o_addr[0],
                         dut.dc_resp_rdata_ff, o_rdata[0]));
        if (tr() && o_load[0]) $display("  [%0d] D$ の返事 addr %h → %h", cyc, o_addr[0], dut.dc_resp_rdata_ff);
        if (cyc - o_cyc[0] > 2) n_dc_late++;
        if (cyc - o_cyc[0] > n_dc_lat_max) n_dc_lat_max = cyc - o_cyc[0];
        o_del(0);
      end
    end
    // accept
    tg = lsu_tag_t'(dut.dc_req_tag_ff);
    acc = dut.dc_req_valid_ff && dut.dc_req_accepted;
    if (dut.dc_req_accepted && !dut.dc_req_valid_ff) fail("要求が無いのに D$ が accept した");
    dkill = !dut.dc_req_we_ff && ((dut.dc_req_brmask_ff & dut.dc_br_kill_mask_ff) != '0 || dut.dc_kill_all_ff);
    if (dut.dc_req_valid_ff && dkill) begin
      if (acc) fail($sformatf("このサイクルに kill される load（LDQ %0d）を D$ が accept した", tg.ldq_idx));
      else n_dc_drop++;
    end
    // 順序違反の load の値をアドレスの元にした load は、flush されるまでにでたらめなアドレス（TX や 1024 以上）を出しうる。
    // その返事は比べず、その load が commit したら NG にする
    cmp = dut.dc_req_addr_ff < addr_t'(MEM_WORDS);
    if (acc) begin
      o_load.push_back(!dut.dc_req_we_ff);
      o_cmp.push_back(cmp);
      o_tag.push_back(dut.dc_req_tag_ff);
      o_rdata.push_back(cmp ? dc_get(dut.dc_req_addr_ff) : '0);
      o_addr.push_back(dut.dc_req_addr_ff);
      o_brmask.push_back(dut.dc_req_we_ff ? '0 : dut.dc_req_brmask_ff & ~dut.dc_br_resolve_mask_ff);
      o_cyc.push_back(cyc);
      if (!dut.dc_req_we_ff) begin
        idx = int'(tg.ldq_idx);
        id = ldq_owner[idx];
        if (tg.is_store) fail("load の要求なのに tag.is_store = 1");
        if (!cmp) n_dc_far++;
        if (id < 0 || !tbl.exists(id)) fail($sformatf("生きていない load の要求を D$ が accept した（LDQ %0d）", idx));
        else begin
          if (tbl[id].done)
            fail($sformatf("WB 済みの load の要求が D$ に出た: %s", ins_str(tbl[id])));
          if (dut.dc_req_addr_ff >= addr_t'(MEM_WORDS))
            note_bad(id, $sformatf("範囲外のアドレス %h の load が D$ に出た: %s", dut.dc_req_addr_ff, ins_str(tbl[id])));
        end
        n_dc_ld++;
        if (tr()) $display("  [%0d] D$ load LDQ %0d addr %h", cyc, idx, dut.dc_req_addr_ff);
      end else begin
        idx = int'(tg.stq_idx);
        if (!tg.is_store) fail("store の要求なのに tag.is_store = 0");
        if (dut.dc_req_brmask_ff != '0) fail($sformatf("store の要求の brmask=%b", dut.dc_req_brmask_ff));
        if (!cst_valid[idx]) fail($sformatf("commit していない store の要求が D$ に出た（STQ %0d）", idx));
        else if (dut.dc_req_addr_ff !== cst_addr[idx] || dut.dc_req_wdata_ff !== cst_data[idx])
          fail($sformatf("store の要求（STQ %0d）addr=%h data=%h、期待 %h %h", idx, dut.dc_req_addr_ff, dut.dc_req_wdata_ff,
                         cst_addr[idx], cst_data[idx]));
        if (dut.dc_req_addr_ff == MMIO_TX_ADDR) begin
          // UART に出る。同じ store が 2 回 accept されると 2 回出る
          if (tx_exp.size() == 0) fail($sformatf("TX に余計な store が出た（STQ %0d、data %h）", idx, dut.dc_req_wdata_ff));
          else begin
            if (dut.dc_req_wdata_ff !== tx_exp[0])
              fail($sformatf("TX に出た %h、commit 順の期待 %h（STQ %0d）", dut.dc_req_wdata_ff, tx_exp[0], idx));
            void'(tx_exp.pop_front());
            n_tx_out++;
          end
          uart_exp.push_back(dut.dc_req_wdata_ff[7:0]);
        end else begin
          dc_mem[dut.dc_req_addr_ff] = dut.dc_req_wdata_ff;
        end
        n_dc_st++;
        if (tr()) $display("  [%0d] D$ store STQ %0d addr %h data %h", cyc, idx, dut.dc_req_addr_ff, dut.dc_req_wdata_ff);
      end
    end
    // このサイクルに kill された load は返事が来ない
    for (int j = o_tag.size() - 1; j >= 0; j--) begin
      if (!o_load[j]) continue;
      if ((o_brmask[j] & dut.dc_br_kill_mask_ff) != '0 || dut.dc_kill_all_ff) begin
        o_del(j);
        n_dc_kill++;
      end else begin
        o_brmask[j] = o_brmask[j] & ~dut.dc_br_resolve_mask_ff;
      end
    end
    // ミスで DRAM から読んだ回数
    if (dut.u_mem_top.d_cache_inst.mem_req_en && !dut.u_mem_top.d_cache_inst.mem_req_we &&
        dut.u_mem_top.d_cache_inst.mem_req_rdy)
      n_dc_miss++;
    for (int i = 0; i < STQ_SIZE; i++) begin
      if (`BE.u_lsu_top.stq_release_mask[i]) begin
        if (!cst_valid[i]) fail($sformatf("commit していない STQ %0d が解放された", i));
        cst_valid[i] = 1'b0;
      end
    end
  endtask

  task automatic check_stuck();
    if (stuck) return;
    foreach (tbl[k]) begin
      if (cyc - tbl[k].t_disp > STUCK_LIMIT) begin
        fail($sformatf("%0d サイクル以上終わらない: %s（ほかに生きている命令 %0d 個）", STUCK_LIMIT, ins_str(tbl[k]),
                       tbl.size()));
        stuck = 1'b1;
        return;
      end
    end
  endtask

  // ---------------- 1 サイクル ----------------

  task automatic tick();
    @(negedge clk);
    cyc++;
    killed_now.delete();
    check_br_update();
    flush = flush_pending || ((mode == M_RANDOM) && flush_en && (rnd(FLUSH_RATE) == 0));
    flush_pending = 1'b0;
    if (flush) do_flush();
    do_commit();
    free_pregs();
    gen_dispatch();
    #1;
    check_wb_lane(L_ALU, complete_idx[0], `BE.wb_i_int[0]);
    check_wb_lane(L_MEM, complete_idx[1], `BE.wb_mem[0]);
    // F1 は 2 本に同じ valid / rd / rob_idx を出す。値は rd が I なら wb_f_int、そうでなければ wb_f_float[0] を見る
    if (`BE.wb_f_float[0].valid !== `BE.wb_f_int.valid ||
        (`BE.wb_f_int.valid && (`BE.wb_f_float[0].rd !== `BE.wb_f_int.rd || `BE.wb_f_float[0].rob_idx !== `BE.wb_f_int.rob_idx)))
      fail($sformatf("F1 の 2 本が違う wb_f_float[0]={%b,%h,%0d} wb_f_int={%b,%h,%0d}", `BE.wb_f_float[0].valid,
                     `BE.wb_f_float[0].rd, `BE.wb_f_float[0].rob_idx, `BE.wb_f_int.valid, `BE.wb_f_int.rd,
                     `BE.wb_f_int.rob_idx));
    check_wb_lane(L_FS, complete_idx[2], (`BE.wb_f_int.rd.typ == PREG_TYPE_INT) ? `BE.wb_f_int : `BE.wb_f_float[0]);
    check_wb_lane(L_FL, complete_idx[3], `BE.wb_f_float[1]);
    check_lsu();
    dc_monitor();
    if (cyc % 64 == 0) check_stuck();
  endtask

  task automatic drain(string what);
    int n;
    mode = M_IDLE;
    n = 0;
    while ((tbl.size() != 0 || flush_pending || !stq_store_done) && !stuck) begin
      tick();
      n++;
      if (n > STUCK_LIMIT * 2) begin
        fail($sformatf("%s: 終わらない命令が %0d 個残った（store 書き終わり %b）", what, tbl.size(), stq_store_done));
        stuck = 1'b1;
      end
    end
    // 空けたものを使えるようにしておく
    tick();
    tick();
  endtask

  // ---------------- 定型テスト ----------------

  function automatic int dir_add(int k, int s1, int s2, fu_op_t op, imm_raw_t imm);
    dir_kind[dir_n] = k;
    dir_s1[dir_n] = s1;
    dir_s2[dir_n] = s2;
    dir_op[dir_n] = op;
    dir_imm[dir_n] = imm;
    dir_n++;
    return dir_n - 1;
  endfunction

  function automatic int ev_of(int d, int ev);
    int id;
    id = dir_id[d];
    case (ev)
      EV_WB:   return ev_wb.exists(id) ? ev_wb[id] : -1000000;
      EV_ADDR: return ev_addr.exists(id) ? ev_addr[id] : -1000000;
      default: return ev_data.exists(id) ? ev_data[id] : -1000000;
    endcase
  endfunction

  function automatic string ev_name(int ev);
    case (ev)
      EV_WB:   return "WB";
      EV_ADDR: return "アドレス";
      default: return "データ";
    endcase
  endfunction

  // p を c が読む 2 命令を流して、イベントの間隔が gap になるか見る
  // 定型テストの命令を全部 dispatch するまで回す。詰まったら打ち切る
  task automatic dir_issue();
    int n;
    n = 0;
    while (dir_pos < dir_n && !stuck) begin
      tick();
      n++;
      if (n > STUCK_LIMIT) begin
        fail($sformatf("定型テスト: %0d サイクルで dispatch が %0d / %0d 個までしか進まない", STUCK_LIMIT, dir_pos, dir_n));
        stuck = 1'b1;
      end
    end
  endtask

  task automatic dir_pair(int kp, int kc, int c_src, int ev_c, int gap, imm_raw_t imm_c);
    int p, c, tp, tc;
    dir_n = 0;
    dir_pos = 0;
    ev_wb.delete();
    ev_addr.delete();
    ev_data.delete();
    p = dir_add(kp, -1, -1, OP_BEQ, 20'h00011);
    if (c_src == 1) c = dir_add(kc, p, -1, OP_BEQ, imm_c);
    else c = dir_add(kc, -1, p, OP_BEQ, imm_c);
    mode = M_DIR;
    dir_issue();
    drain("定型テスト");
    tp = ev_of(p, EV_WB);
    tc = ev_of(c, ev_c);
    n_dir++;
    if (tc - tp != gap)
      fail($sformatf("%s→%s（%s）の間隔 %0d、期待 %0d（%s の WB %0d、%s の%s %0d）", kind_name(kp), kind_name(kc),
                     ev_name(ev_c), tc - tp, gap, kind_name(kp), tp, kind_name(kc), ev_name(ev_c), tc));
  endtask

  // 依存の鎖を n 本流して、WB が毎サイクル続くか見る
  task automatic dir_chain(int k, int n, int gap);
    int prev, cur, tp, tc;
    dir_n = 0;
    dir_pos = 0;
    ev_wb.delete();
    prev = dir_add(k, -1, -1, OP_BEQ, 20'h00003);
    for (int i = 1; i < n; i++) begin
      cur = dir_add(k, prev, -1, OP_BEQ, 20'h00005);
      prev = cur;
    end
    mode = M_DIR;
    dir_issue();
    drain("定型テスト");
    for (int i = 1; i < n; i++) begin
      tp = ev_of(i - 1, EV_WB);
      tc = ev_of(i, EV_WB);
      n_dir++;
      if (tc - tp != gap)
        fail($sformatf("%s の鎖の %0d 番目の間隔 %0d、期待 %0d", kind_name(k), i, tc - tp, gap));
    end
  endtask

  task automatic run_directed();
    $display("定型テスト");
    rec_ev = 1'b1;
    dir_chain(K_ADDI, 8, 1);
    dir_chain(K_FCSIGN, 6, 1);
    dir_chain(K_FMUL, 5, 1);
    dir_chain(K_FADD, 4, 2);
    dir_chain(K_FSQRT, 4, 2);
    dir_chain(K_FDIV, 4, 2);
    dir_pair(K_FLI, K_FCSIGN, 1, EV_WB, 1, 20'h00001);
    dir_pair(K_FMUL, K_FMUL, 1, EV_WB, 1, '0);
    dir_pair(K_ITOF, K_FADD, 2, EV_WB, 2, '0);
    dir_pair(K_FADD, K_FMUL, 1, EV_WB, 1, '0);
    dir_pair(K_FMUL, K_FCSIGN, 1, EV_WB, 1, 20'h00001);
    dir_pair(K_FTOI, K_ADDI, 1, EV_WB, 1, 20'h00007);
    dir_pair(K_ADDI, K_ITOF, 1, EV_WB, 2, '0);
    dir_pair(K_FMUL, K_FTOI, 1, EV_WB, 1, '0);
    dir_pair(K_FTOI, K_ITOF, 1, EV_WB, 2, '0);
    dir_pair(K_FDIV, K_FTOI, 1, EV_WB, 1, '0);
    dir_pair(K_FADD, K_FDIV, 2, EV_WB, 2, '0);
    dir_pair(K_FDIV, K_FADD, 1, EV_WB, 2, '0);
    dir_pair(K_FMUL, K_FDIV, 1, EV_WB, 2, '0);
    dir_pair(K_ADDI, K_BR, 1, EV_WB, 1, 20'h00010);
    dir_pair(K_FADD, K_FBR, 2, EV_WB, 1, 20'h00010);
    dir_pair(K_FDIV, K_FBR, 1, EV_WB, 1, 20'h00010);
    dir_pair(K_ADDI, K_SW, 1, EV_ADDR, 1, 20'h00004);
    dir_pair(K_FLI, K_SW, 2, EV_DATA, 1, 20'h00004);
    dir_pair(K_FMUL, K_SW, 2, EV_DATA, 1, 20'h00004);
    dir_pair(K_FTOI, K_SW, 2, EV_DATA, 1, 20'h00004);
    dir_pair(K_ADDI, K_LW, 1, EV_ADDR, 1, 20'h00004);
    dir_pair(K_FTOI, K_LW, 1, EV_ADDR, 1, 20'h00004);
    dir_pair(K_FSQRT, K_FADD, 1, EV_WB, 2, '0);
    dir_pair(K_FDIV, K_FCSIGN, 1, EV_WB, 1, 20'h00002);
    dir_pair(K_FSQRT, K_SW, 2, EV_DATA, 1, 20'h00004);
    dir_pair(K_FDIV, K_SW, 2, EV_DATA, 1, 20'h00004);
    rec_ev = 1'b0;
  endtask

  // ---------------- UART（ホスト側） ----------------

  int cycle = 0;  // boot の間も数える
  always @(posedge clk) cycle <= cycle + 1;

  // ホストの UART 受信（FPGA の TX を受け取る）
  logic rx_enable = 1'b0;
  logic [7:0] rx_bytes[$];
  int rx_cycle[$];

  initial begin
    logic [7:0] b;
    wait (rx_enable);
    forever begin
      @(negedge host_rx);
      // start bit の真ん中で確かめてから、各 bit の真ん中で取る
      repeat (CLK_PER_BIT / 2) @(posedge clk);
      if (host_rx !== 1'b0) begin
        $display("[%0d] UART 受信：start bit が短い（グリッチ）", cycle);
        errors++;
        continue;
      end
      for (int i = 0; i < 8; i++) begin
        repeat (CLK_PER_BIT) @(posedge clk);
        b[i] = host_rx;
      end
      repeat (CLK_PER_BIT) @(posedge clk);
      if (host_rx !== 1'b1) begin
        $display("[%0d] UART 受信：stop bit が 1 でない（データ %h）", cycle, b);
        errors++;
      end
      rx_bytes.push_back(b);
      rx_cycle.push_back(cycle);
    end
  end

  // ホストの UART 送信（FPGA の RX へ）。DUT と同じ posedge で変えないよう negedge で動かす
  task automatic uart_send(input logic [7:0] b);
    host_tx = 1'b0;
    repeat (CLK_PER_BIT) @(negedge clk);
    for (int i = 0; i < 8; i++) begin
      host_tx = b[i];
      repeat (CLK_PER_BIT) @(negedge clk);
    end
    host_tx = 1'b1;
    repeat (CLK_PER_BIT) @(negedge clk);
  endtask

  task automatic uart_send_word(input logic [31:0] w);
    for (int i = 0; i < 4; i++) uart_send(w[8*i+:8]);
  endtask

  // idx 番目に受け取るバイトが want であることを確かめる
  task automatic expect_byte(input int idx, input logic [7:0] want, input int timeout);
    int start;
    start = cycle;
    while (rx_bytes.size() <= idx) begin
      if (cycle - start > timeout) begin
        fail($sformatf("%0d バイト目（期待 %h）が %0d サイクル待っても来ない", idx, want, timeout));
        return;
      end
      @(posedge clk);
    end
    if (rx_bytes[idx] !== want) fail($sformatf("%0d バイト目 期待 %h 実際 %h", idx, want, rx_bytes[idx]));
  endtask

  // ---------------- boot ----------------

  logic [31:0] prog[N_PROG];
  logic [31:0] data[N_DATA];

  task automatic run_boot();
    int start;
    logic [127:0] line;
    logic [31:0] want, got;

    // バイトの並びが分かるように全バイト違う値にする
    for (int i = 0; i < N_PROG; i++) prog[i] = {8'(4 * i + 3), 8'(4 * i + 2), 8'(4 * i + 1), 8'(4 * i)} ^ 32'ha5000000;
    // データは load の結果をアドレスの元に使えるよう小さい値にする（下の 2 バイトは全部違う）
    for (int i = 0; i < N_DATA; i++) data[i] = {18'h0, 6'(i), 8'(4 * i + 1)};

    repeat (20) @(negedge clk);
    resetn = 1'b1;
    rx_enable = 1'b1;

    // 1. 0x99
    expect_byte(0, 8'h99, 2000);

    // 2. プログラム
    uart_send_word(32'(N_PROG * 4));
    for (int i = 0; i < N_PROG; i++) uart_send_word(prog[i]);

    // 3. 0xaa
    expect_byte(1, 8'haa, 2000);

    // 4. データ
    for (int i = 0; i < N_DATA; i++) uart_send_word(data[i]);

    start = cycle;
    while (!dut.boot_done) begin
      if (cycle - start > 2000) begin
        fail("データを送り終えても boot_done が立たない");
        break;
      end
      @(posedge clk);
    end
    $display("[%0d] boot_done", cycle);

    // IMEM：0 番地からプログラムが入っている
    for (int i = 0; i < N_PROG; i++) begin
      // IMEM は偶数・奇数の番地で 2 つのバンクに分かれている（FETCH_W = 2）
      if (i % 2 == 0) got = dut.u_mem_top.imem_inst.gen_interleaved.gen_bank[0].ram[i/2];
      else got = dut.u_mem_top.imem_inst.gen_interleaved.gen_bank[1].ram[i/2];
      if (got !== prog[i]) fail($sformatf("IMEM[%0d] 期待 %h 実際 %h", i, prog[i], got));
    end

    // DRAM：0 番地からデータが入っている（1 行 = 4 ワード、行の端数は 0 埋め）
    for (int i = 0; i < (N_DATA + 3) / 4 * 4; i++) begin
      line = dut.u_mem_top.gen_sim_dram.sim_dram[i/4];
      got = line[32*(i%4)+:32];
      want = (i < N_DATA) ? data[i] : 32'h0;
      if (got !== want) fail($sformatf("DRAM ワード %0d 期待 %h 実際 %h", i, want, got));
    end

    // load の期待値の元は boot 直後の DRAM
    for (int i = 0; i < MEM_WORDS; i++) begin
      line = dut.u_mem_top.gen_sim_dram.sim_dram[i/4];
      mem_init[i] = line[32*(i%4)+:32];
    end

    // コアのリセットが解ける
    repeat (2) @(posedge clk);
    if (dut.core_rst_ff !== 1'b0) fail("boot_done の後もコアがリセットのまま");
  endtask

  // ---------------- 最後の照合 ----------------

  // 今のメモリの中身（D$ に valid なラインがあればそれ、無ければ DRAM）
  // D$ は 2-way × 2048 セット。meta_ram は {valid, dirty, tag}（アドレスは 25bit なので tag は 12bit、全部で 14bit）
  localparam int DC_META_W = 14;
  localparam int DC_TAG_BITS = 12;

  function automatic word_t real_mem(int a);
    int idx, ofs;
    logic [127:0] line;
    logic [DC_META_W-1:0] m0, m1;
    idx = (a >> 2) & 11'h7ff;
    ofs = a & 3;
    m0 = dut.u_mem_top.d_cache_inst.meta_ram_0[idx];
    m1 = dut.u_mem_top.d_cache_inst.meta_ram_1[idx];
    // アドレスは 1024 未満なので D$ のタグは 0
    if (m0[DC_META_W-1] && m0[DC_TAG_BITS-1:0] == '0)
      line = dut.u_mem_top.d_cache_inst.data_ram_0[idx];
    else if (m1[DC_META_W-1] && m1[DC_TAG_BITS-1:0] == '0)
      line = dut.u_mem_top.d_cache_inst.data_ram_1[idx];
    else line = dut.u_mem_top.gen_sim_dram.sim_dram[a >> 2];
    return line[32*ofs+:32];
  endfunction

  task automatic final_check();
    int start, n;
    for (int a = 0; a < MEM_WORDS; a++)
      if (real_mem(a) !== arch_get(addr_t'(a)))
        fail($sformatf("最後のメモリ[%h]=%h、commit 順に書いた値 %h", a, real_mem(a), arch_get(addr_t'(a))));
    if (tx_exp.size() != 0) fail($sformatf("commit した TX の store のうち %0d 個が D$ に出ていない", tx_exp.size()));

    // UART から出終わるのを待つ（1 バイト 10 bit）
    start = cycle;
    while (rx_bytes.size() < 2 + uart_exp.size() && cycle - start < (uart_exp.size() + 8) * 10 * CLK_PER_BIT + 1000)
      @(posedge clk);
    repeat (20 * CLK_PER_BIT) @(posedge clk);
    n = rx_bytes.size() - 2;
    if (n != uart_exp.size()) fail($sformatf("UART から出たバイトは %0d 個、TX の store からは %0d 個", n, uart_exp.size()));
    for (int i = 0; i < n && i < uart_exp.size(); i++) begin
      if (rx_bytes[i+2] !== uart_exp[i]) begin
        fail($sformatf("UART の %0d バイト目（boot の後）%h、期待 %h", i, rx_bytes[i+2], uart_exp[i]));
        break;
      end
    end
  endtask

  // ---------------- 本体 ----------------

  initial begin
    if (!$value$plusargs("cycles=%d", cycles)) cycles = 100000;
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$value$plusargs("trace=%d", trace_to)) trace_to = 0;
    void'($urandom(seed));
    $display("core_top_backend_only: seed=%0d cycles=%0d", seed, cycles);

    flush = 1'b0;
    in_valid_int = '0;
    in_valid_mem = '0;
    in_valid_fpu = '0;
    in_uop_int = '0;
    in_uop_mem = '0;
    in_uop_fpu = '0;
    cyc = 0;
    errors = 0;
    stuck = 1'b0;
    next_id = 0;
    mode = M_IDLE;
    rate = 100;
    flush_en = 1'b0;
    rec_ev = 1'b0;
    in_ld = '0;
    in_st = '0;
    in_br_valid = '0;
    in_br_tag = '0;
    in_commit_ld = '0;
    in_commit_st = '0;
    flush_pending = 1'b0;
    tx_exp.delete();
    uart_exp.delete();
    commit_rate = 100;
    for (int t = 0; t < 2; t++) begin
      for (int i = 0; i < NPREG; i++) begin
        pst[t][i] = P_FREE;
        pval[t][i] = '0;
        preaders[t][i] = 0;
        pwriter[t][i] = -1;
        pfree_at[t][i] = 0;
      end
      for (int i = 0; i < 8; i++) recent[t][i] = -1;
      recent_pos[t] = 0;
    end
    for (int i = 0; i < ROB_SIZE; i++) begin
      rob_owner[i] = -1;
      rob_free_at[i] = 0;
    end
    for (int i = 0; i < MAX_BR; i++) begin
      tag_owner[i] = -1;
      tag_free_at[i] = 0;
    end
    for (int i = 0; i < LDQ_SIZE; i++) ldq_owner[i] = -1;
    for (int i = 0; i < STQ_SIZE; i++) begin
      stq_owner[i] = -1;
      cst_valid[i] = 1'b0;
    end
    for (int k = 0; k < NK; k++) begin
      n_disp[k] = 0;
      n_done[k] = 0;
    end
    n_killed = 0;
    n_br = 0;
    n_mis = 0;
    n_two_mis = 0;
    n_flush = 0;
    n_same_cycle = 0;
    n_dual = '{0, 0, 0};
    n_dual_lsu = 0;
    n_dir = 0;
    n_commit = 0;
    n_viol_flush = 0;
    n_bad_killed = 0;
    n_tx = 0;
    n_tx_out = 0;
    n_wb_killed = 0;
    n_dc_ld = 0;
    n_dc_st = 0;
    n_dc_drop = 0;
    n_dc_miss = 0;
    n_dc_far = 0;
    n_dc_kill = 0;
    n_dc_late = 0;
    n_dc_lat_max = 0;
    n_ld_fwd_like = 0;

    $display("boot");
    run_boot();
    if (errors != 0) begin
      $display("FAIL: boot で %0d 個", errors);
      $finish;
    end

    run_directed();

    // ランダム。dispatch の頻度を 1000 サイクルごとに変える
    $display("ランダムテスト");
    mode = M_RANDOM;
    flush_en = 1'b1;
    for (int i = 0; i < int'(cycles) && !stuck; i++) begin
      if (i % 1000 == 0) begin
        case (rnd(3))
          0: rate = 100;
          1: rate = 70;
          default: rate = 30;
        endcase
        commit_rate = rnd(3) == 0 ? 40 : 100;
      end
      tick();
    end
    flush_en = 1'b0;
    commit_rate = 100;
    drain("ランダムテストの後");

    final_check();

    $display("定型テストの間隔 %0d 個", n_dir);
    for (int k = 0; k < NK; k++)
      $display("  %s dispatch %0d / 終わった %0d", kind_name(k), n_disp[k], n_done[k]);
    $display("  分岐の resolve %0d、mispredict %0d（同じサイクルに 2 本 %0d）、flush %0d、消えた命令 %0d", n_br, n_mis,
             n_two_mis, n_flush, n_killed);
    $display("  同じサイクルに dispatch した命令の rd を読んだ %0d", n_same_cycle);
    $display("  同じサイクルに同じ IQ に 2 つ入れた INT %0d / MEM %0d / FPU %0d、LSU に 2 つ入れた %0d",
             n_dual[Q_INT], n_dual[Q_MEM], n_dual[Q_FPU], n_dual_lsu);
    $display("  commit %0d、順序違反の flush %0d、値が違ったが commit せずに消えた命令 %0d、TX の store %0d（D$ が accept %0d、UART に出たバイト %0d）",
             n_commit, n_viol_flush, n_bad_killed, n_tx, n_tx_out, rx_bytes.size() - 2);
    $display("  load の WB のうち forward %0d、消えたサイクルに WB に出た load %0d", n_ld_fwd_like, n_wb_killed);
    $display("  D$：load の accept %0d（kill されるので accept しなかった %0d、後から kill %0d、範囲外 %0d）", n_dc_ld,
             n_dc_drop, n_dc_kill, n_dc_far);
    $display("  D$：store の accept %0d、DRAM からの読み出し %0d", n_dc_st, n_dc_miss);
    $display("  D$：返事が 3 サイクル以上後 %0d、最長 %0d サイクル、最後に返事を待っていた要求 %0d", n_dc_late, n_dc_lat_max,
             o_tag.size());
    if (errors == 0) $display("PASS");
    else $display("FAIL: %0d 個", errors);
    $finish;
  end

endmodule

`undef BE

`default_nettype wire
