(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/specs_wave2.ml                                  *)
(* Description: Post-Freeze Wave 2 protocol specifications in the typed OCaml   *)
(*              EDSL (mdio_c45, mil1553, i2s_audio, nec_ir, rc5_ir, iso7816,    *)
(*              modbus_rtu, midi).                                              *)
(*              Every wire state uses strongly-typed Ast / Units / Isa_csr /    *)
(*              Vliw / Label / Branch_if / Goto_slot / Loop_decr_branch /       *)
(*              Wait_while / Repeat_pace / Csr_write_stmt constructors and      *)
(*              lowers bit-for-bit identically to the committed .hex binaries.  *)
(* ============================================================================ *)

open Units
open Ast

(* 1. IEEE 802.3 Clause 45 Extended PHY Management (mdio_c45.pasm / tb_mdio_c45.sv) *)
let mdio_c45_spec : protocol_spec =
  {
    name = "mdio_c45";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (khz 3_125.0); (* 3.125 MHz MDC @ 50 MHz (T = 16 clocks/bit) *)
        Custom_bound
          {
            name = "c45_turnaround";
            min_dur = dur_bit_times (bit_times 2); (* 2-bit TA = Z0 on Read *)
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 7);
            Tx_shifter_ctrl 0x05; (* Timer0, MSB-first *)
            Tx_frame_len 0; (* 32-bit Preamble / Write body *)
            Rx_shifter_ctrl 0x17; (* ExtPin rising MDC, MSB-first, auto-push *)
            Rx_frame_len 17; (* {TA[0], RDATA[15:0]} *)
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 2 }; (* uio[0] MDIO *)
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 4 }; (* uio[1] MDC  *)
            Csr_init (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01);
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x00);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                ];
              loc = "mdio_c45:init";
            };
            {
              state_name = "poll_req";
              stmts =
                [
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "poll_req";
                      slot = [];
                      loc = "mdio_c45:poll_req";
                    };
                  (* Phase 1: 32-bit Clause 45 Preamble (0xFFFF_FFFF) *)
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "mdio_c45:wait_pre";
                    };
                  (* Wait for Word 1 (body) and inspect host_flag0 (sig 11) *)
                  Wait_while
                    { cond = Tx_fifo_empty; loc = "mdio_c45:wait_body" };
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0B);
                  Vliw [ Op_nop ];
                  Branch_if
                    {
                      cond = Cond_code Isa_csr.PinHigh;
                      target = "c45_read";
                      slot = [];
                      loc = "mdio_c45:dispatch";
                    };
                  (* Clause 45 Address (OP=00) / Write (OP=01): 32b host-driven *)
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "mdio_c45:wait_wr";
                    };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x11);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "poll_req"; slot = [] };
                ];
              loc = "mdio_c45:poll_req";
            };
            {
              state_name = "c45_read";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x0E);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "mdio_c45:wait_rhdr";
                    };
                  (* 2-bit Turnaround TA = Z0 *)
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x01);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "mdio_c45:wait_ta1";
                    };
                  (* Arm 17-bit rising-MDC RX to capture TA[0] + RDATA[15:0] *)
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x11);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x17);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "mdio_c45:wait_ta0";
                    };
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x08);
                  Vliw [ Op_nop ];
                  Branch_if
                    {
                      cond = Cond_code Isa_csr.PinHigh;
                      target = "c45_noack";
                      slot = [];
                      loc = "mdio_c45:ta0_check";
                    };
                  (* Clocks 48..63: Capture 16-bit RDATA MSB-first *)
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x10);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "mdio_c45:wait_rdata";
                    };
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "poll_req"; slot = [] };
                ];
              loc = "mdio_c45:c45_read";
            };
            {
              state_name = "c45_noack";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x10);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "mdio_c45:wait_noack";
                    };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x02);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "poll_req"; slot = [] };
                ];
              loc = "mdio_c45:c45_noack";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "mdio_c45:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = true;
                deadline = Some (dur_us (us 50));
                loc = "mdio_c45:on_send";
              };
            On_frame
              {
                require_crc_ok = false;
                filter_dst = None;
                deadline = Some (dur_us (us 50));
                loc = "mdio_c45:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_control_handshake
                    {
                      token_codec = "MdioC45Frame";
                      data_codec = "MdioC45Data16";
                      ack_pid = 0x10;
                      nak_pid = 0x02;
                    };
                loc = "mdio_c45:session";
              };
          ];
      };
  }

