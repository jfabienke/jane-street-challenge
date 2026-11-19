// ============================================================================
// File: sim/regress/tb_rp2350_pio_can.sv
// Project: Jane Street Protocol Emulator ASIC / Gowin FPGA Target
// Description: Dual-clock cycle-accurate verification of full-rate CAN 2.0B
//              multi-word streaming with autonomous CRC-15 append and the
//              shared host-side known-state preamble over the Adafruit Metro
//              RP2350 (150.000 MHz) PIO Parallel Host Bus connected to
//              50.143 MHz fpga_top (J3/J4 header pins, SBB-07 §7.3):
//                - RP2350 sys_clk : 150.000 MHz (T = 6.667 ns), PIO 16.8
//                  fractional divider 766/256 = 2.9921875 -> 50.1305 MHz tick,
//                  8-cycle beats (Th = 4, Tl = 4, ~1.28 us / 32-bit word).
//                - FPGA sys_clk   : 50.142857 MHz (rPLL 27 * 13 / 7 MHz).
//              Sub-tests:
//                1. Known-state preamble (KNOWN_STATE_PREAMBLE_MICROCODE)
//                   scrubs wedged RX_RECEIVING deserializer, active periodic
//                   timers, non-empty TX/RX FIFOs, and W1C errors to idle.
//                2. Full-rate 501.4 kbit/s (T = 100) 5-word CAN 2.0B frame:
//                   Words 0..3 preloaded before RUN; Word 5 (tail_word)
//                   streamed over RP2350 PIO in ~2.1 us after RUN -> all 4
//                   destuffed golden RX words match + tag 0x10 (FRAME_OK).
//                3. Maximum-rate 1.003 Mbit/s (T = 50) 5-word CAN 2.0B frame:
//                   all 4 destuffed golden RX words match + tag 0x10 (FRAME_OK).
// ============================================================================

