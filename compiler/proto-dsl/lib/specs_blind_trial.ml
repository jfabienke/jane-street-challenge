(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/specs_blind_trial.ml                            *)
(* Description: OCaml EDSL encoding of the 6 Blind-ISA Trial protocols authored *)
(*              by an isolated agent restricted solely to spec/isa_csr.toml,    *)
(*              compiler/proto-asm/README.md, and docs/architecture/ADD.md      *)
(*              (zero access to rtl/, examples/, proto-dsl/, or sim/).          *)
(*              See docs/project/BLIND_ISA_TRIAL.md for full provenance & log:  *)
(*                1. rc6_ir    — Philips RC-6 Mode 0 IR (sigrok ir_rc6)         *)
(*                2. em4100    — EM4100 125 kHz RFID 64b Manch (sigrok em4100)  *)
(*                3. avr_pdi   — Atmel AVR PDI 12-bit sync (sigrok avr_pdi)     *)
(*                4. nes_snes  — NES/SNES controller reader (sigrok nes_gamepad)*)
(*                5. biss_c    — BiSS-C sensor controller + HW CRC-6            *)
(*                6. spacewire — ECSS-E-ST-50-12C 2-wire Data-Strobe (DS) TX    *)
(* ============================================================================ *)

open Units
open Ast

let br loc cond target =
  Branch_if { cond = Cond_code cond; target; slot = []; loc }

let goto_tgt target = Goto_slot { target; slot = [] }

let wait_c loc cond = Wait_while { cond = Cond_code cond; loc }

