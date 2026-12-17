# Frontend 仕様メモ（2段・multi-way 構成）

この文書は、`src/frontend/frontend_top.sv` をトップとする 2 段構成（F0 / F1）・multi-way（既定 `FETCH_W = 2`）フロントエンドの現行仕様と外部契約をまとめる。

## 1. 構成と責務

`frontend_top` は外部の 1 サイクル同期命令メモリ（`src/memory/i_mem.sv` 等）と接続し、毎サイクル最大 `FETCH_W` 命令をフェッチして `fetch_packet_t` 単位で Fetch Queue へ投入する。

| 構成要素 | ファイル | 役割 |
| --- | --- | --- |
| トップ | [`frontend_top.sv`](frontend_top.sv) | F0/F1 パイプライン制御、stall / flush / redirect、サブモジュール統合 |
| BTB | [`btb.sv`](btb.sv) | 非 `ret` の `JALR` ターゲット予測（F0 検索 → F1 出力レジスタ、`en` で保持） |
| GShare | [`gshare.sv`](gshare.sv) | 条件分岐の方向予測（2bit ヒステリシスカウンタ、F0 検索 → F1 出力レジスタ、`en` で保持） |
| GHR | [`ghr.sv`](ghr.sv) | 投機 GHR・コミット GHR・`br_tag` 単位のスナップショット保持と復帰 |
| RAS | [`ras.sv`](ras.sv) | `call` / `ret` 予測スタック・`br_tag` 単位のフルスタックスナップショットと復帰 |
| 分岐デコーダ | [`br_decoder.sv`](br_decoder.sv) | F1 の `FETCH_W` 命令に対する分岐種別・直接分岐先・`call`/`ret` 判定（整数分岐のみ、FP 分岐なし） |
| 分岐検査 | [`br_checker.sv`](br_checker.sv) | 最古の taken レーン選択、有効レーンマスク、`target_pc`・レーン別 `predict_pcs`・各種マスク生成 |
| 分岐タグ管理 | [`brtag_mng.sv`](brtag_mng.sv) | 条件分岐・`JALR` 向けの `br_tag` 割当、`brmask` 生成、解決・誤予測時の回収（`JAL` には割当しない） |
| Fetch Queue | [`fetchq.sv`](fetchq.sv) | `fetch_packet_t` の無効レーンを切り詰めて 1 命令単位（`fetchq_entry_t`）で保持し、先頭から最大 `DISPATCH_W` 命令を出力する FIFO。滞留・投入・出力エントリへ `resolve_mask` を反映 |
| FTQ | [`ftq.sv`](ftq.sv) | 分岐を含むパケットの `pc_head` と `gshare_idx` を commit まで保持（redirect 読出し・head 読出し・tail 復元） |
| 共通定義 | [`../defs/frontend_defs.sv`](../defs/frontend_defs.sv) | `frontend_pkg`（`FETCH_W`・BTB/GShare サイズおよび構造体型定義） |

## 2. アドレス・パラメータ管理

- 命令は `isa::instr_t`（32 bit）、PC はワードアドレッシングの `types::pc_t`（16 bit）。逐次加算は `+1`（パケット単位は `+FETCH_W`）。
- 構造体幅を決める定数は package を単一ソースとする：
  - `frontend_pkg`: `FETCH_W = 2`, `BTB_ENTRY_SIZE = 128`, `BTB_TAG_WIDTH = 9`, `GSHARE_ENTRY_SIZE = 128`
  - `ooo_types`: `MAX_BR = 8`, `FTQ_IDX_WIDTH = 5`, `DISPATCH_W = 2`
- モジュール側で変更可能なパラメータ（`frontend_top`）：
  - `RAS_SIZE = 8`, `GHR_ENTRY = 16`, `FETCHQ_IDX_WIDTH = 5`, `RESET_PC = '0`

## 3. 外部インターフェース

全状態は `clk` 立ち上がり更新、`rst` は active-high 同期リセット。

