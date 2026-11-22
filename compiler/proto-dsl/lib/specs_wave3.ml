(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/specs_wave3.ml                                  *)
(* Description: Strongly-typed OCaml EDSL protocol specifications for Wave 3    *)
(*              protocols (#29-#36): spi_target, i2c_target, swd_rw, hdmi_cec,  *)
(*              wiegand26, apa102, dht22, and spdif_bmc.                        *)
(*              All wire microcode is built strictly from typed AST/VLIW/CSR    *)
(*              constructors (zero raw .pasm strings) and lowers bit-for-bit to *)
(*              the committed golden .hex images in compiler/proto-asm/examples.*)
(* ============================================================================ *)

open Units
open Ast

let br loc cond target =
  Branch_if { cond = Cond_code cond; target; slot = []; loc }

let goto_tgt target = Goto_slot { target; slot = [] }

let wait_c loc cond = Wait_while { cond = Cond_code cond; loc }

(* 1. Autonomous SPI Mode 0 Target (Responder) Transceiver (spi_target.pasm) *)
let spi_target_spec : protocol_spec =
  {
    name = "spi_target";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 1_000.0) ];
    wire =
      {
        config =
          [
            Tx_shifter_ctrl 0x07;
            Tx_frame_len 8;
            Rx_shifter_ctrl 0x00;
            Rx_frame_len 8;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 }; (* MISO Hi-Z until CS#=0 *)
            Csr_init (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01); (* uio[1] SCLK rising *)
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x03);  (* uio[3] MOSI *)
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 0x02);  (* uio[2] CS# *)
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "spi_target:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x07);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x08);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x08);
                  Csr_write_stmt (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x03);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                ];
            };
            {
              state_name = "wait_cs_low";
              loc = "spi_target:wait_cs_low";
              stmts =
                [
                  br "spi_target:wait_cs_low" Isa_csr.PinHigh "wait_cs_low";
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x07);
                ];
            };
            {
              state_name = "xfer_byte";
              loc = "spi_target:xfer_byte";
              stmts =
                [
                  Vliw [ Op_shift_load; Op_tx_pop ];
                  Label "wait_byte";
                  br "spi_target:wait_byte_rx" Isa_csr.RxFrameDone "byte_done";
                  br "spi_target:wait_byte_cs" Isa_csr.PinHigh "cs_deassert";
                  goto_tgt "wait_byte";
                ];
            };
            {
              state_name = "byte_done";
              loc = "spi_target:byte_done";
              stmts =
                [
                  Vliw [ Op_rx_push ];
                  br "spi_target:byte_done_cs" Isa_csr.PinHigh "cs_deassert";
                  br "spi_target:byte_done_empty" Isa_csr.TxFifoEmpty
                    "wait_cs_high";
                  goto_tgt "xfer_byte";
                ];
            };
            {
              state_name = "wait_cs_high";
              loc = "spi_target:wait_cs_high";
              stmts =
                [ br "spi_target:wait_cs_high" Isa_csr.PinLow "wait_cs_high" ];
            };
            {
              state_name = "cs_deassert";
              loc = "spi_target:cs_deassert";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "wait_cs_low";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "spi_target:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 20));
                loc = "spi_target:on_send";
              };
            On_frame
              {
                require_crc_ok = false;
                filter_dst = None;
                deadline = Some (dur_us (us 20));
                loc = "spi_target:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "SpiTargetBurst";
                      direction = `Full_duplex;
                      parity_or_crc_check = false;
                    };
                loc = "spi_target:session";
              };
          ];
      };
  }

(* 2. 7-Bit I2C Target (Responder) with Hardware Address Match (i2c_target.pasm) *)
let i2c_target_spec : protocol_spec =
  {
    name = "i2c_target";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 400.0) ];
    wire =
      {
        config =
          [
            Tx_shifter_ctrl 0x07;
            Tx_frame_len 8;
            Rx_shifter_ctrl 0x00;
            Rx_frame_len 7;
            Channel_map { ch = 0; pin = 0; out_src = 0; oe_src = 1 }; (* Open-drain safe at boot *)
            Csr_init (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01); (* uio[1] SCL rising *)
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x00);  (* uio[0] SDA *)
            Csr_init (Isa_csr.CSR_HFT_HASH_LO, 0x50);   (* 7-bit target address *)
            Csr_init (Isa_csr.CSR_HFT_HASH_HI, 0x00);
            Csr_init (Isa_csr.CSR_HFT_CFG, 0x00);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "i2c_target:init";
              stmts =
                [
                  Vliw [ Op_pin_out 0x1 ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x07);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x08);
                  Csr_write_stmt (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x03);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                ];
            };
            {
              state_name = "wait_idle";
              loc = "i2c_target:wait_idle";
              stmts =
                [
                  Vliw [ Op_pin_out 0x1 ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x00);
                  Vliw [ Op_nop ];
                  br "i2c_target:wait_idle" Isa_csr.PinLow "wait_idle";
                ];
            };
            {
              state_name = "wait_start";
              loc = "i2c_target:wait_start";
              stmts =
                [
                  br "i2c_target:wait_start_sda" Isa_csr.PinHigh "wait_start";
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x01);
                  Vliw [ Op_nop ];
                  br "i2c_target:verify_scl_hi" Isa_csr.PinLow "wait_idle";
                  wait_c "i2c_target:wait_scl_lo0" Isa_csr.PinHigh;
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x07);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x07);
                  Label "wait_addr7";
                  br "i2c_target:wait_addr7" Isa_csr.RxFrameDone "got_addr7";
                  goto_tgt "wait_addr7";
                ];
            };
            {
              state_name = "got_addr7";
              loc = "i2c_target:got_addr7";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_EVENT_LATCH_CTRL, 0xF0);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x01);
                  Vliw [ Op_rx_push ];
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0A);
                  Vliw [ Op_nop ];
                  br "i2c_target:addr_match" Isa_csr.PinHigh "addr_matched";
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x02);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "wait_stop";
                ];
            };
            {
              state_name = "addr_matched";
              loc = "i2c_target:addr_matched";
              stmts =
                [
                  Label "wait_rw_bit";
                  br "i2c_target:wait_rw_bit" Isa_csr.RxFrameDone "got_rw_bit";
                  goto_tgt "wait_rw_bit";
                ];
            };
            {
              state_name = "got_rw_bit";
              loc = "i2c_target:got_rw_bit";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x01);
                  Vliw [ Op_nop ];
                  wait_c "i2c_target:wait_scl8_lo" Isa_csr.PinHigh;
                  Vliw [ Op_pin_oe 0x1 ];
                  wait_c "i2c_target:wait_ack9_hi" Isa_csr.PinLow;
                  wait_c "i2c_target:wait_ack9_lo" Isa_csr.PinHigh;
                  Vliw [ Op_pin_out 0x1 ];
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x08);
                  Vliw [ Op_nop ];
                  br "i2c_target:check_rw" Isa_csr.PinHigh "tgt_read";
                  Vliw [ Op_rx_push ];
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x08);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x07);
                  Label "wait_wr_data";
                  br "i2c_target:wait_wr_data" Isa_csr.RxFrameDone "got_wr_data";
                  goto_tgt "wait_wr_data";
                ];
            };
            {
              state_name = "got_wr_data";
              loc = "i2c_target:got_wr_data";
              stmts =
                [
                  Vliw [ Op_rx_push ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x01);
                  Vliw [ Op_nop ];
                  wait_c "i2c_target:wait_w8_lo" Isa_csr.PinHigh;
                  Vliw [ Op_pin_oe 0x1 ];
                  wait_c "i2c_target:wait_wack_hi" Isa_csr.PinLow;
                  wait_c "i2c_target:wait_wack_lo" Isa_csr.PinHigh;
                  Vliw [ Op_pin_out 0x1 ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "wait_stop";
                ];
            };
            {
              state_name = "tgt_read";
              loc = "i2c_target:tgt_read";
              stmts =
                [
                  Vliw [ Op_rx_push ];
                  Csr_write_stmt (Isa_csr.CSR_SHIFT_CLK_PIN, 0x09);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Vliw [ Op_shift_load; Op_tx_pop ];
                  wait_c "i2c_target:wait_rd_tx" Isa_csr.TxFrameBusy;
                  Vliw [ Op_pin_out 0x1 ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x11);
                  Vliw [ Op_irq_assert ];
                ];
            };
            {
              state_name = "wait_stop";
              loc = "i2c_target:wait_stop";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x01);
                  Vliw [ Op_nop ];
                  wait_c "i2c_target:wait_stop_scl" Isa_csr.PinLow;
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x00);
                  Vliw [ Op_nop ];
                  wait_c "i2c_target:wait_stop_sda" Isa_csr.PinLow;
                  goto_tgt "wait_idle";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "i2c_target:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "i2c_target:on_send";
              };
            On_frame
              {
                require_crc_ok = false;
                filter_dst = None;
                deadline = Some (dur_us (us 50));
                loc = "i2c_target:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "I2cTargetTransfer";
                      crc_width = None;
                      crc_poly = None;
                      expect_rx_words = 1;
                    };
                loc = "i2c_target:session";
              };
          ];
      };
  }

(* 3. ARM Serial Wire Debug (ADIv5.2/ADIv6) Full Bidirectional Read+Write Engine (swd_rw.pasm) *)
let swd_rw_spec : protocol_spec =
  {
    name = "swd_rw";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (khz 3_125.0); (* 3.125 MHz SWCLK @ 50 MHz (16 clocks/bit) *)
        Custom_bound
          {
            name = "swd_trn";
            min_dur = dur_bit_times (bit_times 1);
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0x01;
            Tx_frame_len 8;
            Rx_shifter_ctrl 0x51;
            Rx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 2 }; (* uio[0] SWDIO *)
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 4 }; (* uio[1] SWCLK *)
            Crc_cfg
              {
                width = 1;
                poly = 0x01l;
                seed = 0x00l;
                expect = 0x00l;
                refin = false;
                refout = false;
                xorout = false;
              };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 7);
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x00);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "swd_rw:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B0, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_EXPECT_B0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                ];
            };
            {
              state_name = "poll_req";
              loc = "swd_rw:poll_req";
              stmts =
                [
                  br "swd_rw:poll_req" Isa_csr.TxFifoEmpty "poll_req";
                  (* Phase 1: 8-bit SWD Request Packet *)
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x08);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "swd_rw:wait_req" Isa_csr.TxFrameBusy;
                  (* Phase 2: Turnaround + 3-bit Target ACK[2:0] *)
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x01);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_ack0" Isa_csr.TxFrameBusy;
                  br "swd_rw:check_ack0" Isa_csr.PinLow "ack0_zero";
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_ack1_ok" Isa_csr.TxFrameBusy;
                  br "swd_rw:check_ack1_ok" Isa_csr.PinHigh "ack1_err";
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_ack2_ok" Isa_csr.TxFrameBusy;
                  br "swd_rw:check_ack2_ok" Isa_csr.PinHigh "ack_err_tail";
                  (* ACK == 3'b001 (OK): dispatch on host_flag0 (0=Read, 1=Write) *)
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0B);
                  Vliw [ Op_nop ];
                  br "swd_rw:dispatch_rw" Isa_csr.PinHigh "swd_write_data";
                  (* Phase 3A: SWD Read 32b RDATA + 1b Parity + 2b TRN/Idle *)
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x51);
                  Vliw
                    [
                      Op_crc_reset;
                      Op_shift_load;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "swd_rw:wait_rdata" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x01);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_par" Isa_csr.TxFrameBusy;
                  Vliw [ Op_crc_en ];
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x02);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_tail" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x01);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_req";
                ];
            };
            {
              state_name = "swd_write_data";
              loc = "swd_rw:swd_write_data";
              stmts =
                [
                  (* Phase 3B: ACK[2] clk + 1b TRN + 32b WDATA + 1b HW Parity + 8b Idle (54 clks) *)
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x02);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_wtrn" Isa_csr.TxFrameBusy;
                  wait_c "swd_rw:wait_wdata_fifo" Isa_csr.TxFifoEmpty;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x61);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw
                    [
                      Op_crc_reset;
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x71);
                  Vliw [ Op_shift_load ];
                  wait_c "swd_rw:wait_w_hold" Isa_csr.TxFrameDone;
                  wait_c "swd_rw:wait_w_end" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Vliw [ Op_pin_oe 0x1 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x08);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_w_idle" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x11);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_req";
                ];
            };
            {
              state_name = "ack0_zero";
              loc = "swd_rw:ack0_zero";
              stmts =
                [
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_ack1_z" Isa_csr.TxFrameBusy;
                  br "swd_rw:check_ack1_z" Isa_csr.PinHigh "ack1_hi";
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_ack2_f" Isa_csr.TxFrameBusy;
                  br "swd_rw:check_ack2_f" Isa_csr.PinHigh "ack2_fault";
                ];
            };
            {
              state_name = "ack_err_tail";
              loc = "swd_rw:ack_err_tail";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x02);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_trn_err" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x07);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_req";
                ];
            };
            {
              state_name = "ack1_err";
              loc = "swd_rw:ack1_err";
              stmts =
                [
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_a1e" Isa_csr.TxFrameBusy;
                  goto_tgt "ack_err_tail";
                ];
            };
            {
              state_name = "ack1_hi";
              loc = "swd_rw:ack1_hi";
              stmts =
                [
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_ack2_w" Isa_csr.TxFrameBusy;
                  br "swd_rw:check_ack2_w" Isa_csr.PinHigh "ack_err_tail";
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x02);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_trn_w" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x02);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_req";
                ];
            };
            {
              state_name = "ack2_fault";
              loc = "swd_rw:ack2_fault";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x02);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "swd_rw:wait_trn_f" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x04);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_req";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "swd_rw:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 15));
                loc = "swd_rw:on_send";
              };
            On_frame
              {
                require_crc_ok = true;
                filter_dst = None;
                deadline = Some (dur_us (us 15));
                loc = "swd_rw:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_control_handshake
                    {
                      token_codec = "SwdRwRequest";
                      data_codec = "SwdRwDataWord";
                      ack_pid = 0x01;
                      nak_pid = 0x02;
                    };
                loc = "swd_rw:session";
              };
          ];
      };
  }

(* 4. HDMI-CEC Single-Wire Open-Drain Arbitrated Control Bus (hdmi_cec.pasm) *)
let hdmi_cec_spec : protocol_spec =
  {
    name = "hdmi_cec";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (baud 417); (* 2.4 ms bit period *)
        Custom_bound
          {
            name = "cec_start_low";
            min_dur = dur_us (us 3_500);
            max_dur = Some (dur_us (us 3_900));
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0x04;
            Channel_map { ch = 0; pin = 0; out_src = 0; oe_src = 1 }; (* Open-drain safe at boot *)
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x00);
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 7);
            Csr_init (Isa_csr.CSR_IO_ARB_CTRL, 0x00);
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 0x00);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "hdmi_cec:init";
              stmts =
                [
                  Vliw [ Op_pin_out 0x1 ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x03);
                  Csr_write_stmt (Isa_csr.CSR_IO_ARB_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x00);
                ];
            };
            {
              state_name = "poll_tx";
              loc = "hdmi_cec:poll_tx";
              stmts =
                [
                  br "hdmi_cec:poll_tx" Isa_csr.TxFifoEmpty "poll_tx";
                  (* Phase 1: Start Bit 37T LOW + 8T HIGH *)
                  Csr_write_stmt (Isa_csr.CSR_IO_ARB_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Vliw [ Op_pin_oe 0x1; Op_timer_start (Timer0, `Periodic) ];
                  Repeat_pace { count = 37; timer = Timer0 };
                  Vliw [ Op_pin_out 0x1 ];
                  Repeat_pace { count = 8; timer = Timer0 };
                  (* Phase 2: 9-bit data+EOM with SBB-04 open-drain arbitration *)
                  Csr_write_stmt (Isa_csr.CSR_IO_ARB_CTRL, 0x01);
                  Vliw [ Op_shift_load_left; Op_tx_pop ];
                  Vliw [ Op_loop_load 8 ];
                ];
            };
            {
              state_name = "bit_loop";
              loc = "hdmi_cec:bit_loop";
              stmts =
                [
                  (* 0..6T LOW (unrolled inside outer hardware loop) *)
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Vliw [ Op_pin_oe 0x1 ];
                  Repeat_pace { count = 4; timer = Timer0 };
                  Repeat_pace { count = 2; timer = Timer0 };
                  (* 6T..15T data bit with arb check at 10T *)
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Repeat_pace { count = 4; timer = Timer0 };
                  br "hdmi_cec:arb_check" Isa_csr.ArbLost "cec_arb_lost";
                  Repeat_pace { count = 4; timer = Timer0 };
                  Repeat_pace { count = 1; timer = Timer0 };
                  (* 15T..24T HIGH + shift left *)
                  Vliw [ Op_pin_out 0x1 ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Vliw [ Op_shift_left_zero ];
                  Repeat_pace { count = 4; timer = Timer0 };
                  Repeat_pace { count = 4; timer = Timer0 };
                  Repeat_pace { count = 1; timer = Timer0 };
                  Loop_decr_branch { target = "bit_loop"; slot = [] };
                  (* 10th bit: Follower ACK slot *)
                  Csr_write_stmt (Isa_csr.CSR_IO_ARB_CTRL, 0x00);
                  Vliw [ Op_pin_oe 0x1 ];
                  Repeat_pace { count = 4; timer = Timer0 };
                  Repeat_pace { count = 2; timer = Timer0 };
                  Vliw [ Op_pin_out 0x1 ];
                  Repeat_pace { count = 4; timer = Timer0 };
                  br "hdmi_cec:sample_ack" Isa_csr.PinHigh "cec_no_ack";
                  Repeat_pace { count = 14; timer = Timer0 };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_tx";
                ];
            };
            {
              state_name = "cec_no_ack";
              loc = "hdmi_cec:cec_no_ack";
              stmts =
                [
                  Repeat_pace { count = 14; timer = Timer0 };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x02);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_tx";
                ];
            };
            {
              state_name = "cec_arb_lost";
              loc = "hdmi_cec:cec_arb_lost";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_IO_ARB_CTRL, 0x00);
                  Vliw [ Op_pin_out 0x1 ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x04);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_tx";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "hdmi_cec:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 2_400));
                loc = "hdmi_cec:on_send";
              };
            On_event
              {
                event_name = "cec_arb_lost";
                action =
                  Retry
                    {
                      backoff = Fixed_backoff;
                      slot = Some (dur_us (us 2_400));
                      max_attempts = 5;
                    };
                deadline = Some (dur_us (us 2_400));
                loc = "hdmi_cec:on_arb_lost";
              };
            Host_session
              {
                pattern =
                  Pat_contention_backoff
                    {
                      frame_codec = "HdmiCecBlock";
                      max_attempts = 5;
                      slot_ns = 2_400_000;
                    };
                loc = "hdmi_cec:session";
              };
          ];
      };
  }

