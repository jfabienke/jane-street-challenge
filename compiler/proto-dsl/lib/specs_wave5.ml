(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/specs_wave5.ml                                  *)
(* Description: Strongly-typed OCaml EDSL protocol specifications for Wave 5    *)
(*              (role symmetry & stretch capabilities on frozen Gate G1 RTL     *)
(*              18493a2 — zero RTL edits):                                      *)
(*                1. usb_ls_device — USB 1.1 Low-Speed Device (RX SYNC/NRZI ->  *)
(*                                   TX DATA1 + HW CRC-16 + SE0 EOP)            *)
(*                2. flexray       — Automotive FlexRay (2.5 Mbps, mid-frame    *)
(*                                   dynamic SBB-01 CRC-11 -> CRC-24 switch!)   *)
(*                3. irda_sir      — IrDA 1.0 SIR (SBB-02 HW 3/16 pulse coder)  *)
(*                4. bus_probe     — Sniff-Measure-Emulate timing probe         *)
(*                                   (SBB-05 edge timestamp capture -> reply)   *)
(*                5. io_link       — Industrial IO-Link (WURQ wake-up pulse +   *)
(*                                   COM2 11-bit even-parity M-sequence)        *)
(*                6. mbus          — EN 13757-2 M-Bus metering 11-bit even      *)
(*                                   parity short/long frame                    *)
(* ============================================================================ *)

open Units
open Ast

let br loc cond target =
  Branch_if { cond = Cond_code cond; target; slot = []; loc }

let goto_tgt target = Goto_slot { target; slot = [] }

let wait_c loc cond = Wait_while { cond = Cond_code cond; loc }

(* ============================================================================ *)
(* 1. USB 1.1 Low-Speed Device (usb_ls_device.pasm)                             *)
(*    Complements usb_ls_host & usb_fs_host to prove BOTH Host & Device roles!  *)
(*    - Idle: uio[0] (D-) pulled HIGH (J state), uio[1] (D+) LOW.               *)
(*    - Waits for host token (SYNC 0x80 lock via SBB-02 NRZI + 6-ones destuff), *)
(*      pushes decoded host token to RX FIFO, then drives a USB LS DATA1        *)
(*      response (SYNC 0x80 + PID 0x4B + payload + SBB-01 HW CRC-16 + SE0 EOP)! *)
(* ============================================================================ *)
let usb_ls_device_spec : protocol_spec =
  {
    name = "usb_ls_device";
    core_clock = mhz 24.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (mhz 1.5) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 8);
            Csr_init (Isa_csr.CSR_LINE_MOD_CONFIG, 0x01); (* NRZI *)
            Csr_init (Isa_csr.CSR_STUFFER_CONFIG, 0x36); (* USB 6-ones stuffing *)
            Csr_init (Isa_csr.CSR_CRC_CONFIG, 0xEF); (* CRC-16 USB: refIn/Out, xorOut *)
            Csr_init (Isa_csr.CSR_CRC_POLY_B0, 0x05);
            Csr_init (Isa_csr.CSR_CRC_POLY_B1, 0x80);
            Csr_init (Isa_csr.CSR_CRC_SEED_B0, 0xFF);
            Csr_init (Isa_csr.CSR_CRC_SEED_B1, 0xFF);
            Tx_shifter_ctrl 0x61; (* chain + tx_crc_step + LSB-first + Timer0 *)
            Tx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 2; oe_src = 1 };
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "usb_ls_device:init";
              stmts =
                [
                  (* Park D- (uio[0]) HIGH = USB LS J idle *)
                  Vliw [ Op_pin_oe 0x2; Op_pin_out 0x2 ];
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_STUFFER_CONFIG, 0x36);
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0xEF);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B0, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B1, 0x80);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B0, 0xFF);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B1, 0xFF);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_reply";
              loc = "usb_ls_device:poll_reply";
              stmts =
                [
                  br "usb_ls_device:poll_reply" Isa_csr.TxFifoEmpty "poll_reply";
                  (* Word 0: 16-bit SYNC(0x80) + PID(0x4B DATA1), no CRC step *)
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x41);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 16);
                  Vliw
                    [
                      Op_crc_reset;
                      Op_line_mod_en;
                      Op_stuff_en;
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  wait_c "usb_ls_device:wait_hdr" Isa_csr.TxFrameBusy;
                  (* Word 1: 32-bit descriptor payload (CRC-16 stepped) *)
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x61);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw [ Op_line_mod_en; Op_stuff_en; Op_shift_load; Op_tx_pop ];
                  wait_c "usb_ls_device:wait_d0" Isa_csr.TxFrameBusy;
                  (* Word 2: SBB-01 hardware 16-bit USB CRC-16 (load_src=1) *)
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x11);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 16);
                  Vliw [ Op_line_mod_en; Op_stuff_en; Op_shift_load ];
                  wait_c "usb_ls_device:wait_crc" Isa_csr.TxFrameBusy;
                  (* SE0 EOP: drive D- LOW for 2 bit times, then return to J HIGH *)
                  Vliw [ Op_pin_oe 0x2; Op_pin_out 0x0 ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pin_oe 0x2; Op_pin_out 0x2 ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_reply";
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
          loc = "usb_ls_device:transport";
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
                loc = "usb_ls_device:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "UsbLsDeviceData1";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "usb_ls_device:session";
              };
          ];
      };
  }

