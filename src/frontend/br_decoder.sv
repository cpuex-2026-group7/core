`timescale 1ns / 1ps
`default_nettype none

module br_decoder #(
    parameter int RA = isa::RA
) (
    input wire isa::instr_t instr[frontend_pkg::FETCH_W],
    input wire types::pc_t pcs[frontend_pkg::FETCH_W],
    output frontend_pkg::brdec_resp_t brdec_resp
);

  localparam int FETCH_W = frontend_pkg::FETCH_W;

  // ISA v3.0 分岐・ジャンプデコード (16bit pc_t に合わせて符号拡張)
  always_comb begin
    brdec_resp.branch_types = '0;
    brdec_resp.target_pcs   = '0;
    brdec_resp.call         = '0;
    brdec_resp.ret          = '0;
    for (int i = 0; i < FETCH_W; i++) begin
      types::word_t raw;
      types::pc_t   ofs;
      raw = types::word_t'(instr[i]);
      ofs = '0;

      if (raw[31:28] == isa::IBR_OP4) begin
        // beq1..bge1 (hc=0, 15bit signed) / beq2..bge2 (hc=1, 14bit signed)
        brdec_resp.branch_types[i] = frontend_pkg::BR_BRANCH;
        ofs = raw[25]
            ? types::pc_t'({{2{raw[24]}}, raw[24:17], raw[10], raw[4:0]})
            : types::pc_t'({raw[24], raw[24:16], raw[10], raw[4:0]});
        brdec_resp.target_pcs[i] = pcs[i] + ofs;
      end else if (raw[31:29] == isa::FBR_OP3) begin
        // fbeq1..fbge1 (hc=0, 14bit signed) / fbeq2..fbge2 (hc=1, 13bit signed)
        brdec_resp.branch_types[i] = frontend_pkg::BR_BRANCH;
        ofs = raw[26]
            ? types::pc_t'({{3{raw[25]}}, raw[25:19], raw[10], raw[4:0]})
            : types::pc_t'({{2{raw[25]}}, raw[25:19], raw[16], raw[10], raw[4:0]});
        brdec_resp.target_pcs[i] = pcs[i] + ofs;
      end else if (raw[31:26] == isa::JAL_OP6) begin
        // jal (16bit signed ofs = [25:10], rd = [4:0])
        brdec_resp.branch_types[i] = frontend_pkg::BR_JAL;
        brdec_resp.target_pcs[i]   = pcs[i] + types::pc_t'(raw[25:10]);
        brdec_resp.call[i]         = (instr[i].rd == types::reg_addr_t'(RA));
      end else if (raw[31:26] == isa::JALR_OP6) begin
        // jalr (rd = [4:0], rs1 = [9:5])
        brdec_resp.branch_types[i] = frontend_pkg::BR_JALR;
        brdec_resp.call[i]         = (instr[i].rd == types::reg_addr_t'(RA));
        brdec_resp.ret[i]          = (instr[i].rd != types::reg_addr_t'(RA)) &&
                                     (instr[i].rs1 == types::reg_addr_t'(RA));
        brdec_resp.target_pcs[i]   = pcs[i] + types::pc_t'(1);  // unknown or sequential
      end else begin
        brdec_resp.branch_types[i] = frontend_pkg::BR_NONE;
        brdec_resp.target_pcs[i]   = pcs[i] + types::pc_t'(1);  // sequential
      end
    end
  end
endmodule

`default_nettype wire
