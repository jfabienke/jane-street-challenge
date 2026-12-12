// These monitors instantiate the frozen implementation. All inputs except
// the initial reset and the explicitly fixed USB CRC profile are symbolic.
module crc16_contract(input clk, rst_n, crc_reset, crc_en, data_in);
  wire [31:0] crc_reg;
  wire crc_valid;
  sbb01_galois_crc dut (
    .clk(clk), .rst_n(rst_n), .crc_en(crc_en), .crc_reset(crc_reset),
    .data_in(data_in), .app_en(1'b0), .csr_crc_config(8'h0f),
    .csr_crc_poly(32'h8005), .csr_crc_seed(32'hffff), .csr_crc_expect(32'h800d),
    .crc_reg(crc_reg), .crc_valid(crc_valid)
  );

  // Independent reflected, right-shifting recurrence. The PID boundary
  // can assert reset and step on the same cycle. Reset must win.
  reg [15:0] reflected;
  wire [15:0] reversed;
  for (genvar i = 0; i < 16; i++) assign reversed[i] = crc_reg[15-i];
  always @(posedge clk) begin
    if (!rst_n) reflected <= 0;
    else if (crc_reset) reflected <= '1;
    else if (crc_en)
      reflected <= (reflected >> 1) ^ ((reflected[0] ^ data_in) ? 16'ha001 : 16'h0);
    if (rst_n) begin
      assert(reversed == reflected);
      assert(crc_reg[31:16] == 0);
      assert(crc_valid == (reflected == 16'hb001));
    end
  end
endmodule

module pc_contract(input clk, rst_n, core_run, single_step, stall, cond_met,
    input [2:0] next_addr_sel, input [5:0] branch_target,
    input [7:0] imm_val, csr_trap_vector,
    input loop_branch_req, external_trap_req, trap_mask);
  wire [7:0] pc, exec_pc;
  wire illegal_insn_trap, branch_taken_prev, trap_triggered, bubble;
  sbb03_pc_gen dut (.*);
  wire running = core_run || single_step;
  wire active = running && !bubble;
  wire takes_branch = loop_branch_req ||
      (cond_met && next_addr_sel != 0 && next_addr_sel != 5);
  reg past_valid = 0;
  always @(posedge clk) begin
    past_valid <= rst_n;
    if (rst_n && past_valid) begin
      if ($past(!active)) begin
        assert(exec_pc == $past(exec_pc));
        assert(branch_taken_prev == $past(branch_taken_prev));
        assert(!trap_triggered);
      end
      if ($past(active && !stall && !external_trap_req)) begin
        assert(exec_pc == $past(pc));
        if (active && $past(!cond_met && !loop_branch_req))
          assert(pc == $past(pc) + 8'd1);
        assert(illegal_insn_trap == $past(branch_taken_prev && takes_branch));
        if ($past(branch_taken_prev && takes_branch)) begin
          assert(trap_triggered);
          assert(!branch_taken_prev);
        end
        if ($past(!branch_taken_prev && takes_branch && next_addr_sel != 4))
          assert(branch_taken_prev);
      end
    end
  end
  reg redirect;
  always @(posedge clk) begin
    redirect <= rst_n && past_valid && $past(active && !external_trap_req) &&
                active && external_trap_req && !trap_mask;
    if (rst_n && redirect) begin
      assert(bubble && trap_triggered && !branch_taken_prev);
      assert(exec_pc == $past(csr_trap_vector));
      assert(pc == exec_pc);
    end
  end
endmodule

module frac_contract(input clk, rst_n, core_paused, clear_acc, timer_zero,
                     input [7:0] frac_step);
  wire carry_stretch;
  wire [7:0] phase_acc;
  sbb05_frac_baud dut (.*);
  // One extra reload clock iff the requested fraction crosses a unit.
  // Phase error in 1/256-clock units is exactly the retained remainder.
  reg valid = 0;
  wire [8:0] ideal = {1'b0,phase_acc} + {1'b0,frac_step};
  always @(posedge clk) begin
    valid <= rst_n;
    if (rst_n && valid) begin
      if ($past(core_paused)) assert(phase_acc == $past(phase_acc));
      else if ($past(clear_acc)) assert(phase_acc == 0);
      else if ($past(timer_zero)) assert({$past(carry_stretch), phase_acc} == $past(ideal));
      else assert(phase_acc == $past(phase_acc));
    end
  end
endmodule
