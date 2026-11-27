// Two physical 1024x24 activation-pair ROMs.  Each exposes two synchronous
// read ports so one sigmoid serves i/o and one tanh serves g/tanh(c).  Pair
// word layout remains {LUT[p+1], LUT[p]} from the frozen model image.
`include "a2f_paths.svh"
`ifndef A2F_ACTIVATION_ROM_SV
`define A2F_ACTIVATION_ROM_SV
module a2f_activation_rom (
    input  logic        clk,
    input  logic [9:0]  sig_addr_a,
    input  logic [9:0]  sig_addr_b,
    input  logic [9:0]  tanh_addr_a,
    input  logic [9:0]  tanh_addr_b,
    output logic [23:0] sig_pair_a,
    output logic [23:0] sig_pair_b,
    output logic [23:0] tanh_pair_a,
    output logic [23:0] tanh_pair_b
);
  (* ram_style = "block", rom_style = "block" *) logic [23:0] sig_mem [0:1023];
  (* ram_style = "block", rom_style = "block" *) logic [23:0] tanh_mem [0:1023];

  initial begin
    $readmemh({`A2M, "/sigmoid_pairs.mem"}, sig_mem);
    $readmemh({`A2M, "/tanh_pairs.mem"}, tanh_mem);
  end

  always_ff @(posedge clk) begin
    sig_pair_a  <= sig_mem[sig_addr_a];
    sig_pair_b  <= sig_mem[sig_addr_b];
    tanh_pair_a <= tanh_mem[tanh_addr_a];
    tanh_pair_b <= tanh_mem[tanh_addr_b];
  end
endmodule
`endif
