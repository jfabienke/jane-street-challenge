// ============================================================================
// File: sim/regress/tb_mdio.sv
// Description: Full-core regression bench for IEEE 802.3 Clause 22 Ethernet
//              PHY Management (MDIO / MDC) — Post-Freeze Wave 1 Protocol (#17)
//              - Step 1: Read PHYAD=5, REGAD=2 (PHYIDR1 = 0x2000) -> verifies
//                        32b preamble, 14b header, Hi-Z turnaround (uio_oe[0]=0),
//                        PHY TA[0]=0 ACK, 16b RX FIFO data 0x2000, status 0x10
//              - Step 2: Read PHYAD=5, REGAD=1 (BMSR = 0x796D) -> 64 MDC clks
//              - Step 3: Detached PHY (no TA[0]=0) -> Layer-1 status 0x02
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_mdio;
  localparam int T = 16; // 16 clocks per MDC period (3.125 MHz @ 50 MHz)

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_in;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  wire mem_en, mem_we;
  wire [7:0] mem_addr;
  wire [63:0] mem_wdata;
  reg  [63:0] mem_rdata;
  reg  [63:0] sram [0:255];

  wire core_run, trapped, halted;
  wire [7:0] exec_pc;
  wire tx_serial_out, tx_frame_busy, tx_frame_done;

  always @(posedge clk) begin
    if (mem_en && mem_we) sram[mem_addr] <= mem_wdata;
    if (mem_en)           mem_rdata      <= sram[mem_addr];
  end

  proto_core dut (
      .clk           (clk),
      .rst_n         (rst_n),
      .ui_in         (ui_in),
      .uo_out        (uo_out),
      .uio_in        (uio_in),
      .uio_out       (uio_out),
      .uio_oe        (uio_oe),
      .mem_en        (mem_en),
      .mem_we        (mem_we),
      .mem_addr      (mem_addr),
      .mem_wdata     (mem_wdata),
      .mem_rdata     (mem_rdata),
      .core_run      (core_run),
      .trapped       (trapped),
      .halted        (halted),
      .exec_pc       (exec_pc),
      .tx_serial_out (tx_serial_out),
      .tx_frame_busy (tx_frame_busy),
      .tx_frame_done (tx_frame_done)
  );

  // MDIO Physical Bus Model (uio[0]=MDIO with pull-up, uio[1]=MDC)
  reg phy_drive = 1'b0;
  reg phy_mdio  = 1'b1;

  wire mdio_bus = uio_oe[0] ? uio_out[0] : (phy_drive ? phy_mdio : 1'b1);
  wire mdc_bus  = uio_oe[1] ? uio_out[1] : 1'b0;
  assign uio_in = {6'h3F, mdc_bus, mdio_bus};

  task automatic host_beat(input logic cmd_data_n, input logic [5:0] payload, output logic [5:0] resp);
    begin
      ui_in = {1'b1, cmd_data_n, payload};
      repeat (4) @(posedge clk); #1;
      resp = uo_out[5:0];
      ui_in[7] = 1'b0;
      repeat (4) @(posedge clk); #1;
    end
  endtask

  task automatic host_write_csr(input logic [6:0] addr, input logic [7:0] data);
    logic [5:0] dummy;
    begin
      host_beat(1'b1, 6'b000000, dummy);
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy);
      host_beat(1'b0, {2'b00, data[3:0]}, dummy);
      host_beat(1'b0, {2'b01, data[7:4]}, dummy);
    end
  endtask

  task automatic host_push_tx(input logic [31:0] word);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000010, dummy);
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, word[b*4 +: 4]}, dummy);
      end
    end
  endtask

  task automatic host_pop_rx_tagged(output logic [31:0] word, output logic is_status);
    logic [5:0] dummy, nib;
    int b;
    begin
      word = 32'h0;
      is_status = 1'b0;
      host_beat(1'b1, 6'b100011, dummy);
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, 4'h0}, nib);
        word[b*4 +: 4] = nib[3:0];
        if (b == 0) is_status = nib[5];
      end
    end
  endtask

  int errors = 0;
  task automatic check(input bit cond, input string msg);
    begin
      if (!cond) begin
        errors = errors + 1;
        $display("  [FAIL] %s", msg);
      end else begin
        $display("  [PASS] %s", msg);
      end
    end
  endtask

  // IEEE 802.3 Clause 22 PHY Responder BFM (64 MDC clocks)
  task automatic run_mdio_phy_bfm(
      input  bit          phy_present,
      input  logic [15:0] reg_val,
      output logic [31:0] cap_preamble,
      output logic [13:0] cap_hdr,
      output bit          ta1_hiz_ok,
      output int          mdc_edges
  );
    int c;
    begin
      cap_preamble = 32'h0;
      cap_hdr = 14'h0;
      ta1_hiz_ok = 1'b0;
      mdc_edges = 0;
      phy_drive = 1'b0;
      phy_mdio  = 1'b1;

      // 1. Capture 32-bit preamble on MDC rising edges 0..31
      for (c = 0; c < 32; c = c + 1) begin
        @(posedge mdc_bus);
        cap_preamble = {cap_preamble[30:0], mdio_bus};
        mdc_edges = mdc_edges + 1;
      end

      // 2. Capture 14-bit header {ST, OP, PHYAD, REGAD} MSB-first on edges 32..45
      for (c = 0; c < 14; c = c + 1) begin
        @(posedge mdc_bus);
        cap_hdr = {cap_hdr[12:0], mdio_bus};
        mdc_edges = mdc_edges + 1;
      end

      // 3. TA[1] (edge 46): host must have released MDIO (uio_oe[0] == 0)
      @(posedge mdc_bus);
      ta1_hiz_ok = (uio_oe[0] == 1'b0);
      mdc_edges = mdc_edges + 1;
      // Launch TA[0] = 0 after 1-clock Clause 22 t_valid (20 ns <= 300 ns spec)
      @(posedge clk);
      if (phy_present) begin
        phy_drive = 1'b1;
        phy_mdio  = 1'b0;
      end

      // 4. TA[0] (edge 47): PHY drives 0; then launch MSB of RDATA for edge 48
      @(posedge mdc_bus);
      mdc_edges = mdc_edges + 1;
      @(posedge clk);
      if (phy_present) begin
        phy_drive = 1'b1;
        phy_mdio  = reg_val[15];
      end

      // 5. 16-bit RDATA MSB-first on edges 48..63 (update after 1-clock t_valid)
      for (c = 0; c < 16; c = c + 1) begin
        @(posedge mdc_bus);
        mdc_edges = mdc_edges + 1;
        @(posedge clk);
        if (phy_present && c < 15) begin
          phy_mdio = reg_val[14 - c];
        end else begin
          phy_drive = 1'b0;
          phy_mdio  = 1'b1;
        end
      end
      @(negedge mdc_bus);
    end
  endtask

  int i, mdc_cnt;
  logic [31:0] cap_pre, rx_word, status_word;
  logic [13:0] cap_hdr;
  bit hiz_ok;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_mdio: IEEE 802.3 Clause 22 MDIO PHY Management Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/mdio.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2));
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    // Step 1: Clause 22 Read PHYAD=5, REGAD=2 -> PHYIDR1 = 0x2000
    // Header 14b = {2'b01, 2'b10, 5'd5, 5'd2} = 14'b01_10_00101_00010 = 14'h18A2 -> << 18 = 32'h6288_0000
    $display("[Step 1] MDIO Read PHYAD=5, REGAD=2 (PHYIDR1 = 0x2000)...");
    fork
      begin
        host_push_tx(32'hFFFF_FFFF);
        host_push_tx(32'h6288_0000);
      end
      run_mdio_phy_bfm(1'b1, 16'h2000, cap_pre, cap_hdr, hiz_ok, mdc_cnt);
    join
    repeat (30) @(posedge clk);

    check(cap_pre == 32'hFFFF_FFFF, $sformatf("32-bit MDIO preamble = 0x%08X", cap_pre));
    check(cap_hdr == 14'h18A2, $sformatf("14-bit Clause 22 header = 0x%04X (ST=01, OP=10, PHY=5, REG=2)", cap_hdr));
    check(hiz_ok, "Host released MDIO (uio_oe[0]==0) during TA[1] turnaround");
    check(mdc_cnt == 64, $sformatf("MDIO transaction clocked exact %0d MDC cycles (spec = 64)", mdc_cnt));

    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word[15:0] == 16'h2000, $sformatf("RX FIFO captured PHYIDR1 = 0x%04X", rx_word[15:0]));
    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[31:24] == 8'h10, $sformatf("Layer-1 status = 0x%02X (MDIO_READ_OK)", status_word[31:24]));

    repeat (20) @(posedge clk);

    // Step 2: Clause 22 Read PHYAD=5, REGAD=1 -> BMSR = 0x796D
    // Header 14b = {2'b01, 2'b10, 5'd5, 5'd1} = 14'h18A1 -> << 18 = 32'h6284_0000
    $display("[Step 2] MDIO Read PHYAD=5, REGAD=1 (BMSR = 0x796D)...");
    fork
      begin
        host_push_tx(32'hFFFF_FFFF);
        host_push_tx(32'h6284_0000);
      end
      run_mdio_phy_bfm(1'b1, 16'h796D, cap_pre, cap_hdr, hiz_ok, mdc_cnt);
    join
    repeat (30) @(posedge clk);

    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word[15:0] == 16'h796D && mdc_cnt == 64,
          $sformatf("RX FIFO captured BMSR = 0x%04X across %0d MDC clocks", rx_word[15:0], mdc_cnt));
    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[31:24] == 8'h10, $sformatf("Layer-1 status = 0x%02X", status_word[31:24]));

    repeat (20) @(posedge clk);

    // Step 3: Detached PHY (no TA[0]=0 drive) -> status 0x02 (MDIO_NO_ACK)
    $display("[Step 3] MDIO Read with detached PHY -> expecting status 0x02 (MDIO_NO_ACK)...");
    fork
      begin
        host_push_tx(32'hFFFF_FFFF);
        host_push_tx(32'h6288_0000);
      end
      run_mdio_phy_bfm(1'b0, 16'h0000, cap_pre, cap_hdr, hiz_ok, mdc_cnt);
    join
    repeat (30) @(posedge clk);

    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[31:24] == 8'h02 && mdc_cnt == 64,
          $sformatf("Detached PHY reported Layer-1 status = 0x%02X (MDIO_NO_ACK) over %0d MDC clocks", status_word[31:24], mdc_cnt));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_mdio");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_mdio (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_mdio (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
