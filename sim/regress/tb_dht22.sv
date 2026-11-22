// ============================================================================
// File: sim/regress/tb_dht22.sv
// Description: Full-core regression bench for AOSONG DHT22 / AM2302 Single-Wire
//              Open-Drain Temperature & Humidity Sensor — Wave 3B (#35):
//              - Verifies strict open-drain compliance on uio[0] (0 violations)
//              - Verifies Host 20T LOW Start Pulse, Sensor 8T+8T response, and
//                40-bit pulse-width hardware deserialization:
//                  RH = 65.2% (0x028C), Temp = 23.5 C (0x00EB), Checksum = 0x79!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_dht22;
  localparam int T = 16; // 10 us base tick scaled to 16 clocks

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  reg sensor_pull_low = 1'b0;
  wire host_pull_low  = uio_oe[0] && !uio_out[0];
  wire dht_bus        = (host_pull_low || sensor_pull_low) ? 1'b0 : 1'b1;
  wire [7:0] uio_in   = {7'h7F, dht_bus};

  wire mem_en, mem_we;
  wire [7:0] mem_addr;
  wire [63:0] mem_wdata;
  reg  [63:0] mem_rdata;
  reg  [63:0] sram [0:255];

  wire core_run, trapped, halted;
  wire [7:0] exec_pc;
  wire tx_serial_out, tx_frame_busy, tx_frame_done;

  int od_violations = 0;
  always @(posedge clk) begin
    if (rst_n && core_run && uio_oe[0] && uio_out[0]) od_violations <= od_violations + 1;
  end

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

  // AOSONG DHT22 Sensor Responder BFM
  task automatic run_dht22_sensor(input logic [39:0] data40, output int start_lo_clks);
    int b;
    begin
      sensor_pull_low = 1'b0;
      while (dht_bus !== 1'b0) @(posedge clk);
      start_lo_clks = 0;
      while (dht_bus === 1'b0) begin start_lo_clks = start_lo_clks + 1; @(posedge clk); end

      // Host released HIGH: wait 3T then drive 8T LOW + 8T HIGH presence handshake
      repeat (3 * T) @(posedge clk);
      sensor_pull_low = 1'b1; repeat (8 * T) @(posedge clk);
      sensor_pull_low = 1'b0; repeat (8 * T) @(posedge clk);

      // Drive 40 bits MSB-first: 5T LOW + (2.5T HIGH for 0, 7T HIGH for 1)
      for (b = 39; b >= 0; b = b - 1) begin
        sensor_pull_low = 1'b1; repeat (5 * T) @(posedge clk);
        sensor_pull_low = 1'b0; repeat (data40[b] ? 7 * T : (2 * T + T / 2)) @(posedge clk);
      end
      // Trailing 5T LOW end-of-transmission pulse then release HIGH
      sensor_pull_low = 1'b1; repeat (5 * T) @(posedge clk);
      sensor_pull_low = 1'b0; repeat (3 * T) @(posedge clk);
    end
  endtask

  int i, start_clks;
  logic [15:0] rh_val, temp_val;
  logic [7:0]  csum_val, calc_csum;
  logic [31:0] rx_data32, rx_csum, st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_dht22: AOSONG DHT22 / AM2302 Single-Wire Sensor Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/dht22.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_CH0_OE_SRC, 8'h01);       // Open-drain safe before boot
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T)); // 1T = 16 clks
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'(4 * T + T / 2)); // 4.5T = 72 clks (45 us threshold!)
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    rh_val   = 16'h028C; // 65.2 %RH
    temp_val = 16'h00EB; // 23.5 C
    csum_val = (rh_val[15:8] + rh_val[7:0] + temp_val[15:8] + temp_val[7:0]) & 8'hFF;

    fork
      host_push_tx(32'h0000_0001); // Trigger sensor read
      run_dht22_sensor({rh_val, temp_val, csum_val}, start_clks);
    join
    repeat (4 * T) @(posedge clk);

    host_pop_rx_tagged(rx_data32, is_st);
    host_pop_rx_tagged(rx_csum, is_st);
    host_pop_rx_tagged(st_word, is_st);
    calc_csum = (rx_data32[31:24] + rx_data32[23:16] + rx_data32[15:8] + rx_data32[7:0]) & 8'hFF;

    check(start_clks >= 19 * T && start_clks <= 22 * T,
          $sformatf("Host Start Pulse = %0d clocks (~20T)", start_clks));
    check(rx_data32 == {rh_val, temp_val} && rx_csum[7:0] == csum_val && calc_csum == rx_csum[7:0] &&
          is_st && st_word[31:24] == 8'h10,
          $sformatf("DHT22 40-bit readout: RH=%0d.%0d%%, T=%0d.%0dC, csum=0x%02X, st=0x%02X",
                    rx_data32[31:16]/10, rx_data32[31:16]%10,
                    rx_data32[15:0]/10, rx_data32[15:0]%10, rx_csum[7:0], st_word[31:24]));
    check(od_violations == 0, $sformatf("Strict open-drain compliance on DHT22 (violations=%0d)", od_violations));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_dht22");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_dht22 (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_dht22 (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
