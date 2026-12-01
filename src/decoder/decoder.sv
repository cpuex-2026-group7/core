`timescale 1ns / 1ps
`default_nettype none

// NOP, HALTのことを考えた実装はしていない。問題があれば直す。
module decoder #(
    parameter int DISPATCH_W = 2
) (
    input wire frontend_pkg::fetchq_entry_t fetchq_out[DISPATCH_W],
    output uop_types::dec_uop_t dec_uop[DISPATCH_W]
);

  // disp_uopの情報生成の責務

  // fetch packetの情報からdecoderが構成する情報
  // - pc
  // - predict_pc
  // - ftq_idx
  // - brmask
  // - br_tag

  // decoderが構成する情報
  // - imm_type
  // - imm
  // - is_store
  // - dest_eu
  // - dest_fu
  // - fu_op
  // - lat

  // 別の場所で構成される情報
  // - rd(on rename)
  // - rs1(on rename)
  // - rs2(on rename)
  // - rob_idx (on dispatch)
  // - ldq_idx (assigned in LSU and applied in dispatch)
  // - stq_idx (assigned in LSU and applied in dispatch)

  always_comb begin : fetch_packet_info
    for (int i = 0; i < DISPATCH_W; i++) begin
      dec_uop[i].pc = fetchq_out[i].pc;
      dec_uop[i].predict_pc = fetchq_out[i].predict_pc;
      dec_uop[i].ftq_idx = fetchq_out[i].ftq_idx;
      dec_uop[i].brmask = fetchq_out[i].brmask;
      dec_uop[i].br_tag = fetchq_out[i].brtag;
    end
  end

  always_comb begin : imm
    for (int i = 0; i < DISPATCH_W; i++) begin
      dec_uop[i].imm_type = isa::imm_t'(fetchq_out[i].instr[27:26]);
      unique case (dec_uop[i].imm_type)
        isa::IMM_A: dec_uop[i].imm = fetchq_out[i].instr[19:0];
        isa::IMM_B: dec_uop[i].imm = fetchq_out[i].instr[19:0];
        isa::IMM_C: dec_uop[i].imm = {5'd0, fetchq_out[i].instr[14:0]};
        isa::IMM_D: dec_uop[i].imm = {5'd0, fetchq_out[i].instr[24:20], fetchq_out[i].instr[9:0]};
      endcase
    end
  end

  always_comb begin : is_store
    for (int i = 0; i < DISPATCH_W; i++) begin
      dec_uop[i].is_store = (fetchq_out[i].instr[31:29] == 3'b011);
    end
  end

  // golf time!
  always_comb begin : lat_dest_eu
    for (int i = 0; i < DISPATCH_W; i++) begin
      logic is_mem, is_vlong, is_long, id_is_10, tmp;
      is_mem =
            (fetchq_out[i].instr[31:25] == 7'b0011010) ||
            (fetchq_out[i].instr[31:25] == 7'b0101000) ||
            (fetchq_out[i].instr[31:27] == 5'b01111);

      is_vlong =
            (fetchq_out[i].instr[31:25] == 7'b1101010) ||
            (fetchq_out[i].instr[31:25] == 7'b1101111);

      is_long =
            (fetchq_out[i].instr[31:27] == 5'b10110)   ||
            (fetchq_out[i].instr[31:25] == 7'b1101000) ||
            (fetchq_out[i].instr[31:26] == 6'b110110)  ||
            (fetchq_out[i].instr[31:25] == 7'b1101110);

      dec_uop[i].dest_eu = {is_vlong, fetchq_out[i].instr[31] & ~is_vlong, is_mem | is_long};
    end
  end

  // golf time! 2
  always_comb begin : dest_fu
    for (int i = 0; i < DISPATCH_W; i++) begin
      dec_uop[i].dest_fu = {
        fetchq_out[i].instr[31] & (fetchq_out[i].instr[30:26] == 5'b10110),
        fetchq_out[i].instr[31] & (fetchq_out[i].instr[30:29] == 2'b01
                        || fetchq_out[i].instr[30:25] == 6'b101000
                        || fetchq_out[i].instr[30:25] == 6'b101111)
      };
    end
  end

endmodule

`default_nettype wire
