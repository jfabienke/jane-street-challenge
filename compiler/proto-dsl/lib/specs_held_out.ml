(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/specs_held_out.ml                               *)
(* Description: Strongly-typed OCaml EDSL protocol specifications for the 8     *)
(*              sealed-draw held-out protocols drawn via League of Entropy      *)
(*              drand round 6692565 (docs/project/HELD_OUT_DRAW.json):          *)
(*              tdm_audio, sda2506, swim, morse, dsi, qi_wpc, sdcard_spi,       *)
(*              and microwire. All wire microcode is built strictly from typed  *)
(*              AST/VLIW/CSR constructors and lowers bit-for-bit to the         *)
(*              committed .hex images in compiler/proto-asm/examples/.          *)
(* ============================================================================ *)

open Units
open Ast

let br loc cond target =
  Branch_if { cond = Cond_code cond; target; slot = []; loc }

let goto_tgt target = Goto_slot { target; slot = [] }

let wait_c loc cond = Wait_while { cond = Cond_code cond; loc }

let loop_br target = Loop_decr_branch { target; slot = [] }

(* 1. TDM Multi-Channel Audio Transceiver (tdm_audio.pasm) *)
let tdm_audio_spec : protocol_spec =
  {
    name = "tdm_audio";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 3_125.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0xC5;
            Tx_frame_len 0;
            Rx_shifter_ctrl 0x17;
            Rx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 };
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 4 };
            Channel_map { ch = 2; pin = 2; out_src = 0; oe_src = 4 };
            Csr_init (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01);
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x03);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "tdm_audio:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x4 ];
                  Csr_write_stmt (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x03);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH2, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_tdm";
              loc = "tdm_audio:poll_tdm";
              stmts =
                [
                  br "tdm_audio:poll_tdm" Isa_csr.TxFifoEmpty "poll_tdm";
                  Vliw [ Op_pin_oe 0x4; Op_pin_out 0x4 ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x01);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "tdm_audio:wait_fsync" Isa_csr.TxFrameBusy;
                  Vliw [ Op_pin_oe 0x4 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0xC5);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x17);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "tdm_audio:wait_slots" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_tdm";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "tdm_audio:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "tdm_audio:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "TdmAudioFrame";
                      direction = `Full_duplex;
                      parity_or_crc_check = false;
                    };
                loc = "tdm_audio:session";
              };
          ];
      };
  }

(* 2. Siemens SDA 2506-5 Serial EEPROM Master (sda2506.pasm) *)
let sda2506_spec : protocol_spec =
  {
    name = "sda2506";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 3_125.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0x01;
            Tx_frame_len 16;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 };
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 4 };
            Channel_map { ch = 2; pin = 2; out_src = 0; oe_src = 4 };
            Channel_map { ch = 3; pin = 0; out_src = 0; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "sda2506:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0xC; Op_pin_out 0x4 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH2, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH3, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH3_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH3_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_cmd";
              loc = "sda2506:poll_cmd";
              stmts =
                [
                  br "sda2506:poll_cmd" Isa_csr.TxFifoEmpty "poll_cmd";
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "sda2506:wait_cmd" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pin_oe 0xC ];
                  Vliw [ Op_loop_load 3 ];
                  Label "ce_strobe";
                  Vliw [ Op_pace_wait Timer0 ];
                  loop_br "ce_strobe";
                  Vliw [ Op_pin_oe 0xC; Op_pin_out 0x4 ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_cmd";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "sda2506:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "sda2506:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "Sda2506Cmd";
                      crc_width = None;
                      crc_poly = None;
                      expect_rx_words = 0;
                    };
                loc = "sda2506:session";
              };
          ];
      };
  }

(* 3. STM8 SWIM Open-Drain Debug Bus Master (swim.pasm) *)
let swim_spec : protocol_spec =
  {
    name = "swim";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 2_000.0) ]; (* 25 clks = 0.5 us = 2 SWIM clks @ 4 MHz *)
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 25; frac = 0 };
            Tx_shifter_ctrl 0xC5;
            Tx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 };
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 3 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "swim:init";
              stmts =
                [
                  Vliw [ Op_pin_out 0x2 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0xC5);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x03);
                ];
            };
            {
              state_name = "poll_swim";
              loc = "swim:poll_swim";
              stmts =
                [
                  br "swim:poll_swim" Isa_csr.TxFifoEmpty "poll_swim";
                  Vliw [ Op_pin_oe 0x2; Op_timer_start (Timer0, `Periodic) ];
                  Vliw [ Op_loop_load 63 ];
                  Label "sync_lo";
                  Vliw [ Op_pace_wait Timer0 ];
                  loop_br "sync_lo";
                  Vliw [ Op_pin_out 0x2 ];
                  Vliw [ Op_loop_load 10 ];
                  Label "sync_hi";
                  Vliw [ Op_pace_wait Timer0 ];
                  loop_br "sync_hi";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x03);
                  wait_c "swim:wait_swim" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_swim";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "swim:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 100));
                loc = "swim:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "Stm8SwimCmd";
                      crc_width = None;
                      crc_poly = None;
                      expect_rx_words = 0;
                    };
                loc = "swim:session";
              };
          ];
      };
  }