(* 2. MIL-STD-1553B Avionics Command/Status & Data Word Transceiver (mil1553.pasm / tb_mil1553.sv) *)
let mil1553_spec : protocol_spec =
  {
    name = "mil1553";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (khz 1_000.0); (* 1.0 Mbit/s MIL-STD-1553B Manchester II *)
        Custom_bound
          {
            name = "sync_half_pulse";
            min_dur = dur_ns (ns 1_500); (* 1.5T invalid-Manchester sync half *)
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Timer1_reload { cycles = 24; frac = 0 }; (* 1.5T sync half *)
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 7);
            Line_mod Manchester;
            Csr_init (Isa_csr.CSR_LINE_MOD_CONFIG, 0x06); (* Manchester II: 1=H->L, 0=L->H *)
            Tx_shifter_ctrl 0x05; (* Timer0, MSB-first *)
            Tx_frame_len 17; (* 16-bit word + 1-bit odd parity *)
            Channel_map { ch = 0; pin = 0; out_src = 2; oe_src = 2 }; (* uio[0] BUS_P *)
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 0x0B); (* host_flag0: 0=Cmd/St, 1=Data *)
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x06);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x11);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0B);
                ];
              loc = "mil1553:init";
            };
            {
              state_name = "poll_tx";
              stmts =
                [
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "poll_tx";
                      slot = [];
                      loc = "mil1553:poll_tx";
                    };
                  Branch_if
                    {
                      cond = Cond_code Isa_csr.PinHigh;
                      target = "data_sync";
                      slot = [];
                      loc = "mil1553:sync_sel";
                    };
                ];
              loc = "mil1553:poll_tx";
            };
            {
              state_name = "cmd_sync";
              stmts =
                [
                  (* +1.5T HIGH followed by -1.5T LOW (Command/Status Sync) *)
                  Vliw [ Op_pin_oe 0x1; Op_pin_out 0x1 ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Vliw [ Op_timer_start (Timer1, `Oneshot) ];
                  Repeat_pace { count = 1; timer = Timer1 };
                  Vliw [ Op_pin_oe 0x1 ];
                  Vliw [ Op_timer_start (Timer1, `Oneshot) ];
                  Repeat_pace { count = 1; timer = Timer1 };
                  Goto_slot { target = "send_manch"; slot = [] };
                ];
              loc = "mil1553:cmd_sync";
            };
            {
              state_name = "data_sync";
              stmts =
                [
                  (* -1.5T LOW followed by +1.5T HIGH (Data Sync) *)
                  Vliw [ Op_pin_oe 0x1 ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Vliw [ Op_timer_start (Timer1, `Oneshot) ];
                  Repeat_pace { count = 1; timer = Timer1 };
                  Vliw [ Op_pin_oe 0x1; Op_pin_out 0x1 ];
                  Vliw [ Op_timer_start (Timer1, `Oneshot) ];
                  Repeat_pace { count = 1; timer = Timer1 };
                ];
              loc = "mil1553:data_sync";
            };
            {
              state_name = "send_manch";
              stmts =
                [
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                      Op_line_mod_en;
                    ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "mil1553:wait_word";
                    };
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "poll_tx"; slot = [] };
                ];
              loc = "mil1553:send_manch";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "mil1553:transport";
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
                loc = "mil1553:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "Mil1553Word20";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "mil1553:session";
              };
          ];
      };
  }

