// a2f_mvm_engine.sv  (A2 folded_v7 Track A)
// The folded_v2 60-lane/68-column topology, image addressing, latency, and
// exact frozen widths are unchanged.  Datapath/address registers use a
// synchronous reset so inferred BRAM addresses never originate in an
// asynchronously controlled register.  There is no DSP packing.
`include "a2f_paths.svh"
`ifndef A2F_MVM_ENGINE_SV
`define A2F_MVM_ENGINE_SV

module a2f_mvm_engine (
    input  logic               clk,
    input  logic               rst_n,
    input  logic               start,
    input  logic signed [11:0] x      [0:47],
    input  logic signed [11:0] h_prev [0:19],
    input  logic signed [15:0] b_bias [0:59],
    output logic               busy,
    output logic               done,
    output logic signed [25:0] accW   [0:59],
    output logic signed [24:0] accR   [0:59],
    output logic signed [15:0] pre    [0:59]
);
  import a2f_math_pkg::*;

  localparam logic [6:0] LAST_COLUMN = 7'd67;
  logic        issuing;
  logic [6:0]  column;

  logic [71:0] bank_q [0:9];
  a2f_rom72 #(.INIT_FILE({`A2M,"/mvm_bank_00.mem"})) u_bank_00(.clk(clk),.addr(column),.q(bank_q[0]));
  a2f_rom72 #(.INIT_FILE({`A2M,"/mvm_bank_01.mem"})) u_bank_01(.clk(clk),.addr(column),.q(bank_q[1]));
  a2f_rom72 #(.INIT_FILE({`A2M,"/mvm_bank_02.mem"})) u_bank_02(.clk(clk),.addr(column),.q(bank_q[2]));
  a2f_rom72 #(.INIT_FILE({`A2M,"/mvm_bank_03.mem"})) u_bank_03(.clk(clk),.addr(column),.q(bank_q[3]));
  a2f_rom72 #(.INIT_FILE({`A2M,"/mvm_bank_04.mem"})) u_bank_04(.clk(clk),.addr(column),.q(bank_q[4]));
  a2f_rom72 #(.INIT_FILE({`A2M,"/mvm_bank_05.mem"})) u_bank_05(.clk(clk),.addr(column),.q(bank_q[5]));
  a2f_rom72 #(.INIT_FILE({`A2M,"/mvm_bank_06.mem"})) u_bank_06(.clk(clk),.addr(column),.q(bank_q[6]));
  a2f_rom72 #(.INIT_FILE({`A2M,"/mvm_bank_07.mem"})) u_bank_07(.clk(clk),.addr(column),.q(bank_q[7]));
  a2f_rom72 #(.INIT_FILE({`A2M,"/mvm_bank_08.mem"})) u_bank_08(.clk(clk),.addr(column),.q(bank_q[8]));
  a2f_rom72 #(.INIT_FILE({`A2M,"/mvm_bank_09.mem"})) u_bank_09(.clk(clk),.addr(column),.q(bank_q[9]));

  logic signed [11:0] operand_issue;
  // Ten physically distinct but value-identical operand registers bound the
  // fanout of the 60-DSP multiplier input cone.  They do not change the
  // logical 60-lane topology, column order, or arithmetic.
  (* keep = "true", dont_touch = "true" *)
  logic signed [11:0] operand_s1_bank [0:9];
  logic [6:0]  column_s1, column_s2;
  logic        valid_s1, valid_s2;
  logic signed [11:0] weight_s1 [0:59];
  logic signed [23:0] product_s2 [0:59];

  always_comb begin
    if (column < 7'd48)
      operand_issue = x[column];
    else
      operand_issue = h_prev[column-7'd48];
    for (int bank = 0; bank < 10; bank++)
      for (int lane = 0; lane < 6; lane++)
        weight_s1[6*bank+lane] = $signed(bank_q[bank][12*lane +: 12]);
  end

  logic signed [25:0] acc_w_reg [0:59];
  logic signed [24:0] acc_r_reg [0:59];
  logic done_reg, busy_reg;
  assign done = done_reg;
  assign busy = busy_reg;

  // Synchronous reset is intentional: column and accumulator bits are in the
  // address cone of the inferred weight/activation BRAMs.  Their reset value
  // is not externally visible while valid_s1/valid_s2 are low.
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      issuing <= 1'b0; column <= '0;
      valid_s1 <= 1'b0; valid_s2 <= 1'b0;
      done_reg <= 1'b0; busy_reg <= 1'b0;
      column_s1 <= '0; column_s2 <= '0;
      for (int bank = 0; bank < 10; bank++)
        operand_s1_bank[bank] <= '0;
      for (int row = 0; row < 60; row++) begin
        product_s2[row] <= '0;
        acc_w_reg[row] <= '0;
        acc_r_reg[row] <= '0;
      end
    end else begin
      done_reg <= 1'b0;

      if (start) begin
        issuing <= 1'b1;
        column <= 7'd0;
        busy_reg <= 1'b1;
        for (int row = 0; row < 60; row++) begin
          acc_w_reg[row] <= '0;
          acc_r_reg[row] <= '0;
        end
      end else if (issuing) begin
        if (column == LAST_COLUMN)
          issuing <= 1'b0;
        else
          column <= column + 7'd1;
      end

      for (int bank = 0; bank < 10; bank++)
        operand_s1_bank[bank] <= operand_issue;
      column_s1 <= column;
      valid_s1 <= issuing && !start;

      for (int bank = 0; bank < 10; bank++)
        for (int lane = 0; lane < 6; lane++)
          product_s2[6*bank+lane] <= weight_s1[6*bank+lane]
              * operand_s1_bank[bank];
      column_s2 <= column_s1;
      valid_s2 <= valid_s1;

      if (valid_s2) begin
        if (column_s2 < 7'd48) begin
          for (int row = 0; row < 60; row++)
            acc_w_reg[row] <= acc_w_reg[row]
                + {{2{product_s2[row][23]}}, product_s2[row]};
        end else begin
          for (int row = 0; row < 60; row++)
            acc_r_reg[row] <= acc_r_reg[row]
                + {{1{product_s2[row][23]}}, product_s2[row]};
        end
        if (column_s2 == LAST_COLUMN) begin
          done_reg <= 1'b1;
          busy_reg <= 1'b0;
        end
      end
    end
  end

  logic signed [19:0] w_shifted;
  logic signed [16:0] r_shifted;
  logic signed [20:0] pre_sum;
  always_comb begin
    for (int row = 0; row < 60; row++) begin
      accW[row] = acc_w_reg[row];
      accR[row] = acc_r_reg[row];
      w_shifted = rshr_s26_7(acc_w_reg[row]);
      r_shifted = rshr_s25_9(acc_r_reg[row]);
      pre_sum = $signed({w_shifted[19], w_shifted})
              + $signed({{4{r_shifted[16]}}, r_shifted})
              + $signed({{5{b_bias[row][15]}}, b_bias[row]});
      pre[row] = sat_s16_from_s21(pre_sum);
    end
  end
endmodule

`endif
