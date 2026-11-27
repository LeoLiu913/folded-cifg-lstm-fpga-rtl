// Single-port synchronous 72-bit model ROM.  The physical address and lane
// contract is exactly the frozen mvm_bank_bb image contract.
`ifndef A2F_ROM72_SV
`define A2F_ROM72_SV
module a2f_rom72 #(
    // Vivado 2019.2 synthesis does not accept a typed string parameter.
    parameter INIT_FILE = ""
) (
    input  logic        clk,
    input  logic [6:0]  addr,
    output logic [71:0] q
);
  (* ram_style = "block", rom_style = "block" *) logic [71:0] mem [0:67];
  initial $readmemh(INIT_FILE, mem);
  always_ff @(posedge clk) q <= mem[addr];
endmodule
`endif