(* 4. ITU-R M.1677-1 International Morse Code (CW/OOK) Transmitter (morse.pasm) *)
let morse_spec : protocol_spec =
  {
    name = "morse";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 1_000.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 50; frac = 0 };
            Tx_shifter_ctrl 0xC5;
            Tx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 };
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "morse:init";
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
              state_name = "poll_morse";
              loc = "morse:poll_morse";
              stmts =
                [
                  br "morse:poll_morse" Isa_csr.TxFifoEmpty "poll_morse";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  wait_c "morse:wait_morse" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_morse";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "morse:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 100));
                loc = "morse:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "MorseCwStream";
                      direction = `Tx_only;
                      parity_or_crc_check = false;
                    };
                loc = "morse:session";
              };
          ];
      };
  }

(* 5. Tridonic DSI Lighting Controller — Hardware SBB-02 Manchester (dsi.pasm) *)
let dsi_spec : protocol_spec =
  {
    name = "dsi";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 1_250.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 40; frac = 0 };
            Line_mod Manchester;
            Tx_shifter_ctrl 0x05;
            Tx_frame_len 9;
            Channel_map { ch = 0; pin = 0; out_src = 2; oe_src = 1 };
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "dsi:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x2; Op_pin_out 0x2 ];
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x06);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x09);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_dsi";
              loc = "dsi:poll_dsi";
              stmts =
                [
                  br "dsi:poll_dsi" Isa_csr.TxFifoEmpty "poll_dsi";
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                      Op_line_mod_en;
                    ];
                  Vliw [ Op_pin_oe 0x2 ];
                  wait_c "dsi:wait_dsi" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Vliw [ Op_loop_load 1 ];
                  Label "stop_bits";
                  Vliw [ Op_pace_wait Timer0 ];
                  loop_br "stop_bits";
                  Vliw [ Op_pin_oe 0x2; Op_pin_out 0x2 ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_dsi";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "dsi:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 100));
                loc = "dsi:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "DsiLightingFrame";
                      direction = `Tx_only;
                      parity_or_crc_check = false;
                    };
                loc = "dsi:session";
              };
          ];
      };
  }

(* 6. WPC Qi Wireless Power 2 kbps Differential Biphase (BMC) TX (qi_wpc.pasm) *)
let qi_wpc_spec : protocol_spec =
  {
    name = "qi_wpc";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 2_500.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 20; frac = 0 };
            Tx_shifter_ctrl 0xC5;
            Tx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 };
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "qi_wpc:init";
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
              state_name = "poll_qi";
              loc = "qi_wpc:poll_qi";
              stmts =
                [
                  br "qi_wpc:poll_qi" Isa_csr.TxFifoEmpty "poll_qi";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  wait_c "qi_wpc:wait_qi" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_qi";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "qi_wpc:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 100));
                loc = "qi_wpc:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "QiBmcPacket";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "qi_wpc:session";
              };
          ];
      };
  }

