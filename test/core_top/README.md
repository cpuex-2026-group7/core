# `core_top` 全体テスト

`core_top`（`frontend_top` / `decoder` / `rename_top` / `rob` / `backend_top` / 本物 FPU RTL / `mem_top`）をフル統合して Verilator でエンドツーエンド検証するテストスイートです。

## 実行方法（WSL2 Ubuntu）

```sh
cd test/core_top
make                              # 全 14 ケースをビルド＆実行
make CASE=fib                     # 個別ケースのみ実行
make CASE=random SEED=42 RAND_TESTS=20 RAND_LEN=200
make CASE=fib TRACE=1             # コミットトレース出力（TRACE=2 で FE/DISP/EX/BR_UPD も表示）
make CASE=load_viol WAVE=1        # tb_core_top.vcd に波形を出力
make FPU_MODEL=1                  # 本物 FPU RTL の代わりに簡易モデルで実行
make lint                         # Verilator lint チェック
make clean                        # obj_dir と波形を削除
```

## テストケース一覧

| ケース名 | 検証内容 |
| --- | --- |
| `boot_alu` | UART ブート（端数 0 埋めデータ含む）、`nop` / `addi` / `add` / `sub` / `sra`（正負シフト）、`x0` 保護、RAW/WAW ハザード、`halt` |
| `mem_uart` | 初期 DRAM 読み込み、`lw` / `sw` / `flw` / `fsw`、STQ→LDQ フォワーディング、複数キャッシュライン、UART TX (`0xFFFF_FFFF`) シリアル出力 |
| `branch` | `beq` / `bne` / `blt` / `bge`（符号付き比較含む）、分岐予測学習と反転誤予測、誤予測パス上のレジスタ書込・ストア・UART 送信の squash |
| `jump` | `jal` / `jalr`、リンク PC (`pc+1`)、`x0` リンク捨て、ネスト呼出による RAS push/pop、間接ジャンプ (`jalr` non-ret) の BTB 学習とターゲット切替誤予測復帰 |
| `fpu` | `fli` / `flhi`（全 14 定数＋範囲外 0） / `fcsign`（全 4 モード） / `itof` / `ftoi`（四捨五入・正負） / `fadd` / `fsub` / `fmul` / `fdiv` / `fsqrt`、`f0=0.0` 保護、長短レイテンシ混在 OoO 完了 |
| `fbranch` | `fbeq` / `fbne` / `fblt` / `fbge`、`+0.0 == -0.0` 判定、FP ループと誤予測パス squash |
| `load_viol` | 長レイテンシ `fdiv` 連鎖による遅延ストアと後続同一アドレスロードで意図的にメモリ順序違反 (`excp`) を発生させ、フラッシュ・再実行復帰を検証 |
| `fib` | 再帰フィボナッチ（`test/fib.s` 相当、`fib(10) = 55`）＋ UART TX 出力 |
| `stress` | ROB / IQ / LDQ / STQ / Freelist / BRTAG を飽和させるバックプレッシャー＆ストール復帰 |
| `random` | シード駆動ランダム ISA プログラム（全命令混在・前後分岐・UART TX、既定 5 本） |

## 検証項目

1. UART プロトコル（`0x99` → プログラムサイズ・本体 → `0xaa` → 初期データ → `boot_done`）と IMEM / DRAM 初期値の照合
2. ROB コミットごとの Golden ISA v2.3 モデル（`isa_ref_pkg.sv`）との逐次比較（PC・書き込み有無・論理レジスタ番号・結果値）
3. `halt` 後の全アーキテクチャレジスタ（`x0`–`x31`, `f0`–`f31`）・D$+DRAM 合成メモリ（`0`–`1023`）・UART TX 出力バイト列の最終照合
4. `branch` / `jump` / `fbranch` / `fib` の分岐誤予測回数および `load_viol` の `excp` 発生回数の確認
