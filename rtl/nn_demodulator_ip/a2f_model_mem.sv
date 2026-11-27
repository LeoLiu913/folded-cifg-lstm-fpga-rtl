// Small non-MVM model parameters for folded_v2.  The ten MVM banks and both
// activation pair tables are instantiated directly as synchronous block ROMs
// in their consumers, avoiding the duplicated unpacked arrays from folded_v1.
`include "a2f_paths.svh"
`ifndef A2F_MODEL_MEM_SV
`define A2F_MODEL_MEM_SV
module a2f_model_mem (
    output logic signed [15:0] b       [0:59],
    output logic signed [15:0] ln_gamma[0:19],
    output logic signed [15:0] ln_beta [0:19],
    output logic signed [11:0] fcW      [0:3][0:19],
    output logic signed [31:0] fcb      [0:3],
    output logic signed [11:0] h0       [0:19],
    output logic signed [15:0] c0       [0:19]
);
  logic [63:0]  bias_words [0:19];
  logic [31:0]  ln_words   [0:19];
  logic [63:0]  fcw_words  [0:19];
  logic [127:0] fcb_words  [0:0];
  logic [31:0]  state_words[0:19];

  initial begin
    $readmemh({`A2M,"/bias_igo.mem"}, bias_words);
    $readmemh({`A2M,"/layernorm_gamma_beta.mem"}, ln_words);
    $readmemh({`A2M,"/fc_weights.mem"}, fcw_words);
    $readmemh({`A2M,"/fc_bias.mem"}, fcb_words);
    $readmemh({`A2M,"/state_init.mem"}, state_words);
  end

  // Static unpacking is expressed as continuous wiring.  This avoids the
  // Vivado 2019.2 false-undriven treatment of unpacked output arrays written
  // from an initial loop while retaining the identical physical word ABI.
  generate
    for (genvar k = 0; k < 20; k++) begin : g_param_unpack
      assign b[k]        = $signed(bias_words[k][15:0]);
      assign b[20+k]     = $signed(bias_words[k][31:16]);
      assign b[40+k]     = $signed(bias_words[k][47:32]);
      assign ln_gamma[k] = $signed(ln_words[k][15:0]);
      assign ln_beta[k]  = $signed(ln_words[k][31:16]);
      assign h0[k]       = $signed(state_words[k][11:0]);
      assign c0[k]       = $signed(state_words[k][31:16]);
      for (genvar cls = 0; cls < 4; cls++) begin : g_fcw_unpack
        assign fcW[cls][k] = $signed(fcw_words[k][12*cls +: 12]);
      end
    end
    for (genvar cls = 0; cls < 4; cls++) begin : g_fcb_unpack
      assign fcb[cls] = $signed(fcb_words[0][32*cls +: 32]);
    end
  endgenerate
endmodule
`endif