(* 1. Philips RC-6 Mode 0 IR Transmitter (rc6_ir.pasm) *)
let rc6_ir_spec : protocol_spec =
  {
    name = "rc6_ir";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (baud 2_250) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 22_222; frac = 57 }; (* 444.4445 us half-bit *)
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
              loc = "rc6_ir:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x2 ]; (* CH1 = 0 idle LOW *)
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
              state_name = "wait_tx";
              loc = "rc6_ir:wait_tx";
              stmts =
                [
                  br "rc6_ir:wait_tx" Isa_csr.TxFifoEmpty "wait_tx";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  wait_c "rc6_ir:wait_busy" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "wait_tx";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "rc6_ir:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 500));
                loc = "rc6_ir:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "Rc6Mode0Ir";
                      direction = `Tx_only;
                      parity_or_crc_check = false;
                    };
                loc = "rc6_ir:session";
              };
          ];
      };
  }

(* 2. EM4100 125 kHz RFID 64-bit Manchester Transponder (em4100.pasm) *)
let em4100_spec : protocol_spec =
  {
    name = "em4100";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (baud 1_953) ];
    wire =
      {
        config =
          [
            Csr_init (Isa_csr.CSR_PRESCALER_DIV, 200);
            Timer0_reload { cycles = 128; frac = 0 }; (* 25600 clks = 512 us *)
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 64);
            Csr_init (Isa_csr.CSR_LINE_MOD_CONFIG, 0x02); (* SBB-02 Manchester *)
            Tx_shifter_ctrl 0xC5;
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
              loc = "em4100:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x2 ]; (* CH1 = 0 idle LOW *)
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0xC5);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "wait_tx";
              loc = "em4100:wait_tx";
              stmts =
                [
                  br "em4100:wait_tx" Isa_csr.TxFifoEmpty "wait_tx";
                  Vliw
                    [
                      Op_line_mod_en;
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  wait_c "em4100:wait_busy" Isa_csr.TxFrameBusy;
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "wait_tx";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "em4100:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 500));
                loc = "em4100:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "Em4100Rfid64";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "em4100:session";
              };
          ];
      };
  }

(* 3. Atmel AVR PDI 2-Wire Synchronous Programmer (avr_pdi.pasm) *)
let avr_pdi_spec : protocol_spec =
  {
    name = "avr_pdi";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (mhz 1.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 50; frac = 0 };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 25);
            Csr_init (Isa_csr.CSR_IO_SPI_MODE, 0x00);
            Tx_shifter_ctrl 0x01; (* LSB-first + Timer0 *)
            Tx_frame_len 12; (* Start(0) + 8b + EvenPar + 2 Stop(1) *)
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 2 };
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 4 };
            Channel_map { ch = 2; pin = 0; out_src = 0; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "avr_pdi:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x4; Op_pin_out 0x4 ]; (* CH2 = 1 idle HIGH *)
                  Csr_write_stmt (Isa_csr.CSR_IO_SPI_MODE, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 12);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH2, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "wait_tx";
              loc = "avr_pdi:wait_tx";
              stmts =
                [ br "avr_pdi:wait_tx" Isa_csr.TxFifoEmpty "wait_tx" ];
            };
            {
              state_name = "tx_next";
              loc = "avr_pdi:tx_next";
              stmts =
                [
                  br "avr_pdi:tx_next" Isa_csr.TxFifoEmpty "tx_done";
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                  wait_c "avr_pdi:wait_busy" Isa_csr.TxFrameBusy;
                  goto_tgt "tx_next";
                ];
            };
            {
              state_name = "tx_done";
              loc = "avr_pdi:tx_done";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "wait_tx";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "avr_pdi:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "avr_pdi:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "AvrPdi12Bit";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "avr_pdi:session";
              };
          ];
      };
  }

(* 4. Nintendo NES/SNES Controller Reader (nes_snes.pasm) *)
let nes_snes_spec : protocol_spec =
  {
    name = "nes_snes";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 83.3) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 600; frac = 0 }; (* 12 us tick *)
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 300);
            Csr_init (Isa_csr.CSR_IO_SPI_MODE, 0x00);
            Csr_init (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01); (* uio[1] CLK rising *)
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x02); (* uio[2] DATA *)
            Tx_shifter_ctrl 0x15; (* dummy CRC load_src for 8 CLK pulses *)
            Tx_frame_len 8;
            Rx_shifter_ctrl 0x00;
            Rx_frame_len 8;
            Channel_map { ch = 0; pin = 0; out_src = 0; oe_src = 4 };
            Channel_map { ch = 1; pin = 1; out_src = 5; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "nes_snes:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x1 ]; (* LATCH idle LOW *)
                  Csr_write_stmt (Isa_csr.CSR_IO_SPI_MODE, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_SHIFT_CLK_PIN, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 8);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 8);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x15);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "wait_trigger";
              loc = "nes_snes:wait_trigger";
              stmts =
                [
                  br "nes_snes:wait_trigger" Isa_csr.TxFifoEmpty "wait_trigger";
                  Vliw [ Op_tx_pop; Op_timer_start (Timer0, `Periodic) ];
                  (* Pulse LATCH HIGH for 1 Timer0 tick, then LOW *)
                  Vliw [ Op_pin_oe 0x1; Op_pin_out 0x1 ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pin_oe 0x1 ];
                  (* Arm RX on uio[1] CLK rising (clk_sel=ExtPin=3, MSB-first, auto_arm=0 -> 0x07) *)
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x07);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "nes_snes:wait_tx" Isa_csr.TxFrameBusy;
                  Vliw [];
                  Vliw [];
                  Vliw [];
                  Vliw [];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Vliw [ Op_rx_push ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "wait_trigger";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "nes_snes:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 200));
                loc = "nes_snes:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "NesGamepad8Bit";
                      direction = `Full_duplex;
                      parity_or_crc_check = false;
                    };
                loc = "nes_snes:session";
              };
          ];
      };
  }

(* 5. BiSS-C Industrial Clocked Sensor Controller + HW CRC-6 (biss_c.pasm) *)
let biss_c_spec : protocol_spec =
  {
    name = "biss_c";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (mhz 1.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 50; frac = 0 };
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 25);
            Csr_init (Isa_csr.CSR_IO_SPI_MODE, 0x02); (* CPOL=1 idle HIGH *)
            Csr_init (Isa_csr.CSR_SHIFT_CLK_PIN, 0x00); (* uio[0] MA rising *)
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x01); (* uio[1] SLO *)
            Csr_init (Isa_csr.CSR_CRC_CONFIG, 0x05); (* 6-bit CRC *)
            Csr_init (Isa_csr.CSR_CRC_POLY_B0, 0x03); (* x^6 + x + 1 *)
            Csr_init (Isa_csr.CSR_CRC_SEED_B0, 0x00);
            Csr_init (Isa_csr.CSR_CRC_EXPECT_B0, 0x02);
            Tx_shifter_ctrl 0x15; (* dummy CRC load_src for 24 MA clocks *)
            Tx_frame_len 24;
            Rx_shifter_ctrl 0x00;
            Rx_frame_len 24;
            Channel_map { ch = 0; pin = 0; out_src = 5; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "biss_c:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_IO_SPI_MODE, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_SHIFT_CLK_PIN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B0, 0x03);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B1, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B0, 0x00);
                  (* Complementing all six transmitted CRC bits leaves x^6 * 0x3f mod 0x43. *)
                  Csr_write_stmt (Isa_csr.CSR_CRC_EXPECT_B0, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 24);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 24);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x15);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "wait_trigger";
              loc = "biss_c:wait_trigger";
              stmts =
                [
                  br "biss_c:wait_trigger" Isa_csr.TxFifoEmpty "wait_trigger";
                  Vliw [ Op_tx_pop; Op_crc_reset ];
                  (* Arm RX on ExtPin MA rising (clk_sel=3, MSB-first, auto_arm=0, rx_crc_step=1 -> 0x47) *)
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x47);
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic) ];
                  wait_c "biss_c:wait_tx" Isa_csr.TxFrameBusy;
                  Vliw [];
                  Vliw [];
                  Vliw [];
                  Vliw [];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Vliw [ Op_rx_push ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "wait_trigger";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "biss_c:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 100));
                loc = "biss_c:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "BissCSensor24";
                      direction = `Full_duplex;
                      parity_or_crc_check = true;
                    };
                loc = "biss_c:session";
              };
          ];
      };
  }

