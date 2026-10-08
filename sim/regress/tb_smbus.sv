// ============================================================================
// File: sim/regress/tb_smbus.sv
// Description: Self-checking regression testbench for SMBus / PMBus Protocol:
//              - Open-drain SCL (uio[2]) and SDA (uio[3]) with pull-up resistors
//              - SBB-04 Open-Drain Crossbar (OE_SRC = 3, OUT_SRC = 0)
//              - Master transmits Write Byte with Packet Error Checking (PEC):
//                START condition
//                Slave Address: 0x5A (0xB4 with W=0) + ACK
//                Command Code: 0x21 (VOUT_MARGIN_HIGH) + ACK
//                Data Byte: 0x5A (+5% Margin) + ACK
//                PEC Byte: 0x7B (Calculated by SBB-01 CRC-8) + ACK
//                STOP condition
//              - SBB-01 Galois CRC Engine computes CRC-8 (poly 0x07) over SDA
//              - SBB-03 Condition Evaluator checks ACK with COND_PIN_LOW on SDA,
//                branching to NACK trap if SDA remains high
//              - Behavioral SMBus Slave verifies START, 4 bytes, computes CRC-8
//              - Self-checking tests for both valid ACK transaction and NACK trap
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_smbus;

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

  // 50 MHz simulation clock (20 ns period)
  initial clk = 1'b0;
  always #10 clk = ~clk;

  // Microcode SRAM Model
  always @(posedge clk) begin
    if (mem_en && mem_we) sram[mem_addr] <= mem_wdata;
    if (mem_en)           mem_rdata      <= sram[mem_addr];
  end

  // DUT: proto_core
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

  // Host Interface Driver Tasks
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

  task automatic host_read_csr(input logic [6:0] addr, output logic [7:0] data);
    logic [5:0] lo, hi;
    begin
      host_beat(1'b1, 6'b100000, lo);                // CMD_CSR, RNW=1
      host_beat(1'b1, {2'b00, addr[3:0]}, lo);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, lo);
      host_beat(1'b0, 6'b000000, lo);
      host_beat(1'b0, 6'b010000, hi);
      data = {hi[3:0], lo[3:0]};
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

  // --------------------------------------------------------------------------
  // Open-Drain Bus Model with Pull-Up Resistors
  // SCL = uio[2], SDA = uio[3]
  // --------------------------------------------------------------------------
  wire master_scl_oe  = uio_oe[2];
  wire master_scl_out = uio_out[2];
  wire master_sda_oe  = uio_oe[3];
  wire master_sda_out = uio_out[3];

  reg  slave_sda_oe = 1'b0;
  reg  slave_sda_out = 1'b1;
  reg  slave_ack_enable = 1'b1;

  wire scl_line = (master_scl_oe && !master_scl_out) ? 1'b0 : 1'b1;
  wire sda_line = ((master_sda_oe && !master_sda_out) || (slave_sda_oe && !slave_sda_out)) ? 1'b0 : 1'b1;

  assign uio_in[7:4] = 4'hF;
  assign uio_in[3]   = sda_line;
  assign uio_in[2]   = scl_line;
  assign uio_in[1:0] = 2'b11;

  // --------------------------------------------------------------------------
  // Behavioral SMBus / PMBus Slave Model with Hardware CRC-8 PEC Engine
  // --------------------------------------------------------------------------
  reg [7:0] rx_bytes [0:3]; // 0: Addr, 1: Cmd, 2: Data, 3: PEC
  reg [3:0] bit_index = 4'd0;
  int byte_count = 0;
  reg in_transaction = 1'b0;
  reg start_seen = 1'b0;
  reg stop_seen = 1'b0;
  reg [7:0] pec_crc = 8'h00;
  reg pec_verified = 1'b0;

  reg [7:0] dut_crc_at_ack [0:3];

  reg prev_sda, prev_scl;
  always @(posedge clk) begin
    prev_sda <= sda_line;
    prev_scl <= scl_line;

    if (scl_line && prev_scl) begin
      if (prev_sda && !sda_line) begin
        // START condition
        in_transaction <= 1'b1;
        start_seen     <= 1'b1;
        byte_count     <= 0;
        bit_index      <= 4'd0;
        slave_sda_oe   <= 1'b0;
        pec_crc        <= 8'h00;
        $display("  [SMBus Slave] START condition detected.");
      end else if (!prev_sda && sda_line) begin
        // STOP condition
        in_transaction <= 1'b0;
        stop_seen      <= 1'b1;
        slave_sda_oe   <= 1'b0;
        $display("  [SMBus Slave] STOP condition detected.");
      end
    end
  end

  // Function to step SMBus CRC-8 (polynomial 0x07: x^8 + x^2 + x + 1)
  function automatic [7:0] step_smbus_crc8(input [7:0] cur_crc, input b);
    reg msb;
    begin
      msb = cur_crc[7] ^ b;
      step_smbus_crc8 = (cur_crc << 1) ^ (msb ? 8'h07 : 8'h00);
    end
  endfunction

  // Byte reception and ACK driving
  always @(posedge clk) begin
    if (in_transaction) begin
      // Sample SDA on SCL rising edge
      if (!prev_scl && scl_line) begin
        if (bit_index < 4'd8) begin
          rx_bytes[byte_count][7 - bit_index[2:0]] <= sda_line;
          pec_crc <= step_smbus_crc8(pec_crc, sda_line);
          bit_index <= bit_index + 4'd1;
        end else if (bit_index == 4'd8) begin
          // 9th clock: ACK bit period
          bit_index <= 4'd0;
          if (byte_count < 4) begin
            dut_crc_at_ack[byte_count] <= dut.u_sbb01.u_galois_crc.crc_reg[7:0];
          end
          $display("  [SMBus Slave] Byte %0d received: 0x%02X (Accumulated CRC: 0x%02X)",
                   byte_count, rx_bytes[byte_count], pec_crc);
          if (byte_count == 3) begin
            // After 4th byte (PEC), residue must be 0x00
            if (pec_crc == 8'h00) begin
              pec_verified <= 1'b1;
              $display("  [SMBus Slave] PEC Check PASSED! CRC-8 residue is 0x00.");
            end else begin
              $display("  [SMBus Slave] PEC Check detected invalid residue: 0x%02X", pec_crc);
            end
          end
          byte_count <= byte_count + 1;
        end
      end

      // Drive ACK on SCL falling edge after 8th data bit (only if slave_ack_enable is true)
      if (prev_scl && !scl_line) begin
        if (bit_index == 4'd8 && slave_ack_enable) begin
          // Drive ACK Low
          slave_sda_oe  <= 1'b1;
          slave_sda_out <= 1'b0;
        end else begin
          // Release ACK
          slave_sda_oe  <= 1'b0;
          slave_sda_out <= 1'b1;
        end
      end
    end
  end

  // --------------------------------------------------------------------------
  // Main Verification Flow
  // --------------------------------------------------------------------------
  initial begin
    int u;
    reg [63:0] ucode_rom [0:255];
    logic [7:0] core_status;

    $display("==================================================================");
    $display("  tb_smbus: SMBus / PMBus with Hardware PEC & NACK Verification");
    $display("==================================================================");

    // Initial reset
    rst_n = 1'b0;
    ui_in = 8'h00;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk); #1;

    // 1. Configure SBB-04 Crossbar, SBB-01 Galois CRC, and SBB-03 Condition Evaluator
    $display("[Step 1] Configuring SBB-04 Open-Drain Crossbar, SBB-01 CRC-8 & COND_PIN...");
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd8);  // 8 clocks per half-period (fast sim)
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

    // SBB-03 Condition Pin: SDA is uio[3] -> select pin 3 for COND_PIN_LOW / HIGH
    host_write_csr(CSR_COND_PIN_SEL, 8'd3);

    // SBB-01 Galois CRC Engine:
    // SMBus PEC Polynomial: x^8 + x^2 + x + 1 -> 0x07
    // Input pin = 3 (uio[3] SDA)
    host_write_csr(CSR_DESER_IN_PIN, 8'd3);
    host_write_csr(CSR_CRC_POLY_B0, 8'h07);
    host_write_csr(CSR_CRC_POLY_B1, 8'h00);
    host_write_csr(CSR_CRC_POLY_B2, 8'h00);
    host_write_csr(CSR_CRC_POLY_B3, 8'h00);
    host_write_csr(CSR_CRC_CONFIG, 8'h07); // width = 8, no reflection
    // Note: SMBus specifies initial CRC seed 0x00. Microcode does not pulse crc_reset;
    // the SBB-01 CRC engine starts at 0x00 from CSR configuration / power-on reset.
    host_write_csr(CSR_CRC_SEED_B0, 8'h00);
    host_write_csr(CSR_CRC_SEED_B1, 8'h00);
    host_write_csr(CSR_CRC_SEED_B2, 8'h00);
    host_write_csr(CSR_CRC_SEED_B3, 8'h00);
    host_write_csr(CSR_CRC_EXPECT_B0, 8'h00); // Expected residue = 0x00
    host_write_csr(CSR_CRC_EXPECT_B1, 8'h00);
    host_write_csr(CSR_CRC_EXPECT_B2, 8'h00);
    host_write_csr(CSR_CRC_EXPECT_B3, 8'h00);

    // Disable CAN and stuffer
    host_write_csr(CSR_LINE_MOD_CONFIG, 8'h00);
    host_write_csr(CSR_STUFFER_CONFIG, 8'h00);
    host_write_csr(CSR_CAN_CTRL, 8'h00);

    // 2. Load compiled smbus_pec.hex into SRAM (131 instructions)
    $display("[Step 2] Loading smbus_pec.hex microcode into SRAM...");
    for (u = 0; u < 256; u = u + 1) ucode_rom[u] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/smbus_pec.hex", ucode_rom);
    for (u = 0; u < 131; u = u + 1) begin
      host_write_sram(8'(u), ucode_rom[u]);
    end

    // 3. Test 1: Normal Transaction with ACK
    $display("[Step 3] Executing SMBus Write Byte with PEC Transaction (ACK expected)...");
    slave_ack_enable = 1'b1;
    host_write_csr(CSR_CORE_CTRL, 8'h01); // RUN

    // Wait until transaction completes
    repeat (4000) @(posedge clk); #1;

    // Verify SMBus Protocol Invariants and PEC
    $display("[Step 4] Verifying Protocol & Hardware PEC CRC-8...");

    if (!start_seen) begin
      $display("FAIL: START condition not detected!");
      $finish(1);
    end
    $display("  [PASS] START condition verified.");

    if (!stop_seen) begin
      $display("FAIL: STOP condition not detected!");
      $finish(1);
    end
    $display("  [PASS] STOP condition verified.");

    if (rx_bytes[0] !== 8'hB4) begin
      $display("FAIL: Slave Address mismatch! Expected 0xB4, got 0x%02X", rx_bytes[0]);
      $finish(1);
    end
    $display("  [PASS] Slave Address 0x5A + W (0xB4) verified.");

    if (rx_bytes[1] !== 8'h21) begin
      $display("FAIL: Command Code mismatch! Expected 0x21, got 0x%02X", rx_bytes[1]);
      $finish(1);
    end
    $display("  [PASS] Command Code 0x21 (VOUT_MARGIN_HIGH) verified.");

    if (rx_bytes[2] !== 8'h5A) begin
      $display("FAIL: Data Byte mismatch! Expected 0x5A, got 0x%02X", rx_bytes[2]);
      $finish(1);
    end
    $display("  [PASS] Data Byte 0x5A (+5%% Margin) verified.");

    if (rx_bytes[3] !== 8'h7B) begin
      $display("FAIL: PEC Byte mismatch! Expected 0x7B, got 0x%02X", rx_bytes[3]);
      $finish(1);
    end
    $display("  [PASS] PEC Byte 0x7B verified.");

    if (!pec_verified) begin
      $display("FAIL: PEC residue verification failed!");
      $finish(1);
    end
    $display("  [PASS] Slave PEC residue exactly 0x00.");

    // Verify DUT SBB-01 Galois CRC-8 dynamically tracked SDA bits
    if (dut_crc_at_ack[0] !== 8'h05 || dut_crc_at_ack[1] !== 8'hFC ||
        dut_crc_at_ack[2] !== 8'h7B || dut_crc_at_ack[3] !== 8'h00) begin
      $display("FAIL: DUT hardware CRC engine did not track SDA! Got [0x%02X, 0x%02X, 0x%02X, 0x%02X], expected [0x05, 0xFC, 0x7B, 0x00]. CSR_DESER_IN_PIN wiring fault!",
               dut_crc_at_ack[0], dut_crc_at_ack[1], dut_crc_at_ack[2], dut_crc_at_ack[3]);
      $finish(1);
    end
    $display("  [PASS] DUT SBB-01 Galois CRC-8 engine tracked SDA dynamically (0x05 -> 0xFC -> 0x7B -> 0x00 residue).");

    host_read_csr(CSR_CORE_STATUS, core_status);
    if (core_status[1] !== 1'b0) begin
      $display("FAIL: Core unexpectedly trapped during ACKed transaction!");
      $finish(1);
    end
    $display("  [PASS] Core executed cleanly without trap (All ACKs valid, PEC residue 0x00).");

    // 4. Test 2: NACK Trap Verification
    $display("[Step 5] Testing NACK Trapping via COND_PIN_HIGH (pin_high) check on SDA...");
    // Reset core
    host_write_csr(CSR_CORE_CTRL, 8'h04); // Reset
    repeat (10) @(posedge clk);
    host_write_csr(CSR_CORE_CTRL, 8'h00);

    // Disable slave ACK (slave leaves SDA high during ACK cycle -> NACK)
    slave_ack_enable = 1'b0;

    // Start core
    host_write_csr(CSR_CORE_CTRL, 8'h01); // RUN
    fork : wait_nack_trap
      begin
        repeat (1000) @(posedge clk);
      end
      begin
        wait (dut.trapped);
        @(posedge clk);
      end
    join_any
    disable wait_nack_trap;
    host_write_csr(CSR_CORE_CTRL, 8'h00); // Stop core

    // Check core status: must have branched to nack_trap and asserted trap!
    host_read_csr(CSR_CORE_STATUS, core_status);
    $display("      CSR_CORE_STATUS after NACK: 0x%02X (trapped=%b)", core_status, core_status[1]);

    if (core_status[1] !== 1'b1) begin
      $display("FAIL: Core failed to trap on NACK!");
      $finish(1);
    end
    $display("  [PASS] NACK trap successfully verified: emulator trapped upon unacknowledged byte.");

    // 5. Test 3: Hardware CRC-8 Residue Mismatch Trapping (Mutation Test)
    $display("[Step 6] Testing PEC CRC-8 Mismatch Trapping with flipped PEC bit (Negative Test)...");
    // Reset core
    host_write_csr(CSR_CORE_CTRL, 8'h04); // Reset
    repeat (10) @(posedge clk);
    host_write_csr(CSR_CORE_CTRL, 8'h00);

    // Corrupt bit 2 of PEC byte in SRAM (PC 100: release SDA high instead of driving low)
    host_write_sram(8'd100, 64'h0000000000102000);
    slave_ack_enable = 1'b1;
    in_transaction = 1'b0; bit_index = 4'd0; byte_count = 0; slave_sda_oe = 1'b0; // slave model back to idle
    repeat (4) @(posedge clk);

    // Start core
    host_write_csr(CSR_CORE_CTRL, 8'h01); // RUN
    fork : wait_trap
      begin
        repeat (3000) @(posedge clk);
      end
      begin
        wait (dut.trapped);
        @(posedge clk);
      end
    join_any
    disable wait_trap;
    host_write_csr(CSR_CORE_CTRL, 8'h00); // Stop core

    // Check core status: microcode must fail crc_valid check and execute trap!
    host_read_csr(CSR_CORE_STATUS, core_status);
    $display("      CSR_CORE_STATUS after corrupted PEC: 0x%02X (trapped=%b)", core_status, core_status[1]);

    if (core_status[1] !== 1'b1) begin
      $display("FAIL: Core failed to trap on corrupted PEC CRC-8 residue mismatch!");
      $finish(1);
    end
    $display("  [PASS] PEC mismatch trap successfully verified: emulator trapped on non-zero CRC residue.");

    // Restore pristine SRAM word 100
    host_write_sram(8'd100, ucode_rom[100]);

    $display("\n==================================================================");
    $display("  REGRESS PASS: tb_smbus");
    $display("==================================================================");
    $finish(0);
  end

endmodule