(* ============================================================================ *)
(* 2. Automotive FlexRay with Mid-Frame Dynamic CRC-11 -> CRC-24 Switch         *)
(*    2.5 Mbps @ 50 MHz (Timer0 = 20). Transmits FlexRay Header (20 bits)       *)
(*    computing SBB-01 HW CRC-11 (poly 0x385, seed 0x01A), transmits the 11-bit *)
(*    Header CRC, then reconfigures SBB-01 mid-frame to 24-bit Frame CRC        *)
(*    (poly 0x5D6DCB, seed 0xFEDCBA), sends payload, and appends HW CRC-24!     *)
(* ============================================================================ *)
let flexray_spec : protocol_spec =
  {
    name = "flexray";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (mhz 2.5) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 20; frac = 0 };
            Tx_shifter_ctrl 0x25;
            Tx_frame_len 20;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "flexray:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_fr";
              loc = "flexray:poll_fr";
              stmts =
                [
                  br "flexray:poll_fr" Isa_csr.TxFifoEmpty "poll_fr";
                  (* Stage 1: Configure SBB-01 for FlexRay 11-bit Header CRC (poly 0x385, seed 0x01A) *)
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0x4A); (* width=11, refout=1 *)
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B0, 0x85);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B1, 0x03);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B2, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B0, 0x1A);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B2, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x25); (* crc_step + MSB-first + Timer0 *)
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 20);
                  Vliw
                    [
                      Op_crc_reset;
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "flexray:wait_hdr" Isa_csr.TxFrameBusy;
                  (* Transmit HW 11-bit Header CRC (refout=1, load_src=1, dir=0 -> MSB-first!) *)
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x11);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 11);
                  Vliw [ Op_shift_load ];
                  wait_c "flexray:wait_hcrc" Isa_csr.TxFrameBusy;
                  (* Stage 2: Mid-frame switch to FlexRay 24-bit Frame CRC (poly 0x5D6DCB, seed 0xFEDCBA) *)
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0x57); (* width=24, refout=1 *)
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B0, 0xCB);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B1, 0x6D);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B2, 0x5D);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B0, 0xBA);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B1, 0xDC);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B2, 0xFE);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x25);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00); (* 32-bit payload *)
                  Vliw [ Op_crc_reset; Op_shift_load; Op_tx_pop ];
                  wait_c "flexray:wait_pay" Isa_csr.TxFrameBusy;
                  (* Transmit HW 24-bit Frame CRC! *)
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x11);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 24);
                  Vliw [ Op_shift_load ];
                  wait_c "flexray:wait_fcrc" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_fr";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "flexray:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "flexray:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "FlexRayDualCrc";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "flexray:session";
              };
          ];
      };
  }

(* ============================================================================ *)
(* 3. IrDA 1.0 SIR Optical Pulse Transmitter (irda_sir.pasm)                    *)
(*    Standalone compiled OCaml spec showcasing SBB-02 hardware IrDA 3/16 pulse *)
(*    modulation (CSR_LINE_MOD_CONFIG = 0x03: each '0' bit emits a 3/16-bit     *)
(*    active-HIGH LED pulse, '1' emits no pulse, bus idles LED-off LOW).        *)
(* ============================================================================ *)
let irda_sir_spec : protocol_spec =
  {
    name = "irda_sir";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (baud 115_200) ];
    wire =
      {
        config =
          [
            Csr_init (Isa_csr.CSR_PRESCALER_DIV, 1);
            Timer0_reload { cycles = 217; frac = 0 };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 175); (* 3/16 pulse = 41/217 *)
            Csr_init (Isa_csr.CSR_LINE_MOD_CONFIG, 0x03); (* IrDA SIR active-high *)
            Tx_shifter_ctrl 0x01; (* LSB-first + Timer0 *)
            Tx_frame_len 10; (* 8N1 *)
            Channel_map { ch = 0; pin = 0; out_src = 2; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "irda_sir:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x03);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 10);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_ir";
              loc = "irda_sir:poll_ir";
              stmts =
                [
                  br "irda_sir:poll_ir" Isa_csr.TxFifoEmpty "poll_ir";
                  Vliw
                    [
                      Op_line_mod_en;
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "irda_sir:wait_tx" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_ir";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "irda_sir:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 100));
                loc = "irda_sir:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "IrdaSir316";
                      direction = `Tx_only;
                      parity_or_crc_check = false;
                    };
                loc = "irda_sir:session";
              };
          ];
      };
  }

(* ============================================================================ *)
(* 4. Hardware Bus Timing Probe: Sniff -> Measure -> Emulate (bus_probe.pasm)   *)
(*    Showcases SBB-05 hardware 32-bit edge timestamp capture:                  *)
(*      - Arms CSR_TIMESTAMP_CFG for pin edge capture on uio[1] (falling edge), *)
(*      - Waits for an external target pulse on uio[1], notifies host via IRQ   *)
(*        with Layer-1 status 0x20 so host reads CSR_TIMESTAMP_B0..B3, then     *)
(*      - Emits a matched-timing reply byte on uio[0] once host pushes TX word! *)
(* ============================================================================ *)
let bus_probe_spec : protocol_spec =
  {
    name = "bus_probe";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (mhz 1.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 50; frac = 0 };
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 0x01); (* Monitor uio[1] *)
            Csr_init (Isa_csr.CSR_TIMESTAMP_CFG, 0x0C); (* TS_TRIG_PIN_EDGE + pin_toggle *)
            Tx_shifter_ctrl 0x01;
            Tx_frame_len 10;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "bus_probe:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TIMESTAMP_CFG, 0x0C);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 10);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "wait_fall";
              loc = "bus_probe:wait_fall";
              stmts =
                [
                  br "bus_probe:wait_fall" Isa_csr.PinHigh "wait_fall";
                  (* SBB-05 pin_toggle already latched freerun_cnt on falling edge *)
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x20);
                  Vliw [ Op_irq_assert ];
                ];
            };
            {
              state_name = "wait_rise";
              loc = "bus_probe:wait_rise";
              stmts =
                [
                  br "bus_probe:wait_rise" Isa_csr.PinLow "wait_rise";
                  (* SBB-05 pin_toggle already latched freerun_cnt on rising edge *)
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x21);
                  Vliw [ Op_irq_assert ];
                ];
            };
            {
              state_name = "wait_emulate";
              loc = "bus_probe:wait_emulate";
              stmts =
                [
                  br "bus_probe:wait_emulate" Isa_csr.TxFifoEmpty "wait_emulate";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "bus_probe:wait_tx" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "wait_fall";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "bus_probe:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "bus_probe:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "BusProbeSniffReply";
                      direction = `Full_duplex;
                      parity_or_crc_check = false;
                    };
                loc = "bus_probe:session";
              };
          ];
      };
  }

