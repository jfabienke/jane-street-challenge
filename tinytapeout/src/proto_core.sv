// ============================================================================
// File: rtl/proto_core.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Description: Unified Core Integration & Interconnect Module.
//              Single-sources all wiring between SBB-01, SBB-03, SBB-04,
//              SBB-05, SBB-06 and SBB-07, including microcode field slicing,
//              core reset gating, SRAM boot/core arbitration, the SBB-04 pad
//              interface and the SBB-06 FIFOs.
//              Instantiated identically by ASIC top level and FPGA target.
// ============================================================================

`default_nettype none

import proto_pkg::*;

module proto_core (
    input  wire        clk,
    input  wire        rst_n,

    // Host Bus Interface (from ASIC pads or FPGA SPI shim)
    input  wire [7:0]  ui_in,
    output wire [7:0]  uo_out,

    // External Protocol Channels (standard unidirectional ports)
    input  wire [7:0]  uio_in,
    output wire [7:0]  uio_out,
    output wire [7:0]  uio_oe,

    // SRAM Memory Macro Interface (256x64)
    output wire        mem_en,
    output wire        mem_we,
    output wire [7:0]  mem_addr,
    output wire [63:0] mem_wdata,
    input  wire [63:0] mem_rdata,

    // Core Observability & Diagnostics
    output wire        core_run,
    output wire        trapped,
    output wire        halted,
    output wire [7:0]  exec_pc,
    output wire        tx_serial_out,
    output wire        tx_frame_busy,
    output wire        tx_frame_done
);

  // --------------------------------------------------------------------------
  // 1. SRAM Bootloader / Core Execution Arbitration
  // --------------------------------------------------------------------------
  wire        sram_boot_en;
  wire        sram_boot_we;
  wire [7:0]  sram_boot_addr;
  wire [63:0] sram_boot_wdata;
  wire [63:0] sram_boot_rdata = mem_rdata;

  wire [7:0]  core_pc;
  wire [63:0] core_ucode      = mem_rdata;

  assign mem_en    = 1'b1;
  assign mem_we    = sram_boot_en ? sram_boot_we : 1'b0;
  assign mem_addr  = sram_boot_en ? sram_boot_addr : core_pc;
  assign mem_wdata = sram_boot_wdata;

  // --------------------------------------------------------------------------
  // 2. SBB-06 Split TX/RX Staging FIFOs (4 x 32 bit each, instantiated below)
  // --------------------------------------------------------------------------
  wire [63:0] active_ucode;
  wire [63:0] current_ucode;

  wire        tx_fifo_push;      // SBB-07 framer: CMD_TX_FIFO word complete
  wire [31:0] tx_fifo_wdata;
  wire [31:0] tx_fifo_head;
  wire        tx_fifo_empty;
  wire        tx_fifo_full;
  wire [2:0]  tx_fifo_occ;
  wire        tx_underrun;

  wire        rx_fifo_pop;       // SBB-07 framer: CMD_RX_FIFO word read
  wire [31:0] rx_fifo_head;
  wire        rx_fifo_head_is_status; // SBB-06: 1=tagged status word, 0=payload data
  wire        rx_fifo_empty;
  wire        rx_fifo_full;
  wire [2:0]  rx_fifo_occ;
  wire        rx_fifo_overflow;
  wire        status_rx_push;    // SBB-07 -> SBB-06: push tagged status word
  wire [31:0] status_rx_wdata;   // SBB-07 -> SBB-06: packed 32-bit status word

  // --------------------------------------------------------------------------
  // 3. Inter-Module Routing Signals
  // --------------------------------------------------------------------------
  // SBB-03 Sequencer Signals
  wire [7:0]  imm_val;
  wire [1:0]  imm_dest;
  wire [2:0]  next_addr_sel;
  wire [3:0]  cond_code;
  wire [1:0]  loop_ctrl;
  wire [5:0]  branch_target;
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
  wire        rx_auto_push;
  wire        rx_frame_done;
  wire        crc_valid;
  wire [31:0] crc_out;
  wire        hft_symbol_match;
  wire        rx_overrun;
  wire        rx_framing_err;

  // SBB-07 CSR Outputs
  wire        core_step;
  wire        core_reset;
  wire        trap_ack;
  wire        csr_error_clear;
  wire [7:0]  csr_trap_vector;
  wire [3:0]  csr_cond_pin_sel;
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
  wire [7:0]  csr_timer_resync;
  wire [6:0]  csr_event_latch_ctrl;
  wire        clear_glitch_trig;
  wire        clear_event_latch;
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

  // SBB-04 CSRs (channel x in bits [3x+2:3x])
  wire [11:0] csr_out_src;
  wire [11:0] csr_oe_src;
  wire [11:0] csr_xbar;
  wire        csr_io_sync_stages;
  wire [1:0]  csr_io_glitch_cfg;
  wire [3:0]  csr_io_arb_ctrl;
  wire [1:0]  csr_io_spi_mode;
  wire [7:0]  csr_line_mod_config;
  wire [7:0]  csr_stuffer_config;

  // SBB-01 <-> SBB-02 line coding / stuffing interface
  wire        stuff_err;
  wire        line_coder_out;
  wire        stuff_insert, stuff_bit, tx_prev_stuff;
  wire        tx_ev_any, tx_ev_auto, tx_ev_term, tx_next_out, tx_next_auto;
  wire        tx_frame_start, tx_chain_load, tx_chain_xfer, tx_hold_full, sbb02_sof_sync;
  wire        host_flag0, host_flag1;
  wire        bit_monitor_err;
  wire        event_latch;
  wire        timer0_running;
  wire        timer1_running;
  wire        sync_crc_reset;
  wire [15:0] csr_sync_pat;
  wire [5:0]  csr_sync_ctrl;
  wire        sync_hit, sync_locked;
  wire        rx_pin_raw, rx_strobe_raw, rx_idle_w;
  wire        rx_dec_data, rx_dec_strobe, rx_manch_mode, rx_dec_abort;
  wire        arb_lost;
  wire        tx_last_bit;
  wire [5:0]  rx_last_bit_cnt;
  wire        auto_tx_pop;

  reg         rx_sampled_bit;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n)
      rx_sampled_bit <= 1'b0;
    else if (rx_dec_strobe)
      rx_sampled_bit <= rx_dec_data;
  end

  // In-flight TX chain commands encoded in CSR_TX_FRAME_LEN (0x11) writes with imm[7]=1:
  //   0x8F (imm[7:6]=2'b10, imm[4]=0): chain 15-bit CRC unconditionally
  //   0x9F (imm[7:6]=2'b10, imm[4]=1): chain 15-bit CRC when !rx_sampled_bit (DLC[0]==0)
  //   0xCA (imm[7:6]=2'b11):           chain 10-bit recessive tail (0x3FF, stuff_en=0)
  (* keep *) wire raw_tx_len_wr   = (current_ucode[CSR_ADDR_MSB:CSR_ADDR_LSB] == CSR_TX_FRAME_LEN);
  (* keep *) wire raw_crc_chain   = raw_tx_len_wr && (current_ucode[IMM_LSB+7:IMM_LSB+6] == 2'b10) &&
                                    (!current_ucode[IMM_LSB+4] || !rx_sampled_bit);
  (* keep *) wire raw_tail_chain  = raw_tx_len_wr && (current_ucode[IMM_LSB+7:IMM_LSB+6] == 2'b11);
  wire tx_crc_chain_req  = active_ucode[CSR_STROBE_BIT] && raw_crc_chain;
  wire tx_tail_chain_req = active_ucode[CSR_STROBE_BIT] && raw_tail_chain;
  wire [4:0] tx_chain_len = {1'b0, current_ucode[IMM_LSB+3:IMM_LSB]};

  // --------------------------------------------------------------------------
  // SBB-07: Host Interface, DPU Bridge & CSR Bank
  // --------------------------------------------------------------------------
  sbb07_host #(
      .TX_FIFO_DEPTH        (4),
      .RX_FIFO_DEPTH        (4)
  ) u_sbb07 (
      .clk                  (clk),
      .rst_n                (rst_n),
      .ui_in                (ui_in),
      .uo_out               (uo_out),

      .tx_fifo_full         (tx_fifo_full),
      .tx_fifo_empty        (tx_fifo_empty),
      .tx_fifo_occ          (tx_fifo_occ),
      .tx_fifo_push         (tx_fifo_push),
      .tx_fifo_wdata        (tx_fifo_wdata),

      .rx_fifo_full         (rx_fifo_full),
      .rx_fifo_empty        (rx_fifo_empty),
      .rx_fifo_occ          (rx_fifo_occ),
      .rx_fifo_pop          (rx_fifo_pop),
      .rx_fifo_rdata        (rx_fifo_head),
      .rx_fifo_is_status    (rx_fifo_head_is_status),
      .status_rx_push       (status_rx_push),
      .status_rx_wdata      (status_rx_wdata),

      .tx_frame_done        (tx_frame_done),
      .rx_frame_done        (rx_frame_done),
      .crc_valid            (crc_valid),
      .stuff_err            (stuff_err),
      .sync_locked          (sync_locked),
      .rx_overrun           (rx_overrun | rx_fifo_overflow),
      .tx_underrun          (tx_underrun),
      .rx_framing_err       (rx_framing_err),
      .rx_last_bit_cnt      (rx_last_bit_cnt),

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
      .csr_timer_resync     (csr_timer_resync),
      .csr_event_latch_ctrl (csr_event_latch_ctrl),
      .clear_glitch_trig    (clear_glitch_trig),
      .clear_event_latch    (clear_event_latch),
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
      .csr_ch0_out_src      (csr_out_src[2:0]),
      .csr_ch0_oe_src       (csr_oe_src[2:0]),
      .csr_ch1_out_src      (csr_out_src[5:3]),
      .csr_ch1_oe_src       (csr_oe_src[5:3]),
      .csr_ch2_out_src      (csr_out_src[8:6]),
      .csr_ch2_oe_src       (csr_oe_src[8:6]),
      .csr_ch3_out_src      (csr_out_src[11:9]),
      .csr_ch3_oe_src       (csr_oe_src[11:9]),
      .csr_io_crossbar_ch0  (csr_xbar[2:0]),
      .csr_io_crossbar_ch1  (csr_xbar[5:3]),
      .csr_io_crossbar_ch2  (csr_xbar[8:6]),
      .csr_io_crossbar_ch3  (csr_xbar[11:9]),
      .csr_io_sync_stages   (csr_io_sync_stages),
      .csr_io_glitch_cfg    (csr_io_glitch_cfg),
      .csr_io_arb_ctrl      (csr_io_arb_ctrl),
      .csr_io_spi_mode      (csr_io_spi_mode),
      .csr_line_mod_config  (csr_line_mod_config),
      .csr_stuffer_config   (csr_stuffer_config),
      .host_flag0           (host_flag0),
      .host_flag1           (host_flag1),
      .csr_sync_pat         (csr_sync_pat),
      .csr_sync_ctrl        (csr_sync_ctrl),

      .ucode_imm_dest       (active_ucode[IMM_DEST_MSB:IMM_DEST_LSB]),
      .ucode_imm            (current_ucode[IMM_MSB:IMM_LSB]),
      .ucode_csr_strobe     (active_ucode[CSR_STROBE_BIT]),
      .ucode_csr_addr       (current_ucode[CSR_ADDR_MSB:CSR_ADDR_LSB]),
      .ucode_dma_req_trig   (active_ucode[DMA_REQ_TRIG_BIT]),
      .ucode_irq_assert     (active_ucode[IRQ_ASSERT_BIT])
  );

  // --------------------------------------------------------------------------
  // SBB-04: I/O Conditioning & Crossbar (synchronized, filtered pins in;
  // 4 logical channels out to uio[7:0])
  // --------------------------------------------------------------------------
  wire [7:0] sync_uio_in;
  wire core_rst_n = rst_n & ~core_reset;

  sbb04_io u_sbb04 (
      .clk                  (clk),
      .rst_n                (rst_n),
      .core_rst_n           (core_rst_n),
      .uio_in               (uio_in),
      .uio_out              (uio_out),
      .uio_oe               (uio_oe),
      .pins_in              (sync_uio_in),
      .csr_io_sync_stages   (csr_io_sync_stages),
      .csr_io_glitch_cfg    (csr_io_glitch_cfg),
      .csr_out_src          (csr_out_src),
      .csr_oe_src           (csr_oe_src),
      .csr_xbar             (csr_xbar),
      .csr_io_arb_ctrl      (csr_io_arb_ctrl),
      .csr_io_spi_mode      (csr_io_spi_mode),
      .csr_deser_in_pin     (csr_deser_in_pin),
      .ucode_pin_out        (active_ucode[PIN_OUT_MSB:PIN_OUT_LSB]),
      .ucode_pin_oe         (active_ucode[PIN_OE_MSB:PIN_OE_LSB]),
      .ucode_shift_load     (tx_frame_start),                       // frame start only (chained words keep ARB_LOST / SPI phase)
      .ucode_timer0_start   (active_ucode[TIMER_START_BIT] & ~current_ucode[TIMER_SEL_BIT]),
      .tx_serial_out        (tx_serial_out),
      .line_coder_out       (line_coder_out),
      .tx_frame_busy        (tx_frame_busy),
      .tx_last_bit          (tx_last_bit),
      .timer0_strobe        (timer0_zero),
      .glitch_pulse         (glitch_pulse_out),
      .timer0_sample_strobe (timer0_sample_strobe),
      .arb_lost             (arb_lost),
      .bit_monitor_err      (bit_monitor_err),
      .tx_mon               ()
  );

  // --------------------------------------------------------------------------
  // SBB-03: Sequencer & Microcode Execution Engine
  // --------------------------------------------------------------------------
  // During an active stuffed RX or TX frame ((!rx_gate || tx_frame_busy) && !pin_latch_drv0),
  // Timer 1 pacing steps on destuffed bits (rx_dec_strobe); between frames or while driving an
  // ACK/error/overload flag on pad 0 via pin_latch, it steps on raw Timer 1 strobes.
  wire rx_gate;
  wire pin_latch_drv0 = uio_oe[0] && !uio_out[0] && !tx_frame_busy;
  (* keep *) wire seq_t1_use_dec = csr_stuffer_config[4] && (csr_stuffer_config[3:0] != 4'd0) && (!rx_gate || tx_frame_busy) && !pin_latch_drv0;
  (* keep *) wire seq_timer1_zero = seq_t1_use_dec ? rx_dec_strobe : timer1_zero;

  sbb03_seq u_sbb03 (
      .clk               (clk),
      .rst_n             (core_rst_n),
      .core_run          (core_run),
      .single_step       (core_step),
      .instr_word        (core_ucode),
      .trap_ack          (trap_ack),
      .sync_uio_in       (sync_uio_in),
      .csr_cond_pin_sel  (csr_cond_pin_sel),
      .timer0_zero       (timer0_zero),
      .timer1_zero       (seq_timer1_zero),
      .crc_valid         (crc_valid),
      .tx_fifo_empty     (tx_fifo_empty),
      .tx_fifo_full      (tx_fifo_full),
      .rx_fifo_empty     (rx_fifo_empty),
      .rx_fifo_full      (rx_fifo_full),
      .stuff_err         (stuff_err),
      .arb_lost          (arb_lost),
      .glitch_trig       (glitch_trig),
      .tx_frame_done     (csr_tx_shifter_ctrl[6] ? tx_hold_full : tx_frame_done),  // chain mode: next-word register full
      .tx_frame_busy     (tx_frame_busy),
      .rx_frame_done     (rx_frame_done),
      .rx_sampled_bit    (rx_sampled_bit),
      .bit_monitor_err   (bit_monitor_err),
      .event_latch       (event_latch),
      .host_flag0        (host_flag0),
      .host_flag1        (host_flag1),
      .timer0_running    (timer0_running),
      .timer1_running    (timer1_running),
      .sync_locked       (sync_locked),
      .rx_field_val      (rx_holding_data[7:0]),
      .csr_trap_vector   (csr_trap_vector),
      .pc                (core_pc),
      .exec_pc           (exec_pc),
      .active_ucode      (active_ucode),
      .current_ucode     (current_ucode),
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
  // SBB-05: Timing, Pacing & Fractional-N Baud Generator
  // --------------------------------------------------------------------------
  sbb05_time u_sbb05 (
      .clk                  (clk),
      .rst_n                (rst_n),
      .core_paused          (~core_run),
      .ucode_timer_start    (active_ucode[TIMER_START_BIT]),
      .ucode_timer_sel      (current_ucode[TIMER_SEL_BIT]),
      .ucode_timer_mode     (current_ucode[TIMER_MODE_MSB:TIMER_MODE_LSB]),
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
      .csr_timer_resync     (csr_timer_resync),
      .csr_event_latch_ctrl (csr_event_latch_ctrl),
      .csr_cond_pin_sel     (csr_cond_pin_sel),
      .csr_deser_in_pin     (csr_deser_in_pin),
      .sync_uio_in          (sync_uio_in),
      .tx_frame_busy        (tx_frame_busy),
      .timer1_arm_half_bit  (timer1_arm_half_bit | sbb02_sof_sync),  // SBB-01 start edge or SBB-02 CAN SOF
      .timer1_arm_full_bit  (timer1_arm_full_bit),
      .timer1_abort_halt    (timer1_abort_halt),
      // Timestamp "SFD" source: the RX sync-word match while the detector is
      // on, otherwise the RX start edge / CAN SOF (as before).
      .sfd_event            (csr_sync_ctrl[0] ? sync_hit : (timer1_arm_half_bit | sbb02_sof_sync)),
      .hft_match            (hft_symbol_match),
      .glitch_arm_strobe    (1'b0),
      .clear_glitch_trig    (clear_glitch_trig),
      .clear_event_latch    (clear_event_latch),
      .timer0_zero          (timer0_zero),
      .timer1_zero          (timer1_zero),
      .timer0_sample_strobe (timer0_sample_strobe),
      .glitch_pulse_out     (glitch_pulse_out),
      .glitch_trig          (glitch_trig),
      .event_latch          (event_latch),
      .timer0_running       (timer0_running),
      .timer1_running       (timer1_running),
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
      .shift_dir           (current_ucode[SHIFT_DIR_BIT]),
      .shift_en            (active_ucode[SHIFT_EN_BIT]),
      .shift_amt           (current_ucode[SHIFT_AMT_MSB:SHIFT_AMT_LSB]),
      .shift_load          (active_ucode[SHIFT_LOAD_BIT]),
      .crc_en              (active_ucode[CRC_EN_BIT]),
      .crc_reset           (active_ucode[CRC_RESET_BIT]),
      .sync_crc_reset      (sync_crc_reset),
      .rx_fifo_push_ucode  (active_ucode[RX_FIFO_PUSH_BIT]),
      .timer0_strobe       (timer0_zero),
      .timer1_strobe       (timer1_zero),
      .sync_uio_in         (sync_uio_in),
      .timer1_arm_half_bit (timer1_arm_half_bit),
      .timer1_arm_full_bit (timer1_arm_full_bit),
      .timer1_abort_halt   (timer1_abort_halt),
      .tx_fifo_head        (tx_fifo_head),
      .rx_holding_data     (rx_holding_data),
      .rx_fifo_push_req    (rx_fifo_push_req),
      .rx_auto_push        (rx_auto_push),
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
      .arb_lost            (arb_lost),
      .tx_fifo_empty       (tx_fifo_empty),
      .tx_crc_chain_req    (tx_crc_chain_req),
      .tx_tail_chain_req   (tx_tail_chain_req),
      .tx_chain_len        (tx_chain_len),
      .auto_tx_pop         (auto_tx_pop),
      .tx_serial_out       (tx_serial_out),
      .tx_frame_busy       (tx_frame_busy),
      .tx_frame_done       (tx_frame_done),
      .tx_last_bit         (tx_last_bit),
      .rx_frame_done       (rx_frame_done),
      .crc_valid           (crc_valid),
      .crc_out             (crc_out),
      .hft_symbol_match    (hft_symbol_match),
      .rx_overrun          (rx_overrun),
      .rx_framing_err      (rx_framing_err),
      .rx_last_bit_cnt     (rx_last_bit_cnt),
      .stuff_insert        (stuff_insert),
      .stuff_bit           (stuff_bit),
      .tx_prev_stuff       (tx_prev_stuff),
      .tx_ev_any           (tx_ev_any),
      .tx_ev_auto          (tx_ev_auto),
      .tx_ev_term          (tx_ev_term),
      .tx_next_out         (tx_next_out),
      .tx_next_auto        (tx_next_auto),
      .tx_frame_start      (tx_frame_start),
      .tx_chain_load       (tx_chain_load),
      .tx_chain_xfer       (tx_chain_xfer),
      .tx_hold_full        (tx_hold_full),
      .rx_data_in          (rx_dec_data),
      .rx_strobe_in        (rx_dec_strobe),
      .rx_manch_mode       (rx_manch_mode),
      .rx_stream           (csr_stuffer_config[7]),
      .rx_abort            (rx_dec_abort),
      .rx_pin_raw          (rx_pin_raw),
      .rx_strobe_raw       (rx_strobe_raw),
      .rx_idle             (rx_idle_w)
  );

  // --------------------------------------------------------------------------
  // SBB-02: Line Coding (NRZ / NRZI / Manchester) & Parameterized Bit Stuffing
  // --------------------------------------------------------------------------
  (* keep *) wire sbb02_rx_pin = (tx_frame_busy && csr_io_arb_ctrl[3]) ? uio_out[0] : rx_pin_raw;

  sbb02_line u_sbb02 (
      .clk                  (clk),
      .rst_n                (rst_n),
      .csr_line_mod_config  (csr_line_mod_config),
      .csr_stuffer_config   (csr_stuffer_config),
      .csr_timer1_reload    ({csr_timer1_reload_hi, csr_timer1_reload_lo}),
      .csr_error_clear      (csr_error_clear),
      .ucode_line_mod_en    (current_ucode[LINE_MOD_EN_BIT]),
      .ucode_stuff_en       (current_ucode[STUFF_EN_BIT] | auto_tx_pop),
      .ucode_stuff_err_clr  (active_ucode[STUFF_ERR_CLR_BIT]),
      .ucode_shift_load     (tx_frame_start),
      .tx_chain_load        (tx_chain_load),
      .tx_chain_xfer        (tx_chain_xfer),
      .tx_ev_any            (tx_ev_any),
      .tx_ev_auto           (tx_ev_auto),
      .tx_ev_term           (tx_ev_term),
      .tx_next_out          (tx_next_out),
      .tx_next_auto         (tx_next_auto),
      .tx_serial_out        (tx_serial_out),
      .tx_frame_busy        (tx_frame_busy),
      .timer0_sample_strobe (timer0_sample_strobe),
      .stuff_insert         (stuff_insert),
      .stuff_bit            (stuff_bit),
      .tx_prev_stuff        (tx_prev_stuff),
      .line_coder_out       (line_coder_out),
      .rx_pin               (sbb02_rx_pin),
      .rx_strobe_raw        (rx_strobe_raw),
      .rx_idle              (rx_idle_w),
      .rx_data              (rx_dec_data),
      .rx_strobe            (rx_dec_strobe),
      .rx_manch_mode        (rx_manch_mode),
      .rx_abort             (rx_dec_abort),
      .stuff_err            (stuff_err),
      .sof_sync             (sbb02_sof_sync),
      .rx_gate              (rx_gate),
      .csr_sync_ctrl        (csr_sync_ctrl),
      .csr_sync_pat         (csr_sync_pat),
      .sync_hit             (sync_hit),
      .sync_locked          (sync_locked),
      .sync_crc_reset       (sync_crc_reset)
  );

  // --------------------------------------------------------------------------
  // SBB-06: Split TX/RX Staging FIFOs
  // --------------------------------------------------------------------------
  sbb06_fifos #(.DEPTH(4)) u_sbb06 (
      .clk              (clk),
      .rst_n            (rst_n),
      .tx_push          (tx_fifo_push),
      .tx_wdata         (tx_fifo_wdata),
      .ucode_tx_pop     (active_ucode[TX_FIFO_POP_BIT] | auto_tx_pop),
      .tx_head          (tx_fifo_head),
      .tx_empty         (tx_fifo_empty),
      .tx_full          (tx_fifo_full),
      .tx_occ           (tx_fifo_occ),
      .rx_auto_push     (rx_auto_push),
      .ucode_rx_push    (active_ucode[RX_FIFO_PUSH_BIT]),
      .ucode_rx_src_sel (current_ucode[RX_SRC_SEL_BIT]),
      .rx_holding_data  (rx_holding_data),
      .sync_pins        (sync_uio_in),
      .status_rx_push   (status_rx_push),
      .status_rx_wdata  (status_rx_wdata),
      .host_rx_pop      (rx_fifo_pop),
      .rx_head          (rx_fifo_head),
      .rx_head_is_status(rx_fifo_head_is_status),
      .rx_empty         (rx_fifo_empty),
      .rx_full          (rx_fifo_full),
      .rx_occ           (rx_fifo_occ),
      .csr_error_clear  (csr_error_clear),
      .tx_underrun      (tx_underrun),
      .rx_overflow      (rx_fifo_overflow)
  );


endmodule
`default_nettype wire