(* 3. Philips I2S Full-Duplex Stereo Audio Transceiver (i2s_audio.pasm / tb_i2s_audio.sv) *)
let i2s_audio_spec : protocol_spec =
  {
    name = "i2s_audio";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (khz 3_125.0); (* 3.125 MHz BCLK @ 50 MHz (T = 16 clocks/bit) *)
        Custom_bound
          {
            name = "ws_lead_bclk";
            min_dur = dur_bit_times (bit_times 1); (* 1-BCLK Philips I2S LRCK lead *)
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 7);
            Tx_shifter_ctrl 0x05; (* Timer0, MSB-first *)
            Tx_frame_len 16;
            Rx_shifter_ctrl 0x17; (* ExtPin rising BCLK, MSB-first, auto-push *)
            Rx_frame_len 16;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 }; (* uio[0] SDOUT *)
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 4 }; (* uio[1] BCLK  *)
            Channel_map { ch = 2; pin = 2; out_src = 0; oe_src = 4 }; (* uio[2] LRCK  *)
            Csr_init (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01);
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x03); (* uio[3] SDIN *)
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x4 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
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
              loc = "i2s_audio:init";
            };
            {
              state_name = "poll_stereo";
              stmts =
                [
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "poll_stereo";
                      slot = [];
                      loc = "i2s_audio:poll_stereo";
                    };
                  (* Left Channel (LRCK = 0): 1-BCLK lead + 16-bit PCM TX/RX *)
                  Vliw [ Op_pin_oe 0x4 ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x01);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "i2s_audio:wait_l_lead";
                    };
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x17);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "i2s_audio:wait_l_data";
                    };
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  (* Right Channel (LRCK = 1): 1-BCLK lead + 16-bit PCM TX/RX *)
                  Wait_while
                    { cond = Tx_fifo_empty; loc = "i2s_audio:wait_r_fifo" };
                  Vliw [ Op_pin_oe 0x4; Op_pin_out 0x4 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x01);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "i2s_audio:wait_r_lead";
                    };
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x17);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "i2s_audio:wait_r_data";
                    };
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "poll_stereo"; slot = [] };
                ];
              loc = "i2s_audio:poll_stereo";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "i2s_audio:transport";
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
                loc = "i2s_audio:on_send";
              };
            On_frame
              {
                require_crc_ok = false;
                filter_dst = None;
                deadline = Some (dur_us (us 20));
                loc = "i2s_audio:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "I2sStereoPcm16";
                      direction = `Full_duplex;
                      parity_or_crc_check = false;
                    };
                loc = "i2s_audio:session";
              };
          ];
      };
  }

(* 4. NEC Infrared Remote Control Transceiver (nec_ir.pasm / tb_nec_ir.sv) *)
let nec_ir_spec : protocol_spec =
  {
    name = "nec_ir";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (baud 1_778); (* 562.5 us base sub-slot tick *)
        Custom_bound
          {
            name = "leader_mark";
            min_dur = dur_us (us 9_000); (* 16T = 9.0 ms leader mark *)
            max_dur = None;
          };
        Custom_bound
          {
            name = "leader_space";
            min_dur = dur_us (us 4_500); (* 8T = 4.5 ms leader space *)
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 }; (* Scaled 1T = 16 clocks *)
            Timer1_reload { cycles = 24; frac = 0 }; (* Scaled 1.5T RX sample point *)
            Tx_shifter_ctrl 0xC1; (* Auto-chain, chain, Timer0, LSB-first *)
            Tx_frame_len 0; (* 32 sub-slots/word *)
            Rx_shifter_ctrl 0x12; (* Timer1, LSB-first, auto-push *)
            Rx_frame_len 0; (* 32-bit NEC frame *)
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 }; (* uio[0] IR TX *)
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 4 }; (* uio[0] idle-LOW fallback *)
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x01); (* uio[1] active-low IR RX *)
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 0x01);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x2 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0xC1);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                ];
              loc = "nec_ir:init";
            };
            {
              state_name = "idle_poll";
              stmts =
                [
                  Branch_if
                    {
                      cond = Cond_code Isa_csr.PinLow;
                      target = "rx_nec";
                      slot = [];
                      loc = "nec_ir:idle_rx";
                    };
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "idle_poll";
                      slot = [];
                      loc = "nec_ir:idle_tx";
                    };
                ];
              loc = "nec_ir:idle_poll";
            };
            {
              state_name = "tx_nec";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "nec_ir:wait_tx";
                    };
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x11);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
              loc = "nec_ir:tx_nec";
            };
            {
              state_name = "rx_nec";
              stmts =
                [
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.PinLow;
                      loc = "nec_ir:wait_ldr_mark";
                    };
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.PinHigh;
                      loc = "nec_ir:wait_ldr_space";
                    };
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x12);
                  Vliw [ Op_loop_load 31 ];
                  Label "rx_bit_loop";
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.PinLow;
                      loc = "nec_ir:wait_mark_end";
                    };
                  Vliw [ Op_timer_start (Timer1, `Oneshot) ];
                  Repeat_pace { count = 1; timer = Timer1 };
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.PinHigh;
                      loc = "nec_ir:wait_next_mark";
                    };
                  Loop_decr_branch { target = "rx_bit_loop"; slot = [] };
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.PinLow;
                      loc = "nec_ir:wait_stop_mark";
                    };
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
              loc = "nec_ir:rx_nec";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "nec_ir:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 563));
                loc = "nec_ir:on_send";
              };
            On_frame
              {
                require_crc_ok = false;
                filter_dst = None;
                deadline = Some (dur_us (us 563));
                loc = "nec_ir:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "NecIrFrame32";
                      direction = `Full_duplex;
                      parity_or_crc_check = true;
                    };
                loc = "nec_ir:session";
              };
          ];
      };
  }

(* 5. Philips RC-5 Infrared Transceiver (rc5_ir.pasm / tb_rc5_ir.sv) *)
let rc5_ir_spec : protocol_spec =
  {
    name = "rc5_ir";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (baud 562); (* 1.778 ms RC-5 Manchester bit period *)
        Custom_bound
          {
            name = "rc5_half_bit";
            min_dur = dur_us (us 889);
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Timer1_reload { cycles = 16; frac = 0 };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 7);
            Line_mod Manchester;
            Tx_shifter_ctrl 0x05; (* Timer0, MSB-first *)
            Tx_frame_len 14; (* 14-bit RC-5 word *)
            Rx_shifter_ctrl 0x06; (* Timer1, MSB-first, Manchester self-clocked *)
            Rx_frame_len 14;
            Channel_map { ch = 0; pin = 0; out_src = 2; oe_src = 4 }; (* uio[0] RC-5 TX *)
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x05); (* uio[5] active-low IR RX *)
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x0E);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x0E);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x06);
                ];
              loc = "rc5_ir:init";
            };
            {
              state_name = "idle_poll";
              stmts =
                [
                  Branch_if
                    {
                      cond = Rx_done;
                      target = "rx_done";
                      slot = [];
                      loc = "rc5_ir:idle_rx";
                    };
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "idle_poll";
                      slot = [];
                      loc = "rc5_ir:idle_tx";
                    };
                ];
              loc = "rc5_ir:idle_poll";
            };
            {
              state_name = "tx_rc5";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                      Op_line_mod_en;
                    ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "rc5_ir:wait_tx";
                    };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x11);
                  Vliw [ Op_irq_assert ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x06);
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
              loc = "rc5_ir:tx_rc5";
            };
            {
              state_name = "rx_done";
              stmts =
                [
                  Vliw [ Op_rx_push ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
              loc = "rc5_ir:rx_done";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "rc5_ir:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 1_778));
                loc = "rc5_ir:on_send";
              };
            On_frame
              {
                require_crc_ok = false;
                filter_dst = None;
                deadline = Some (dur_us (us 1_778));
                loc = "rc5_ir:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "Rc5Word14";
                      direction = `Full_duplex;
                      parity_or_crc_check = false;
                    };
                loc = "rc5_ir:session";
              };
          ];
      };
  }

