(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/specs_wave4.ml                                  *)
(* Description: Strongly-typed OCaml EDSL protocol specifications for Wave 4    *)
(*              (high-impact competitor parity & stretch protocols on frozen    *)
(*              Gate G1 RTL 18493a2 — zero RTL edits):                          *)
(*                1. usb_pd    — USB Power Delivery 2.0/3.0 (300 kbps BMC +     *)
(*                               4b/5b SOP + CRC-32 + EOP)                      *)
(*                2. dali      — IEC 62386 DALI (1200 bps Manchester forward)   *)
(*                3. lin       — LIN 2.2A / ISO 17987 (13-bit Break + 0x55 +    *)
(*                               PID + Data + Enhanced Checksum)                *)
(*                4. sdcard_sd — Native 1-bit SD Bus (48-bit CMD + HW CRC-7)    *)
(*                5. i3c       — MIPI I3C (Open-Drain 0x7E/W -> Push-Pull CCC)  *)
(*                6. can_fd    — CAN FD (Mid-frame BRS baud switch + HW CRC-17) *)
(* ============================================================================ *)

open Units
open Ast

let br loc cond target =
  Branch_if { cond = Cond_code cond; target; slot = []; loc }

let goto_tgt target = Goto_slot { target; slot = [] }

let wait_c loc cond = Wait_while { cond = Cond_code cond; loc }

(* Boot with HOST_FLAG0 for host-paced, bidirectional bursts. A FIFO
   word clocks 1..32 bits (CSR lengths). Capture resolved data on SCL/CLK
   rising edges, including externally driven slots. Hold clock low while
   the host changes direction or drains the result. *)
let select_exchange =
  [ Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 11);
    br "exchange:mode" Isa_csr.PinHigh "exchange";
    Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0) ]