(* 5. SIA Wiegand 26-Bit Access Control / RFID Dual-Line Transmitter (wiegand26.pasm) *)
let wiegand26_spec : protocol_spec =
  {
    name = "wiegand26";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (baud 500);
        Custom_bound
          {
            name = "wiegand_pulse_width";
            min_dur = dur_us (us 20);
            max_dur = Some (dur_us (us 100));
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0x04;
            Channel_map { ch = 0; pin = 0; out_src = 0; oe_src = 4 }; (* uio[0] DATA0 *)
            Channel_map { ch = 1; pin = 1; out_src = 0; oe_src = 4 }; (* uio[1] DATA1 *)
            Crc_cfg
              {
                width = 1;
                poly = 0x01l;
                seed = 0x00l;
                expect = 0x01l;
                refin = false;
                refout = false;
                xorout = false;
              };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "wiegand26:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x3 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B0, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_EXPECT_B0, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_tx";
              loc = "wiegand26:poll_tx";
              stmts =
                [
                  br "wiegand26:poll_tx" Isa_csr.TxFifoEmpty "poll_tx";
                  Vliw
                    [
                      Op_shift_load_left;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Vliw [ Op_loop_load 25 ];
                ];
            };
            {
              state_name = "bit_loop";
              loc = "wiegand26:bit_loop";
              stmts =
                [
                  Vliw [ Op_crc_reset ];
                  Vliw [ Op_crc_en ];
                  Vliw [ Op_nop ];
                  br "wiegand26:bit_branch" Isa_csr.CrcValid "pulse_d1";
                ];
            };
            {
              state_name = "pulse_d0";
              loc = "wiegand26:pulse_d0";
              stmts =
                [
                  Vliw
                    [
                      Op_pin_oe 0x3;
                      Op_pin_out 0x2;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Vliw [ Op_pace_wait Timer0 ];
                  goto_tgt "inter_bit";
                ];
            };
            {
              state_name = "pulse_d1";
              loc = "wiegand26:pulse_d1";
              stmts =
                [
                  Vliw
                    [
                      Op_pin_oe 0x3;
                      Op_pin_out 0x1;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Vliw [ Op_pace_wait Timer0 ];
                ];
            };
            {
              state_name = "inter_bit";
              loc = "wiegand26:inter_bit";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x3 ];
                  Vliw [ Op_shift_left_zero ];
                  Repeat_pace { count = 4; timer = Timer0 };
                  Repeat_pace { count = 3; timer = Timer0 };
                  Loop_decr_branch { target = "bit_loop"; slot = [] };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_tx";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "wiegand26:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 100));
                loc = "wiegand26:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "Wiegand26Credential";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "wiegand26:session";
              };
          ];
      };
  }

