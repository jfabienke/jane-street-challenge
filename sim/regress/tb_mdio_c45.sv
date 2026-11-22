// ============================================================================
// File: sim/regress/tb_mdio_c45.sv
// Description: Full-core regression bench for IEEE 802.3 Clause 45 Extended
//              PHY Management (10G/25G/100G MMD) — Post-Freeze Wave 2A (#21):
//              - Frame 1: Address (ST=00, OP=00, PRTAD=3, DEVAD=1, ADDR=0x1234)
//              - Frame 2: Write   (ST=00, OP=01, PRTAD=3, DEVAD=1, DATA=0xCAFE)
//              - Frame 3: Read    (ST=00, OP=11, PRTAD=3, DEVAD=1, TA=Z0 -> 0xCAFE)
//              Verifies exact 64 MDC clocks per frame, ST=00/OP encoding,
//              Hi-Z turnaround on Read, and exact RX FIFO readback + status.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_mdio_c45;
  localparam int T = 16;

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
      for (b = 0; b < 8; b = b + 1)
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, word[b*4 +: 4]}, dummy);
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

  // Clause 45 MMD PHY Responder state
  logic [15:0] mmd_addr_reg = 16'h0000;
  logic [15:0] mmd_data_reg = 16'h0000;

  task automatic run_c45_mmd_bfm(
      output logic [31:0] cap_pre,
      output logic [13:0] cap_hdr,
      output logic [1:0]  cap_ta,
      output logic [15:0] cap_data,
      output bit          ta1_hiz,
      output int          mdc_edges
  );
    int c;
    logic [1:0] op;
    begin
      cap_pre = 32'h0;
      cap_hdr = 14'h0;
      cap_ta  = 2'b00;
      cap_data = 16'h0;
      ta1_hiz = 1'b0;
      mdc_edges = 0;
      phy_drive = 1'b0;
      phy_mdio  = 1'b1;

      for (c = 0; c < 32; c = c + 1) begin
        @(posedge mdc_bus);
        cap_pre = {cap_pre[30:0], mdio_bus};
        mdc_edges = mdc_edges + 1;
      end
      for (c = 0; c < 14; c = c + 1) begin
        @(posedge mdc_bus);
        cap_hdr = {cap_hdr[12:0], mdio_bus};
        mdc_edges = mdc_edges + 1;
      end

      op = cap_hdr[11:10];
      if (op == 2'b00 || op == 2'b01) begin
        // Address / Write: host drives TA=10 and 16b addr/data
        for (c = 0; c < 2; c = c + 1) begin
          @(posedge mdc_bus);
          cap_ta = {cap_ta[0], mdio_bus};
          mdc_edges = mdc_edges + 1;
        end
        for (c = 0; c < 16; c = c + 1) begin
          @(posedge mdc_bus);
          cap_data = {cap_data[14:0], mdio_bus};
          mdc_edges = mdc_edges + 1;
        end
        if (op == 2'b00) mmd_addr_reg = cap_data;
        else             mmd_data_reg = cap_data;
      end else begin
        // Read / Post-Read-Inc: TA=Z0, then MMD drives 16b mmd_data_reg
        @(posedge mdc_bus);
        ta1_hiz = (uio_oe[0] == 1'b0);
        mdc_edges = mdc_edges + 1;
        @(posedge clk);
        phy_drive = 1'b1;
        phy_mdio  = 1'b0;

        @(posedge mdc_bus);
        mdc_edges = mdc_edges + 1;
        @(posedge clk);
        phy_mdio  = mmd_data_reg[15];

        for (c = 0; c < 16; c = c + 1) begin
          @(posedge mdc_bus);
          mdc_edges = mdc_edges + 1;
          @(posedge clk);
          if (c < 15) begin
            phy_mdio = mmd_data_reg[14 - c];
          end else begin
            phy_drive = 1'b0;
            phy_mdio  = 1'b1;
          end
        end
      end
      @(negedge mdc_bus);
    end
  endtask

  int i, edges;
  logic [31:0] cap_pre, rx_word, st_word;
  logic [13:0] cap_hdr;
  logic [1:0]  cap_ta;
  logic [15:0] cap_data;
  bit hiz_ok;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_mdio_c45: IEEE 802.3 Clause 45 Extended MMD PHY Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/mdio_c45.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2 - 1));
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    // Frame 1: Clause 45 Address (ST=00, OP=00, PRTAD=3, DEVAD=1, TA=10, ADDR=0x1234)
    host_write_csr(CSR_COND_PIN_SEL, 8'h20); // Masked write: host_flag0 = 0 (Addr/Write)
    fork
      begin
        host_push_tx(32'hFFFF_FFFF);
        host_push_tx({2'b00, 2'b00, 5'd3, 5'd1, 2'b10, 16'h1234});
      end
      run_c45_mmd_bfm(cap_pre, cap_hdr, cap_ta, cap_data, hiz_ok, edges);
    join
    repeat (30) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);
    check(cap_pre == 32'hFFFF_FFFF && cap_hdr == {2'b00, 2'b00, 5'd3, 5'd1} && cap_ta == 2'b10 &&
          mmd_addr_reg == 16'h1234 && edges == 64 && is_st && st_word[31:24] == 8'h11,
          $sformatf("Clause 45 Address frame: hdr=0x%04X, TA=%b, ADDR=0x%04X, clks=%0d, st=0x%02X",
                    cap_hdr, cap_ta, mmd_addr_reg, edges, st_word[31:24]));

    // Frame 2: Clause 45 Write (ST=00, OP=01, PRTAD=3, DEVAD=1, TA=10, DATA=0xCAFE)
    fork
      begin
        host_push_tx(32'hFFFF_FFFF);
        host_push_tx({2'b00, 2'b01, 5'd3, 5'd1, 2'b10, 16'hCAFE});
      end
      run_c45_mmd_bfm(cap_pre, cap_hdr, cap_ta, cap_data, hiz_ok, edges);
    join
    repeat (30) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);
    check(cap_hdr == {2'b00, 2'b01, 5'd3, 5'd1} && mmd_data_reg == 16'hCAFE && edges == 64 &&
          is_st && st_word[31:24] == 8'h11,
          $sformatf("Clause 45 Write frame: hdr=0x%04X, WDATA=0x%04X, clks=%0d, st=0x%02X",
                    cap_hdr, mmd_data_reg, edges, st_word[31:24]));

    // Frame 3: Clause 45 Read (ST=00, OP=11, PRTAD=3, DEVAD=1, TA=Z0 -> RDATA=0xCAFE)
    host_write_csr(CSR_COND_PIN_SEL, 8'h60); // Masked write: host_flag0 = 1 (Read)
    fork
      begin
        host_push_tx(32'hFFFF_FFFF);
        host_push_tx({2'b00, 2'b11, 5'd3, 5'd1, 18'h0});
      end
      run_c45_mmd_bfm(cap_pre, cap_hdr, cap_ta, cap_data, hiz_ok, edges);
    join
    repeat (30) @(posedge clk);
    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word == 32'h0000_CAFE && hiz_ok && edges == 64,
          $sformatf("Clause 45 Read frame: RDATA=0x%04X, HiZ=%0b, clks=%0d", rx_word[15:0], hiz_ok, edges));
    host_pop_rx_tagged(st_word, is_st);
    check(is_st && st_word[31:24] == 8'h10,
          $sformatf("Clause 45 Read Layer-1 status = 0x%02X (expected 0x10)", st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_mdio_c45");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_mdio_c45 (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_mdio_c45 (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
