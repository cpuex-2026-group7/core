`timescale 1ns / 1ps
`default_nettype none

// free list (bitvector)

// 1'b1 represents free slot.

// assumes NUM_PREG_I = NUM_PREG_F
// if you want to let them be different,
// just disable entries by assigning zeros to freelist.
module freelist #(
    parameter int NUM_PREG = ooo_types::PREG_NUM_INT,
    parameter int DISPATCH_W = ooo_types::DISPATCH_W
) (
    input wire logic rst,
    input wire logic clk,

    input wire logic mispredict,
    input wire ooo_types::br_tag_t brtag,
    input wire logic excp,

    input wire ooo_types::brmask_t br_alive[DISPATCH_W],
    input wire logic snapshot[DISPATCH_W],
    input wire ooo_types::br_tag_t ss_brtag[DISPATCH_W],

    input wire logic alloc_en,
    input wire ooo_types::preg_type_t req_alloc[DISPATCH_W],
    output ooo_types::preg_t resp_alloc[DISPATCH_W],
    output logic [DISPATCH_W-1:0] resp_valid,

    input wire ooo_types::preg_t req_return[DISPATCH_W],
    input wire ooo_types::preg_t com_payout[DISPATCH_W],

    output logic ready
);

  localparam int IDX_W = (NUM_PREG > 1) ? $clog2(NUM_PREG) : 1;

  logic [NUM_PREG-1:1] alloc_list_I;
  logic [NUM_PREG-1:1] alloc_list_F;

  // bitvector. 1'b1 represents free slot
  logic [NUM_PREG-1:1] free_list_I;
  logic [NUM_PREG-1:1] free_list_F;

  logic [NUM_PREG-1:1] comm_free_list_I;
  logic [NUM_PREG-1:1] comm_free_list_F;

  logic found_I[DISPATCH_W];
  logic found_F[DISPATCH_W];
  logic [IDX_W-1:0] cand_I[DISPATCH_W];
  logic [IDX_W-1:0] cand_F[DISPATCH_W];

  logic ready_I;
  logic ready_F;
  logic do_alloc;

  logic [NUM_PREG-1:1] alloc_preg_I[DISPATCH_W];
  logic [NUM_PREG-1:1] alloc_preg_F[DISPATCH_W];
  logic [NUM_PREG-1:1] alloc_preg_I_en[DISPATCH_W];
  logic [NUM_PREG-1:1] alloc_preg_F_en[DISPATCH_W];
  logic [NUM_PREG-1:1] alloc_preg_I_all;
  logic [NUM_PREG-1:1] alloc_preg_F_all;
  logic snapshot_en[DISPATCH_W];

  logic [NUM_PREG-1:0] req_return_idx_onehot[DISPATCH_W];
  logic [NUM_PREG-1:1] req_return_idx_mask_I;
  logic [NUM_PREG-1:1] req_return_idx_mask_F;

  logic [NUM_PREG-1:0] com_payout_idx_onehot[DISPATCH_W];
  logic [NUM_PREG-1:1] com_payout_mask_I;
  logic [NUM_PREG-1:1] com_payout_mask_F;

  // find_empty_slot expects bitmap: 1=used, 0=empty.
  // Bit 0 is fixed to 1'b1 so preg 0 (zero register) is never allocated.
  find_empty_slot #(
      .SIZE(NUM_PREG),
      .FIND_NUM(DISPATCH_W)
  ) u_find_empty_I (
      .bitmap({~free_list_I, 1'b1}),
      .found (found_I),
      .slot  (cand_I)
  );

  find_empty_slot #(
      .SIZE(NUM_PREG),
      .FIND_NUM(DISPATCH_W)
  ) u_find_empty_F (
      .bitmap({~free_list_F, 1'b1}),
      .found (found_F),
      .slot  (cand_F)
  );

  assign ready_I = found_I[DISPATCH_W-1];
  assign ready_F = found_F[DISPATCH_W-1];
  assign ready = ready_I && ready_F;
  assign do_alloc = alloc_en && ready && !mispredict && !excp;

  always_comb begin : gate_alloc_and_snap
    alloc_preg_I_all = '0;
    alloc_preg_F_all = '0;
    for (int i = 0; i < DISPATCH_W; ++i) begin
      alloc_preg_I_en[i] = do_alloc ? alloc_preg_I[i] : '0;
      alloc_preg_F_en[i] = do_alloc ? alloc_preg_F[i] : '0;
      alloc_preg_I_all |= alloc_preg_I_en[i];
      alloc_preg_F_all |= alloc_preg_F_en[i];
      snapshot_en[i] = do_alloc && snapshot[i];
    end
  end

  alloclist #(
      .NUM_PREG(NUM_PREG),
      .DISPATCH_W(DISPATCH_W)
  ) u_alloc_list (
      .clk(clk),
      .rst(rst || excp),
      .br_alive(br_alive),
      .alloc_preg_I(alloc_preg_I_en),
      .alloc_preg_F(alloc_preg_F_en),
      .snapshot(snapshot_en),
      .ss_brtag(ss_brtag),
      .get_br(brtag),
      .out_alloclist_I(alloc_list_I),
      .out_alloclist_F(alloc_list_F)
  );

  always_comb begin : assign_alloc
    int idx_I;
    int idx_F;
    logic [NUM_PREG-1:0] alloc_mask_I;
    logic [NUM_PREG-1:0] alloc_mask_F;

    idx_I = 0;
    idx_F = 0;
    for (int i = 0; i < DISPATCH_W; ++i) begin
      alloc_mask_I = '0;
      alloc_mask_F = '0;
      resp_alloc[i].typ = req_alloc[i];
      resp_alloc[i].idx = '0;
      resp_valid[i] = 1'b0;
      unique case (req_alloc[i])
        ooo_types::PREG_TYPE_INT: begin
          if (ready && found_I[idx_I]) begin
            resp_alloc[i].idx = ooo_types::preg_idx_t'(cand_I[idx_I]);
            resp_valid[i] = 1'b1;
            alloc_mask_I[cand_I[idx_I]] = 1'b1;
          end
          idx_I++;
        end
        ooo_types::PREG_TYPE_FLOAT: begin
          if (ready && found_F[idx_F]) begin
            resp_alloc[i].idx = ooo_types::preg_idx_t'(cand_F[idx_F]);
            resp_valid[i] = 1'b1;
            alloc_mask_F[cand_F[idx_F]] = 1'b1;
          end
          idx_F++;
        end
        ooo_types::PREG_TYPE_NONE: begin
        end
        default: begin
`ifndef SYNTHESIS
          $warning("Unexpected case at freelist.sv/assign_alloc");
`endif
        end
      endcase
      alloc_preg_I[i] = alloc_mask_I[NUM_PREG-1:1];
      alloc_preg_F[i] = alloc_mask_F[NUM_PREG-1:1];
    end
  end

  // assumes PREG_COUNT_I = PREG_COUNT_F
  generate
    for (genvar i = 0; i < DISPATCH_W; ++i) begin : gen_one_hot_dec
      one_hot_dec #(
          .SIZE(NUM_PREG)
      ) u_one_hot_dec (
          .num(req_return[i].idx[IDX_W-1:0]),
          .onehot(req_return_idx_onehot[i])
      );
      one_hot_dec #(
          .SIZE(NUM_PREG)
      ) u_payout_one_hot_dec (
          .num(com_payout[i].idx[IDX_W-1:0]),
          .onehot(com_payout_idx_onehot[i])
      );
    end
  endgenerate

  always_comb begin : calc_ret_mask
    req_return_idx_mask_I = '0;
    req_return_idx_mask_F = '0;
    for (int i = 0; i < DISPATCH_W; ++i) begin
      unique case (req_return[i].typ)
        ooo_types::PREG_TYPE_INT: begin
          req_return_idx_mask_I |= req_return_idx_onehot[i][NUM_PREG-1:1];
        end
        ooo_types::PREG_TYPE_FLOAT: begin
          req_return_idx_mask_F |= req_return_idx_onehot[i][NUM_PREG-1:1];
        end
        ooo_types::PREG_TYPE_NONE: ;
        default: ;
      endcase
    end
  end

  always_comb begin : calc_payout_mask
    com_payout_mask_I = '0;
    com_payout_mask_F = '0;
    for (int i = 0; i < DISPATCH_W; ++i) begin
      unique case (com_payout[i].typ)
        ooo_types::PREG_TYPE_INT: begin
          com_payout_mask_I |= com_payout_idx_onehot[i][NUM_PREG-1:1];
        end
        ooo_types::PREG_TYPE_FLOAT: begin
          com_payout_mask_F |= com_payout_idx_onehot[i][NUM_PREG-1:1];
        end
        ooo_types::PREG_TYPE_NONE: ;
        default: ;
      endcase
    end
  end

  always_ff @(posedge clk) begin : update_freelist
    if (rst) begin
      free_list_I <= '1;
      free_list_F <= '1;
      comm_free_list_I <= '1;
      comm_free_list_F <= '1;
    end else if (excp) begin
      free_list_I <= comm_free_list_I;
      free_list_F <= comm_free_list_F;
    end else if (mispredict) begin
      free_list_I <= free_list_I | alloc_list_I | req_return_idx_mask_I;
      free_list_F <= free_list_F | alloc_list_F | req_return_idx_mask_F;
      comm_free_list_I <= (comm_free_list_I & ~com_payout_mask_I) | req_return_idx_mask_I;
      comm_free_list_F <= (comm_free_list_F & ~com_payout_mask_F) | req_return_idx_mask_F;
    end else begin
      free_list_I <= (free_list_I & ~alloc_preg_I_all) | req_return_idx_mask_I;
      free_list_F <= (free_list_F & ~alloc_preg_F_all) | req_return_idx_mask_F;
      comm_free_list_I <= (comm_free_list_I & ~com_payout_mask_I) | req_return_idx_mask_I;
      comm_free_list_F <= (comm_free_list_F & ~com_payout_mask_F) | req_return_idx_mask_F;
    end
  end

endmodule

`default_nettype wire
