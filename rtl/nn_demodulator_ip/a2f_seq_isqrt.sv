// Exact sequential floor square-root for the frozen nonnegative LayerNorm
// domain.  Widths are 32-bit internally; the contract result is u20.
`ifndef A2F_SEQ_ISQRT_SV
`define A2F_SEQ_ISQRT_SV
module a2f_seq_isqrt (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,
    input  logic [30:0] value,
    output logic        busy,
    output logic        done,
    output logic [19:0] root
);
  logic [31:0] remainder, bit_value, result;
  logic [31:0] trial;
  logic [4:0] iteration;
  logic running;
  assign busy = running;
  assign root = result[19:0];

  always_comb trial = result + bit_value;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      remainder <= '0; bit_value <= '0; result <= '0;
      iteration <= '0; running <= 1'b0; done <= 1'b0;
    end else begin
      done <= 1'b0;
      if (start) begin
        remainder <= {1'b0, value};
        bit_value <= 32'h40000000;
        result <= '0;
        iteration <= 5'd16;
        running <= 1'b1;
      end else if (running) begin
        if (remainder >= trial) begin
          remainder <= remainder - trial;
          result <= (result >> 1) + bit_value;
        end else begin
          result <= result >> 1;
        end
        bit_value <= bit_value >> 2;
        iteration <= iteration - 5'd1;
        if (iteration == 5'd1) begin
          running <= 1'b0;
          done <= 1'b1;
        end
      end
    end
  end
endmodule
`endif