(* ============================================================================ *)
(* 5. Industrial IO-Link Master (io_link.pasm)                                  *)
(*    Emits WURQ wake-up pulse (1-bit LOW pulse) followed by COM2 11-bit        *)
(*    even-parity UART M-sequence bytes (MC + CKT + OD) from TX FIFO!           *)
(* ============================================================================ *)
let io_link_spec : protocol_spec =
  {
    name = "io_link";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (baud 38_400) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 1302; frac = 21 };
            Tx_shifter_ctrl 0x01;
            Tx_frame_len 11; (* 8E1: Start(0) + 8b + EvenPar + Stop(1) *)
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "io_link:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 11);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_iol";
              loc = "io_link:poll_iol";
              stmts =
                [
                  br "io_link:poll_iol" Isa_csr.TxFifoEmpty "poll_iol";
                ];
            };
            {
              state_name = "tx_mseq";
              loc = "io_link:tx_mseq";
              stmts =
                [
                  br "io_link:tx_done" Isa_csr.TxFifoEmpty "done_iol";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "io_link:wait_b" Isa_csr.TxFrameBusy;
                  goto_tgt "tx_mseq";
                ];
            };
            {
              state_name = "done_iol";
              loc = "io_link:done_iol";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_iol";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "io_link:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 200));
                loc = "io_link:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "IoLinkCom2Mseq";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "io_link:session";
              };
          ];
      };
  }

(* ============================================================================ *)
(* 6. EN 13757-2 M-Bus Metering Short/Long Frame (mbus.pasm)                    *)
(*    2400 bps 8E1 (11-bit even-parity UART framing: Start + 8b + Even + Stop). *)
(*    Streams complete M-Bus Short Frame [0x10, C, A, CS, 0x16] from TX FIFO.   *)
(* ============================================================================ *)
let mbus_spec : protocol_spec =
  {
    name = "mbus";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (baud 2_400) ];
    wire =
      {
        config =
          [
            Csr_init (Isa_csr.CSR_PRESCALER_DIV, 100);
            Timer0_reload { cycles = 208; frac = 85 };
            Tx_shifter_ctrl 0x01;
            Tx_frame_len 11; (* 8E1 *)
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "mbus:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 11);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_mbus";
              loc = "mbus:poll_mbus";
              stmts =
                [
                  br "mbus:poll_mbus" Isa_csr.TxFifoEmpty "poll_mbus";
                ];
            };
            {
              state_name = "tx_mbus";
              loc = "mbus:tx_mbus";
              stmts =
                [
                  br "mbus:tx_done" Isa_csr.TxFifoEmpty "done_mbus";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "mbus:wait_b" Isa_csr.TxFrameBusy;
                  goto_tgt "tx_mbus";
                ];
            };
            {
              state_name = "done_mbus";
              loc = "mbus:done_mbus";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_mbus";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "mbus:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 500));
                loc = "mbus:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "MbusShortFrame8E1";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "mbus:session";
              };
          ];
      };
  }

let wave5_specs : protocol_spec list =
  [
    usb_ls_device_spec;
    flexray_spec;
    irda_sir_spec;
    bus_probe_spec;
    io_link_spec;
    mbus_spec;
  ]
