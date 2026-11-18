// ============================================================================
// File: sim/regress/tb_usb_ls.sv
// Description: Full-core packet-level regression testbench for USB 1.1
//              Low-Speed (1.5 Mbit/s) Control Setup Transaction on proto_core:
//              - Step 1: 32-bit SETUP Token Packet TX (SYNC=0x80, PID=0x2D,
//                        ADDR=1, ENDP=0, CRC5=0x17) -> NRZI + 2-bit SE0 + 1-bit J EOP
//              - Step 2: 96-bit (3-word auto-chained) DATA0 Packet TX with 0xFF
//                        payload forcing SBB-02 6-ones bit stuffing (96 data bits ->
//                        97 NRZI wire bits) + 2-bit SE0 + 1-bit J EOP
//              - Step 3: Device ACK Handshake Packet RX (SYNC=0x80, PID=0xD2 + SE0)
//                        via SBB-05 edge-resync timer + SBB-02 SYNC hunter & NRZI
//                        decoder -> RX FIFO data word (0xD2) + Layer-1 tagged status
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_usb_ls;
  bit wing_mode;

  localparam int T = 16; // 16 clocks per bit (1.5 Mbit/s @ 24 MHz)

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

  // USB Differential Bus Model:
  // uio[0] = D- (idles High = J in Low-Speed)
  // uio[1] = D+ (idles Low  = J in Low-Speed)
  reg dev_drive = 1'b0;
  reg dev_dm    = 1'b1;
  reg dev_dp    = 1'b0;

  wire bus_dm = uio_oe[0] ? uio_out[0] : (dev_drive ? dev_dm : 1'b1);
  // U12 selects the inverted data leg only while the physical TX_ACTIVE pad is high.
  wire wing_active = uio_oe[7] && uio_out[7];
  wire bus_dp = (wing_mode && wing_active) ? !bus_dm : uio_oe[1] ? uio_out[1] : (dev_drive ? dev_dp : 1'b0);

  assign uio_in = {6'h3F, bus_dp, bus_dm};

  // Host Bus Tasks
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

  logic exp_wire [0:127];
  logic cap_wire [0:127];
  int   n_exp_wire, se0_clks, j_clks, mism, i;
  logic [31:0] setup_word, data_w0, data_w1, data_w2, rx_word, status_word;
  logic is_st;

  // Software reference model: USB 6-ones bit stuffer + NRZI encoder
  task automatic build_expected_usb_wire(
      input  logic [95:0] raw_bits,
      input  int          n_raw_bits,
      output int          n_wire_bits
  );
    int k, ones_run;
    logic nrzi_lvl, bit_val;
    begin
      ones_run = 0;
      nrzi_lvl = 1'b1; // Idle J = 1
      n_wire_bits = 0;
      for (k = 0; k < n_raw_bits; k = k + 1) begin
        bit_val = raw_bits[k];
        nrzi_lvl = bit_val ? nrzi_lvl : ~nrzi_lvl;
        exp_wire[n_wire_bits] = nrzi_lvl;
        n_wire_bits = n_wire_bits + 1;
        if (bit_val) begin
          ones_run = ones_run + 1;
          if (ones_run == 6) begin
            // Insert stuff bit 0 -> toggles NRZI level
            nrzi_lvl = ~nrzi_lvl;
            exp_wire[n_wire_bits] = nrzi_lvl;
            n_wire_bits = n_wire_bits + 1;
            ones_run = 0;
          end
        end else begin
          ones_run = 0;
        end
      end
    end
  endtask

  // Capture transmitted USB wire bits and measure SE0 + J EOP
  task automatic monitor_usb_tx_packet(
      input  int   expected_wire_bits,
      output int   se0_clocks,
      output int   j_clocks
  );
    int b;
    begin
      // Wait for packet transmission start (tx_frame_busy)
      while (!tx_frame_busy) @(posedge clk);
      // Sample in the middle of each bit period
      repeat (T / 2) @(posedge clk);
      for (b = 0; b < expected_wire_bits; b = b + 1) begin
        if (wing_mode && (!wing_active || bus_dp !== !bus_dm))
          $fatal(1, "Wing USB data polarity failed at bit %0d", b);
        cap_wire[b] = bus_dm;
        if (b < expected_wire_bits - 1) repeat (T) @(posedge clk);
      end

      // Wait for SE0 start (D- driven low after tx_frame_busy drops)
      while (!(uio_oe[0] == 1'b1 && bus_dm == 1'b0 && !tx_frame_busy &&
               (!wing_mode || (!wing_active && bus_dp == 1'b0)))) @(posedge clk);
      se0_clocks = 0;
      while (uio_oe[0] == 1'b1 && bus_dm == 1'b0 && bus_dp == 1'b0) begin
        se0_clocks = se0_clocks + 1;
        @(posedge clk);
      end

      // Measure driven J state (uio_oe[0]==1'b1, bus_dm==1, bus_dp==0)
      j_clocks = 0;
      while (uio_oe[0] == 1'b1 && bus_dm == 1'b1 && bus_dp == 1'b0) begin
        j_clocks = j_clocks + 1;
        @(posedge clk);
      end
    end
  endtask

  // Drive a simulated USB Device packet (6-ones stuffer + NRZI + 2-bit SE0 + 1-bit J) onto bus
  task automatic drive_device_usb_packet(input logic [15:0] raw_bits, input int n_bits);
    int k, ones_run;
    logic nrzi_lvl, bit_val;
    begin
      ones_run = 0;
      nrzi_lvl = 1'b1;
      dev_drive = 1'b1;
      for (k = 0; k < n_bits; k = k + 1) begin
        bit_val = raw_bits[k];
        nrzi_lvl = bit_val ? nrzi_lvl : ~nrzi_lvl;
        dev_dm = nrzi_lvl;
        dev_dp = ~nrzi_lvl;
        repeat (T) @(posedge clk);
        if (k < 8) begin
          ones_run = 0; // Destuffer run starts after SYNC lock
        end else if (bit_val) begin
          ones_run = ones_run + 1;
          if (ones_run == 6) begin
            // Insert stuff bit 0 -> toggles NRZI level
            nrzi_lvl = ~nrzi_lvl;
            dev_dm = nrzi_lvl;
            dev_dp = ~nrzi_lvl;
            repeat (T) @(posedge clk);
            ones_run = 0;
          end
        end else begin
          ones_run = 0;
        end
      end
      // 2-bit SE0 EOP
      dev_dm = 1'b0;
      dev_dp = 1'b0;
      repeat (2 * T) @(posedge clk);
      // 1-bit J idle
      dev_dm = 1'b1;
      dev_dp = 1'b0;
      repeat (T) @(posedge clk);
      dev_drive = 1'b0;
    end
  endtask

  initial begin
    $display("==================================================================");
    $display("  tb_usb_ls: USB 1.1 Low-Speed (1.5 Mbit/s) Packet Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    wing_mode = $test$plusargs("TT_PROTO_WING");
    if (wing_mode)
      $readmemh("../hardware/tt-proto-wing/profiles/usb_ls.hex", sram);
    else
      $readmemh("../compiler/proto-asm/examples/usb_ls.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    // Configure Timer 0 and Timer 1 for 16 clocks/bit (reload = T = 16)
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    // Load generated `usb_ls` CRC-16 CSRs (width=16, poly=0x8005, seed=0xFFFF, expect=0x800D, refin=1, refout=1, xorout=1)
    host_write_csr(CSR_CRC_CONFIG, 8'hEF);
    host_write_csr(CSR_CRC_POLY_B0, 8'h05);
    host_write_csr(CSR_CRC_POLY_B1, 8'h80);
    host_write_csr(CSR_CRC_SEED_B0, 8'hFF);
    host_write_csr(CSR_CRC_SEED_B1, 8'hFF);
    host_write_csr(CSR_CRC_EXPECT_B0, 8'h0D);
    host_write_csr(CSR_CRC_EXPECT_B1, 8'h80);
    host_write_csr(CSR_DMA_CTRL, 8'h01);

    // Start Core (executes init block and enters idle_poll)
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (60) @(posedge clk);

    // ------------------------------------------------------------------------
    // Step 1: 32-Bit SETUP Token Packet TX + SE0 EOP
    //   SYNC = 0x80, PID = 0x2D (SETUP), ADDR = 1, ENDP = 0, CRC5 = 0x17
    // ------------------------------------------------------------------------
    $display("[Step 1] Transmitting 32-bit USB SETUP Token Packet + SE0 EOP...");
    setup_word = 32'hBA01_2D80;
    build_expected_usb_wire({64'h0, setup_word}, 32, n_exp_wire);

    fork
      host_push_tx(setup_word);
      monitor_usb_tx_packet(n_exp_wire, se0_clks, j_clks);
    join

    mism = 0;
    for (i = 0; i < n_exp_wire; i = i + 1) begin
      if (cap_wire[i] !== exp_wire[i]) mism = mism + 1;
    end
    check(n_exp_wire == 32 && mism == 0,
          $sformatf("SETUP token NRZI waveform matches all %0d bits (mismatches=%0d)", n_exp_wire, mism));
    check(se0_clks == 2 * T,
          $sformatf("SETUP token EOP drove exact 2-bit SE0 (%0d clocks, expected %0d)", se0_clks, 2 * T));
    check(j_clks == T,
          $sformatf("SETUP token EOP drove exact 1-bit J (%0d clocks, expected %0d)", j_clks, T));

    repeat (20) @(posedge clk);

    // ------------------------------------------------------------------------
    // Step 2: 96-Bit (3-Word Chained) DATA0 Packet TX with 6-Ones Bit Stuffing
    //   Word 0: SYNC=0x80, PID=0xC3 (DATA0), bmRequestType=0x80, bRequest=0x06
    //   Word 1: wValue=0x0100, wIndex=0x00FF (0xFF forces 6-ones bit stuffing!)
    //   Word 2: wLength=0x0008, CRC16=0x947E
    // ------------------------------------------------------------------------
    $display("[Step 2] Transmitting 96-bit Chained DATA0 Packet (with 0xFF 6-ones stuffing)...");
    data_w0 = 32'h0680_C380;
    data_w1 = 32'h00FF_0100;
    data_w2 = 32'h947E_0008;
    build_expected_usb_wire({data_w2, data_w1, data_w0}, 96, n_exp_wire);

    fork
      begin
        host_push_tx(data_w0);
        host_push_tx(data_w1);
        host_push_tx(data_w2);
      end
      monitor_usb_tx_packet(n_exp_wire, se0_clks, j_clks);
    join

    mism = 0;
    for (i = 0; i < n_exp_wire; i = i + 1) begin
      if (cap_wire[i] !== exp_wire[i]) mism = mism + 1;
    end
    check(n_exp_wire == 98 && mism == 0,
          $sformatf("DATA0 3-word chained packet stuffed 96->%0d wire bits with %0d mismatches", n_exp_wire, mism));
    check(se0_clks == 2 * T && j_clks == T,
          $sformatf("DATA0 EOP drove 2-bit SE0 (%0d clks) + 1-bit J (%0d clks)", se0_clks, j_clks));

    repeat (20) @(posedge clk);

    // ------------------------------------------------------------------------
    // Step 3: Device ACK Handshake RX (SYNC=0x80, PID=0xD2 + SE0 EOP)
    // ------------------------------------------------------------------------
    $display("[Step 3] Driving Device ACK Handshake (SYNC=0x80, PID=0xD2 + SE0) into proto_core...");
    drive_device_usb_packet(16'hD280, 16);
    repeat (30) @(posedge clk);

    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word == 32'h0000_00D2,
          $sformatf("RX FIFO Word 0 decoded ACK PID = 0x%02X (is_status=%0b)", rx_word[7:0], is_st));

    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[31:24] == 8'h10 && status_word[14] == 1'b0 && !status_word[10],
          $sformatf("RX FIFO Word 1 is valid PID-only handshake status (0x%08X, crc_valid=0, stuff_err=0)", status_word));

    repeat (20) @(posedge clk);

    // ------------------------------------------------------------------------
    // Step 4: Device Packet RX with 6-Ones Bit Stuffing Removal
    //   SYNC=0x80 followed by byte 0xFF (eight 1s -> inserts stuff bit 0 after
    //   6th 1 -> 9 wire bits after SYNC; SBB-02 destuffer strips the stuff bit
    //   and delivers exact 8-bit 0xFF with stuff_err=0!)
    // ------------------------------------------------------------------------
    $display("[Step 4] Driving Device Bit-Stuffed Packet (SYNC=0x80, Byte=0xFF + stuff bit + SE0)...");
    drive_device_usb_packet(16'hFF80, 16);
    repeat (30) @(posedge clk);

    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word == 32'h0000_00FF,
          $sformatf("RX FIFO destuffed 6-ones packet to exact 0x%02X (is_status=%0b)", rx_word[7:0], is_st));

    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[31:24] == 8'h10 && !status_word[1],
          $sformatf("RX FIFO status word confirms stuff_err=0 (0x%08X)", status_word));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_usb_ls");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_usb_ls (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #5000000;
    $display("REGRESS FAIL: tb_usb_ls (timeout)");
    $finish(1);
  end

endmodule
`default_nettype wire