(* 7. SD Card SPI Mode Master + Hardware SBB-01 CRC-7 (sdcard_spi.pasm) *)
let sdcard_spi_spec : protocol_spec =
  {
    name = "sdcard_spi";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 3_125.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0x25;
            Tx_frame_len 0;
            Rx_shifter_ctrl 0x17;
            Rx_frame_len 8;
            Crc_cfg
              {
                width = 7;
                poly = 0x09l;
                seed = 0x00l;
                expect = 0x00l;
                refin = false;
                refout = false;
                xorout = false;
              };
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 };
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 4 };
            Channel_map { ch = 2; pin = 2; out_src = 0; oe_src = 4 };
            Csr_init (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01);
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x03);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "sdcard_spi:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x4; Op_pin_out 0x4 ];
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B0, 0x09);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0x06);
                  Csr_write_stmt (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x03);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH2, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_cmd";
              loc = "sdcard_spi:poll_cmd";
              stmts =
                [
                  br "sdcard_spi:poll_cmd" Isa_csr.TxFifoEmpty "poll_cmd";
                  Vliw [ Op_pin_oe 0x4 ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x25);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_crc_reset;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "sdcard_spi:wait_w0" Isa_csr.TxFrameBusy;
                  Label "wait_w1_fifo";
                  br "sdcard_spi:wait_w1" Isa_csr.TxFifoEmpty "wait_w1_fifo";
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x65);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x08);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x75);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x07);
                  Vliw [ Op_shift_load ];
                  Vliw [ Op_loop_load 7 ];
                  Label "wait_crc_start";
                  Vliw [ Op_pace_wait Timer0 ];
                  loop_br "wait_crc_start";
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0xC1);
                  wait_c "sdcard_spi:wait_cmd_done" Isa_csr.TxFrameBusy;
                  Label "wait_w2_fifo";
                  br "sdcard_spi:wait_w2" Isa_csr.TxFifoEmpty "wait_w2_fifo";
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x08);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x17);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "sdcard_spi:wait_r1" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Vliw [ Op_pin_oe 0x4; Op_pin_out 0x4 ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_cmd";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "sdcard_spi:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "sdcard_spi:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "SdCardSpiCmd";
                      crc_width = Some 7;
                      crc_poly = Some 0x09;
                      expect_rx_words = 2;
                    };
                loc = "sdcard_spi:session";
              };
          ];
      };
  }

(* 8. National Microwire / 93C46 EEPROM 3-Wire Master (microwire.pasm) *)
let microwire_spec : protocol_spec =
  {
    name = "microwire";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 3_125.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0x05;
            Tx_frame_len 9;
            Rx_shifter_ctrl 0x17;
            Rx_frame_len 16;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 };
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 4 };
            Channel_map { ch = 2; pin = 2; out_src = 0; oe_src = 4 };
            Channel_map { ch = 3; pin = 0; out_src = 0; oe_src = 4 };
            Csr_init (Isa_csr.CSR_SHIFT_CLK_PIN, 0x09);
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x03);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "microwire:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0xC ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_SHIFT_CLK_PIN, 0x09);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x03);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH2, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH3, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH3_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH3_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_mw";
              loc = "microwire:poll_mw";
              stmts =
                [
                  br "microwire:poll_mw" Isa_csr.TxFifoEmpty "poll_mw";
                  Vliw [ Op_pin_oe 0xC; Op_pin_out 0x4 ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x09);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "microwire:wait_cmd" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x17);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "microwire:wait_rx" Isa_csr.TxFrameBusy;
                  Vliw [ Op_nop ];
                  Vliw [ Op_nop ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Vliw [ Op_pin_oe 0xC ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_mw";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "microwire:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "microwire:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "Microwire93c46Cmd";
                      crc_width = None;
                      crc_poly = None;
                      expect_rx_words = 1;
                    };
                loc = "microwire:session";
              };
          ];
      };
  }

let held_out_specs : Ast.protocol_spec list =
  [
    tdm_audio_spec;
    sda2506_spec;
    swim_spec;
    morse_spec;
    dsi_spec;
    qi_wpc_spec;
    sdcard_spi_spec;
    microwire_spec;
  ]