(* 6. ISO/IEC 7816-3 Contact Smartcard T=0 Single-Wire Transceiver (iso7816.pasm / tb_iso7816.sv) *)
let iso7816_spec : protocol_spec =
  {
    name = "iso7816";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (baud 9_600); (* ISO 7816-3 default 9600 bps ETU *)
        Custom_bound
          {
            name = "t0_guard_time";
            min_dur = dur_bit_times (bit_times 2); (* 2-ETU T=0 guard time *)
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Timer1_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0x01; (* Timer0, LSB-first *)
            Tx_frame_len 10; (* {EvenParity, Data[7:0], Start=0} *)
            Rx_shifter_ctrl 0x2A; (* framing_check, auto_arm, Timer1, LSB-first *)
            Rx_frame_len 11; (* Start + 8b Data + EvenP + Guard=1 *)
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 }; (* uio[0] Open-Drain I/O *)
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x00);
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 0x00);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x0A);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x0B);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x2A);
                ];
              loc = "iso7816:init";
            };
            {
              state_name = "idle_poll";
              stmts =
                [
                  Branch_if
                    {
                      cond = Rx_done;
                      target = "rx_byte";
                      slot = [];
                      loc = "iso7816:idle_rx";
                    };
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "idle_poll";
                      slot = [];
                      loc = "iso7816:idle_tx";
                    };
                ];
              loc = "iso7816:idle_poll";
            };
            {
              state_name = "tx_byte";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x03);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "iso7816:wait_tx";
                    };
                  (* Release I/O to Hi-Z and sample NACK at 10.5 ETU *)
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Vliw [ Op_timer_start (Timer1, `Oneshot) ];
                  Repeat_pace { count = 1; timer = Timer1 };
                  Branch_if
                    {
                      cond = Cond_code Isa_csr.PinLow;
                      target = "tx_nack";
                      slot = [];
                      loc = "iso7816:nack_check";
                    };
                  (* Guard time clean -> finish 2nd guard ETU and signal ACK *)
                  Repeat_pace { count = 2; timer = Timer0 };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x2A);
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
              loc = "iso7816:tx_byte";
            };
            {
              state_name = "tx_nack";
              stmts =
                [
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.PinLow;
                      loc = "iso7816:wait_nack_rel";
                    };
                  Repeat_pace { count = 1; timer = Timer0 };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x02);
                  Vliw [ Op_irq_assert ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x2A);
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
              loc = "iso7816:tx_nack";
            };
            {
              state_name = "rx_byte";
              stmts =
                [
                  Vliw [ Op_rx_push ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x11);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
              loc = "iso7816:rx_byte";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "iso7816:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 104));
                loc = "iso7816:on_send";
              };
            On_frame
              {
                require_crc_ok = false;
                filter_dst = None;
                deadline = Some (dur_us (us 104));
                loc = "iso7816:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_control_handshake
                    {
                      token_codec = "Iso7816ApduHeader";
                      data_codec = "Iso7816T0Byte";
                      ack_pid = 0x10;
                      nak_pid = 0x02;
                    };
                loc = "iso7816:session";
              };
          ];
      };
  }

(* 7. Modbus RTU RS-485 Transceiver with Hardware CRC-16-IBM (modbus_rtu.pasm / tb_modbus_rtu.sv) *)
let modbus_rtu_spec : protocol_spec =
  {
    name = "modbus_rtu";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (baud 19_200); (* Standard Modbus RTU 19.2 kbps 8N1 *)
        Ifg (dur_bit_times (bit_times 35)); (* T3.5 = 3.5-character silence *)
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Timer1_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0x01; (* Timer0, LSB-first *)
            Tx_frame_len 10; (* 8N1 *)
            Rx_shifter_ctrl 0x6A; (* rx_crc_step, framing_check, auto_arm, Timer1 *)
            Rx_frame_len 10; (* 8N1 *)
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 }; (* uio[0] RS-485 TXD *)
            Channel_map { ch = 1; pin = 1; out_src = 0; oe_src = 4 }; (* uio[1] RS-485 DE  *)
            Crc_cfg
              {
                width = 16;
                poly = 0x8005l;
                seed = 0xFFFFl;
                expect = 0x0000l;
                refin = false;
                refout = true;
                xorout = false;
              };
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x05); (* uio[5] RS-485 RXD *)
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 0x05);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x2 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x0A);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x0A);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x6A);
                  Vliw [ Op_crc_reset ];
                ];
              loc = "modbus_rtu:init";
            };
            {
              state_name = "idle_poll";
              stmts =
                [
                  Branch_if
                    {
                      cond = Rx_done;
                      target = "rx_frame";
                      slot = [];
                      loc = "modbus_rtu:idle_rx";
                    };
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "idle_poll";
                      slot = [];
                      loc = "modbus_rtu:idle_tx";
                    };
                ];
              loc = "modbus_rtu:idle_poll";
            };
            {
              state_name = "tx_frame";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Vliw [ Op_pin_oe 0x2; Op_pin_out 0x2 ];
                  Label "tx_next_byte";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "modbus_rtu:wait_tx_byte";
                    };
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "tx_end";
                      slot = [];
                      loc = "modbus_rtu:tx_more";
                    };
                  Goto_slot { target = "tx_next_byte"; slot = [] };
                ];
              loc = "modbus_rtu:tx_frame";
            };
            {
              state_name = "tx_end";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x2 ];
                  Repeat_pace { count = 35; timer = Timer0 };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x11);
                  Vliw [ Op_irq_assert ];
                  Vliw [ Op_crc_reset ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x6A);
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
              loc = "modbus_rtu:tx_end";
            };
            {
              state_name = "rx_frame";
              stmts =
                [
                  Vliw [ Op_rx_push ];
                  Vliw [ Op_timer_start (Timer0, `Periodic) ];
                  Vliw [ Op_loop_load 34 ];
                  Label "rx_t35_wait";
                  Repeat_pace { count = 1; timer = Timer0 };
                  Branch_if
                    {
                      cond = Rx_done;
                      target = "rx_frame";
                      slot = [];
                      loc = "modbus_rtu:rx_next";
                    };
                  Loop_decr_branch { target = "rx_t35_wait"; slot = [] };
                  Branch_if
                    {
                      cond = Crc_ok;
                      target = "rx_ok";
                      slot = [];
                      loc = "modbus_rtu:rx_crc";
                    };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x02);
                  Goto_slot { target = "rx_done"; slot = [] };
                  Label "rx_ok";
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Label "rx_done";
                  Vliw [ Op_irq_assert ];
                  Vliw [ Op_crc_reset ];
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
              loc = "modbus_rtu:rx_frame";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "modbus_rtu:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 520));
                loc = "modbus_rtu:on_send";
              };
            On_frame
              {
                require_crc_ok = true;
                filter_dst = None;
                deadline = Some (dur_us (us 520));
                loc = "modbus_rtu:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "ModbusRtuFrame";
                      crc_width = Some 16;
                      crc_poly = Some 0x8005;
                      expect_rx_words = 4;
                    };
                loc = "modbus_rtu:session";
              };
          ];
      };
  }

