// a2f_div20_exact.sv  (A2 folded_v7 Track A)
// The folded_v2 exact constant divide and latency are unchanged.  Pipeline
// registers use synchronous reset so Vivado can legally absorb them into DSP
// pipeline registers; this changes no valid-cycle arithmetic result.
`ifndef A2F_DIV20_EXACT_SV
`define A2F_DIV20_EXACT_SV

module a2f_div20_exact (
    input  logic               clk,
    input  logic               rst_n,
    input  logic               start,
    input  logic               signed_mode,
    input  logic signed [16:0] signed_n,
    input  logic        [30:0] unsigned_n,
    output logic               busy,
    output logic               done,
    output logic signed [29:0] quotient
);
  import a2f_math_pkg::*;

  logic [31:0] a_reg;
  logic [29:0] u_reg;
  logic [57:0] product_reg;
  logic mode_a, mode_u, mode_p;
  logic v_a, v_u, v_p;
  logic signed [31:0] signed_extended;

  always_comb begin
    signed_extended = {{15{signed_n[16]}}, signed_n};
  end

  assign busy = v_a | v_u | v_p;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      a_reg <= '0; u_reg <= '0; product_reg <= '0;
      mode_a <= 1'b0; mode_u <= 1'b0; mode_p <= 1'b0;
      v_a <= 1'b0; v_u <= 1'b0; v_p <= 1'b0;
      quotient <= '0; done <= 1'b0;
    end else begin
      done <= 1'b0;

      v_a <= start;
      if (start) begin
        mode_a <= signed_mode;
        if (signed_mode)
          a_reg <= signed_extended + 32'sd65550;
        else
          a_reg <= {1'b0, unsigned_n} + 32'd10;
      end

      v_u <= v_a;
      if (v_a) begin
        u_reg <= a_reg[31:2];
        mode_u <= mode_a;
      end

      v_p <= v_u;
      if (v_u) begin
        product_reg <= u_reg * DIV5_MAGIC;
        mode_p <= mode_u;
      end

      if (v_p) begin
        if (mode_p)
          quotient <= $signed({2'b00, product_reg[57:30]}) - 30'sd3277;
        else
          quotient <= $signed({2'b00, product_reg[57:30]});
        done <= 1'b1;
      end
    end
  end
endmodule

`endif