let exchange_states =
  let open Isa_csr in
  let wr r n = Csr_write_stmt (r,n) in
  [ { state_name = "exchange"; loc = "exchange:init";
      stmts = [ wr CSR_IO_SPI_MODE 0; wr CSR_SHIFT_CLK_PIN 1;
                wr CSR_TX_SHIFTER_CTRL 5;
                wr CSR_IO_CROSSBAR_CH0 0; wr CSR_IO_CROSSBAR_CH1 1;
                wr CSR_CH0_OUT_SRC 1; wr CSR_CH1_OUT_SRC 5 ] };
    { state_name = "burst"; loc = "exchange:burst";
      stmts = [ br "exchange:empty" TxFifoEmpty "burst";
                br "exchange:full" RxFifoFull "burst";
                wr CSR_RX_SHIFTER_CTRL 7;
                Vliw [Op_shift_load; Op_tx_pop; Op_timer_start (Timer0, `Periodic)];
                wait_c "exchange:busy" TxFrameBusy;
                Vliw []; Vliw []; Vliw []; Vliw [];
                wr CSR_RX_SHIFTER_CTRL 0;
                Vliw [Op_rx_push]; goto_tgt "burst" ] } ]

(* HOST_FLAG0 selects transparent framed traffic. Host codecs supply the
   stuffed CAN FD bits (BRS=0) or PD BMC half-cells. HOST_FLAG1 selects
   receive. Acquire the first active level, sample near mid-cell, then
   stream words into the FIFO until the end of the word where the host clears HOST_FLAG1. *)
let select_stream =
  [ Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 11);
    br "stream:mode" Isa_csr.PinHigh "stream";
    Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0) ]

let stream_states ~period ~frac ~start =
  let open Isa_csr in
  let wr r n = Csr_write_stmt (r,n) in
  [ { state_name = "stream"; loc = "stream:init";
      stmts = [ wr CSR_TIMER0_RELOAD_HI 0; wr CSR_TIMER0_FRAC frac;
                wr CSR_IO_CROSSBAR_CH0 0; wr CSR_CH0_OUT_SRC 1;
                wr CSR_CH0_OE_SRC 2; wr CSR_STUFFER_CONFIG 0;
                wr CSR_TX_SHIFTER_CTRL 0xc5; wr CSR_TX_FRAME_LEN 0;
                wr CSR_RX_FRAME_LEN 0; wr CSR_DESER_IN_PIN 0 ] };
    { state_name = "select"; loc = "stream:select";
      stmts = [ wr CSR_COND_PIN_SEL 12; br "stream:receive" PinHigh "listen";
                br "stream:empty" TxFifoEmpty "select";
                wr CSR_TIMER0_RELOAD_LO period;
                Vliw [Op_shift_load; Op_tx_pop; Op_timer_start (Timer0, `Periodic)];
                wait_c "stream:busy" TxFrameBusy;
                Vliw [Op_timer_stop Timer0; Op_irq_assert]; goto_tgt "select" ] };
    { state_name = "listen"; loc = "stream:listen";
      stmts = [ wr CSR_TIMER0_RELOAD_LO (period / 2 - 4);
                wr CSR_RX_SHIFTER_CTRL 0x15; wr CSR_COND_PIN_SEL 0;
                Vliw [Op_wait_until start];
                Vliw [Op_timer_start (Timer0, `Periodic)];
                wr CSR_TIMER0_RELOAD_LO period; wr CSR_COND_PIN_SEL 12;
                Vliw [Op_wait_until PinLow]; Vliw [Op_wait_until RxFrameDone];
                Vliw [Op_timer_stop Timer0; Op_csr (CSR_RX_SHIFTER_CTRL,0)];
                goto_tgt "select" ] } ]

(* ============================================================================ *)
(* 1. USB Power Delivery 2.0/3.0 (usb_pd.pasm)                                  *)
(*    300 kbps Bi-Phase Mark Code (600 kHz half-bit UI cell rate @ 50 MHz:      *)
(*    Timer0 = 83, Frac = 85 -> 50e6 / (83 + 85/256) = 600,009 Hz, +15 ppm).    *)
(*    Streams Preamble + SOP (SYNC-1/1/1/2) + 4b/5b Header + CRC-32 + EOP       *)
(*    through auto-chained 32-bit MSB-first TX FIFO words with zero-glitch      *)
(*    idle-LOW dual-channel priority mux on uio[0] (CC1).                       *)
(* ============================================================================ *)
let usb_pd_spec : protocol_spec =
  let reload_n, frac_f, _ppm =
    match
      solve_fractional_baud ~core_clock_hz:50_000_000 ~baud_rate:600_000
        ~prescaler_div:1
    with
    | Ok (n, f, p) -> (n, f, p)
    | Error msg -> failwith msg
  in
  {
    name = "usb_pd";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 300.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = reload_n; frac = frac_f };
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
              loc = "usb_pd:init";
              stmts = select_stream @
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
              state_name = "poll_pd";
              loc = "usb_pd:poll_pd";
              stmts =
                [
                  br "usb_pd:poll_pd" Isa_csr.TxFifoEmpty "poll_pd";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  wait_c "usb_pd:wait_tx" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_pd";
                ];
            };
          ] @ stream_states ~period:reload_n ~frac:frac_f ~start:Isa_csr.PinHigh;
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "usb_pd:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "usb_pd:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "UsbPdBmc4b5b";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "usb_pd:session";
              };
          ];
      };
  }

(* ============================================================================ *)
(* 2. IEC 62386 DALI (dali.pasm)                                                *)
(*    1200 bps Manchester (SBB-02 hardware IEEE 802.3 Manchester: 1=L->H,       *)
(*    0=H->L, exact match to IEC 62386-101!). Idle HIGH via CH0/CH1 priority    *)
(*    mux; sends 17-bit Forward Frame (1 Start bit '1' + 8b Addr + 8b Cmd)      *)
(*    followed by automatic 2+ bit idle-HIGH stop condition.                    *)
(* ============================================================================ *)
let dali_spec : protocol_spec =
  {
    name = "dali";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (baud 1_200) ];
    wire =
      {
        config =
          [
            Csr_init (Isa_csr.CSR_PRESCALER_DIV, 250);
            Timer0_reload { cycles = 166; frac = 171 };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 83);
            Csr_init (Isa_csr.CSR_LINE_MOD_CONFIG, 0x02);
            Tx_shifter_ctrl 0x05;
            Tx_frame_len 17;
            Channel_map { ch = 0; pin = 0; out_src = 2; oe_src = 1 };
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "dali:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x2; Op_pin_out 0x2 ];
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 17);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_dali";
              loc = "dali:poll_dali";
              stmts =
                [
                  br "dali:poll_dali" Isa_csr.TxFifoEmpty "poll_dali";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_line_mod_en;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  wait_c "dali:wait_tx" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_dali";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "dali:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 500));
                loc = "dali:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "DaliManchester";
                      direction = `Tx_only;
                      parity_or_crc_check = false;
                    };
                loc = "dali:session";
              };
          ];
      };
  }

