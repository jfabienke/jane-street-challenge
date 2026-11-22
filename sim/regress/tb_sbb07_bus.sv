// ============================================================================
// File: sim/regress/tb_sbb07_bus.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-07 (DPU Bridge, Host Interface & CSR Subsystem)
// Description: Comprehensive Regression & Contract Verification Testbench for SBB-07.
//              Verifies:
//              1. 4-, 6-, and 8-cycle beat sweeps obeying the pad timing contract.
//              2. Registered pad outputs (uo_out[6] DREQ, uo_out[7] IRQ) & pad skew protection.
//              3. Microcode IRQ latching into CSR_IRQ_STATUS[4] (W1C) & DREQ sticky flags.
//              4. Lost-wakeup re-arming on RX FIFO and TX FIFO interrupts.
//              5. Coincident W1C hardware events.
//              6. True W1P single-cycle self-clearing for CSR_TIMESTAMP_CFG[4].
//              7. Multi-word microcode SRAM readback auto-increment and halt-mode port arbitration.
//              8. Tag error rejection and mid-transaction command header resynchronization.
// ============================================================================

`timescale 1ns/1ps

import proto_pkg::*;

module tb_sbb07_bus;

  reg        clk;
  reg        rst_n;

  // Host Bus pins
  reg  [7:0] ui_in;
  wire [7:0] uo_out;

  // Microcode interface
  wire       core_run;
  wire       core_step;
  wire       core_reset;
  reg        core_trapped;
  reg  [4:0] core_active_ucode;
  wire [7:0] csr_trap_vector;
  wire [3:0] csr_cond_pin_sel;
  wire       trap_ack;

  reg        ucode_csr_strobe;
  reg  [6:0] ucode_csr_addr;
  reg  [7:0] ucode_imm;
  reg  [1:0] ucode_imm_dest;
  reg        ucode_irq_assert;
  reg        ucode_dma_req_trig;

  // SRAM interface
  wire        sram_boot_en;
  wire        sram_boot_we;
  wire [7:0]  sram_boot_addr;
  wire [63:0] sram_boot_wdata;
  wire [63:0] sram_boot_rdata;

  // FIFO interface
  wire        tx_fifo_push;
  wire [31:0] tx_fifo_wdata;
  reg         tx_fifo_full;
  reg         tx_fifo_empty;
  reg  [1:0]  tx_fifo_occ;

  wire        rx_fifo_pop;
  reg  [31:0] rx_fifo_rdata;
  reg         rx_fifo_is_status;
  reg         rx_fifo_full;
  reg         rx_fifo_empty;
  reg  [2:0]  rx_fifo_occ;
  wire        status_rx_push;
  wire [31:0] status_rx_wdata;

  // Status & error inputs
  reg        tx_frame_done;
  reg        rx_frame_done;
  reg        crc_valid;
  reg        stuff_err;
  reg        rx_overrun;
  reg        tx_underrun;
  reg        rx_framing_err;
  wire       csr_error_clear;

  // Engine CSR outputs
  wire [7:0] csr_timer0_reload_lo;
  wire [7:0] csr_timer0_reload_hi;
  wire [7:0] csr_timer0_frac;
  wire [7:0] csr_timer1_reload_lo;
  wire [7:0] csr_timer1_reload_hi;
  wire [7:0] csr_timer1_frac;
  wire [7:0] csr_timer_sample_pt;
  wire [7:0] csr_prescaler_div;
  wire [7:0] csr_glitch_width;
  wire [7:0] csr_glitch_trigger;
  wire [7:0] csr_timestamp_cfg;
  wire [7:0] csr_timer_resync;
  wire [6:0] csr_event_latch_ctrl;
  wire       clear_glitch_trig;
  wire       clear_event_latch;
  reg  [7:0] csr_timestamp_b0;
  reg  [7:0] csr_timestamp_b1;
  reg  [7:0] csr_timestamp_b2;
  reg  [7:0] csr_timestamp_b3;

  wire [7:0] csr_tx_shifter_ctrl;
  wire [4:0] csr_tx_frame_len;
  wire [7:0] csr_rx_shifter_ctrl;
  wire [4:0] csr_rx_frame_len;
  wire [2:0] csr_shift_clk_pin;
  wire       csr_shift_clk_edge;
  wire [2:0] csr_deser_in_pin;
  wire [7:0] csr_crc_config;
  wire [7:0] csr_crc_poly_b0;
  wire [7:0] csr_crc_poly_b1;
  wire [7:0] csr_crc_poly_b2;
  wire [7:0] csr_crc_poly_b3;
  wire [7:0] csr_crc_seed_b0;
  wire [7:0] csr_crc_seed_b1;
  wire [7:0] csr_crc_seed_b2;
  wire [7:0] csr_crc_seed_b3;
  wire [7:0] csr_crc_expect_b0;
  wire [7:0] csr_crc_expect_b1;
  wire [7:0] csr_crc_expect_b2;
  wire [7:0] csr_crc_expect_b3;
  wire [7:0] csr_hft_hash_lo;
  wire [7:0] csr_hft_hash_hi;
  wire       csr_hft_cfg_upper;
  wire [7:0] csr_line_mod_config;
  wire [7:0] csr_stuffer_config;
  wire [7:0] csr_can_ctrl;
  wire       host_flag0;
  wire       host_flag1;
  wire [7:0] can_status = 8'h00;
  wire [7:0] can_tec = 8'h00, can_rec = 8'h00;
  wire        sync_locked = 1'b0;
  wire [15:0] csr_sync_pat;
  wire [5:0]  csr_sync_ctrl;
  wire [2:0] csr_ch0_out_src;
  wire [2:0] csr_ch0_oe_src;
  wire [2:0] csr_ch1_out_src;
  wire [2:0] csr_ch1_oe_src;
  wire [2:0] csr_ch2_out_src;
  wire [2:0] csr_ch2_oe_src;
  wire [2:0] csr_ch3_out_src;
  wire [2:0] csr_ch3_oe_src;
  wire [2:0] csr_io_crossbar_ch0;
  wire [2:0] csr_io_crossbar_ch1;
  wire [2:0] csr_io_crossbar_ch2;
  wire [2:0] csr_io_crossbar_ch3;
  wire       csr_io_sync_stages;
  wire [1:0] csr_io_glitch_cfg;
  wire [3:0] csr_io_arb_ctrl;
  wire [1:0] csr_io_spi_mode;
  wire [5:0] rx_last_bit_cnt = 6'd32;

  // Mock SRAM macro model (256x64)
  reg [63:0] mock_sram [0:255];
  always @(posedge clk) begin
    if (sram_boot_en && sram_boot_we) begin
      mock_sram[sram_boot_addr] <= sram_boot_wdata;
    end
  end
  assign sram_boot_rdata = mock_sram[sram_boot_addr];

  // DUT instance
  sbb07_host dut (.*);

  // Clock generation: 50 MHz (20 ns period)
  always #10 clk = ~clk;

  // --------------------------------------------------------------------------
  // Dynamic Paced Host Beat Driver Task
  // Obeying Pad Timing Contract: sample uo_out immediately before strobe deassertion.
  // --------------------------------------------------------------------------
  task automatic host_beat_paced(
      input logic       cmd_data_n,
      input logic [5:0] payload,
      output logic [5:0] egress_sampled,
      input int         high_cycles,
      input int         low_cycles
  );
    begin
      ui_in = {1'b1, cmd_data_n, payload}; // STROBE high
      if (high_cycles > 1) begin
        repeat (high_cycles - 1) @(posedge clk);
      end
      #1; // Settling window
      egress_sampled = uo_out[5:0]; // Sample immediately before deassertion
      @(posedge clk);
      ui_in[7] = 1'b0;             // STROBE low
      repeat (low_cycles) @(posedge clk);
    end
  endtask

  // Paced CSR Write
  task automatic host_write_csr_paced(
      input logic [6:0] addr,
      input logic [7:0] data,
      input int         high_cycles,
      input int         low_cycles
  );
    logic [5:0] dummy;
    begin
      // Beat 1: Command Header (RNW=0, TYPE=CMD_CSR)
      host_beat_paced(1'b1, 6'b000000, dummy, high_cycles, low_cycles);
      // Beat 2: Addr Low Nibble (tag 00)
      host_beat_paced(1'b1, {2'b00, addr[3:0]}, dummy, high_cycles, low_cycles);
      // Beat 3: Addr High Nibble (tag 01)
      host_beat_paced(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy, high_cycles, low_cycles);
      // Beat 4: Data Low Nibble (tag 00)
      host_beat_paced(1'b0, {2'b00, data[3:0]}, dummy, high_cycles, low_cycles);
      // Beat 5: Data High Nibble (tag 01)
      host_beat_paced(1'b0, {2'b01, data[7:4]}, dummy, high_cycles, low_cycles);
    end
  endtask

  // Paced CSR Read
  task automatic host_read_csr_paced(
      input  logic [6:0] addr,
      output logic [7:0] data,
      input  int         high_cycles,
      input  int         low_cycles
  );
    logic [5:0] s0, s1;
    begin
      // Beat 1: Command Header (RNW=1, TYPE=CMD_CSR)
      host_beat_paced(1'b1, 6'b100000, s0, high_cycles, low_cycles);
      // Beat 2: Addr Low Nibble (tag 00)
      host_beat_paced(1'b1, {2'b00, addr[3:0]}, s0, high_cycles, low_cycles);
      // Beat 3: Addr High Nibble (tag 01)
      host_beat_paced(1'b1, {2'b01, 1'b0, addr[6:4]}, s0, high_cycles, low_cycles);
      // Beat 4: Read strobe 1 (samples low nibble)
      host_beat_paced(1'b0, 6'h00, s0, high_cycles, low_cycles);
      // Beat 5: Read strobe 2 (samples high nibble)
      host_beat_paced(1'b0, 6'h00, s1, high_cycles, low_cycles);

      if (s0[5:4] !== 2'b00 || s1[5:4] !== 2'b01) begin
        $display("FAIL tb_sbb07_bus: Read tag mismatch! s0 tag=%b s1 tag=%b", s0[5:4], s1[5:4]);
        $finish;
      end
      data = {s1[3:0], s0[3:0]};
    end
  endtask

  // Helper variables
  logic [7:0] tb_rd_val;
  logic [5:0] tb_dummy;
  logic [63:0] rd_word0, rd_word1;
  integer i;

  initial begin
    $display("=== Starting SBB-07 Advanced Protocol & Bus Timing Regression ===");

    // Initialize all inputs
    clk                = 1'b0;
    rst_n              = 1'b0;
    ui_in              = 8'h00;
    core_trapped       = 1'b0;
    core_active_ucode  = 5'd0;
    ucode_csr_strobe   = 1'b0;
    ucode_csr_addr     = 7'd0;
    ucode_imm          = 8'h00;
    ucode_imm_dest     = 2'd0;
    ucode_irq_assert   = 1'b0;
    ucode_dma_req_trig = 1'b0;
    tx_fifo_full       = 1'b0;
    tx_fifo_empty      = 1'b1;
    tx_fifo_occ        = 2'd0;
    rx_fifo_rdata      = 32'h0;
    rx_fifo_is_status  = 1'b0;
    rx_fifo_full       = 1'b0;
    rx_fifo_empty      = 1'b1;
    rx_fifo_occ        = 3'd0;
    tx_frame_done      = 1'b0;
    rx_frame_done      = 1'b0;
    crc_valid          = 1'b0;
    stuff_err          = 1'b0;
    rx_overrun         = 1'b0;
    tx_underrun        = 1'b0;
    rx_framing_err     = 1'b0;
    csr_timestamp_b0   = 8'hAA;
    csr_timestamp_b1   = 8'hBB;
    csr_timestamp_b2   = 8'hCC;
    csr_timestamp_b3   = 8'hDD;

    // Release reset synchronously
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (5) @(posedge clk);

    // ========================================================================
    // Test 1: Beat Sweeps (>= 6 clock cycles/beat obeying Pad Timing Contract)
    // ========================================================================
    $display("[Test 1] Beat Timing Sweeps (6, 8, and 10 clock cycles/beat, contract >= 6 cycles)...");

    // 6-cycle beats (3 cycles high, 3 cycles low: minimum legal beat length)
    host_write_csr_paced(CSR_TIMER0_RELOAD_LO, 8'h34, 3, 3);
    host_write_csr_paced(CSR_TIMER0_RELOAD_HI, 8'h12, 3, 3);
    host_read_csr_paced(CSR_TIMER0_RELOAD_LO, tb_rd_val, 3, 3);
    if (tb_rd_val !== 8'h34) begin
      $display("FAIL tb_sbb07_bus: 6-cycle beat TIMER0_LO mismatch! Got 0x%02h, expected 0x34", tb_rd_val);
      $finish;
    end
    host_read_csr_paced(CSR_TIMER0_RELOAD_HI, tb_rd_val, 3, 3);
    if (tb_rd_val !== 8'h12) begin
      $display("FAIL tb_sbb07_bus: 6-cycle beat TIMER0_HI mismatch! Got 0x%02h, expected 0x12", tb_rd_val);
      $finish;
    end
    $display("  -> 6-cycle beats (3/3) minimum legal beat verified OK");

    // 8-cycle beats (4 cycles high, 4 cycles low, default RP2040 divider)
    host_write_csr_paced(CSR_TIMER1_RELOAD_LO, 8'h78, 4, 4);
    host_write_csr_paced(CSR_TIMER1_RELOAD_HI, 8'h56, 4, 4);
    host_read_csr_paced(CSR_TIMER1_RELOAD_LO, tb_rd_val, 4, 4);
    if (tb_rd_val !== 8'h78) begin
      $display("FAIL tb_sbb07_bus: 8-cycle beat TIMER1_LO mismatch! Got 0x%02h, expected 0x78", tb_rd_val);
      $finish;
    end
    host_read_csr_paced(CSR_TIMER1_RELOAD_HI, tb_rd_val, 4, 4);
    if (tb_rd_val !== 8'h56) begin
      $display("FAIL tb_sbb07_bus: 8-cycle beat TIMER1_HI mismatch! Got 0x%02h, expected 0x56", tb_rd_val);
      $finish;
    end
    $display("  -> 8-cycle beats (4/4) recommended default divider verified OK");

    // 10-cycle beats (5 cycles high, 5 cycles low)
    host_write_csr_paced(CSR_PRESCALER_DIV, 8'h07, 5, 5);
    host_read_csr_paced(CSR_PRESCALER_DIV, tb_rd_val, 5, 5);
    if (tb_rd_val !== 8'h07) begin
      $display("FAIL tb_sbb07_bus: 10-cycle beat PRESCALER_DIV mismatch! Got 0x%02h, expected 0x07", tb_rd_val);
      $finish;
    end
    host_read_csr_paced(CSR_CHIP_ID_REV, tb_rd_val, 5, 5);
    if (tb_rd_val !== 8'h53) begin
      $display("FAIL tb_sbb07_bus: 10-cycle beat CHIP_ID mismatch! Got 0x%02h, expected 0x53", tb_rd_val);
      $finish;
    end
    $display("  -> 10-cycle beats (5/5) verified OK");

    // ========================================================================
    // Test 2: Registered Pad Outputs & Microcode IRQ/DREQ Sticky Flags
    // ========================================================================
    $display("[Test 2] Verifying Registered Pad Outputs & Microcode IRQ/DREQ Sticky Flags...");

    // Initial pad outputs must be 0
    if (uo_out[7] !== 1'b0 || uo_out[6] !== 1'b0) begin
      $display("FAIL tb_sbb07_bus: IRQ or DREQ pad not low!");
      $finish;
    end

    // Pulse ucode_irq_assert for 1 clock cycle while host is idle
    @(posedge clk);
    #1;
    ucode_irq_assert = 1'b1;
    @(posedge clk);
    #1;
    ucode_irq_assert = 1'b0;
    repeat (2) @(posedge clk);

    // CSR_IRQ_STATUS[4] must be latched (sticky)
    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);
    if (tb_rd_val[4] !== 1'b1) begin
      $display("FAIL tb_sbb07_bus: ucode_irq_assert was not recorded in CSR_IRQ_STATUS[4]! Status=0x%02h", tb_rd_val);
      $finish;
    end

    // Pad IRQ_LINE (uo_out[7]) must be 0 because CSR_IRQ_MASK[4] is 0
    if (uo_out[7] !== 1'b0) begin
      $display("FAIL tb_sbb07_bus: IRQ_LINE asserted while masked!");
      $finish;
    end

    // Unmask microcode IRQ (bit 4)
    host_write_csr_paced(CSR_IRQ_MASK, 8'h10, 4, 4);
    repeat (2) @(posedge clk); // Registered pad takes 1 cycle
    if (uo_out[7] !== 1'b1) begin
      $display("FAIL tb_sbb07_bus: IRQ_LINE did not assert when unmasked!");
      $finish;
    end

    // Acknowledge by writing 1 to CSR_IRQ_STATUS[4] (W1C)
    host_write_csr_paced(CSR_IRQ_STATUS, 8'h10, 4, 4);
    repeat (2) @(posedge clk);
    if (uo_out[7] !== 1'b0) begin
      $display("FAIL tb_sbb07_bus: IRQ_LINE did not deassert after W1C clear!");
      $finish;
    end
    $display("  -> Microcode IRQ sticky recording & W1C verified OK");

    // Microcode DREQ: pulse ucode_dma_req_trig for 1 clock cycle
    @(posedge clk);
    #1;
    ucode_dma_req_trig = 1'b1;
    @(posedge clk);
    #1;
    ucode_dma_req_trig = 1'b0;
    repeat (2) @(posedge clk);

    // uo_out[6] (HOST_DREQ) must assert and remain asserted
    if (uo_out[6] !== 1'b1) begin
      $display("FAIL tb_sbb07_bus: HOST_DREQ did not assert on ucode_dma_req_trig!");
      $finish;
    end
    repeat (20) @(posedge clk);
    if (uo_out[6] !== 1'b1) begin
      $display("FAIL tb_sbb07_bus: HOST_DREQ did not remain sticky!");
      $finish;
    end

    // Host performs a stream transfer: 8 beats to push a word into TX FIFO
    // Beat 1: Command Header CMD_TX_FIFO
    host_beat_paced(1'b1, 6'b000010, tb_dummy, 4, 4);
    // 8 data beats
    for (i = 0; i < 8; i = i + 1) begin
      host_beat_paced(1'b0, {i[0] ? 2'b01 : 2'b00, 4'hA}, tb_dummy, 4, 4);
    end
    repeat (2) @(posedge clk);

    // HOST_DREQ must now be cleared!
    if (uo_out[6] !== 1'b0) begin
      $display("FAIL tb_sbb07_bus: HOST_DREQ did not clear after stream transfer!");
      $finish;
    end
    $display("  -> Microcode DREQ sticky latching & stream clear verified OK");

    // ========================================================================
    // Test 3: Lost-Wakeup Re-Arming on RX and TX IRQs
    // ========================================================================
    $display("[Test 3] Verifying Lost-Wakeup Re-Arming on RX and TX IRQs...");

    // TX Empty at reset:
    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);
    if (tb_rd_val[0] !== 1'b1) begin
      $display("FAIL tb_sbb07_bus: TX empty IRQ bit 0 was not set after reset! Got 0x%02h", tb_rd_val);
      $finish;
    end

    // Clear bit 0 while TX FIFO is STILL empty -> must immediately re-arm!
    host_write_csr_paced(CSR_IRQ_STATUS, 8'h01, 4, 4);
    repeat (2) @(posedge clk);
    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);
    if (tb_rd_val[0] !== 1'b1) begin
      $display("FAIL tb_sbb07_bus: TX empty IRQ did not re-arm when condition persisted! Got 0x%02h", tb_rd_val);
      $finish;
    end

    // Now fill TX FIFO: tx_fifo_empty = 0, clear bit 0 -> must stay clear
    @(posedge clk);
    #1;
    tx_fifo_empty = 1'b0;
    host_write_csr_paced(CSR_IRQ_STATUS, 8'h01, 4, 4);
    repeat (2) @(posedge clk);
    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);
    if (tb_rd_val[0] !== 1'b0) begin
      $display("FAIL tb_sbb07_bus: TX empty IRQ did not stay cleared when not empty!");
      $finish;
    end
    $display("  -> TX FIFO empty reset edge & re-arming verified OK");

    // RX Ready re-arming:
    // Put 2 words into RX FIFO
    @(posedge clk);
    #1;
    rx_fifo_empty = 1'b0;
    rx_fifo_occ   = 2'd2;
    rx_fifo_rdata = 32'h11223344;
    repeat (4) @(posedge clk);

    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);
    if (tb_rd_val[1] !== 1'b1) begin
      $display("FAIL tb_sbb07_bus: RX ready IRQ bit 1 was not set!");
      $finish;
    end

    // Host reads 1 word via CMD_RX_FIFO (8 beats)
    host_beat_paced(1'b1, 6'b100011, tb_dummy, 4, 4); // Header CMD_RX_FIFO (RNW=1)
    for (i = 0; i < 8; i = i + 1) begin
      host_beat_paced(1'b0, 6'h00, tb_dummy, 4, 4);
    end

    // FIFO still has 1 word: rx_fifo_empty remains 0
    rx_fifo_occ = 2'd1;
    rx_fifo_rdata = 32'h55667788;
    repeat (2) @(posedge clk);

    // Host writes W1C to bit 1:
    host_write_csr_paced(CSR_IRQ_STATUS, 8'h02, 4, 4);
    repeat (2) @(posedge clk);

    // Status bit 1 MUST re-arm because RX FIFO is still not empty!
    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);
    if (tb_rd_val[1] !== 1'b1) begin
      $display("FAIL tb_sbb07_bus: Lost wakeup! RX ready did not re-arm after partial drain!");
      $finish;
    end

    // Now drain 2nd word and mark empty
    host_beat_paced(1'b1, 6'b100011, tb_dummy, 4, 4);
    for (i = 0; i < 8; i = i + 1) begin
      host_beat_paced(1'b0, 6'h00, tb_dummy, 4, 4);
    end
    @(posedge clk);
    #1;
    rx_fifo_empty = 1'b1;
    rx_fifo_occ   = 2'd0;
    repeat (2) @(posedge clk);

    // Clear bit 1 -> must stay clear
    host_write_csr_paced(CSR_IRQ_STATUS, 8'h02, 4, 4);
    repeat (2) @(posedge clk);
    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);
    if (tb_rd_val[1] !== 1'b0) begin
      $display("FAIL tb_sbb07_bus: RX ready IRQ did not stay cleared after full drain!");
      $finish;
    end
    $display("  -> RX FIFO lost-wakeup prevention re-arming verified OK");

    // ========================================================================
    // Test 3B: Coincident W1C and Hardware Event Arrival
    // ========================================================================
    $display("[Test 3B] Verifying Coincident W1C and Hardware Event Arrival...");

    // First latch ucode_irq into bit 4
    @(posedge clk); #1;
    ucode_irq_assert = 1'b1;
    @(posedge clk); #1;
    ucode_irq_assert = 1'b0;
    repeat (2) @(posedge clk);

    // ISR reads the status first: W1C acknowledges only events the host has read
    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);
    if (tb_rd_val[4] !== 1'b1) begin
      $display("FAIL tb_sbb07_bus: ucode IRQ not latched before W1C! Status=0x%02h", tb_rd_val);
      $finish;
    end

    // Host starts write to CSR_IRQ_STATUS with data=0x10 (to clear bit 4)
    // Concurrently trigger tx_frame_done on the write cycle
    fork
      begin
        host_write_csr_paced(CSR_IRQ_STATUS, 8'h10, 4, 4);
      end
      begin
        @(posedge dut.u_csr_bank.host_csr_we);
        #1;
        tx_frame_done = 1'b1;
        @(posedge clk);
        #1;
        tx_frame_done = 1'b0;
      end
    join
    repeat (2) @(posedge clk);

    // Verify: bit 4 is cleared, but bit 2 (frame_done) is set!
    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);
    if (tb_rd_val[4] !== 1'b0 || tb_rd_val[2] !== 1'b1) begin
      $display("FAIL tb_sbb07_bus: Coincident W1C lost hardware event! Status=0x%02h", tb_rd_val);
      $finish;
    end
    $display("  -> Coincident W1C event preservation verified OK");

    // ========================================================================
    // Test 3C: Event between the ISR's status read and its W1C write-back
    // (formal/tla SBB07Irq NoSilentLoss; lost on RTL generation G2)
    // ========================================================================
    $display("[Test 3C] Verifying event between status read and W1C is not lost...");
    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);
    host_write_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);   // acknowledge everything seen
    @(posedge clk); #1; ucode_irq_assert = 1'b1; @(posedge clk); #1; ucode_irq_assert = 1'b0;
    repeat (2) @(posedge clk);
    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);    // ISR sees event 1
    if (tb_rd_val[4] !== 1'b1) begin
      $display("FAIL tb_sbb07_bus: ucode IRQ event 1 not latched! Status=0x%02h", tb_rd_val);
      $finish;
    end
    @(posedge clk); #1; ucode_irq_assert = 1'b1; @(posedge clk); #1; ucode_irq_assert = 1'b0;  // event 2
    repeat (2) @(posedge clk);
    // Reading an unrelated CSR must NOT clear irq_since_read (F1 address decode check)
    host_read_csr_paced(CSR_CHIP_ID_REV, tb_rd_val, 4, 4);
    if (tb_rd_val !== 8'h53) begin
      $display("FAIL tb_sbb07_bus: CSR_CHIP_ID_REV readback mismatch! Got 0x%02h", tb_rd_val);
      $finish;
    end
    host_write_csr_paced(CSR_IRQ_STATUS, 8'h10, 4, 4);       // W1C event 1
    repeat (2) @(posedge clk);
    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);
    if (tb_rd_val[4] !== 1'b1) begin
      $display("FAIL tb_sbb07_bus: event raised after the status read was cleared unseen! Status=0x%02h", tb_rd_val);
      $finish;
    end
    host_write_csr_paced(CSR_IRQ_STATUS, 8'h10, 4, 4);       // now seen: W1C clears it
    repeat (2) @(posedge clk);
    host_read_csr_paced(CSR_IRQ_STATUS, tb_rd_val, 4, 4);
    if (tb_rd_val[4] !== 1'b0) begin
      $display("FAIL tb_sbb07_bus: W1C of a seen event did not clear it! Status=0x%02h", tb_rd_val);
      $finish;
    end
    $display("  -> Event between status read and W1C preserved, then cleared once seen OK");

    // ========================================================================
    // Test 4: True W1P for CSR_TIMESTAMP_CFG[4]
    // ========================================================================
    $display("[Test 4] Verifying True W1P Self-Clearing for CSR_TIMESTAMP_CFG[4]...");

    // Write CSR_TIMESTAMP_CFG with bit 4 = 1
    host_write_csr_paced(CSR_TIMESTAMP_CFG, 8'h10, 4, 4);
    repeat (2) @(posedge clk);

    // Bit 4 in csr_timestamp_cfg wire must be 0 (single-cycle pulse)
    if (csr_timestamp_cfg[4] !== 1'b0) begin
      $display("FAIL tb_sbb07_bus: CSR_TIMESTAMP_CFG[4] did not self-clear on wire!");
      $finish;
    end

    // Read back: bit 4 must be 0
    host_read_csr_paced(CSR_TIMESTAMP_CFG, tb_rd_val, 4, 4);
    if (tb_rd_val[4] !== 1'b0) begin
      $display("FAIL tb_sbb07_bus: CSR_TIMESTAMP_CFG[4] read back 1 instead of 0!");
      $finish;
    end
    $display("  -> True W1P single-cycle self-clearing verified OK");

    // ========================================================================
    // Test 5: Multi-Word SRAM Readback Auto-Increment & Single-Step Arbitration
    // ========================================================================
    $display("[Test 5] Verifying Multi-Word SRAM Readback & Single-Step Arbitration...");

    // While core is halted and bus is idle, sram_boot_en MUST be 0
    if (sram_boot_en !== 1'b0) begin
      $display("FAIL tb_sbb07_bus: sram_boot_en is high while bus is idle in halt mode!");
      $finish;
    end

    // Load Word 0 at PC 0x20
    // Beat 1: Command Header (CMD_SRAM, RNW=0)
    host_beat_paced(1'b1, 6'b000001, tb_dummy, 4, 4);
    // Beat 2: Addr Low (0x0, tag 00)
    host_beat_paced(1'b1, 6'b000000, tb_dummy, 4, 4);
    // Beat 3: Addr High (0x2, tag 01)
    host_beat_paced(1'b1, 6'b010010, tb_dummy, 4, 4);
    // 16 data beats for Word 0: 64'h1122334455667788
    for (i = 0; i < 16; i = i + 1) begin
      host_beat_paced(1'b0, {i[0] ? 2'b01 : 2'b00, 4'hA}, tb_dummy, 4, 4);
    end

    // Load Word 1 at PC 0x21 (streaming auto-increment)
    for (i = 0; i < 16; i = i + 1) begin
      host_beat_paced(1'b0, {i[0] ? 2'b01 : 2'b00, 4'hB}, tb_dummy, 4, 4);
    end

    // Pre-populate mock SRAM for readback verification
    mock_sram[8'h20] = 64'h0123456789ABCDEF;
    mock_sram[8'h21] = 64'hFEDCBA9876543210;

    // Start multi-word read at PC 0x20
    // Beat 1: Header (CMD_SRAM, RNW=1)
    host_beat_paced(1'b1, 6'b100001, tb_dummy, 4, 4);
    // Beat 2: Addr Low (0x0, tag 00)
    host_beat_paced(1'b1, 6'b000000, tb_dummy, 4, 4);
    // Beat 3: Addr High (0x2, tag 01)
    host_beat_paced(1'b1, 6'b010010, tb_dummy, 4, 4);

    // Read 16 beats of Word 0
    for (i = 0; i < 16; i = i + 1) begin
      host_beat_paced(1'b0, 6'h00, tb_dummy, 4, 4);
      rd_word0[i*4 +: 4] = tb_dummy[3:0];
    end

    // Continue reading 16 beats for Word 1 without sending a new command
    for (i = 0; i < 16; i = i + 1) begin
      host_beat_paced(1'b0, 6'h00, tb_dummy, 4, 4);
      rd_word1[i*4 +: 4] = tb_dummy[3:0];
    end

    repeat (2) @(posedge clk);

    // Verify word 0 and word 1 data match SRAM contents
    if (rd_word0 !== 64'h0123456789ABCDEF) begin
      $display("FAIL tb_sbb07_bus: Word 0 readback mismatch! Got 0x%016h, expected 0x0123456789ABCDEF", rd_word0);
      $finish;
    end
    if (rd_word1 !== 64'hFEDCBA9876543210) begin
      $display("FAIL tb_sbb07_bus: Word 1 readback mismatch! Got 0x%016h, expected 0xFEDCBA9876543210 (nibble 0 got 0x%01h)",
               rd_word1, rd_word1[3:0]);
      $finish;
    end

    // Verify bootloader PC auto-incremented to 0x22!
    if (dut.u_sram_boot.current_pc !== 8'h22) begin
      $display("FAIL tb_sbb07_bus: Multi-word read did not auto-increment PC! Got 0x%02h, expected 0x22",
               dut.u_sram_boot.current_pc);
      $finish;
    end
    $display("  -> Multi-word SRAM read auto-increment and data verification verified OK");

    // ========================================================================
    // Test 6: Tag Error Rejection & Command Resynchronization
    // ========================================================================
    $display("[Test 6] Verifying Tag Error Rejection & Command Resynchronization...");

    // Send valid command header, then an INVALID tag 11 on address low
    host_beat_paced(1'b1, 6'b000000, tb_dummy, 4, 4); // CMD_CSR write
    host_beat_paced(1'b1, 6'b110000, tb_dummy, 4, 4); // Invalid tag 11!

    // State must be aborted to ST_IDLE
    if (dut.u_framer.state !== 3'd0) begin // ST_IDLE
      $display("FAIL tb_sbb07_bus: Framer did not abort to IDLE on invalid tag!");
      $finish;
    end

    // Mid-transaction resynchronization:
    // Start SRAM write header
    host_beat_paced(1'b1, 6'b000001, tb_dummy, 4, 4);
    host_beat_paced(1'b1, 6'b000000, tb_dummy, 4, 4);
    // Abruptly send a new command header (CMD_CSR read 0x7F)
    host_beat_paced(1'b1, 6'b100000, tb_dummy, 4, 4); // RNW=1, CMD_CSR
    host_beat_paced(1'b1, 6'b001111, tb_dummy, 4, 4); // Addr low 0xF
    host_beat_paced(1'b1, 6'b010111, tb_dummy, 4, 4); // Addr high 0x7
    // Read 2 beats and verify 0x53 (CSR_CHIP_ID_REV)
    host_beat_paced(1'b0, 6'h00, tb_dummy, 4, 4);
    tb_rd_val[3:0] = tb_dummy[3:0];
    host_beat_paced(1'b0, 6'h00, tb_dummy, 4, 4);
    tb_rd_val[7:4] = tb_dummy[3:0];
    if (tb_rd_val !== 8'h53) begin
      $display("FAIL tb_sbb07_bus: Mid-transaction CMD_CSR resync readback mismatch! Got 0x%02h, expected 0x53", tb_rd_val);
      $finish;
    end

    $display("  -> Tag error rejection and command resync verified OK");

    // ========================================================================
    // Test 7: Streaming Multi-Byte CSR Write Auto-Increment & Idle Stray Data Rejection
    // ========================================================================
    $display("[Test 7] Verifying Streaming CSR Write Auto-Increment & Idle Stray Data Rejection...");
    // Write 2 consecutive CSRs (CSR_TIMER0_RELOAD_LO=0x08 -> 0xA5, HI=0x09 -> 0x5A) in one CMD_CSR burst
    host_beat_paced(1'b1, 6'b000000, tb_dummy, 4, 4);               // CMD_CSR write
    host_beat_paced(1'b1, {2'b00, CSR_TIMER0_RELOAD_LO[3:0]}, tb_dummy, 4, 4);
    host_beat_paced(1'b1, {2'b01, 1'b0, CSR_TIMER0_RELOAD_LO[6:4]}, tb_dummy, 4, 4);
    host_beat_paced(1'b0, 6'b00_0101, tb_dummy, 4, 4);              // byte 0 lo = 0x5
    host_beat_paced(1'b0, 6'b01_1010, tb_dummy, 4, 4);              // byte 0 hi = 0xA -> 0xA5 @ 0x08
    host_beat_paced(1'b0, 6'b00_1010, tb_dummy, 4, 4);              // byte 1 lo = 0xA
    host_beat_paced(1'b0, 6'b01_0101, tb_dummy, 4, 4);              // byte 1 hi = 0x5 -> 0x5A @ 0x09
    repeat (2) @(posedge clk);
    host_read_csr_paced(CSR_TIMER0_RELOAD_LO, tb_rd_val, 4, 4);
    if (tb_rd_val !== 8'hA5) begin
      $display("FAIL tb_sbb07_bus: Streaming CSR write byte 0 mismatch! Got 0x%02h, expected 0xA5", tb_rd_val);
      $finish;
    end
    host_read_csr_paced(CSR_TIMER0_RELOAD_HI, tb_rd_val, 4, 4);
    if (tb_rd_val !== 8'h5A) begin
      $display("FAIL tb_sbb07_bus: Streaming CSR write auto-inc byte 1 mismatch! Got 0x%02h, expected 0x5A", tb_rd_val);
      $finish;
    end

    // Egress bus stability check on CMD_CSR READ header falling edge (state == ST_ADDR_WAIT):
    // Start a CSR read of 0x09 (0x5A) and read only beat 0 (low nibble) so uo_out[5:4] == 2'b01 (high nibble).
    // Aborting mid-read with a new CMD_CSR READ header enters ST_ADDR_WAIT and must NOT overwrite uo_out[5:4] to 2'b00.
    host_beat_paced(1'b1, 6'b100000, tb_dummy, 4, 4);
    host_beat_paced(1'b1, {2'b00, CSR_TIMER0_RELOAD_HI[3:0]}, tb_dummy, 4, 4);
    host_beat_paced(1'b1, {2'b01, 1'b0, CSR_TIMER0_RELOAD_HI[6:4]}, tb_dummy, 4, 4);
    host_beat_paced(1'b0, 6'h00, tb_dummy, 4, 4);    // beat 0 -> falling edge loads high nibble (tag 2'b01)
    if (uo_out[5:4] !== 2'b01) begin
      $display("FAIL tb_sbb07_bus: Expected tag 2'b01 after beat 0 of CSR read! Got tag=%b", uo_out[5:4]);
      $finish;
    end
    host_beat_paced(1'b1, 6'b100000, tb_dummy, 4, 4); // CMD_CSR read header -> enters ST_ADDR_WAIT
    if (uo_out[5:4] !== 2'b01) begin
      $display("FAIL tb_sbb07_bus: uo_out[5:4] overwritten prematurely on CMD_CSR READ header! Got tag=%b", uo_out[5:4]);
      $finish;
    end

    // Abort to ST_IDLE with an invalid tag, then send a stray DATA beat (cmd_data_n=0, payload=CMD_TX_FIFO)
    host_beat_paced(1'b1, 6'b000000, tb_dummy, 4, 4);
    host_beat_paced(1'b1, 6'b110000, tb_dummy, 4, 4); // Invalid tag -> ST_IDLE
    if (dut.u_framer.state !== 3'd0) begin
      $display("FAIL tb_sbb07_bus: Expected ST_IDLE before stray data test!");
      $finish;
    end
    host_beat_paced(1'b0, 6'b000010, tb_dummy, 4, 4); // Stray DATA beat with payload=CMD_TX_FIFO
    if (dut.u_framer.state !== 3'd0) begin
      $display("FAIL tb_sbb07_bus: Framer left ST_IDLE on stray DATA beat! state=%0d", dut.u_framer.state);
      $finish;
    end
    $display("  -> Streaming CSR write auto-increment & idle stray-data rejection verified OK");

    $display("REGRESS PASS: tb_sbb07_bus");
    $finish;
  end

endmodule
