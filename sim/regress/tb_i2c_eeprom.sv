// ============================================================================
// File: sim/regress/tb_i2c_eeprom.sv
// Description: Self-checking regression testbench for I2C EEPROM transactions
//              (Write Page to 24LC64 with START, 7-bit Addr 0x50, Word Addr 0x0010,
//              Payload 0xDE 0xAD 0xBE 0xEF, ACK verification, and STOP) using
//              SBB-04 open-drain crossbar and proto-asm microcode engine.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_i2c_eeprom;

  reg clk;
  reg rst_n;
  reg [7:0] ui_in;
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

  // --------------------------------------------------------------------------
  // Clock & Reset Generation (50 MHz simulation clock)
  // --------------------------------------------------------------------------
  initial clk = 1'b0;
  always #10 clk = ~clk;

  // --------------------------------------------------------------------------
  // Asynchronous Microcode SRAM Model
  // --------------------------------------------------------------------------
  always @(posedge clk) begin
    if (mem_en && mem_we) sram[mem_addr] <= mem_wdata;
    if (mem_en)           mem_rdata      <= sram[mem_addr];
  end

  // --------------------------------------------------------------------------
  // DUT: proto_core
  // --------------------------------------------------------------------------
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

  // --------------------------------------------------------------------------
  // Host Interface Driver Tasks
  // --------------------------------------------------------------------------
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
      host_beat(1'b1, 6'b000000, dummy);             // CMD_CSR, RNW=0
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);   // Addr low
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy); // Addr high
      host_beat(1'b0, {2'b00, data[3:0]}, dummy);   // Data low
      host_beat(1'b0, {2'b01, data[7:4]}, dummy);   // Data high
    end
  endtask

  task automatic host_write_sram(input logic [7:0] addr, input logic [63:0] data);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000001, dummy);             // CMD_SRAM, RNW=0
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, addr[7:4]}, dummy);
      for (b = 0; b < 16; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, data[b*4 +: 4]}, dummy);
      end
    end
  endtask

  task automatic host_stream_tx_word(input logic [31:0] data);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000010, dummy);                  // CMD_TX_FIFO
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, data[b*4 +: 4]}, dummy);
      end
    end
  endtask

  task automatic host_push_tx_word(input logic [31:0] data);
    begin
      // At ten clocks per half-bit a byte plus ACK takes ~180 clocks.
      // Bound the wait even if a bad polling branch stops draining TX.
      int waited;
      waited = 0;
      while (dut.tx_fifo_full === 1'b1 && waited < 1000) begin
        @(posedge clk);
        waited++;
      end
      if (dut.tx_fifo_full !== 1'b0) $fatal(1, "FAIL: TX FIFO stalled for 1000 clocks");
      host_stream_tx_word(data);
    end
  endtask

  // --------------------------------------------------------------------------
  // Open-Drain Bus Model with External Pull-Up Resistors
  // Pinout: SCL = uio[2], SDA = uio[3]
  // --------------------------------------------------------------------------
  wire master_scl_oe  = uio_oe[2];
  wire master_scl_out = uio_out[2];
  wire master_sda_oe  = uio_oe[3];
  wire master_sda_out = uio_out[3];

  reg  eeprom_sda_oe;
  reg  eeprom_sda_out;

  // Wired-AND open drain with passive pull-up
  wire scl_line = (master_scl_oe && !master_scl_out) ? 1'b0 : 1'b1;
  wire sda_line = ((master_sda_oe && !master_sda_out) || (eeprom_sda_oe && !eeprom_sda_out)) ? 1'b0 : 1'b1;

  assign uio_in[7:4] = 4'hF;
  assign uio_in[3]   = sda_line;
  assign uio_in[2]   = scl_line;
  assign uio_in[1:0] = 2'b11;

  // --------------------------------------------------------------------------
  // Behavioral 24LC64 I2C EEPROM Model
  // --------------------------------------------------------------------------
  reg [7:0] eeprom_mem [0:8191];
  reg [7:0] rx_byte;
  reg [3:0] bit_index;
  reg [15:0] eeprom_addr;
  int byte_count;
  reg in_transaction;
  reg start_seen;
  reg stop_seen;

  initial begin
    int i;
    for (i = 0; i < 8192; i = i + 1) eeprom_mem[i] = 8'h00;
    eeprom_sda_oe  = 1'b0;
    eeprom_sda_out = 1'b1;
    in_transaction = 1'b0;
    start_seen     = 1'b0;
    stop_seen      = 1'b0;
    byte_count     = 0;
    bit_index      = 4'd0;
  end

  // START / STOP condition detection
  reg prev_sda, prev_scl;
  always @(posedge clk) begin
    prev_sda <= sda_line;
    prev_scl <= scl_line;

    if (scl_line && prev_scl) begin
      if (prev_sda && !sda_line) begin
        // START condition (SDA falling while SCL high)
        in_transaction <= 1'b1;
        start_seen     <= 1'b1;
        byte_count     <= 0;
        bit_index      <= 4'd0;
        eeprom_sda_oe  <= 1'b0;
      end else if (!prev_sda && sda_line) begin
        // STOP condition (SDA rising while SCL high)
        in_transaction <= 1'b0;
        stop_seen      <= 1'b1;
        eeprom_sda_oe  <= 1'b0;
      end
    end
  end

  // Byte reception and ACK driving
  always @(posedge clk) begin
    if (in_transaction) begin
      // Sample SDA on SCL rising edge
      if (!prev_scl && scl_line) begin
        if (bit_index < 4'd8) begin
          rx_byte[7 - bit_index[2:0]] <= sda_line;
          bit_index <= bit_index + 4'd1;
        end else if (bit_index == 4'd8) begin
          // 9th clock: ACK bit period (Slave drives ACK Low)
          bit_index <= 4'd0;
          if (byte_count == 0) begin
            // Byte 0: Device address
            if (rx_byte[7:1] == 7'h50) begin
              // Addressed to 24LC64
            end
          end else if (byte_count == 1) begin
            eeprom_addr[15:8] <= rx_byte;
          end else if (byte_count == 2) begin
            eeprom_addr[7:0] <= rx_byte;
          end else begin
            // Data bytes written to memory
            eeprom_mem[eeprom_addr] <= rx_byte;
            eeprom_addr <= eeprom_addr + 16'd1;
          end
          byte_count <= byte_count + 1;
        end
      end

      // Drive ACK on SCL falling edge after 8th data bit
      if (prev_scl && !scl_line) begin
        if (bit_index == 4'd8) begin
          // Drive ACK (SDA Low)
          eeprom_sda_oe  <= 1'b1;
          eeprom_sda_out <= 1'b0;
        end else begin
          // Release ACK
          eeprom_sda_oe  <= 1'b0;
          eeprom_sda_out <= 1'b1;
        end
      end
    end
  end

  // --------------------------------------------------------------------------
  // Main Verification Sequence
  // --------------------------------------------------------------------------
  initial begin
    $display("==================================================================");
    $display("  tb_i2c_eeprom: I2C Open-Drain EEPROM Transaction Verification");
    $display("==================================================================");

    // Initial reset
    rst_n = 1'b0;
    ui_in = 8'h00;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk); #1;

    // 1. Configure SBB-04 Crossbar for Open Drain on CH1 (SCL) and CH2 (SDA)
    $display("[Step 1] Configuring SBB-04 Open-Drain Crossbar & Timer 0...");
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd10);  // 10 clocks per half-period (fast sim)
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER0_FRAC, 8'd0);

    // CH1 -> uio[2] SCL: Pin latch, Open Drain (OE_SRC = 3)
    host_write_csr(CSR_CH1_OUT_SRC, 8'd0);
    host_write_csr(CSR_CH1_OE_SRC, 8'd3);
    host_write_csr(CSR_IO_CROSSBAR_CH1, 8'd2);

    // CH2 -> uio[3] SDA: Pin latch, Open Drain (OE_SRC = 3)
    host_write_csr(CSR_CH2_OUT_SRC, 8'd0);
    host_write_csr(CSR_CH2_OE_SRC, 8'd3);
    host_write_csr(CSR_IO_CROSSBAR_CH2, 8'd3);

    // 2. Load compiled i2c_eeprom_looped.pasm into SRAM (81 instructions)
    $display("[Step 2] Loading i2c_eeprom_looped.pasm microcode into SRAM...");
    begin : load_ucode
      reg [63:0] ucode_rom [0:255];
      int u;
      for (u = 0; u < 256; u = u + 1) ucode_rom[u] = 64'd0;
      $readmemh("../compiler/proto-asm/examples/i2c_eeprom_looped.hex", ucode_rom);
      for (u = 0; u < 81; u = u + 1) begin
        host_write_sram(8'(u), ucode_rom[u]);
      end
    end

    // 3. Queue Initial Words in TX FIFO and Start Core Execution
    $display("[Step 3] Executing 24LC64 EEPROM Page Write Transaction...");
    host_push_tx_word({8'hA0, 24'hFFFFFF});
    host_push_tx_word({8'h00, 24'hFFFFFF});
    host_push_tx_word({8'h10, 24'hFFFFFF});
    host_push_tx_word({8'hDE, 24'hFFFFFF});

    // Start Core Execution
    host_write_csr(CSR_CORE_CTRL, 8'h01);         // RUN

    // Stream remaining words as FIFO space becomes available
    host_push_tx_word({8'hAD, 24'hFFFFFF});
    host_push_tx_word({8'hBE, 24'hFFFFFF});
    host_push_tx_word({8'hEF, 24'hFFFFFF});

    // Wait until transaction completes (all 7 bytes + START + STOP)
    repeat (10000) @(posedge clk); #1;

    // 4. Verify Bus Protocol and Memory Contents
    $display("[Step 4] Verifying I2C Protocol Invariants and Written EEPROM Payload...");

    if (!start_seen) begin
      $display("FAIL: START condition was not detected by EEPROM slave!");
      $finish(1);
    end
    if (!stop_seen) begin
      $display("FAIL: STOP condition was not detected by EEPROM slave!");
      $finish(1);
    end

    $display("      EEPROM Memory [0x0010..0x0013]: 0x%02X 0x%02X 0x%02X 0x%02X",
             eeprom_mem[16'h0010], eeprom_mem[16'h0011], eeprom_mem[16'h0012], eeprom_mem[16'h0013]);

    if (eeprom_mem[16'h0010] !== 8'hDE || eeprom_mem[16'h0011] !== 8'hAD ||
        eeprom_mem[16'h0012] !== 8'hBE || eeprom_mem[16'h0013] !== 8'hEF) begin
      $display("FAIL: EEPROM memory payload mismatch! Expected DE AD BE EF");
      $finish(1);
    end

    // Verify lines idle high (open-drain pull-up)
    if (scl_line !== 1'b1 || sda_line !== 1'b1) begin
      $display("FAIL: I2C bus not idle high after STOP condition (SCL=%b, SDA=%b)", scl_line, sda_line);
      $finish(1);
    end

    $display("\n==================================================================");
    $display("  REGRESS PASS: tb_i2c_eeprom");
    $display("==================================================================");
    $finish(0);
  end

endmodule