(* 6. APA102 / DotStar Synchronous RGB LED Strip Driver (apa102.pasm) *)
let apa102_spec : protocol_spec =
  {
    name = "apa102";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 6_250.0) ]; (* 8 clocks/bit = 6.25 MHz @ 50 MHz *)
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 8; frac = 0 };
            Tx_shifter_ctrl 0xC5;
            Tx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 }; (* uio[0] DATA *)
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 4 }; (* uio[1] CLK *)
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 3);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "apa102:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0xC5);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_strip";
              loc = "apa102:poll_strip";
              stmts =
                [
                  br "apa102:poll_strip" Isa_csr.TxFifoEmpty "poll_strip";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "apa102:wait_strip" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_strip";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "apa102:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 20));
                loc = "apa102:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "Apa102LedStripFrame";
                      direction = `Tx_only;
                      parity_or_crc_check = false;
                    };
                loc = "apa102:session";
              };
          ];
      };
  }

(* 7. AOSONG DHT22 / AM2302 Single-Wire Open-Drain Sensor Reader (dht22.pasm) *)
let dht22_spec : protocol_spec =
  {
    name = "dht22";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (khz 10.0);
        Custom_bound
          {
            name = "dht22_start_low";
            min_dur = dur_us (us 1_000);
            max_dur = Some (dur_us (us 10_000));
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 }; (* 1T = 16 clocks *)
            Timer1_reload { cycles = 72; frac = 0 }; (* 4.5T = 72 clocks sample threshold *)
            Rx_shifter_ctrl 0x06;
            Rx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 0; oe_src = 1 }; (* Open-drain safe at boot *)
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x00);
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 0x00);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "dht22:init";
              stmts =
                [
                  Vliw [ Op_pin_out 0x1 ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x03);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                ];
            };
            {
              state_name = "poll_trig";
              loc = "dht22:poll_trig";
              stmts =
                [
                  br "dht22:poll_trig" Isa_csr.TxFifoEmpty "poll_trig";
                  Vliw [ Op_tx_pop ];
                  (* Phase 1: Host Start Pulse (20T LOW -> release Hi-Z) *)
                  Vliw [ Op_pin_oe 0x1; Op_timer_start (Timer0, `Periodic) ];
                  Repeat_pace { count = 20; timer = Timer0 };
                  Vliw [ Op_pin_out 0x1 ];
                  (* Phase 2: Sensor Presence Handshake *)
                  wait_c "dht22:wait_rel_hi" Isa_csr.PinLow;
                  wait_c "dht22:wait_resp_lo" Isa_csr.PinHigh;
                  wait_c "dht22:wait_resp_hi" Isa_csr.PinLow;
                  wait_c "dht22:wait_bit0_lo" Isa_csr.PinHigh;
                  (* Phase 3: 32-bit {RH[15:0], Temp[15:0]} *)
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x06);
                  Vliw [ Op_loop_load 31 ];
                ];
            };
            {
              state_name = "rx_32_loop";
              loc = "dht22:rx_32_loop";
              stmts =
                [
                  wait_c "dht22:wait_hi32" Isa_csr.PinLow;
                  Vliw [ Op_timer_start (Timer1, `Oneshot) ];
                  Vliw [ Op_pace_wait Timer1 ];
                  wait_c "dht22:wait_lo32" Isa_csr.PinHigh;
                  Loop_decr_branch { target = "rx_32_loop"; slot = [] };
                  Vliw [ Op_rx_push ];
                  (* Phase 4: 8-bit Checksum *)
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x08);
                  Vliw [ Op_loop_load 7 ];
                ];
            };
            {
              state_name = "rx_8_loop";
              loc = "dht22:rx_8_loop";
              stmts =
                [
                  wait_c "dht22:wait_hi8" Isa_csr.PinLow;
                  Vliw [ Op_timer_start (Timer1, `Oneshot) ];
                  Vliw [ Op_pace_wait Timer1 ];
                  wait_c "dht22:wait_lo8" Isa_csr.PinHigh;
                  Loop_decr_branch { target = "rx_8_loop"; slot = [] };
                  Vliw [ Op_rx_push ];
                  wait_c "dht22:wait_end_hi" Isa_csr.PinLow;
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_trig";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "dht22:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 500));
                loc = "dht22:on_send";
              };
            On_frame
              {
                require_crc_ok = false;
                filter_dst = None;
                deadline = Some (dur_us (us 500));
                loc = "dht22:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "Dht22Reading40b";
                      crc_width = None;
                      crc_poly = None;
                      expect_rx_words = 2;
                    };
                loc = "dht22:session";
              };
          ];
      };
  }

