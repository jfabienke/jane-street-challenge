// ============================================================================
// File: sim/regress/tb_modbus_rtu.sv
// Description: Full-core regression bench for Modbus RTU RS-485 Transceiver
//              with Autonomous Hardware CRC-16-IBM (0x8005 / 0xA001) & T3.5
//              Silent Delimiter — Post-Freeze Wave 2B Protocol (#27):
//              - Step 1 (TX): Sends 4-byte Modbus RTU frame, verifies RS-485
//                DE (uio[1]) active HIGH during frame and LOW during T3.5!
//              - Step 2 (RX OK): Slave sends 4-byte response {0x01, 0x03, CRC}
//                -> verifies all 4 bytes + T3.5 + hardware crc_valid=1 (0x10)!
//              - Step 3 (RX ERR): Slave sends corrupted frame -> hardware
//                CRC-16 rejects with MODBUS_CRC_ERR (0x02, crc_valid=0)!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_modbus_rtu;
  localparam int T = 16;

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  reg  rs485_rxd = 1'b1;
  wire [7:0] uio_in = {2'b11, rs485_rxd, 5'b11111};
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

  // Independent reference Modbus RTU CRC-16-IBM (poly 0xA001, seed 0xFFFF)
  function automatic logic [15:0] modbus_crc16_2b(input logic [7:0] b0, input logic [7:0] b1);
    logic [15:0] crc;
    logic [7:0] cur;
    int idx, bit_i;
    begin
      crc = 16'hFFFF;
      for (idx = 0; idx < 2; idx = idx + 1) begin
        cur = (idx == 0) ? b0 : b1;
        crc = crc ^ {8'h00, cur};
        for (bit_i = 0; bit_i < 8; bit_i = bit_i + 1) begin
          if (crc[0]) crc = (crc >> 1) ^ 16'hA001;
          else        crc = crc >> 1;
        end
      end
      modbus_crc16_2b = crc;
    end
  endfunction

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

  task automatic drive_uart_byte(input logic [7:0] data);
    int b;
    begin
      rs485_rxd = 1'b0; repeat (T) @(posedge clk); // Start bit
      for (b = 0; b < 8; b = b + 1) begin
        rs485_rxd = data[b];
        repeat (T) @(posedge clk);
      end
      rs485_rxd = 1'b1; repeat (T) @(posedge clk); // Stop bit
    end
  endtask

  task automatic cap_uart_byte(output logic [7:0] data, output bit de_high);
    int b;
    begin
      while (uio_out[0] !== 1'b0) @(posedge clk);
      de_high = uio_out[1];
      repeat (T + T / 2) @(posedge clk);
      for (b = 0; b < 8; b = b + 1) begin
        data[b] = uio_out[0];
        if (!uio_out[1]) de_high = 1'b0;
        repeat (T) @(posedge clk);
      end
      repeat (T / 2) @(posedge clk);
    end
  endtask

  int i;
  logic [15:0] crc_tx, crc_rx;
  logic [7:0] tx_cap [0:3];
  bit de_ok [0:3];
  logic [31:0] r0, r1, r2, r3, st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_modbus_rtu: Modbus RTU RS-485 + Hardware CRC-16-IBM Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/modbus_rtu.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);

    // Hardware CRC-16-IBM (Modbus RTU): poly=0x8005 (reflected 0xA001), seed=0xFFFF, expect=0x0000
    host_write_csr(CSR_CRC_POLY_B0, 8'h05);
    host_write_csr(CSR_CRC_POLY_B1, 8'h80);
    host_write_csr(CSR_CRC_POLY_B2, 8'h00);
    host_write_csr(CSR_CRC_POLY_B3, 8'h00);
    host_write_csr(CSR_CRC_SEED_B0, 8'hFF);
    host_write_csr(CSR_CRC_SEED_B1, 8'hFF);
    host_write_csr(CSR_CRC_EXPECT_B0, 8'h00);
    host_write_csr(CSR_CRC_EXPECT_B1, 8'h00);
    host_write_csr(CSR_CRC_CONFIG, 8'h4F);
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);
    check(uio_out[1] === 1'b0, "Idle RS-485 DE (uio[1]) is LOW (receive mode)");

    // Step 1: TX 4-byte Modbus RTU frame {0x01, 0x03, CRC_LO, CRC_HI}
    crc_tx = modbus_crc16_2b(8'h01, 8'h03);
    fork
      begin
        host_push_tx({22'h0, 1'b1, 8'h01, 1'b0});
        host_push_tx({22'h0, 1'b1, 8'h03, 1'b0});
        host_push_tx({22'h0, 1'b1, crc_tx[7:0], 1'b0});
        host_push_tx({22'h0, 1'b1, crc_tx[15:8], 1'b0});
      end
      begin
        cap_uart_byte(tx_cap[0], de_ok[0]);
        cap_uart_byte(tx_cap[1], de_ok[1]);
        cap_uart_byte(tx_cap[2], de_ok[2]);
        cap_uart_byte(tx_cap[3], de_ok[3]);
      end
    join
    // Wait for T3.5 silent delimiter (35 * T) + status push
    repeat (42 * T) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);
    check(tx_cap[0]==8'h01 && tx_cap[1]==8'h03 && tx_cap[2]==crc_tx[7:0] && tx_cap[3]==crc_tx[15:8] &&
          de_ok[0] && de_ok[1] && de_ok[2] && de_ok[3] && uio_out[1]===1'b0 && is_st && st_word[31:24]==8'h11,
          $sformatf("Modbus RTU TX 4B={%02X %02X %02X %02X}, DE gated, T3.5 done (st=0x%02X)",
                    tx_cap[0], tx_cap[1], tx_cap[2], tx_cap[3], st_word[31:24]));

    // Step 2: RX valid 4-byte Modbus RTU response {0x11, 0x04, CRC_LO, CRC_HI} + T3.5 silence
    // Note: RX FIFO is 4 entries deep, so pop first byte before T3.5 pushes status (or drain smoothly)
    crc_rx = modbus_crc16_2b(8'h11, 8'h04);
    drive_uart_byte(8'h11);
    drive_uart_byte(8'h04);
    drive_uart_byte(crc_rx[7:0]);
    host_pop_rx_tagged(r0, is_st);
    drive_uart_byte(crc_rx[15:8]);
    repeat (42 * T) @(posedge clk); // T3.5 silence elapsed

    host_pop_rx_tagged(r1, is_st);
    host_pop_rx_tagged(r2, is_st);
    host_pop_rx_tagged(r3, is_st);
    host_pop_rx_tagged(st_word, is_st);
    check(r0[7:0]==8'h11 && r1[7:0]==8'h04 && r2[7:0]==crc_rx[7:0] && r3[7:0]==crc_rx[15:8],
          $sformatf("Modbus RTU RX captured 4B={%02X %02X %02X %02X}", r0[7:0], r1[7:0], r2[7:0], r3[7:0]));
    check(is_st && st_word[31:24]==8'h10 && st_word[14]==1'b1,
          $sformatf("Modbus RTU hardware CRC-16-IBM verified (st=0x%02X, crc_valid=%0b)", st_word[31:24], st_word[14]));

    // Step 3: RX corrupted Modbus RTU frame (1-bit flip in FC 0x04 -> 0x05) -> expect MODBUS_CRC_ERR (0x02)
    drive_uart_byte(8'h11);
    drive_uart_byte(8'h05);
    drive_uart_byte(crc_rx[7:0]);
    host_pop_rx_tagged(r0, is_st);
    drive_uart_byte(crc_rx[15:8]);
    repeat (42 * T) @(posedge clk);
    host_pop_rx_tagged(r1, is_st);
    host_pop_rx_tagged(r2, is_st);
    host_pop_rx_tagged(r3, is_st);
    host_pop_rx_tagged(st_word, is_st);
    check(is_st && st_word[31:24]==8'h02 && st_word[14]==1'b0,
          $sformatf("Corrupted Modbus RTU rejected with MODBUS_CRC_ERR (st=0x%02X, crc_valid=%0b)",
                    st_word[31:24], st_word[14]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_modbus_rtu");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_modbus_rtu (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #6000000;
    $display("REGRESS FAIL: tb_modbus_rtu (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