(* ============================================================================ *)
(* 3. LIN 2.2A / ISO 17987 Master Frame (lin.pasm)                              *)
(*    19.2 kbps @ 50 MHz (Timer0 = 2604, Frac = 43). Sends 13-bit dominant      *)
(*    Synch Break + 1-bit recessive Delimiter (14-bit LSB-first word 0x2000),   *)
(*    then drains 8N1 UART bytes (10-bit LSB-first: 0x55 Sync, PID, Data,       *)
(*    Enhanced Checksum) from TX FIFO until empty.                              *)
(* ============================================================================ *)
let lin_spec : protocol_spec =
  let reload_n, frac_f, _ppm =
    match
      solve_fractional_baud ~core_clock_hz:50_000_000 ~baud_rate:19_200
        ~prescaler_div:1
    with
    | Ok (n, f, p) -> (n, f, p)
    | Error msg -> failwith msg
  in
  {
    name = "lin";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (baud 19_200) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = reload_n; frac = frac_f };
            Tx_shifter_ctrl 0x01;
            Tx_frame_len 14;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "lin:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_lin";
              loc = "lin:poll_lin";
              stmts =
                [
                  br "lin:poll_lin" Isa_csr.TxFifoEmpty "poll_lin";
                  (* First word in FIFO: 14-bit Break (13 zeros + 1 delimiter) *)
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 14);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "lin:wait_break" Isa_csr.TxFrameBusy;
                  (* Switch to 10-bit 8N1 frames for Sync, PID, Data, Checksum *)
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 10);
                ];
            };
            {
              state_name = "tx_bytes";
              loc = "lin:tx_bytes";
              stmts =
                [
                  br "lin:tx_bytes_done" Isa_csr.TxFifoEmpty "frame_done";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "lin:wait_byte" Isa_csr.TxFrameBusy;
                  goto_tgt "tx_bytes";
                ];
            };
            {
              state_name = "frame_done";
              loc = "lin:frame_done";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_lin";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "lin:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 200));
                loc = "lin:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "Lin22MasterFrame";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "lin:session";
              };
          ];
      };
  }

(* ============================================================================ *)
(* 4. Native 1-Bit SD Bus Command Engine with Hardware CRC-7 (sdcard_sd.pasm)   *)
(*    uio[0] = CMD (idle HIGH), uio[1] = SD_CLK (SPI Mode 0: CPOL=0, CPHA=0).   *)
(*    SBB-01 hardware CRC-7 (poly 0x09 = x^7+x^3+1, seed 0x00, non-reflected)   *)
(*    computes the exact 7-bit SD CRC over the 40-bit command payload           *)
(*    (word 0: 32b [start,tx,cmd6,arg31:8]; word 1: 8b arg[7:0]) and            *)
(*    autonomously chains the 7-bit CRC + stop bit '1' (48 bits total)!         *)
(* ============================================================================ *)
let sdcard_sd_spec : protocol_spec =
  {
    name = "sdcard_sd";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 400.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 20; frac = 0 };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 10);
            Csr_init (Isa_csr.CSR_IO_SPI_MODE, 0x00);
            Csr_init (Isa_csr.CSR_CRC_CONFIG, 0x46); (* 7-bit CRC, refout=1 for LSB-first MSB-out *)
            Csr_init (Isa_csr.CSR_CRC_POLY_B0, 0x09); (* x^7 + x^3 + 1 *)
            Csr_init (Isa_csr.CSR_CRC_SEED_B0, 0x00);
            Tx_shifter_ctrl 0x65; (* chain + tx_crc_step + MSB-first + Timer0 *)
            Tx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 };
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "sdcard_sd:init";
              stmts = select_exchange @
                [
                  Csr_write_stmt (Isa_csr.CSR_IO_SPI_MODE, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0x46);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B0, 0x09);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_cmd";
              loc = "sdcard_sd:poll_cmd";
              stmts =
                [
                  br "sdcard_sd:poll_cmd" Isa_csr.TxFifoEmpty "poll_cmd";
                  (* Word 0: upper 32 bits of 40-bit SD command; reset CRC-7 *)
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x65);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw
                    [
                      Op_crc_reset;
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "sdcard_sd:wait_w0" Isa_csr.TxFrameBusy;
                  (* Word 1: lower 8 bits of arg[7:0] *)
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 8);
                  Vliw [ Op_shift_load; Op_tx_pop ];
                  wait_c "sdcard_sd:wait_w1" Isa_csr.TxFrameBusy;
                  (* Word 2: hardware 7-bit CRC (refout=1, load_src=1, dir=0 -> sends CRC MSB-first!) *)
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x51);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 7);
                  Vliw [ Op_shift_load ];
                  wait_c "sdcard_sd:wait_crc" Isa_csr.TxFrameBusy;
                  (* Stop bit '1' + 8 trailing SD clocks (9 ones, chain=0) *)
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 9);
                  Vliw [ Op_shift_load; Op_tx_pop ];
                  wait_c "sdcard_sd:wait_stop" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_cmd";
                ];
            };
          ] @ exchange_states;
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 10;
          dreq_latency_cycles = 1;
          loc = "sdcard_sd:transport";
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
                loc = "sdcard_sd:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "SdCardNativeCmd";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "sdcard_sd:session";
              };
          ];
      };
  }

