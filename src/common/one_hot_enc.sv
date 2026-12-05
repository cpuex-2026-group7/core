`timescale 1ns / 1ps
`default_nettype none

module one_hot_enc #(
    parameter int SIZE = 64
) (
    input wire logic [SIZE-1:0] onehot,
    output logic [((SIZE > 1) ? $clog2(SIZE) : 1)-1:0] num
);

  localparam int IDX_W = (SIZE > 1) ? $clog2(SIZE) : 1;

  always_comb begin
    num = '0;
    for (int i = 0; i < SIZE; i++) begin
      num |= {IDX_W{onehot[i]}} & IDX_W'(i);
    end
  end

endmodule

`default_nettype wire
