(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/specs_wave1.ml                                  *)
(* Description: Strongly-typed OCaml protocol specifications for Wave 1         *)
(*              protocols (usb_fs, mdio, hdlc, ws2812b, dshot600).              *)
(*              Lowered via typed SBB-08 VLIW AST constructors with zero raw    *)
(*              .pasm strings, matching committed compiler/proto-asm/examples/  *)
(*              .hex binaries bit-for-bit.                                      *)
(* ============================================================================ *)

open Units
open Ast

(* 1. USB 1.1 / 2.0 Full-Speed (12 Mbit/s) Packet Transceiver (usb_fs.pasm) *)
let usb_fs_spec : protocol_spec =
  let dp_pin : pin_ref = { name = "dp"; pin_or_sig = 1 } in
  {
    name = "usb_fs";
    core_clock = mhz 48.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (mhz 12.0); (* 12 Mbit/s Full-Speed USB: T = 4 clocks @ 48 MHz *)
        Custom_bound
          {
            name = "se0_eop";
            min_dur = dur_bit_times (bit_times 2); (* 2-bit Single-Ended Zero EOP *)
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 4; frac = 0 };
            Timer1_reload { cycles = 4; frac = 0 };
            Line_mod Nrzi;
            Tx_shifter_ctrl 0xC1;
            Tx_frame_len 0;
            Rx_shifter_ctrl 0x02;
            Rx_frame_len 8;
            Channel_map { ch = 0; pin = 1; out_src = 2; oe_src = 2 }; (* uio[1] D+ active NRZI *)
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 0 }; (* uio[0] D- EOP latch *)
            Channel_map { ch = 2; pin = 1; out_src = 0; oe_src = 0 }; (* uio[1] D+ EOP latch *)
            Crc_cfg
              {
                width = 16;
                poly = 0x8005l;
                seed = 0xFFFFl;
                expect = 0x800Dl;
                refin = true;
                refout = true;
                xorout = true;
              };
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x01);
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 0x01);
            Csr_init (Isa_csr.CSR_STUFFER_CONFIG, 0xB6);
            Csr_init (Isa_csr.CSR_TIMER_RESYNC, 0x15);
            Csr_init (Isa_csr.CSR_SYNC_PAT_LO, 0x01);
            Csr_init (Isa_csr.CSR_SYNC_PAT_HI, 0x00);
            Csr_init (Isa_csr.CSR_SYNC_CTRL, 0x2F);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "usb_fs:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_STUFFER_CONFIG, 0xB6);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0xC1);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x08);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TIMER_RESYNC, 0x15);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_PAT_LO, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_PAT_HI, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x2F);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OE_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH2, 0x01);
                  Vliw [ Op_pin_out 0x6; Op_stuff_err_clr ];
                ];
            };
            {
              state_name = "idle_poll";
              loc = "usb_fs:idle_poll";
              stmts =
                [
                  Branch_if
                    {
                      cond = Pin_low_on dp_pin;
                      target = "rx_packet";
                      slot = [];
                      loc = "usb_fs:idle_poll:rx";
                    };
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "idle_poll";
                      slot = [];
                      loc = "usb_fs:idle_poll:tx";
                    };
                ];
            };
            {
              state_name = "tx_packet";
              loc = "usb_fs:tx_packet";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x00);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_crc_reset;
                      Op_timer_start (Timer0, `Periodic);
                      Op_line_mod_en;
                      Op_stuff_en;
                    ];
                  Vliw [ Op_pin_oe 0x6 ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "usb_fs:wait_tx_done";
                    };
                  Repeat_pace { count = 1; timer = Timer0 };
                  Vliw [ Op_nop ];
                  Vliw [ Op_nop ];
                  Vliw [ Op_pin_oe 0x6; Op_pin_out 0x4 ];
                  Vliw [ Op_nop ];
                  Vliw [ Op_nop ];
                  Vliw [ Op_nop ];
                  Vliw [ Op_pin_out 0x6; Op_stuff_err_clr ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x2F);
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
            };
            {
              state_name = "rx_packet";
              loc = "usb_fs:rx_packet";
              stmts =
                [
                  Wait_until
                    {
                      cond = Rx_done;
                      timeout = None;
                      loc = "usb_fs:rx_frame_done";
                    };
                  Wait_until
                    {
                      cond = Pin_low_on dp_pin;
                      timeout = Some (dur_us (us 50));
                      loc = "usb_fs:rx_se0";
                    };
                  Wait_until
                    {
                      cond = Pin_high_on dp_pin;
                      timeout = Some (dur_us (us 50));
                      loc = "usb_fs:rx_eop_j";
                    };
                  Vliw [ Op_rx_push; Op_stuff_err_clr ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_poll"; slot = [] };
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
          loc = "usb_fs:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 10));
                loc = "usb_fs:on_send";
              };
            On_frame
              {
                require_crc_ok = true;
                filter_dst = None;
                deadline = Some (dur_us (us 10));
                loc = "usb_fs:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_control_handshake
                    {
                      token_codec = "UsbFsTokenPacket";
                      data_codec = "UsbFsDataPacket";
                      ack_pid = 0xD2;
                      nak_pid = 0x5A;
                    };
                loc = "usb_fs:session";
              };
          ];
      };
  }

(* 2. IEEE 802.3 Clause 22 Ethernet PHY Management (mdio.pasm) *)
let mdio_spec : protocol_spec =
  let mdio_pin : pin_ref = { name = "mdio"; pin_or_sig = 0 } in
  {
    name = "mdio";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (khz 3_125.0); (* 3.125 MHz MDC clock: T = 16 clocks @ 50 MHz *)
        Custom_bound
          {
            name = "clause22_frame";
            min_dur = dur_bit_times (bit_times 64);
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0x05;
            Tx_frame_len 0;
            Rx_shifter_ctrl 0x17;
            Rx_frame_len 16;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 2 }; (* uio[0] MDIO *)
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 4 }; (* uio[1] MDC  *)
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 0x08);
            Csr_init (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01);
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x00);
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 0x00);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "mdio:init";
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
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x00);
                ];
            };
            {
              state_name = "poll_req";
              loc = "mdio:poll_req";
              stmts =
                [
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "poll_req";
                      slot = [];
                      loc = "mdio:poll_req:wait";
                    };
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
                      loc = "mdio:wait_pre";
                    };
                  Wait_while
                    {
                      cond = Tx_fifo_empty;
                      loc = "mdio:wait_hdr_word";
                    };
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
                      loc = "mdio:wait_hdr";
                    };
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x01);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "mdio:wait_ta1";
                    };
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "mdio:wait_ta0";
                    };
                  Branch_if
                    {
                      cond = Pin_high_on mdio_pin;
                      target = "no_phy_ack";
                      slot = [];
                      loc = "mdio:check_ta0";
                    };
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x17);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "mdio:wait_rdata";
                    };
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "poll_req"; slot = [] };
                ];
            };
            {
              state_name = "no_phy_ack";
              loc = "mdio:no_phy_ack";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x10);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "mdio:wait_noack";
                    };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x02);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "poll_req"; slot = [] };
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
          loc = "mdio:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = true;
                deadline = Some (dur_us (us 25));
                loc = "mdio:on_send";
              };
            On_frame
              {
                require_crc_ok = false;
                filter_dst = None;
                deadline = Some (dur_us (us 25));
                loc = "mdio:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "MdioClause22Frame";
                      crc_width = None;
                      crc_poly = None;
                      expect_rx_words = 1;
                    };
                loc = "mdio:session";
              };
          ];
      };
  }

(* 3. ISO/IEC 13239 HDLC / SDLC Frame Transceiver (hdlc.pasm) *)
let hdlc_spec : protocol_spec =
  let sync_locked_sig : pin_ref =
    { name = "sync_locked"; pin_or_sig = Isa_csr.CondPinInternal.sync_locked }
  in
  {
    name = "hdlc";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (khz 3_125.0); (* 3.125 Mbit/s: T = 16 clocks @ 50 MHz *)
        Custom_bound
          {
            name = "closing_flag_delim";
            min_dur = dur_bit_times (bit_times 8);
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Timer1_reload { cycles = 16; frac = 0 };
            Line_mod Nrz;
            Tx_shifter_ctrl 0x41;
            Tx_frame_len 0;
            Rx_shifter_ctrl 0x42;
            Rx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 2; oe_src = 4 }; (* uio[0] TX *)
            Crc_cfg
              {
                width = 16;
                poly = 0x1021l;
                seed = 0xFFFFl;
                expect = 0x0000l;
                refin = false;
                refout = true;
                xorout = false;
              };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 0x07);
            Csr_init (Isa_csr.CSR_STUFFER_CONFIG, 0xB5);
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x05);
            Csr_init (Isa_csr.CSR_TIMER_RESYNC, 0x15);
            Csr_init (Isa_csr.CSR_SYNC_PAT_LO, 0x7E);
            Csr_init (Isa_csr.CSR_SYNC_PAT_HI, 0x00);
            Csr_init (Isa_csr.CSR_SYNC_CTRL, 0x2F);
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 0x0F);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "hdlc:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_STUFFER_CONFIG, 0xB5);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x41);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x42);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_TIMER_RESYNC, 0x15);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_PAT_LO, 0x7E);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_PAT_HI, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x2F);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0F);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Vliw [ Op_stuff_err_clr ];
                ];
            };
            {
              state_name = "idle_poll";
              loc = "hdlc:idle_poll";
              stmts =
                [
                  Branch_if
                    {
                      cond = Pin_high_on sync_locked_sig;
                      target = "rx_frame";
                      slot = [];
                      loc = "hdlc:idle_poll:rx";
                    };
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "idle_poll";
                      slot = [];
                      loc = "hdlc:idle_poll:tx";
                    };
                ];
            };
            {
              state_name = "tx_frame";
              loc = "hdlc:tx_frame";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x41);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x08);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_crc_reset;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Wait_while
                    {
                      cond = Tx_fifo_empty;
                      loc = "hdlc:wait_pay";
                    };
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw [ Op_shift_load; Op_tx_pop; Op_stuff_en ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameDone;
                      loc = "hdlc:wait_hold1";
                    };
                  Vliw [ Op_crc_reset ];
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x71);
                  Vliw [ Op_shift_load; Op_stuff_en ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameDone;
                      loc = "hdlc:wait_hold2";
                    };
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x41);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x08);
                  Wait_while
                    {
                      cond = Tx_fifo_empty;
                      loc = "hdlc:wait_close";
                    };
                  Vliw [ Op_shift_load; Op_tx_pop ];
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameDone;
                      loc = "hdlc:wait_hold3";
                    };
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      loc = "hdlc:wait_tx_end";
                    };
                  Vliw [ Op_stuff_err_clr ];
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x42);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x2F);
                  Goto_slot { target = "idle_poll"; slot = [] };
                ];
            };
            {
              state_name = "rx_frame";
              loc = "hdlc:rx_frame";
              stmts =
                [
                  Wait_until
                    {
                      cond = Rx_done;
                      timeout = None;
                      loc = "hdlc:rx_payload";
                    };
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x10);
                  Vliw [ Op_rx_push ];
                  Wait_until
                    {
                      cond = Rx_done;
                      timeout = None;
                      loc = "hdlc:rx_fcs";
                    };
                  Vliw [ Op_rx_push ];
                  Branch_if
                    {
                      cond = Cond_code Isa_csr.StuffErr;
                      target = "rx_crc_err";
                      slot = [];
                      loc = "hdlc:check_stuff";
                    };
                  Branch_if
                    {
                      cond = Crc_ok;
                      target = "rx_ok";
                      slot = [];
                      loc = "hdlc:check_crc";
                    };
                  Label "rx_crc_err";
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x02);
                  Goto_slot { target = "rx_done"; slot = [] };
                  Label "rx_ok";
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Label "rx_done";
                  Vliw [ Op_irq_assert ];
                  Vliw [ Op_timer_start (Timer0, `Periodic) ];
                  Repeat_pace { count = 9; timer = Timer0 };
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x00);
                  Vliw [ Op_stuff_err_clr ];
                  Goto_slot { target = "idle_poll"; slot = [] };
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
          loc = "hdlc:transport";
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
                loc = "hdlc:on_send";
              };
            On_frame
              {
                require_crc_ok = true;
                filter_dst = None;
                deadline = Some (dur_us (us 20));
                loc = "hdlc:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "HdlcFrame";
                      direction = `Full_duplex;
                      parity_or_crc_check = true;
                    };
                loc = "hdlc:session";
              };
          ];
      };
  }

(* 4. WS2812B / SK6812 800 kHz Asymmetric PWM RGB LED Driver (ws2812b.pasm) *)
let ws2812b_spec : protocol_spec =
  {
    name = "ws2812b";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (khz 800.0); (* 3 sub-slots * 420 ns = 1.26 us bit time *)
        Custom_bound
          {
            name = "reset_latch";
            min_dur = dur_us (us 50); (* >= 50 us LOW reset latch *)
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 21; frac = 0 };
            Tx_shifter_ctrl 0x45;
            Tx_frame_len 24;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 }; (* uio[0] DIN active serializer *)
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 4 }; (* uio[0] DIN idle-LOW fallback *)
            Csr_init (Isa_csr.CSR_IRQ_MASK, 0x10);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "ws2812b:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x2 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x45);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x18);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "idle_poll";
              loc = "ws2812b:idle_poll";
              stmts =
                [
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "idle_poll";
                      slot = [];
                      loc = "ws2812b:idle_poll:wait";
                    };
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                ];
            };
            {
              state_name = "chain_poll";
              loc = "ws2812b:chain_poll";
              stmts =
                [
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "check_busy";
                      slot = [];
                      loc = "ws2812b:chain_poll:empty";
                    };
                  Wait_while
                    {
                      cond = Cond_code Isa_csr.TxFrameDone;
                      loc = "ws2812b:wait_hold";
                    };
                  Vliw [ Op_shift_load; Op_tx_pop ];
                  Goto_slot { target = "chain_poll"; slot = [] };
                ];
            };
            {
              state_name = "check_busy";
              loc = "ws2812b:check_busy";
              stmts =
                [
                  Branch_if
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      target = "chain_poll";
                      slot = [];
                      loc = "ws2812b:check_busy:loop";
                    };
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Repeat_pace { count = 121; timer = Timer0 };
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_poll"; slot = [] };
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
          loc = "ws2812b:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 10));
                loc = "ws2812b:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "Ws2812bGrbPixel";
                      direction = `Tx_only;
                      parity_or_crc_check = false;
                    };
                loc = "ws2812b:session";
              };
          ];
      };
  }