| 信号 | 方向・型 | 意味 |
| --- | --- | --- |
| `clk`, `rst` | 入力・1 bit | 単一クロック・同期リセット |
| `fetch_pcs[FETCH_W]` | 出力・`types::pc_t[]` | F0 の要求 PC 配列（リセット時は `RESET_PC + i`） |
| `fetch_en` | 出力・1 bit | `!frontend_stall`。外部命令メモリの `en` へ接続 |
| `instrs[FETCH_W]` | 入力・`isa::instr_t[]` | `fetch_pcs` に対して 1 サイクル同期読み出しで返る F1 命令配列 |
| `br_update` | 入力・`ooo_types::br_update_t` | EX からの分岐解決（`resolve_mask`, `kill_mask`, `mispredict`, `ftq_idx`, `tag`, `taken`, `target`） |
| `req_stall` | 入力・1 bit | 外部要因（I-cache ミス等）によるストール要求 |
| `fetchq_dout[DISPATCH_W]` / `fetchq_valid[DISPATCH_W-1:0]` / `fetchq_pop` | 出力 / 出力 / 入力 | Fetch Queue 読み出し I/F（1 命令単位 `fetchq_entry_t` × `DISPATCH_W`、`fetchq_valid` は下位連続マスク、`fetchq_pop=1` で表示中の全有効命令を一括消費）。`ber`/`excp` エッジで全破棄 |
| `ftq_pop` | 入力・1 bit | commit 時に最古の FTQ エントリを解放 |
| `ghr_push_comm` | 入力・`frontend_pkg::ghr_push_t` | commit 時の確定条件分岐履歴（`size`, `taken`） |
| `excp`, `excp_pc` | 入力・1 bit / `types::pc_t` | ROB 先頭の load violation による全フラッシュと復帰先 PC |
| `gshare_upd_taken[FETCH_W-1:0]` | 入力・`FETCH_W` bit | commit 時のレーン別確定 taken（`gshare_idx` は FTQ head から内部取得） |
| `gshare_upd_valid[FETCH_W-1:0]` | 入力・`FETCH_W` bit | commit 時のレーン別 GShare 更新 valid マスク |

## 4. パイプラインと制御優先順位

- **F0**: `fetch_pcs` を外部命令メモリ・`btb`・`gshare` へ供給し、次サイクルの F1 へラッチする。
- **F1**: `valid_F1 == 1` のとき `br_decoder` → `br_checker` で分岐判定・`predict_pcs`・`target_pc` を計算し、`fire_instr` 成立時に `fetchq`・`ftq`・`brtag_mng`・`ghr`・`ras` を更新する。
- **F1 taken 時の squash**: F1 で分岐成立（`branch_taken == 1`）すると、次サイクルの `fetch_pcs` を `target_pc` に切替え、`valid_F1 <= 1'b0` として投機中だった逐次 F0 命令を無効化する（分岐成立時 1 サイクルバブル、逐次フェッチ時 0 バブル）。
- **制御優先順位**: `rst > excp > ber > frontend_stall / F1`
  - `excp == 1`: `next_pc = excp_pc`、`frontend_stall` を解除、`valid_F1`・`fetchq`・`ftq`・`brtag_mng`・`ras`・`brtag_is_jalr_nonret` を一括フラッシュし、`ghr` は `ghr_commited` へ復帰（BTB 更新なし）。
  - `ber == 1`（`excp == 0`）: `next_pc = br_update.target`、`frontend_stall` を解除、`valid_F1 <= 0`、`fetchq` 全破棄、`ftq` tail を `br_update.ftq_idx + 1` へ復元、`ghr`/`ras` を `br_update.tag` のスナップショットから復元（条件分岐なら `br_update.taken` をシフト反映）、非 `ret` の `JALR` だった場合のみ BTB を更新。
  - `frontend_stall == 1`: `fetch_en = 0` とし、`fetch_pcs`・`pcs_F1`・`valid_F1`・`btb`・`gshare`・外部命令メモリを保持、`fire_instr = 0` により `fetchq` / `ftq` / `brtag_mng` 割当 / `ghr` / `ras` の状態更新を抑止する。

## 5. 予測器とタグ・FTQ の契約

- **BTB**: 非 `ret` の `JALR` のみを `ber` 時に学習（キーはパケット先頭 PC `ftq_resp_redirect.pc`）。条件分岐と `ret` では更新しない。
- **GShare / GHR**: 条件分岐（`BR_BRANCH`）のみ GHR へ記録・GShare 学習する。`gshare_idx` は FTQ に保存し、commit 時に `ftq_head_dout.bp_data.gshare_idx` から読み出して更新する。
- **RAS**: `call`（`JAL`/`JALR` で `rd == x1`）で `pcs_F1[i] + 1` を push、`ret`（`JALR` で `rd != x1 && rs1 == x1`）で pop。`br_tag` ごとにフルスタックスナップショットを保持して `ber` 時に復元する。
- **`br_tag` / `brmask`**: `BR_BRANCH` と `BR_JALR` のみ割当対象（`BR_JAL` は backend で解決しないため割当しない）。空きタグ不足は `brtag_ready = !(|(alive_branch_mask & ~brtag_resp_valid))` で複数分岐同時要求を含めて検出する。
- **Fetch Queue**: 有効レーンは lane 0 から連続する前提で、 1 命令単位（個別 `pc`・`ftq_idx` 付き `fetchq_entry_t`）でリングバッファへ格納し、先頭から最大 `DISPATCH_W` 命令を出力する（`free_slots >= FETCH_W` で `ready`、非バイパス）。滞留中・投入・出力エントリの `brmask` へ `br_update.resolve_mask` を適用する。`ber` / `excp` サイクルの旧出力を消費しないよう後段でも `!ber && !excp` を確認すること。
