# Frontend 回帰テスト（2段・multi-way `frontend_top`）

WSL/Linux の Verilator と C++ ビルド環境で、リポジトリ直下から実行します。

```sh
make -C test/frontend lint
make -C test/frontend
```

ビルド先は `BUILD_DIR=/tmp/frontend-test` などで変更できます。
外部の 1 サイクル同期命令メモリ `i_mem` と `frontend_top` を接続し、テストごとに命令メモリを書き換えて動作を検証します。

確認する動作:

1. `RESET_PC=0` / 非ゼロ（`64`）からの開始と 0 バブル 2-way 逐次フェッチ
2. lane 0 / lane 1 の `JAL`、taken 時の次サイクル F0 squash（誤経路なし）、12 連続 `JAL` での `brtag` リークなし
3. RAS の `call`/`ret`（`PC+1` の push）、`ADDI`/`LW`（`JALR_OP5` の `id != 0`）非発火、`ber` 時の RAS 巻き戻し
4. 末尾レーン not-taken 条件分岐、FTQ head 経由の GShare レーン別学習、2 分岐同時パケットの GHR スナップショット復元
5. BTB の非 `ret` `JALR` 限定学習（`BEQ`/`ret` では汚染しない）とウォームヒット
6. `req_stall` 中の状態保持、`brtag` 残り 1 個での 2 分岐同時パケットのストールと再開
7. `fetchq` 滞留パケットへの `resolve_mask` 反映と、`kill_mask` による若い分岐タグ回収
8. `fetchq` 満杯時の `ber` 割込みと、`excp > ber` 優先順位・全体フラッシュ・`ghr_commited` 復帰