(* 5. DShot600 (600 kbps) ESC Frame Transmitter (dshot600.pasm) *)
let dshot600_spec : protocol_spec =
  {
    name = "dshot600";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (khz 600.0); (* 8 sub-slots * 200 ns = 1.60 us bit time *)
        Custom_bound
          {
            name = "inter_frame_dead_time";
            min_dur = dur_us (us 20); (* >= 20 us LOW dead time *)
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 10; frac = 0 };
            Tx_shifter_ctrl 0xC5;
            Tx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 }; (* uio[0] ESC active serializer *)
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 4 }; (* uio[0] idle-LOW fallback *)
            Csr_init (Isa_csr.CSR_IRQ_MASK, 0x10);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "dshot600:init";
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
              state_name = "idle_poll";
              loc = "dshot600:idle_poll";
              stmts =
                [
                  Branch_if
                    {
                      cond = Tx_fifo_empty;
                      target = "idle_poll";
                      slot = [];
                      loc = "dshot600:idle_poll:wait";
                    };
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
                      loc = "dshot600:wait_frame";
                    };
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Repeat_pace { count = 105; timer = Timer0 };
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_poll"; slot = [] };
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
          loc = "dshot600:transport";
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
                loc = "dshot600:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "Dshot600Frame";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "dshot600:session";
              };
          ];
      };
  }

let wave1_specs : protocol_spec list =
  [ usb_fs_spec; mdio_spec; hdlc_spec; ws2812b_spec; dshot600_spec ]