(* ============================================================================ *)
(* 5. MIPI I3C Controller (i3c.pasm)                                            *)
(*    Demonstrates MIPI I3C's defining physical feature on SBB-04:              *)
(*      Phase 1 (Open-Drain, CSR_CH0_OE_SRC = 3): START + 0x7E/W Broadcast      *)
(*              address (8 bits) + 9th-bit ACK release (OE=0).                  *)
(*      Phase 2 (Push-Pull,  CSR_CH0_OE_SRC = 4): Mid-frame single-cycle switch *)
(*              to Push-Pull for 8-bit CCC + odd-parity T-bit (9 bits) + STOP!  *)
(*    uio[0] = SDA, uio[1] = SCL (CH0/CH2 on SDA, CH1/CH3 on SCL).              *)
(* ============================================================================ *)
let i3c_spec : protocol_spec =
  {
    name = "i3c";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (mhz 2.5) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 20; frac = 0 };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 10);
            Csr_init (Isa_csr.CSR_IO_SPI_MODE, 0x00);
            Tx_shifter_ctrl 0x05;
            Tx_frame_len 9;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 };
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 1 };
            Channel_map { ch = 2; pin = 0; out_src = 0; oe_src = 3 };
            Channel_map { ch = 3; pin = 1; out_src = 0; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "i3c:init";
              stmts = select_exchange @
                [
                  (* Idle: SDA released HIGH (CH2 open-drain), SCL driven HIGH (CH3) *)
                  Vliw [ Op_pin_oe 0xC; Op_pin_out 0xC ];
                  Csr_write_stmt (Isa_csr.CSR_IO_SPI_MODE, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH2, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH3, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OE_SRC, 0x03);
                  Csr_write_stmt (Isa_csr.CSR_CH3_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH3_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "poll_i3c";
              loc = "i3c:poll_i3c";
              stmts =
                [
                  br "i3c:poll_i3c" Isa_csr.TxFifoEmpty "poll_i3c";
                  (* START: pull SDA LOW while SCL is HIGH, then pull SCL LOW *)
                  Vliw
                    [
                      Op_pin_oe 0xC;
                      Op_pin_out 0x8;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pin_oe 0xC; Op_pin_out 0x0 ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 1);
                  (* Phase 1: Open-Drain 0x7E/W + ACK slot (9 bits, OE_SRC = 3).
                     Release CH2 (pin_out bit 2 = 1) so CH2 open-drain does not hold SDA low! *)
                  Vliw [ Op_pin_oe 0xC; Op_pin_out 0x4 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 9);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x03);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  (* Count the eight address bits. Wait for the synchronized
                     ninth SCL rising edge, then sample SDA while SCL is high.
                     Do not leave a completed, unread word in the RX shifter. *)
                ] @ List.init 8 (fun _ -> Vliw [Op_pace_wait Timer0]) @ [
                  Vliw [Op_wait_until Isa_csr.PinLow];
                  Vliw [Op_wait_until Isa_csr.PinHigh];
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0);
                  br "i3c:nack" Isa_csr.PinHigh "nack";
                  wait_c "i3c:wait_od" Isa_csr.TxFrameBusy;
                  (* Phase 2: Mid-frame switch to Push-Pull (OE_SRC = 4) for CCC + T-bit! *)
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "i3c:wait_pp" Isa_csr.TxFrameBusy;
                  (* STOP: hand back to CH2/CH3, hold SDA LOW, raise SCL, then release SDA HIGH *)
                  Vliw [ Op_pin_oe 0xC; Op_pin_out 0x0 ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x01);
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pin_oe 0xC; Op_pin_out 0x8 ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pin_oe 0xC; Op_pin_out 0xC ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_i3c";
                ];
            };
            { state_name = "nack"; loc = "i3c:nack";
              stmts = [
                (* STOP without PP drive, then discard the matching CCC word. *)
                wait_c "i3c:wait_nack" Isa_csr.TxFrameBusy;
                Vliw [ Op_pin_oe 0xC; Op_pin_out 0x0 ];
                Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 1);
                Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 1);
                Vliw [ Op_pace_wait Timer0 ];
                Vliw [ Op_pin_oe 0xC; Op_pin_out 0x8 ];
                Vliw [ Op_pace_wait Timer0 ];
                Vliw [ Op_pin_oe 0xC; Op_pin_out 0xC ];
                wait_c "i3c:discard" Isa_csr.TxFifoEmpty;
                Vliw [Op_tx_pop];
                Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x11);
                Vliw [ Op_irq_assert ]; goto_tgt "poll_i3c" ] };
          ] @ exchange_states;
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "i3c:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "i3c:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "MipiI3cCcc";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "i3c:session";
              };
          ];
      };
  }