(* 6. ECSS-E-ST-50-12C SpaceWire 2-Wire Data-Strobe (DS) TX (spacewire.pasm) *)
let spacewire_spec : protocol_spec =
  {
    name = "spacewire";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (mhz 2.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 25; frac = 0 }; (* 2 Mbit/s = 500 ns/bit *)
            Channel_map { ch = 0; pin = 0; out_src = 0; oe_src = 4 };
            Channel_map { ch = 1; pin = 1; out_src = 0; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "spacewire:init";
              stmts =
                [
                  Vliw [ Op_pin_oe 0x3 ]; (* DATA=0, STROBE=0 idle *)
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                ];
            };
            {
              state_name = "wait_trigger";
              loc = "spacewire:wait_trigger";
              stmts =
                [
                  br "spacewire:wait_trigger" Isa_csr.TxFifoEmpty "wait_trigger";
                  Vliw [ Op_tx_pop; Op_timer_start (Timer0, `Periodic) ];
                  (* 10-bit SpaceWire Data Character {P=0, F=0, D=0xA5 (LSB-first: 1,0,1,0,0,1,0,1)}
                     Atomic VLIW pin_out updates both DATA (bit 0) and STROBE (bit 1) on the
                     exact same clock edge (0 ns skew), toggling DATA^STROBE on every bit! *)
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x2; Op_pace_wait Timer0 ]; (* Bit 0=0 -> D=0,S=1 *)
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x0; Op_pace_wait Timer0 ]; (* Bit 1=0 -> D=0,S=0 *)
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x1; Op_pace_wait Timer0 ]; (* Bit 2=1 -> D=1,S=0 *)
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x0; Op_pace_wait Timer0 ]; (* Bit 3=0 -> D=0,S=0 *)
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x1; Op_pace_wait Timer0 ]; (* Bit 4=1 -> D=1,S=0 *)
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x0; Op_pace_wait Timer0 ]; (* Bit 5=0 -> D=0,S=0 *)
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x2; Op_pace_wait Timer0 ]; (* Bit 6=0 -> D=0,S=1 *)
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x3; Op_pace_wait Timer0 ]; (* Bit 7=1 -> D=1,S=1 *)
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x2; Op_pace_wait Timer0 ]; (* Bit 8=0 -> D=0,S=1 *)
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x3; Op_pace_wait Timer0 ]; (* Bit 9=1 -> D=1,S=1 *)
                  Vliw [ Op_pin_oe 0x3; Op_pin_out 0x0 ]; (* Return idle D=0,S=0 *)
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  goto_tgt "wait_trigger";
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "spacewire:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "spacewire:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "SpaceWireDs10";
                      direction = `Tx_only;
                      parity_or_crc_check = true;
                    };
                loc = "spacewire:session";
              };
          ];
      };
  }

let blind_trial_specs : protocol_spec list =
  [
    rc6_ir_spec;
    em4100_spec;
    avr_pdi_spec;
    nes_snes_spec;
    biss_c_spec;
    spacewire_spec;
  ]
