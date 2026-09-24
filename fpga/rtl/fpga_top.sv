// ============================================================================
// File: fpga/rtl/fpga_top.sv
// Project: Jane Street Protocol Emulator (Tang Nano 20K Bring-Up Target)
// Description: Top-level FPGA wrapper for Tang Nano 20K (Gowin GW2AR-LV18).
//              Integrates core ASIC RTL with Gowin BSRAM macro, internal
//              BL616 SPI shim, and 24 TT pad lines routed to headers.
// ============================================================================

`default_nettype none

import proto_pkg::*;

module fpga_top (
    // Tang Nano 20K Dedicated Hardware Pins
    input  wire        clk,        // Pin 4: 27 MHz crystal oscillator
    input  wire        rst_n_btn,  // Pin 88: Active-low user button S2 (high when pressed)
    input  wire        retest_btn, // Pin 87: Active-high user button S1 (re-triggers BIST)

    // Onboard LEDs (active low on Tang Nano 20K)
    output wire [5:0]  led,        // Pins 20..15

    // BL616 Inter-Chip Link (Tang Nano 20K internal nets)
    input  wire        spi_sclk,   // Pin 13
    input  wire        spi_cs_n,   // Pin 86
    input  wire        spi_mosi,   // Pin 76
    output wire        spi_miso,   // Pin 75
    output wire        uart_txd,   // Pin 69: Routed to BL616 UART RX for IRQ

    // External 2.54mm Header Pins (Protocol Channels Under Test)
    inout  wire [7:0]  ext_uio     // Mapped to free header pins
);

  // --------------------------------------------------------------------------
  // Internal Power-On Reset (POR) + Active-High Button Reset
  // On the Tang Nano 20K (PCB rev 3923), button S2 (pin 88) has an external 1k
  // pull-down to GND (doc/sch.txt). When unpressed, pin 88 is 0; when pressed,
  // it pulls up to +3.3V (1).
  // --------------------------------------------------------------------------
  reg [7:0] por_shift = 8'h00;
  always_ff @(posedge clk) begin
    por_shift <= {por_shift[6:0], 1'b1};
  end

  // System active-low reset: released 8 clocks after power-on, asserted if S2 is pressed
  wire rst_n = por_shift[7] & ~rst_n_btn;

  // --------------------------------------------------------------------------
  // 1. Host Bus Signals (Between SPI Shim and SBB-07)
  // --------------------------------------------------------------------------
  wire [7:0] ui_in;
  wire [7:0] uo_out;

  fpga_spi_shim u_spi_shim (
      .clk         (clk),
      .rst_n       (rst_n),
      .spi_sclk    (spi_sclk),
      .spi_cs_n    (spi_cs_n),
      .spi_mosi    (spi_mosi),
      .spi_miso    (spi_miso),
      .shim_ui_in  (ui_in),
      .shim_uo_out (uo_out),
      .irq_to_mcu  (uart_txd)
  );

  // --------------------------------------------------------------------------
  // 2. Inferred 256x64 Gowin BSRAM Microcode Memory
  // --------------------------------------------------------------------------
  wire        sram_boot_en;
  wire        sram_boot_we;
  wire [7:0]  sram_boot_addr;
  wire [63:0] sram_boot_wdata;
  wire [63:0] sram_boot_rdata;

  wire [7:0]  core_pc;
  wire [63:0] core_ucode;

  // Multiplexed SRAM access (bootloader writes when halted, core reads when running)
  wire        mem_en    = 1'b1;
  wire        mem_we    = sram_boot_en ? sram_boot_we : 1'b0;
  wire [7:0]  mem_addr  = sram_boot_en ? sram_boot_addr : core_pc;
  wire [63:0] mem_wdata = sram_boot_wdata;
  wire [63:0] mem_rdata;

  fpga_sram_macro u_bsram (
      .clk   (clk),
      .en    (mem_en),
      .we    (mem_we),
      .addr  (mem_addr),
      .wdata (mem_wdata),
      .rdata (mem_rdata)
  );

  assign sram_boot_rdata = mem_rdata;
  assign core_ucode      = mem_rdata;

  // --------------------------------------------------------------------------
  // 3. Core Engine-Lets Interconnect
  // --------------------------------------------------------------------------
  // SBB-03 Sequencer Signals
  wire [7:0]  exec_pc;
  wire [63:0] active_ucode;
  wire [7:0]  imm_val;
  wire [1:0]  imm_dest;
  wire [2:0]  next_addr_sel;
  wire [3:0]  cond_code;
  wire [1:0]  loop_ctrl;
  wire [5:0]  branch_target;
  wire        halted;
  wire        trapped;
  wire        step_done;
  wire        cond_met;
  wire [7:0]  loop_cnt;
  wire        illegal_insn_trap;
  wire        in_delay_slot;

  // SBB-05 Timing Signals
  wire        timer0_zero;
  wire        timer1_zero;
  wire        timer0_sample_strobe;
  wire        glitch_pulse_out;
  wire        glitch_trig;
  wire [7:0]  csr_timestamp_b0, csr_timestamp_b1, csr_timestamp_b2, csr_timestamp_b3;
  wire [31:0] freerun_timestamp;
  wire [15:0] timer0_cnt;
  wire [15:0] timer1_cnt;

  // SBB-01 Shift Signals
  wire        timer1_arm_half_bit;
  wire        timer1_arm_full_bit;
  wire        timer1_abort_halt;
  wire [31:0] rx_holding_data;
  wire        rx_fifo_push_req;
  wire        tx_serial_out;
  wire        tx_frame_busy;
  wire        tx_frame_done;
  wire        rx_frame_done;
  wire        crc_valid;
  wire [31:0] crc_out;
  wire        hft_symbol_match;
  wire        rx_overrun;
  wire        rx_framing_err;

  // SBB-07 CSR Outputs
  wire        core_run;
  wire        core_step;
  wire        core_reset;
  wire        trap_ack;
  wire        csr_error_clear;
  wire [7:0]  csr_trap_vector;
  wire [2:0]  csr_cond_pin_sel;
  wire [7:0]  csr_timer0_reload_lo;
  wire [7:0]  csr_timer0_reload_hi;
  wire [7:0]  csr_timer0_frac;
  wire [7:0]  csr_timer1_reload_lo;
  wire [7:0]  csr_timer1_reload_hi;
  wire [7:0]  csr_timer1_frac;
  wire [7:0]  csr_timer_sample_pt;
  wire [7:0]  csr_prescaler_div;
  wire [7:0]  csr_glitch_width;
  wire [7:0]  csr_glitch_trigger;
  wire [7:0]  csr_timestamp_cfg;
  wire [7:0]  csr_tx_shifter_ctrl;
  wire [4:0]  csr_tx_frame_len;
  wire [7:0]  csr_rx_shifter_ctrl;
  wire [4:0]  csr_rx_frame_len;
  wire [2:0]  csr_shift_clk_pin;
  wire        csr_shift_clk_edge;
  wire [2:0]  csr_deser_in_pin;
  wire [7:0]  csr_crc_config;
  wire [7:0]  csr_crc_poly_b0, csr_crc_poly_b1, csr_crc_poly_b2, csr_crc_poly_b3;
  wire [7:0]  csr_crc_seed_b0, csr_crc_seed_b1, csr_crc_seed_b2, csr_crc_seed_b3;
  wire [7:0]  csr_crc_expect_b0, csr_crc_expect_b1, csr_crc_expect_b2, csr_crc_expect_b3;
  wire [7:0]  csr_hft_hash_lo, csr_hft_hash_hi;
  wire        csr_hft_cfg_upper;

  // --------------------------------------------------------------------------
  // SBB-07: DPU Bridge, Host Framer & CSR Bank
  // --------------------------------------------------------------------------
  sbb07_host u_sbb07 (
      .clk                  (clk),
      .rst_n                (rst_n),
      .ui_in                (ui_in),
      .uo_out               (uo_out),

      .tx_fifo_full         (1'b0),
      .tx_fifo_empty        (1'b1),
      .tx_fifo_occ          (2'd0),
      .rx_fifo_full         (1'b0),
      .rx_fifo_empty        (1'b1),
      .rx_fifo_occ          (2'd0),
      .rx_fifo_rdata        (32'h00000000),

      .tx_frame_done        (tx_frame_done),
      .rx_frame_done        (rx_frame_done),
      .stuff_err            (1'b0),
      .rx_overrun           (rx_overrun),
      .tx_underrun          (1'b0),
      .rx_framing_err       (rx_framing_err),

      .core_trapped         (trapped),
      .core_active_ucode    (active_ucode[4:0]),

      .core_run             (core_run),
      .core_step            (core_step),
      .core_reset           (core_reset),
      .trap_ack             (trap_ack),
      .csr_error_clear      (csr_error_clear),

      .sram_boot_en         (sram_boot_en),
      .sram_boot_we         (sram_boot_we),
      .sram_boot_addr       (sram_boot_addr),
      .sram_boot_wdata      (sram_boot_wdata),
      .sram_boot_rdata      (sram_boot_rdata),

      .csr_trap_vector      (csr_trap_vector),
      .csr_cond_pin_sel     (csr_cond_pin_sel),
      .csr_timer0_reload_lo (csr_timer0_reload_lo),
      .csr_timer0_reload_hi (csr_timer0_reload_hi),
      .csr_timer0_frac      (csr_timer0_frac),
      .csr_timer1_reload_lo (csr_timer1_reload_lo),
      .csr_timer1_reload_hi (csr_timer1_reload_hi),
      .csr_timer1_frac      (csr_timer1_frac),
      .csr_timer_sample_pt  (csr_timer_sample_pt),
      .csr_prescaler_div    (csr_prescaler_div),
      .csr_glitch_width     (csr_glitch_width),
      .csr_glitch_trigger   (csr_glitch_trigger),
      .csr_timestamp_cfg    (csr_timestamp_cfg),
      .csr_timestamp_b0     (csr_timestamp_b0),
      .csr_timestamp_b1     (csr_timestamp_b1),
      .csr_timestamp_b2     (csr_timestamp_b2),
      .csr_timestamp_b3     (csr_timestamp_b3),
      .csr_tx_shifter_ctrl  (csr_tx_shifter_ctrl),
      .csr_tx_frame_len     (csr_tx_frame_len),
      .csr_rx_shifter_ctrl  (csr_rx_shifter_ctrl),
      .csr_rx_frame_len     (csr_rx_frame_len),
      .csr_shift_clk_pin    (csr_shift_clk_pin),
      .csr_shift_clk_edge   (csr_shift_clk_edge),
      .csr_deser_in_pin     (csr_deser_in_pin),
      .csr_crc_config       (csr_crc_config),
      .csr_crc_poly_b0      (csr_crc_poly_b0),
      .csr_crc_poly_b1      (csr_crc_poly_b1),
      .csr_crc_poly_b2      (csr_crc_poly_b2),
      .csr_crc_poly_b3      (csr_crc_poly_b3),
      .csr_crc_seed_b0      (csr_crc_seed_b0),
      .csr_crc_seed_b1      (csr_crc_seed_b1),
      .csr_crc_seed_b2      (csr_crc_seed_b2),
      .csr_crc_seed_b3      (csr_crc_seed_b3),
      .csr_crc_expect_b0    (csr_crc_expect_b0),
      .csr_crc_expect_b1    (csr_crc_expect_b1),
      .csr_crc_expect_b2    (csr_crc_expect_b2),
      .csr_crc_expect_b3    (csr_crc_expect_b3),
      .csr_hft_hash_lo      (csr_hft_hash_lo),
      .csr_hft_hash_hi      (csr_hft_hash_hi),
      .csr_hft_cfg_upper    (csr_hft_cfg_upper),

      .ucode_imm_dest       (active_ucode[IMM_DEST_MSB:IMM_DEST_LSB]),
      .ucode_imm            (active_ucode[IMM_MSB:IMM_LSB]),
      .ucode_csr_strobe     (active_ucode[CSR_STROBE_BIT]),
      .ucode_csr_addr       (active_ucode[CSR_ADDR_MSB:CSR_ADDR_LSB]),
      .ucode_dma_req_trig   (active_ucode[DMA_REQ_TRIG_BIT]),
      .ucode_irq_assert     (active_ucode[IRQ_ASSERT_BIT])
  );

  // --------------------------------------------------------------------------
  // SBB-03: Sequencer & Branch Control Logic
  // --------------------------------------------------------------------------
  wire core_rst_n = rst_n & ~core_reset;

  sbb03_seq u_sbb03 (
      .clk               (clk),
      .rst_n             (core_rst_n),
      .core_run          (core_run),
      .single_step       (core_step),
      .instr_word        (core_ucode),
      .trap_ack          (trap_ack),
      .sync_uio_in       (ext_uio),
      .csr_cond_pin_sel  (csr_cond_pin_sel),
      .timer0_zero       (timer0_zero),
      .timer1_zero       (timer1_zero),
      .crc_valid         (crc_valid),
      .tx_fifo_empty     (1'b1),
      .tx_fifo_full      (1'b0),
      .rx_fifo_empty     (1'b1),
      .rx_fifo_full      (1'b0),
      .stuff_err         (1'b0),
      .arb_lost          (1'b0),
      .glitch_trig       (glitch_trig),
      .tx_frame_done     (tx_frame_done),
      .tx_frame_busy     (tx_frame_busy),
      .rx_frame_done     (rx_frame_done),
      .csr_trap_vector   (csr_trap_vector),
      .pc                (core_pc),
      .exec_pc           (exec_pc),
      .active_ucode      (active_ucode),
      .imm_val           (imm_val),
      .imm_dest          (imm_dest),
      .next_addr_sel     (next_addr_sel),
      .cond_code         (cond_code),
      .loop_ctrl         (loop_ctrl),
      .branch_target     (branch_target),
      .halted            (halted),
      .trapped           (trapped),
      .step_done         (step_done),
      .cond_met          (cond_met),
      .loop_cnt          (loop_cnt),
      .illegal_insn_trap (illegal_insn_trap),
      .in_delay_slot     (in_delay_slot)
  );

  // --------------------------------------------------------------------------
  // SBB-05: Timing, Pacing & Fractional-N Baud Subsystem
  // --------------------------------------------------------------------------
  sbb05_time u_sbb05 (
      .clk                  (clk),
      .rst_n                (rst_n),
      .core_paused          (~core_run),
      .ucode_timer_start    (active_ucode[TIMER_START_BIT]),
      .ucode_timer_sel      (active_ucode[TIMER_SEL_BIT]),
      .ucode_timer_mode     (active_ucode[TIMER_MODE_MSB:TIMER_MODE_LSB]),
      .csr_timer0_reload_lo (csr_timer0_reload_lo),
      .csr_timer0_reload_hi (csr_timer0_reload_hi),
      .csr_timer0_frac      (csr_timer0_frac),
      .csr_timer1_reload_lo (csr_timer1_reload_lo),
      .csr_timer1_reload_hi (csr_timer1_reload_hi),
      .csr_timer1_frac      (csr_timer1_frac),
      .csr_timer_sample_pt  (csr_timer_sample_pt),
      .csr_prescaler_div    (csr_prescaler_div),
      .csr_glitch_width     (csr_glitch_width),
      .csr_glitch_trigger   (csr_glitch_trigger),
      .csr_timestamp_cfg    (csr_timestamp_cfg),
      .csr_cond_pin_sel     (csr_cond_pin_sel),
      .sync_uio_in          (ext_uio),
      .timer1_arm_half_bit  (timer1_arm_half_bit),
      .timer1_arm_full_bit  (timer1_arm_full_bit),
      .timer1_abort_halt    (timer1_abort_halt),
      .hft_match            (hft_symbol_match),
      .glitch_arm_strobe    (1'b0),
      .clear_glitch_trig    (1'b0),
      .timer0_zero          (timer0_zero),
      .timer1_zero          (timer1_zero),
      .timer0_sample_strobe (timer0_sample_strobe),
      .glitch_pulse_out     (glitch_pulse_out),
      .glitch_trig          (glitch_trig),
      .csr_timestamp_b0     (csr_timestamp_b0),
      .csr_timestamp_b1     (csr_timestamp_b1),
      .csr_timestamp_b2     (csr_timestamp_b2),
      .csr_timestamp_b3     (csr_timestamp_b3),
      .freerun_timestamp    (freerun_timestamp),
      .timer0_cnt           (timer0_cnt),
      .timer1_cnt           (timer1_cnt)
  );

  // --------------------------------------------------------------------------
  // SBB-01: Shift Datapath, CRC & HFT Match
  // --------------------------------------------------------------------------
  sbb01_shift u_sbb01 (
      .clk                 (clk),
      .rst_n               (rst_n),
      .shift_dir           (active_ucode[SHIFT_DIR_BIT]),
      .shift_en            (active_ucode[SHIFT_EN_BIT]),
      .shift_amt           (active_ucode[SHIFT_AMT_MSB:SHIFT_AMT_LSB]),
      .shift_load          (active_ucode[SHIFT_LOAD_BIT]),
      .crc_en              (active_ucode[CRC_EN_BIT]),
      .crc_reset           (active_ucode[CRC_RESET_BIT]),
      .rx_fifo_push_ucode  (active_ucode[RX_FIFO_PUSH_BIT]),
      .timer0_strobe       (timer0_zero),
      .timer1_strobe       (timer1_zero),
      .sync_uio_in         (ext_uio),
      .timer1_arm_half_bit (timer1_arm_half_bit),
      .timer1_arm_full_bit (timer1_arm_full_bit),
      .timer1_abort_halt   (timer1_abort_halt),
      .tx_fifo_head        (32'h00000000),
      .rx_holding_data     (rx_holding_data),
      .rx_fifo_push_req    (rx_fifo_push_req),
      .csr_crc_poly_b0     (csr_crc_poly_b0),
      .csr_crc_poly_b1     (csr_crc_poly_b1),
      .csr_crc_poly_b2     (csr_crc_poly_b2),
      .csr_crc_poly_b3     (csr_crc_poly_b3),
      .csr_crc_config      (csr_crc_config),
      .csr_crc_seed_b0     (csr_crc_seed_b0),
      .csr_crc_seed_b1     (csr_crc_seed_b1),
      .csr_crc_seed_b2     (csr_crc_seed_b2),
      .csr_crc_seed_b3     (csr_crc_seed_b3),
      .csr_crc_expect_b0   (csr_crc_expect_b0),
      .csr_crc_expect_b1   (csr_crc_expect_b1),
      .csr_crc_expect_b2   (csr_crc_expect_b2),
      .csr_crc_expect_b3   (csr_crc_expect_b3),
      .csr_tx_shifter_ctrl (csr_tx_shifter_ctrl),
      .csr_tx_frame_len    (csr_tx_frame_len),
      .csr_rx_shifter_ctrl (csr_rx_shifter_ctrl),
      .csr_rx_frame_len    (csr_rx_frame_len),
      .csr_shift_clk_pin   (csr_shift_clk_pin),
      .csr_shift_clk_edge  (csr_shift_clk_edge),
      .csr_deser_in_pin    (csr_deser_in_pin),
      .csr_error_clear     (csr_error_clear),
      .csr_hft_hash_lo     (csr_hft_hash_lo),
      .csr_hft_hash_hi     (csr_hft_hash_hi),
      .csr_hft_cfg         ({7'h00, csr_hft_cfg_upper}),
      .tx_serial_out       (tx_serial_out),
      .tx_frame_busy       (tx_frame_busy),
      .tx_frame_done       (tx_frame_done),
      .rx_frame_done       (rx_frame_done),
      .crc_valid           (crc_valid),
      .crc_out             (crc_out),
      .hft_symbol_match    (hft_symbol_match),
      .rx_overrun          (rx_overrun),
      .rx_framing_err      (rx_framing_err)
  );

  // --------------------------------------------------------------------------
  // Default Physical Pin Wiring
  // --------------------------------------------------------------------------
  assign ext_uio[0]   = tx_serial_out; // Channel 0: Serial TX out
  assign ext_uio[7:1] = 7'bzzzzzzz;    // High-Z inputs for other channels

  // --------------------------------------------------------------------------
  // In-Fabric Built-In Self-Test (BIST) Engine (Autonomous Oracle Verification)
  // --------------------------------------------------------------------------
  wire pass_can15;
  wire pass_usb;
  wire pass_eth32;
  wire pass_uart;
  wire pass_frac_baud;
  wire bist_all_pass;
  wire bist_running;

  fpga_oracle_bist u_oracle_bist (
      .clk            (clk),
      .rst_n          (rst_n),
      .retest_btn     (retest_btn),
      .pass_can15     (pass_can15),
      .pass_usb       (pass_usb),
      .pass_eth32     (pass_eth32),
      .pass_uart      (pass_uart),
      .pass_frac_baud (pass_frac_baud),
      .bist_all_pass  (bist_all_pass),
      .bist_running   (bist_running)
  );

  // --------------------------------------------------------------------------
  // Onboard Diagnostic Heartbeat & Oracle Telemetry LEDs (Active-Low on Tang Nano 20K)
  // --------------------------------------------------------------------------
  reg [24:0] hb_cnt;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) hb_cnt <= 25'd0;
    else        hb_cnt <= hb_cnt + 25'd1;
  end

  assign led[0] = ~pass_can15;     // LED0 Solid ON: CAN 2.0B CRC-15 Oracle Verified
  assign led[1] = ~pass_usb;       // LED1 Solid ON: USB 1.1 CRC-5 Oracle Verified
  assign led[2] = ~pass_eth32;     // LED2 Solid ON: Ethernet CRC-32 Oracle Verified
  assign led[3] = ~pass_uart;      // LED3 Solid ON: UART 8E1 Parity Oracle Verified
  assign led[4] = ~hb_cnt[24];     // LED4 Blinking 1 Hz Heartbeat
  assign led[5] = ~bist_all_pass;  // LED5 Solid ON: ALL Oracles Verified (incl Frac-N)

endmodule
