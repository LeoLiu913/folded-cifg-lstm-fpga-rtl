// Exact unsigned restoring divider.  Used only for the variable LayerNorm
// reciprocal; divide-by-20 uses the separately pipelined exact constant unit.
`ifndef A2F_SEQ_UDIV_SV
`define A2F_SEQ_UDIV_SV
module a2f_seq_udiv #(
    parameter integer WIDTH = 24
) (
    input  logic             clk,
    input  logic             rst_n,
    input  logic             start,
    input  logic [WIDTH-1:0] numerator,
    input  logic [WIDTH-1:0] denominator,
    output logic             busy,
    output logic             done,
    output logic [WIDTH-1:0] quotient
);
  logic [WIDTH-1:0] numerator_reg, denominator_reg, quotient_reg;
  logic [WIDTH:0] remainder, shifted_remainder;
  logic [5:0] bit_index;
  logic running;
  assign busy = running;
  assign quotient = quotient_reg;
  always_comb shifted_remainder = (remainder << 1)
                                      | numerator_reg[bit_index-1'b1];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      numerator_reg <= '0; denominator_reg <= '0; quotient_reg <= '0;
      remainder <= '0; bit_index <= '0; running <= 1'b0; done <= 1'b0;
    end else begin
      done <= 1'b0;
      if (start) begin
        numerator_reg <= numerator;
        denominator_reg <= denominator;
        quotient_reg <= '0;
        remainder <= '0;
        bit_index <= WIDTH;
        running <= 1'b1;
      end else if (running) begin
        if (shifted_remainder >= {1'b0, denominator_reg}) begin
          remainder <= shifted_remainder - {1'b0, denominator_reg};
          quotient_reg[bit_index-1'b1] <= 1'b1;
        end else begin
          remainder <= shifted_remainder;
        end
        bit_index <= bit_index - 1'b1;
        if (bit_index == 1) begin
          running <= 1'b0;
          done <= 1'b1;
        end
      end
    end
  end
endmodule
`endif
