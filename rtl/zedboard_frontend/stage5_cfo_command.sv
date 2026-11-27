// stage5_cfo_command
//
// Low-rate PS -> PL transport for the accepted CFO command.
//
// THE ARCHITECTURAL COMMAND (ADR-003 sections 6/7) is:
//
//     accepted increment[35:0]  +  valid/update
//
// THE PHYSICAL TRANSPORT IS NOT AN ABI.  ADR-003 section 8 calls the PS/PL partition a
// recommendation, not a permanent interface, and section 19 leaves it open.  This block
// implements the simplest deterministic transport that can deliver a signed 36-bit value
// ATOMICALLY across two 32-bit control registers; the register layout below is
// Stage-5 replay scaffolding and is deliberately NOT frozen as a platform ABI.
//
// WHY ATOMICITY MATTERS HERE.  A 36-bit command cannot cross a 32-bit register boundary in
// one write.  If the NCO sampled the pair while the PS was halfway through updating it,
// the accumulator would be loaded with a SPLICE of the old and new increments - a
// perfectly plausible-looking frequency that matches neither command and that no counter
// would flag.  The shadow-then-pulse protocol below makes that unrepresentable: the NCO
// only ever sees a value that was fully assembled before `apply` was raised.
//
//     write ctrl_lo[31:0]   -> shadow low  32 bits   (no effect on the NCO)
//     write ctrl_hi[3:0]    -> shadow high 4 bits    (no effect on the NCO)
//     write apply = 1       -> ONE cmd_valid pulse carrying the assembled 36-bit word
//
// `apply` is edge-detected, so a level held high by a GPIO cannot re-issue the command
// every cycle.  The NCO itself decides what a command means (ADR-003 section 6: the
// increment changes, the phase stays continuous); this block only delivers it.
//
// VALIDITY GATING IS NOT IMPLEMENTED HERE.  ADR-003 section 7 keeps estimate-validity
// policy external, and Stage 5 has no estimator: the host supplies an already-accepted,
// source-defined command.  No quality threshold is implemented or implied.
`ifndef STAGE5_CFO_COMMAND_SV
`define STAGE5_CFO_COMMAND_SV
`default_nettype none

module stage5_cfo_command #(
    parameter int P_BITS = 36
) (
    input  wire                        aclk,
    input  wire                        aresetn,

    // ---- low-rate control (AXI-GPIO driven; NOT an ABI) ----------------------
    input  wire [31:0]                 ctrl_lo,      // increment[31:0]
    input  wire [31:0]                 ctrl_hi,      // increment[35:32] in [3:0]
    input  wire                        ctrl_apply,   // rising edge issues the command

    // ---- accepted-command interface to cfo_corrector_nco ---------------------
    output wire signed [P_BITS-1:0]    cmd_increment,
    output wire                        cmd_valid,

    // ---- observability -------------------------------------------------------
    input  wire signed [P_BITS-1:0]    active_increment_i,   // from the NCO
    output wire [31:0]                 status_commands,
    output wire [31:0]                 status_active_lo,
    output wire [31:0]                 status_active_hi,
    output wire [31:0]                 status_issued_lo,
    output wire [31:0]                 status_issued_hi,
    output wire                        status_pending_valid,
    output wire                        status_range_error
);
  logic                     apply_q;
  logic                     issue;
  logic signed [P_BITS-1:0] issued;
  logic [31:0]              c_cmd;
  logic                     sticky_range;

  wire apply_edge = ctrl_apply & ~apply_q;
  // the assembled word must occupy exactly P_BITS; anything in ctrl_hi[31:4] means the
  // host wrote a value this transport cannot represent, which is a host bug, not a CFO
  wire hi_bad = |ctrl_hi[31:(P_BITS-32)];

  wire signed [P_BITS-1:0] assembled = {ctrl_hi[(P_BITS-32)-1:0], ctrl_lo};

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      apply_q <= 1'b0; issue <= 1'b0; issued <= '0; c_cmd <= '0; sticky_range <= 1'b0;
    end else begin
      apply_q <= ctrl_apply;
      issue   <= 1'b0;
      if (apply_edge) begin
        if (hi_bad) begin
          sticky_range <= 1'b1;          // flagged and NOT issued
        end else begin
          issued <= assembled;           // atomic: both halves already stable
          issue  <= 1'b1;
          c_cmd  <= c_cmd + 32'd1;
        end
      end
    end
  end

  // sign-extend the top (P_BITS-32) bits into a 32-bit status word so the host can
  // reassemble the exact signed increment from the two readbacks
  localparam int HI_W = P_BITS - 32;

  assign cmd_increment        = issued;
  assign cmd_valid            = issue;
  assign status_commands      = c_cmd;
  assign status_active_lo     = active_increment_i[31:0];
  assign status_active_hi     = {{(32-HI_W){active_increment_i[P_BITS-1]}},
                                 active_increment_i[P_BITS-1:32]};
  assign status_issued_lo     = issued[31:0];
  assign status_issued_hi     = {{(32-HI_W){issued[P_BITS-1]}}, issued[P_BITS-1:32]};
  assign status_pending_valid = issue;
  assign status_range_error   = sticky_range;

endmodule

`default_nettype wire
`endif
