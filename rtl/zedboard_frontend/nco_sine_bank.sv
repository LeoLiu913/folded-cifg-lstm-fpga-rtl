`timescale 1ns/1ps
// nco_sine_bank.sv
// One parity bank of the frozen NCO sine table, with two synchronous read
// ports so that sin[addr], sin[addr+1], cos[addr] and cos[addr+1] can all be
// fetched in one cycle from two banks.
//
//   even bank : mem[j] = sin[2j]
//   odd  bank : mem[j] = sin[2j+1]      j = 0..2047
//
// Contents come from the generated image; they are never hand-entered.
`include "nco_rom_path.svh"
`ifndef NCO_SINE_BANK_SV
`define NCO_SINE_BANK_SV

module nco_sine_bank #(
    parameter int BANK      = 0,      // 0 = even, 1 = odd
    parameter int DEPTH     = 2048,
    parameter int AMP_BITS  = 18
)(
    input  logic                        clk,
    input  logic                        en,
    input  logic [$clog2(DEPTH)-1:0]    addr_a,
    input  logic [$clog2(DEPTH)-1:0]    addr_b,
    output logic signed [AMP_BITS-1:0]  q_a,
    output logic signed [AMP_BITS-1:0]  q_b
);
  (* rom_style = "block" *) logic [AMP_BITS-1:0] mem [0:DEPTH-1];

  initial begin
    if (BANK == 0) $readmemh({`NCO_ROM_DIR, "/nco_sine_even_s18.mem"}, mem);
    else           $readmemh({`NCO_ROM_DIR, "/nco_sine_odd_s18.mem"},  mem);
  end

  always_ff @(posedge clk) begin
    if (en) begin
      q_a <= mem[addr_a];
      q_b <= mem[addr_b];
    end
  end
endmodule

`endif