(* ============================================================================ *)
(* 6. CAN FD with Mid-Frame Bit-Rate Switch (BRS) & HW CRC-17 (can_fd.pasm)     *)
(*    Demonstrates on-the-fly baud switching on SBB-05 + 17-bit CAN FD CRC      *)
(*    (poly 0x1685B, width 17) + SBB-02 5-identical-bit stuffing on frozen RTL: *)
(*      Phase 1 (Arbitration @ 1 Mbps, Timer0=50): SOF + 11b ID + RRS + IDE +   *)
(*              FDF + res + BRS=1 (17 bits, CRC-17 stepped).                    *)
(*      Phase 2 (Data Phase @ 4.17 Mbps, Timer0=12): ESI + 4b DLC + 16b Data    *)
(*              (21 bits, CRC-17 stepped) + 17-bit HW CRC-17!                   *)
(*      Phase 3 (Ack/EOF @ 1 Mbps, Timer0=50): CRC_DELIM + ACK + EOF (11 ones). *)
(* ============================================================================ *)
let can_fd_spec : protocol_spec =
  {
    name = "can_fd";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (mhz 4.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 50; frac = 0 };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 25);
            Csr_init (Isa_csr.CSR_STUFFER_CONFIG, 0x15); (* CAN any-identical, N=5 *)
            Csr_init (Isa_csr.CSR_CRC_CONFIG, 0x50); (* 17-bit CRC, refout=1 for LSB-first MSB-out *)
            Csr_init (Isa_csr.CSR_CRC_POLY_B0, 0x5B);
            Csr_init (Isa_csr.CSR_CRC_POLY_B1, 0x68);
            Csr_init (Isa_csr.CSR_CRC_POLY_B2, 0x01);
            Csr_init (Isa_csr.CSR_CRC_SEED_B0, 0x00);
            Csr_init (Isa_csr.CSR_CRC_SEED_B1, 0x00);
            Csr_init (Isa_csr.CSR_CRC_SEED_B2, 0x00);
            Tx_shifter_ctrl 0x65;
            Tx_frame_len 17;
            Channel_map { ch = 0; pin = 0; out_src = 2; oe_src = 3 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "can_fd:init";
              stmts = select_stream @
                [
                  Csr_write_stmt (Isa_csr.CSR_STUFFER_CONFIG, 0x15);
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0x50);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B0, 0x5B);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B1, 0x68);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B2, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B2, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x03);
                ];
            };
            {
              state_name = "poll_fd";
              loc = "can_fd:poll_fd";
              stmts =
                [
                  br "can_fd:poll_fd" Isa_csr.TxFifoEmpty "poll_fd";
                  (* Phase 1: Nominal 1 Mbps Arbitration + FDF + BRS (17 bits) *)
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_LO, 50);
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_HI, 0);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x65);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 17);
                  Vliw
                    [
                      Op_crc_reset;
                      Op_stuff_en;
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "can_fd:wait_arb" Isa_csr.TxFrameBusy;
                  (* Phase 2: BRS -> Fast 4.17 Mbps Data Phase (Timer0 = 12) *)
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_LO, 12);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 21);
                  Vliw
                    [
                      Op_stuff_en;
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "can_fd:wait_data" Isa_csr.TxFrameBusy;
                  (* Hardware CRC-17 at fast data-phase rate (refout=1, load_src=1, dir=0 -> MSB-first!) *)
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x51);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 17);
                  Vliw [ Op_stuff_en; Op_shift_load ];
                  wait_c "can_fd:wait_crc" Isa_csr.TxFrameBusy;
                  (* Phase 3: Return to 1 Mbps nominal for CRC_DELIM + ACK + EOF (unstuffed) *)
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_LO, 50);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 11);
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "can_fd:wait_eof" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "poll_fd";
                ];
            };
          ] @ stream_states ~period:50 ~frac:0 ~start:Isa_csr.PinLow;
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "can_fd:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "can_fd:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "CanFdBrsCrc17";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "can_fd:session";
              };
          ];
      };
  }

let wave4_specs : protocol_spec list =
  [ usb_pd_spec; dali_spec; lin_spec; sdcard_sd_spec; i3c_spec; can_fd_spec ]