`timescale 1ns/1ps

import proto_pkg::*;

module tb_rp2350_pio_can;

  // --------------------------------------------------------------------------
  // 1. Asynchronous Dual Clock Domains:
  //    - FPGA sys_clk         = 50.142857 MHz (half-period = 9.9715 ns)
  //    - Metro RP2350 sys_clk = 150.000000 MHz (half-period = 3.3333 ns)
  // --------------------------------------------------------------------------
  reg fpga_clk = 1'b0;
  always #9.9715 fpga_clk = ~fpga_clk;

  reg rp2350_clk = 1'b0;
  always #3.3333 rp2350_clk = ~rp2350_clk;

  // RP2350 PIO 16.8 fractional clock divider: 766/256 = 2 + 254/256 = 2.9921875
  // -> 150.000 MHz / 2.9921875 = 50.1305 MHz PIO tick
  reg [15:0] pio_div_acc = 16'd0;
  reg        pio_tick    = 1'b0;
  always @(posedge rp2350_clk) begin
    if (pio_div_acc + 16'd256 >= 16'd766) begin
      pio_div_acc <= pio_div_acc + 16'd256 - 16'd766;
      pio_tick    <= 1'b1;
    end else begin
      pio_div_acc <= pio_div_acc + 16'd256;
      pio_tick    <= 1'b0;
    end
  end

  // --------------------------------------------------------------------------
  // 2. Tang Nano 20K Top-Level Wrapper on J3/J4 Parallel Bus + CAN Loopback
  // --------------------------------------------------------------------------
  wire [5:0] led;
  wire       spi_miso, uart_txd;
  tri1 [7:0] ext_uio; // Recessive pull-up on bus lines when pads are High-Z
  reg  [7:0] pico_ui_in = 8'h00;
  wire [5:0] pico_uo_out;
  reg        wedge_rx_pin = 1'b1;
  reg        drive_wedge  = 1'b0;

  wire rp2350_dreq = led[4]; // Pin 19: HOST_DREQ
  wire rp2350_irq  = led[5]; // Pin 20: IRQ_LINE

  // Pin 25 (ext_uio[0], CAN TX) -> Pin 26 (ext_uio[1], CAN RX), with recessive pull-up when High-Z
  assign ext_uio[1]   = drive_wedge ? wedge_rx_pin : ((ext_uio[0] === 1'bz) ? 1'b1 : ext_uio[0]);
  assign ext_uio[7:2] = 6'b111111;

  fpga_top dut (
      .clk         (fpga_clk),
      .rst_n_btn   (1'b0),
      .retest_btn  (1'b0),
      .led         (led),
      .spi_sclk    (1'b0),
      .spi_cs_n    (1'b1),
      .spi_mosi    (1'b0),
      .spi_miso    (spi_miso),
      .uart_txd    (uart_txd),
      .pico_ui_in  (pico_ui_in),
      .pico_uo_out (pico_uo_out),
      .ext_uio     (ext_uio)
  );

  // Unused top-level indicator wires tied to dummy sink for clean Verilator lint
  wire _unused_ok = &{1'b0, led[3:0], spi_miso, uart_txd, rp2350_irq};

  // --------------------------------------------------------------------------
  // 3. Metro RP2350 PIO 8-Cycle Beat Transport Tasks (PioTimingConfig::rp2350_metro_150mhz)
  // --------------------------------------------------------------------------
  task automatic wait_pio_ticks(input int n);
    int k;
    begin
      for (k = 0; k < n; k = k + 1) begin
        @(posedge rp2350_clk);
        while (!pio_tick) @(posedge rp2350_clk);
      end
    end
  endtask

  task automatic pio_beat(
      input  logic       cmd_data_n,
      input  logic [1:0] tag,
      input  logic [3:0] payload,
      output logic [5:0] sampled_in
  );
    begin
      wait_pio_ticks(1);
      pico_ui_in <= {1'b1, cmd_data_n, tag, payload};
      wait_pio_ticks(4);
      sampled_in = pico_uo_out;
      pico_ui_in <= {1'b0, cmd_data_n, tag, payload};
      wait_pio_ticks(3);
    end
  endtask

  task automatic rp2350_write_csr(input logic [6:0] addr, input logic [7:0] data);
    logic [5:0] dummy;
    begin
      pio_beat(1'b1, 2'b00, 4'b0000, dummy);
      pio_beat(1'b1, 2'b00, addr[3:0], dummy);
      pio_beat(1'b1, 2'b01, {1'b0, addr[6:4]}, dummy);
      pio_beat(1'b0, 2'b00, data[3:0], dummy);
      pio_beat(1'b0, 2'b01, data[7:4], dummy);
    end
  endtask

  task automatic rp2350_read_csr(input logic [6:0] addr, output logic [7:0] data);
    logic [5:0] s0, s1, dummy;
    begin
      pio_beat(1'b1, 2'b10, 4'b0000, dummy);
      pio_beat(1'b1, 2'b00, addr[3:0], dummy);
      pio_beat(1'b1, 2'b01, {1'b0, addr[6:4]}, dummy);
      pio_beat(1'b0, 2'b00, 4'h0, s0);
      pio_beat(1'b0, 2'b00, 4'h0, s1);
      data = {s1[3:0], s0[3:0]};
    end
  endtask

  task automatic rp2350_write_sram(input logic [7:0] pc_addr, input logic [63:0] word);
    logic [5:0] dummy;
    int nib;
    begin
      pio_beat(1'b1, 2'b00, 4'b0001, dummy); // CMD_SRAM_BOOT (RNW=0, TYPE=00001)
      pio_beat(1'b1, 2'b00, pc_addr[3:0], dummy);
      pio_beat(1'b1, 2'b01, pc_addr[7:4], dummy);
      for (nib = 0; nib < 16; nib = nib + 1) begin
        pio_beat(1'b0, {1'b0, nib[0]}, word[nib*4 +: 4], dummy);
      end
    end
  endtask

  task automatic rp2350_enter_tx_stream;
    logic [5:0] dummy;
    begin
      pio_beat(1'b1, 2'b00, 4'b0010, dummy); // CMD_TX_FIFO (RNW=0, TYPE=00010)
    end
  endtask

  task automatic rp2350_stream_tx_word(input logic [31:0] word);
    logic [5:0] dummy;
    int b;
    begin
      // [0] wait 1 gpio 16 (evaluated on PIO clock-enabled tick)
      wait_pio_ticks(1);
      while (!rp2350_dreq) wait_pio_ticks(1);
      // [1] set x, 7 + [2] pull ifempty block (2 PIO ticks before first out pins)
      wait_pio_ticks(2);
      for (b = 0; b < 8; b = b + 1) begin
        pio_beat(1'b0, {1'b0, b[0]}, word[b*4 +: 4], dummy);
      end
    end
  endtask

  task automatic rp2350_enter_rx_stream;
    logic [5:0] dummy;
    begin
      pio_beat(1'b1, 2'b10, 4'b0011, dummy); // CMD_RX_FIFO (RNW=1, TYPE=00011)
    end
  endtask

  task automatic rp2350_stream_rx_word(output logic [31:0] word, output logic is_status);
    logic [5:0]  samp;
    logic [31:0] accum;
    int b;
    begin
      accum = 32'd0;
      // [0] wait 1 gpio 16 (evaluated on PIO clock-enabled tick)
      wait_pio_ticks(1);
      while (!rp2350_dreq) wait_pio_ticks(1);
      // [1] jmp pin frame_status (samples GPIO 15 = pico_uo_out[5] = is_status)
      wait_pio_ticks(1);
      is_status = pico_uo_out[5];
      // [2] set x, 7
      wait_pio_ticks(1);
      for (b = 0; b < 8; b = b + 1) begin
        pio_beat(1'b0, {1'b0, b[0]}, 4'h0, samp);
        accum = accum | ({28'd0, samp[3:0]} << (b * 4));
      end
      word = accum;
      // [7] push block + [8] jmp 0
      wait_pio_ticks(2);
    end
  endtask

  // --------------------------------------------------------------------------
  // 4. Shared Host-Side Known-State Preamble (matching scripts/demo_uart_hardware.py)
  // --------------------------------------------------------------------------
  logic [63:0] scrub [0:13];
  logic [63:0] can_ucode [0:41];
  logic [31:0] words_tx [0:3];
  logic [31:0] exp_rx   [0:3];
  logic [31:0] got_rx   [0:3];

  task automatic rp2350_reset_to_known_state;
    logic [7:0] irq_st;
    logic [31:0] dump_w;
    logic dump_is_st;
    int k;
    begin
      scrub[0]  = 64'd1 << 12;
      scrub[1]  = 64'd1 << 12;
      scrub[2]  = 64'd1 << 12;
      scrub[3]  = 64'd1 << 12;
      scrub[4]  = (64'd69 << 56) | (64'd1 << 44) | (64'd1 << 41) | (64'd1 << 32) | (64'd1 << 17) | (64'd1 << 14);
      scrub[5]  = 64'd1 << 13;
      scrub[6]  = (64'd2 << 32) | (64'h3F << 26);
      scrub[7]  = 64'd0;
      scrub[8]  = (64'h00 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'h12;
      scrub[9]  = (64'h00 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'h10;
      scrub[10] = (64'd1 << 17) | (64'd0 << 16) | (64'd3 << 14);
      scrub[11] = (64'd1 << 17) | (64'd1 << 16) | (64'd3 << 14);
      scrub[12] = (64'd12 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34);
      scrub[13] = 64'd0;

      rp2350_write_csr(7'h00, 8'h04);
      rp2350_write_csr(7'h00, 8'h00);
      rp2350_write_csr(7'h04, 8'h00);
      rp2350_read_csr(7'h05, irq_st);
      rp2350_write_csr(7'h05, 8'hFF);

      for (k = 0; k < 4; k = k + 1) begin
        rp2350_write_csr(7'(8'h30 + 2*k), 8'h00);
        rp2350_write_csr(7'(8'h31 + 2*k), 8'h01);
        rp2350_write_csr(7'(8'h38 + k),   8'(k));
      end
      rp2350_write_csr(7'h3C, 8'h00);
      rp2350_write_csr(7'h3D, 8'h00);
      rp2350_write_csr(7'h3E, 8'h00);
      rp2350_write_csr(7'h3F, 8'h00);

      rp2350_write_csr(7'h0F, 8'h00);
      rp2350_write_csr(7'h18, 8'h00);
      rp2350_write_csr(7'h19, 8'h00);
      rp2350_write_csr(7'h1E, 8'h00);
      rp2350_write_csr(7'h40, 8'h00);
      rp2350_write_csr(7'h41, 8'h80);
      rp2350_write_csr(7'h47, 8'h00);
      rp2350_write_csr(7'h4B, 8'h80);

      rp2350_write_csr(7'h08, 8'd4);
      rp2350_write_csr(7'h09, 8'd0);
      rp2350_write_csr(7'h0A, 8'd0);
      rp2350_write_csr(7'h0B, 8'd4);
      rp2350_write_csr(7'h0C, 8'd0);
      rp2350_write_csr(7'h0D, 8'd0);
      rp2350_write_csr(7'h0E, 8'd0);
      rp2350_write_csr(7'h10, 8'h01);
      rp2350_write_csr(7'h11, 8'd1);
      rp2350_write_csr(7'h12, 8'h11);
      rp2350_write_csr(7'h13, 8'd1);

      for (k = 0; k < 14; k = k + 1) begin
        rp2350_write_sram(8'(k), scrub[k]);
      end
      rp2350_write_csr(7'h00, 8'h01);
      repeat (500) @(posedge fpga_clk);
      rp2350_write_csr(7'h00, 8'h04);
      rp2350_write_csr(7'h00, 8'h00);

      rp2350_write_csr(7'h02, 8'h03);
      repeat (6) @(posedge fpga_clk);
      rp2350_enter_rx_stream();
      for (k = 0; k < 8; k = k + 1) begin
        if (rp2350_dreq) begin
          rp2350_stream_rx_word(dump_w, dump_is_st);
          repeat (4) @(posedge fpga_clk);
        end
      end
      rp2350_write_csr(7'h02, 8'h00);

      rp2350_write_csr(7'h30, 8'h01);
      rp2350_write_csr(7'h31, 8'h04);
      rp2350_write_csr(7'h38, 8'h00);
      rp2350_write_csr(7'h07, 8'h20);
      rp2350_write_csr(7'h07, 8'h00);
      rp2350_read_csr(7'h05, irq_st);
      rp2350_write_csr(7'h05, 8'hFF);
    end
  endtask

  // --------------------------------------------------------------------------
  // 5. Unmodified 42-Word CAN 2.0B Chained CRC-15 Microcode (demo_can_hardware.py)
  // --------------------------------------------------------------------------
  task automatic run_can_full_rate_test(input int t_clks, input int rate_khz);
    logic [63:0] ld_first, ld_chain, ld_crc, ld_tail;
    logic [31:0] tail_word, status_word, rx_w;
    logic        is_st;
    logic [7:0]  core_st, dma_st, st_tag;
    realtime     t_run, t_tail_done;
    int          k, sample_pt;
    begin
      words_tx[0] = 32'h088F_76C6;
      words_tx[1] = 32'h1840_2008;
      words_tx[2] = 32'h0000_0000;
      words_tx[3] = 32'hFFFF_FF80;
      tail_word   = 32'h0000_03FF;

      exp_rx[0]   = 32'h088F_76C6;
      exp_rx[1]   = 32'h1840_2008;
      exp_rx[2]   = 32'h0000_0000;
      exp_rx[3]   = 32'hFFCC_2B00;

      ld_first = (64'd1 << 46) | (64'd1 << 44) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14) | (64'd1 << 42);
      ld_chain = (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 42);
      ld_crc   = (64'd1 << 46) | (64'd1 << 42);
      ld_tail  = (64'd1 << 46) | (64'd1 << 12);

      can_ucode[0]  = (64'd0  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34);
      can_ucode[1]  = 64'd0;
      can_ucode[2]  = ld_first;
      can_ucode[3]  = (64'd3  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34);
      can_ucode[4]  = 64'd0;
      can_ucode[5]  = ld_chain;
      can_ucode[6]  = (64'd6  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34);
      can_ucode[7]  = 64'd0;
      can_ucode[8]  = (64'd8  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34);
      can_ucode[9]  = 64'd0;
      can_ucode[10] = ld_chain;
      can_ucode[11] = (64'd11 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34);
      can_ucode[12] = 64'd0;
      can_ucode[13] = (64'd7  << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_FRAME_LEN);
      can_ucode[14] = (64'd14 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34);
      can_ucode[15] = 64'd0;
      can_ucode[16] = ld_chain;
      can_ucode[17] = (64'd17 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34);
      can_ucode[18] = 64'd0;
      can_ucode[19] = (64'd15 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_FRAME_LEN);
      can_ucode[20] = (64'h51 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_SHIFTER_CTRL);
      can_ucode[21] = ld_crc;
      can_ucode[22] = (64'd22 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34);
      can_ucode[23] = 64'd0;
      can_ucode[24] = (64'h41 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_SHIFTER_CTRL);
      can_ucode[25] = (64'd10 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_FRAME_LEN);
      can_ucode[26] = (64'd26 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34);
      can_ucode[27] = 64'd0;
      can_ucode[28] = ld_tail;
      can_ucode[29] = (64'd29 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34);
      can_ucode[30] = 64'd0;
      can_ucode[31] = (64'h12 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_RX_SHIFTER_CTRL);
      can_ucode[32] = (64'd32 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34);
      can_ucode[33] = 64'd0;
      can_ucode[34] = (64'd39 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd5  << 34);
      can_ucode[35] = 64'd0;
      can_ucode[36] = (64'h02 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_PUSH_RX_STATUS);
      can_ucode[37] = (64'd40 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0  << 34);
      can_ucode[38] = 64'd0;
      can_ucode[39] = (64'h10 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_PUSH_RX_STATUS);
      can_ucode[40] = (64'd40 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0  << 34);
      can_ucode[41] = 64'd0;

      rp2350_reset_to_known_state();

      sample_pt = (t_clks / 2) - 1;
      rp2350_write_csr(CSR_PRESCALER_DIV,    8'd0);
      rp2350_write_csr(CSR_TIMER0_RELOAD_LO, 8'(t_clks & 8'hFF));
      rp2350_write_csr(CSR_TIMER0_RELOAD_HI, 8'((t_clks >> 8) & 8'hFF));
      rp2350_write_csr(CSR_TIMER0_FRAC,      8'd0);
      rp2350_write_csr(CSR_TIMER_SAMPLE_PT,  8'(sample_pt & 8'hFF));
      rp2350_write_csr(CSR_TIMER1_RELOAD_LO, 8'(t_clks & 8'hFF));
      rp2350_write_csr(CSR_TIMER1_RELOAD_HI, 8'((t_clks >> 8) & 8'hFF));
      rp2350_write_csr(CSR_TIMER1_FRAC,      8'd0);

      rp2350_write_csr(CSR_TX_FRAME_LEN,     8'd0);
      rp2350_write_csr(CSR_TX_SHIFTER_CTRL,  8'h41);
      rp2350_write_csr(CSR_STUFFER_CONFIG,   8'h95);
      rp2350_write_csr(CSR_LINE_MOD_CONFIG,  8'h00);

      rp2350_write_csr(CSR_CRC_POLY_B0,      8'h99);
      rp2350_write_csr(CSR_CRC_POLY_B1,      8'h45);
      rp2350_write_csr(CSR_CRC_POLY_B2,      8'h00);
      rp2350_write_csr(CSR_CRC_POLY_B3,      8'h00);
      rp2350_write_csr(CSR_CRC_CONFIG,       8'h4E);

      rp2350_write_csr(CSR_DESER_IN_PIN,     8'd1); // Pin 26 (ext_uio[1]) looped from Pin 25
      rp2350_write_csr(CSR_RX_SHIFTER_CTRL,  8'h52);
      rp2350_write_csr(CSR_RX_FRAME_LEN,     8'd0);
      rp2350_write_csr(CSR_CH0_OUT_SRC,      8'd2);
      rp2350_write_csr(CSR_CH0_OE_SRC,       8'd4);
      rp2350_write_csr(CSR_IO_CROSSBAR_CH0,  8'd0);

      for (k = 0; k < 42; k = k + 1) begin
        rp2350_write_sram(8'(k), can_ucode[k]);
      end

      // Preload Words 0..3 into the 4-word SBB-06 TX FIFO before RUN
      rp2350_write_csr(CSR_DMA_CTRL, 8'h01);
      wait_pio_ticks(6); // Allow CSR_DMA_CTRL write to settle in registered HOST_DREQ
      rp2350_enter_tx_stream();
      for (k = 0; k < 4; k = k + 1) begin
        rp2350_stream_tx_word(words_tx[k]);
      end
      repeat (4) @(posedge fpga_clk);
      if (rp2350_dreq !== 1'b0) begin
        $display("FAIL tb_rp2350_pio_can (T=%0d): HOST_DREQ remained high after 4 preloaded words!", t_clks);
        $finish(1);
      end

      // Start core (RUN = 1) and immediately stream Word 5 (tail_word) via RP2350 PIO
      t_run = $realtime;
      rp2350_write_csr(CSR_CORE_CTRL, 8'h01);
      rp2350_enter_tx_stream();
      rp2350_stream_tx_word(tail_word);
      t_tail_done = $realtime - t_run;

      // Switch to RX DMA flow control and read 4 destuffed words + 1 tagged Layer-1 status word
      rp2350_write_csr(CSR_DMA_CTRL, 8'h03);
      wait_pio_ticks(6); // Allow CSR_DMA_CTRL direction switch to settle in registered HOST_DREQ
      rp2350_enter_rx_stream();
      for (k = 0; k < 4; k = k + 1) begin
        rp2350_stream_rx_word(rx_w, is_st);
        got_rx[k] = rx_w;
        if (is_st || got_rx[k] !== exp_rx[k]) begin
          $display("FAIL tb_rp2350_pio_can (T=%0d): RX word %0d mismatch! is_status=%b got=0x%08X exp=0x%08X",
                   t_clks, k, is_st, got_rx[k], exp_rx[k]);
          $finish(1);
        end
      end

      rp2350_stream_rx_word(status_word, is_st);
      st_tag = status_word[31:24];
      rp2350_read_csr(CSR_CORE_STATUS, core_st);
      rp2350_read_csr(CSR_DMA_STATUS, dma_st);

      if (!is_st || st_tag !== 8'h10 || status_word[14] !== 1'b1 || core_st !== 8'h00 || (dma_st & 8'h78) !== 8'h00) begin
        $display("FAIL tb_rp2350_pio_can (T=%0d): status mismatch! is_st=%b word=0x%08X (tag=0x%02X cv=%b) core=0x%02X dma=0x%02X",
                 t_clks, is_st, status_word, st_tag, status_word[14], core_st, dma_st);
        $finish(1);
      end

      $display("  [PASS] CAN 2.0B %0d kbit/s (T=%0d): 4/4 golden words + status=0x%08X (FRAME_OK, crc_valid=1), tail_word delivered in %0.3f us",
               rate_khz, t_clks, status_word, t_tail_done / 1000.0);
    end
  endtask

  // --------------------------------------------------------------------------
  // 6. Main Test Sequence
  // --------------------------------------------------------------------------
  logic [7:0] chip_id, core_st, dma_st;

  initial begin
    $display("==================================================================");
    $display("  tb_rp2350_pio_can: Metro RP2350 (150 MHz) PIO <-> FPGA CAN 2.0B");
    $display("==================================================================");

    repeat (20) @(posedge fpga_clk);

    rp2350_read_csr(7'h7F, chip_id);
    if (chip_id !== 8'h53) begin
      $display("FAIL tb_rp2350_pio_can: Chip ID 0x%02X != 0x53", chip_id);
      $finish(1);
    end

    // Sub-test 1: Wedge RX deserializer mid-frame (RX_RECEIVING), start both timers
    // periodic, push TX FIFO words, and verify rp2350_reset_to_known_state() scrubs all state.
    drive_wedge = 1'b1;
    wedge_rx_pin = 1'b1;
    rp2350_write_csr(CSR_TIMER0_RELOAD_LO, 8'd20);
    rp2350_write_csr(CSR_TIMER1_RELOAD_LO, 8'd20);
    rp2350_write_csr(CSR_RX_SHIFTER_CTRL, 8'h3A); // Timer 1, auto-arm, auto-push, framing check
    rp2350_write_csr(CSR_RX_FRAME_LEN, 8'd10);
    rp2350_write_csr(CSR_DESER_IN_PIN, 8'd1);
    // Start Timer 0 & Timer 1 periodic and spin
    rp2350_write_sram(8'd0, (64'd1 << 17) | (64'd1 << 14));
    rp2350_write_sram(8'd1, (64'd1 << 17) | (64'd1 << 16) | (64'd1 << 14));
    rp2350_write_sram(8'd2, (64'd2 << 56) | (64'd2 << 54) | (64'd2 << 38));
    rp2350_write_sram(8'd3, 64'd0);
    rp2350_write_csr(CSR_DMA_CTRL, 8'h01);
    rp2350_enter_tx_stream();
    rp2350_stream_tx_word(32'hDEAD_BEEF);
    rp2350_stream_tx_word(32'hCAFE_BABE);
    rp2350_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (10) @(posedge fpga_clk);
    wedge_rx_pin = 1'b0; // Falling edge arms RX deserializer into RX_START_CHECK -> RX_RECEIVING
    repeat (35) @(posedge fpga_clk);
    // Halt & soft-reset ONLY (0x04) first to confirm RX deserializer & timers stay non-idle without scrub
    rp2350_write_csr(CSR_CORE_CTRL, 8'h04);
    rp2350_write_csr(CSR_CORE_CTRL, 8'h00);
    if (dut.u_core.rx_idle_w !== 1'b0 || dut.u_core.tx_fifo_empty !== 1'b0) begin
      $display("FAIL tb_rp2350_pio_can: wedge setup did not leave RX busy / TX FIFO occupied!");
      $finish(1);
    end
    drive_wedge = 1'b0;

    // Now run the shared host-side known-state preamble and verify complete recovery
    rp2350_reset_to_known_state();
    rp2350_read_csr(CSR_CORE_STATUS, core_st);
    rp2350_read_csr(CSR_DMA_STATUS, dma_st);
    if (dut.u_core.rx_idle_w !== 1'b1 ||
        dut.u_core.timer0_running !== 1'b0 ||
        dut.u_core.timer1_running !== 1'b0 ||
        core_st !== 8'h01 ||
        dma_st !== 8'h00) begin
      $display("FAIL tb_rp2350_pio_can: known-state preamble incomplete! rx_idle=%b t0=%b t1=%b core=0x%02X dma=0x%02X",
               dut.u_core.rx_idle_w, dut.u_core.timer0_running, dut.u_core.timer1_running, core_st, dma_st);
      $finish(1);
    end
    $display("  [PASS] Known-state preamble scrubbed wedged RX_RECEIVING, active timers, TX/RX FIFOs & W1C flags.");

    // Sub-test 2: Full-rate 501.4 kbit/s (T = 100 clocks @ 50.143 MHz) CAN 2.0B
    run_can_full_rate_test(100, 501);

    // Sub-test 3: Maximum-rate 1.003 Mbit/s (T = 50 clocks @ 50.143 MHz) CAN 2.0B
    run_can_full_rate_test(50, 1003);

    $display("REGRESS PASS: tb_rp2350_pio_can");
    $finish(0);
  end

  initial begin
    #25_000_000;
    $display("FAIL tb_rp2350_pio_can: simulation timeout!");
    $finish(1);
  end

endmodule