(* 8. IEC 60958 / S/PDIF Bi-Phase Mark Code (BMC) Audio Subframe TX (spdif_bmc.pasm) *)
let spdif_bmc_spec : protocol_spec =
  {
    name = "spdif_bmc";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 6_250.0) ]; (* 8 clocks/UI = 6.25 MHz BMC cell rate *)
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 8; frac = 0 };
            Tx_shifter_ctrl 0xC5;
            Tx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 }; (* S/PDIF TX, parked idle *)
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 4 }; (* Idle-LOW push-pull fallback *)
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "spdif_bmc:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x2 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0xC5);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_audio";
              loc = "spdif_bmc:poll_audio";
              stmts =
                [
                  br "spdif_bmc:poll_audio" Isa_csr.TxFifoEmpty "poll_audio";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  wait_c "spdif_bmc:wait_stream" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_audio";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "spdif_bmc:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 20));
                loc = "spdif_bmc:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "SpdifBmcSubframe";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "spdif_bmc:session";
              };
          ];
      };
  }

let wave3_specs : Ast.protocol_spec list =
  [
    spi_target_spec;
    i2c_target_spec;
    swd_rw_spec;
    hdmi_cec_spec;
    wiegand26_spec;
    apa102_spec;
    dht22_spec;
    spdif_bmc_spec;
  ]
