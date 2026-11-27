// a2f_argmax4_exact.sv  (A2 folded_v7 Track A)
// Exact balanced four-input argmax for signed s30 logits.  Each comparison is
// strict greater-than; equality selects the lower class index.  The resulting
// behavior is identical to the frozen serial 0,1,2,3 comparison order.
`ifndef A2F_ARGMAX4_EXACT_SV
`define A2F_ARGMAX4_EXACT_SV
module a2f_argmax4_exact (
    input  logic signed [29:0] logit [0:3],
    output logic        [1:0]  winner
);
  logic signed [29:0] pair01_value, pair23_value;
  logic        [1:0]  pair01_index, pair23_index;

  always_comb begin
    if (logit[1] > logit[0]) begin
      pair01_value = logit[1];
      pair01_index = 2'd1;
    end else begin
      pair01_value = logit[0];
      pair01_index = 2'd0;
    end

    if (logit[3] > logit[2]) begin
      pair23_value = logit[3];
      pair23_index = 2'd3;
    end else begin
      pair23_value = logit[2];
      pair23_index = 2'd2;
    end

    if (pair23_value > pair01_value)
      winner = pair23_index;
    else
      winner = pair01_index;
  end
endmodule
`endif
