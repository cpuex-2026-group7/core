`timescale 1ns / 1ps
`default_nettype none

module test_btb;
  import types::*;

  localparam int NENTRY = frontend_pkg::BTB_ENTRY_SIZE;

  // PC_A と PC_B は同じ index (1)、異なる tag。PC_C は別の index (2)。
  localparam pc_t PC_A = 16'h0081;
  localparam pc_t PC_B = 16'h0101;
  localparam pc_t PC_C = 16'h0082;

  logic clk = 0;
  logic rst = 0;
  logic en = 1;
  pc_t pc = '0;
  frontend_pkg::btb_resp_t resp;
  logic update_en = 0;
  frontend_pkg::btb_update_t btb_update = '0;
  int checks = 0;

  btb dut (
      .clk(clk),
      .rst(rst),
      .en(en),
      .pc(pc),
      .resp(resp),
      .update_en(update_en),
      .btb_update(btb_update)
  );

  always #5 clk = ~clk;

  task automatic apply_cycle(
      input logic reset_value,
      input logic enable_value,
      input pc_t addr,
      input pc_t target,
      input logic validness = 1'b1
  );
    @(negedge clk);
    rst = reset_value;
    update_en = enable_value;
    btb_update = '{pc: addr, valid: validness, target: target};
    @(posedge clk);
    #1;
    @(negedge clk);
    rst = 0;
    update_en = 0;
    btb_update = '0;
  endtask

  task automatic check_response(
      input string label_text,
      input logic expected_hit,
      input pc_t expected_target
  );
    if (resp.hit !== expected_hit)
      $fatal(1, "%s: hit expected=%b actual=%b", label_text, expected_hit, resp.hit);
    if (expected_hit && resp.content.target !== expected_target)
      $fatal(1, "%s: target expected=%h actual=%h", label_text, expected_target, resp.content.target);
    if (!expected_hit && resp !== '0)
      $fatal(1, "%s: miss response should be zero, got=%h", label_text, resp);
    checks++;
  endtask

  task automatic check_lookup(
      input string label_text,
      input pc_t addr,
      input logic expected_hit,
      input pc_t expected_target
  );
    @(negedge clk);
    pc = addr;
    @(posedge clk);
    #1;
    check_response(label_text, expected_hit, expected_target);
  endtask

  initial begin
    $dumpfile("btb.vcd");
    $dumpvars(0, test_btb);

    // 1. リセット後は全 index でミスする。
    apply_cycle(1, 0, '0, '0);
    for (int i = 0; i < NENTRY; i++) check_lookup("initial reset", pc_t'(i), 1'b0, '0);

    // 2. update_en=0 は登録されない。
    apply_cycle(0, 0, PC_A, 16'h0200);
    check_lookup("disabled update", PC_A, 1'b0, '0);

    // 3. 登録・ヒット・別 index ミス・タグ不一致ミス。
    apply_cycle(0, 1, PC_A, 16'h0200);
    check_lookup("insert", PC_A, 1'b1, 16'h0200);
    check_lookup("unused index", PC_C, 1'b0, '0);
    check_lookup("tag mismatch", PC_B, 1'b0, '0);

    // 4. 別 index 登録で既存エントリは壊れない。
    apply_cycle(0, 1, PC_C, 16'h0500);
    check_lookup("independent index", PC_C, 1'b1, 16'h0500);
    check_lookup("preserved entry", PC_A, 1'b1, 16'h0200);

    // 5. 同一 PC 上書き・無効更新の保持。
    apply_cycle(0, 1, PC_A, 16'h0300);
    check_lookup("overwrite target", PC_A, 1'b1, 16'h0300);
    apply_cycle(0, 0, PC_A, 16'hdead);
    check_lookup("disabled overwrite", PC_A, 1'b1, 16'h0300);

    // 6. 同一 index 別タグによる置換。
    apply_cycle(0, 1, PC_B, 16'h0400);
    check_lookup("replacement", PC_B, 1'b1, 16'h0400);
    check_lookup("evicted entry", PC_A, 1'b0, '0);
    check_lookup("unrelated entry", PC_C, 1'b1, 16'h0500);

    // 7. 全 index 登録・読出し（target=0 含む）。
    for (int i = 0; i < NENTRY; i++) apply_cycle(0, 1, pc_t'(i), pc_t'(i * 4));
    for (int i = 0; i < NENTRY; i++) check_lookup("all entries", pc_t'(i), 1'b1, pc_t'(i * 4));

    // 8. rst と update_en 同時ならリセット優先。
    apply_cycle(1, 1, PC_A, 16'h0600);
    check_response("reset clears resp", 1'b0, '0);
    for (int i = 0; i < NENTRY; i++) check_lookup("reset populated table", pc_t'(i), 1'b0, '0);

    // 9. 再リセット後の再登録と 1 サイクル連続ストリーム読出し。
    apply_cycle(0, 1, PC_A, 16'h0700);
    apply_cycle(0, 1, PC_C, 16'h0500);
    check_lookup("stream A", PC_A, 1'b1, 16'h0700);
    check_lookup("stream C", PC_C, 1'b1, 16'h0500);
    check_lookup("stream B miss", PC_B, 1'b0, '0);
    check_lookup("stream A again", PC_A, 1'b1, 16'h0700);

    // 10. エッジ間で入力 PC が変化しても登録済み resp は変わらない。
    @(negedge clk);
    pc = PC_B;
    #1;
    check_response("resp holds between edges", 1'b1, 16'h0700);
    pc = PC_C;
    #1;
    check_response("resp unaffected by combinational pc", 1'b1, 16'h0700);
    @(posedge clk);
    #1;
    check_response("next edge latches C", 1'b1, 16'h0500);

    // 11. 同一エントリへの同時読出し・更新は更新前の値を返す。
    @(negedge clk);
    pc = PC_A;
    update_en = 1;
    btb_update = '{pc: PC_A, valid: 1'b1, target: 16'h0800};
    @(posedge clk);
    #1;
    check_response("simultaneous read sees pre-update", 1'b1, 16'h0700);
    @(negedge clk);
    update_en = 0;
    btb_update = '0;
    @(posedge clk);
    #1;
    check_response("next cycle sees post-update", 1'b1, 16'h0800);

    // 12. valid=0 の更新による無効化。
    apply_cycle(0, 1, PC_A, 16'h0900, 1'b0);
    check_lookup("invalidate", PC_A, 1'b0, '0);

    // 13. en=0 の間は resp を保持し、en=1 で新 PC へ進む。
    apply_cycle(0, 1, PC_C, 16'h0a00);
    check_lookup("prime before stall", PC_C, 1'b1, 16'h0a00);
    @(negedge clk);
    en = 0;
    pc = PC_B;
    repeat (3) begin
      @(posedge clk);
      #1;
      check_response("stall holds resp", 1'b1, 16'h0a00);
    end
    @(negedge clk);
    en = 1;
    @(posedge clk);
    #1;
    check_response("resume latches new PC", 1'b0, '0);

    $display("PASS: BTB (%0d checks)", checks);
    $finish;
  end

  initial begin
    #30000;
    $fatal(1, "Timeout");
  end
endmodule

`default_nettype wire