(* 8. MIDI 1.0 (31.25 kbps Current Loop) Full-Duplex Transceiver (midi.pasm / tb_midi.sv) *)
let midi_spec : protocol_spec =
  {
    name = "midi";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (baud 31_250); (* Exact 31.250 kbps @ 50 MHz: /16 * 100 = 1600 clks *)
      ];
    wire =
      {
        config =
          [
            Prescaler_div 16;
            Timer0_reload { cycles = 100; frac = 0 };
            Timer1_reload { cycles = 100; frac = 0 };
            Tx_shifter_ctrl 0x01; (* Timer0, LSB-first *)
            Tx_frame_len 10; (* 8N1 *)
            Rx_shifter_ctrl 0x2A; (* framing_check, auto_arm, Timer1 *)
            Rx_frame_len 10; (* 8N1 *)
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 }; (* uio[0] MIDI OUT *)
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x05); (* uio[5] MIDI IN *)
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x0A);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x0A);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x2A);
                ];
              loc = "midi:init";
            };
            {
              state_name = "idle_poll";
              stmts =
                [
                  Branch_if
                    {
                      cond = Rx_done;
                      target = "rx_midi";
                      slot = [];
                      loc = "midi:idle_rx";
                    };
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "idle_poll";
                      slot = [];
                      loc = "midi:idle_tx";
                    };
                ];
              loc = "midi:idle_poll";
            };
            {
              state_name = "tx_midi";
              stmts =
                [
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Label "wait_tx";
                  Branch_if
                    {
                      cond = Rx_done;
                      target = "rx_during_tx";
                      slot = [];
                      loc = "midi:tx_rx_poll";
                    };
                  Branch_if
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      target = "wait_tx";
                      slot = [];
                      loc = "midi:wait_tx";
                    };
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "tx_midi_more";
                      slot = [];
                      loc = "midi:tx_more";
                    };
                  Goto_slot { target = "tx_midi"; slot = [] };
                ];
              loc = "midi:tx_midi";
            };
            {
              state_name = "tx_midi_more";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x11);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
              loc = "midi:tx_midi_more";
            };
            {
              state_name = "rx_during_tx";
              stmts =
                [
                  Vliw [ Op_rx_push ];
                  Goto_slot { target = "wait_tx"; slot = [] };
                ];
              loc = "midi:rx_during_tx";
            };
            {
              state_name = "rx_midi";
              stmts =
                [
                  Vliw [ Op_rx_push ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
              loc = "midi:rx_midi";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "midi:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 320));
                loc = "midi:on_send";
              };
            On_frame
              {
                require_crc_ok = false;
                filter_dst = None;
                deadline = Some (dur_us (us 320));
                loc = "midi:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "MidiMessageByte";
                      direction = `Full_duplex;
                      parity_or_crc_check = false;
                    };
                loc = "midi:session";
              };
          ];
      };
  }

let wave2_specs : Ast.protocol_spec list =
  [
    mdio_c45_spec;
    mil1553_spec;
    i2s_audio_spec;
    nec_ir_spec;
    rc5_ir_spec;
    iso7816_spec;
    modbus_rtu_spec;
    midi_spec;
  ]
