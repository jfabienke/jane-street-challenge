(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/specs.ml                                        *)
(* Description: Built-in protocol specifications in the OCaml EDSL              *)
(*              (uart_tx, smbus_pec_write, eth_10baset).                        *)
(* ============================================================================ *)

open Units
open Ast

(* 1. Minimal UART 8N1 TX Spec (115,200 baud @ 50 MHz: N=434, F=5) *)
let uart_tx_spec : protocol_spec =
  let reload_n, frac_f, _ppm =
    match
      solve_fractional_baud ~core_clock_hz:50_000_000 ~baud_rate:115_200
        ~prescaler_div:1
    with
    | Ok (n, f, p) -> (n, f, p)
    | Error msg -> failwith msg
  in
  {
    name = "uart_tx";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (baud 115_200) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = reload_n; frac = frac_f };
            Tx_shifter_ctrl 0x01;
            Tx_frame_len 10;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "Idle";
              stmts =
                [
                  On
                    {
                      cond = Tx_fifo_nonempty;
                      action = Goto "Transmit";
                      deadline = None;
                      loc = "uart_tx:Idle";
                    };
                ];
              loc = "uart_tx:Idle";
            };
            {
              state_name = "Transmit";
              stmts = [ Send_tx_word; Goto "Idle" ];
              loc = "uart_tx:Transmit";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "uart_tx:transport";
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
                loc = "uart_tx:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "UartFrameCodec";
                      direction = `Tx_only;
                      parity_or_crc_check = false;
                    };
                loc = "uart_tx:session";
              };
          ];
      };
  }

(* 2a. Open-Drain I2C Master EEPROM Page Write Spec — Unrolled 198-word baseline (i2c_eeprom.pasm) *)
let i2c_eeprom_spec : protocol_spec =
  {
    name = "i2c_eeprom";
    core_clock = mhz 40.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 400.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 10; frac = 0 };
            Channel_map { ch = 1; pin = 2; out_src = 0; oe_src = 3 };
            Channel_map { ch = 2; pin = 3; out_src = 0; oe_src = 3 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states = [];
        transactions =
          [
            {
              tx_name = "eeprom_page_write";
              init = [];
              body =
                [
                  Start_cond { scl_ch = 1; sda_ch = 2 };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_const 0xA0;
                      ack_abort_event = None;
                      loc = "i2c:dev_addr";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_const 0x00;
                      ack_abort_event = None;
                      loc = "i2c:addr_msb";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_const 0x10;
                      ack_abort_event = None;
                      loc = "i2c:addr_lsb";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_const 0xDE;
                      ack_abort_event = None;
                      loc = "i2c:data0";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_const 0xAD;
                      ack_abort_event = None;
                      loc = "i2c:data1";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_const 0xBE;
                      ack_abort_event = None;
                      loc = "i2c:data2";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_const 0xEF;
                      ack_abort_event = None;
                      loc = "i2c:data3";
                    };
                  Stop_cond { scl_ch = 1; sda_ch = 2 };
                ];
              loc = "i2c_eeprom:tx";
            };
          ];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "i2c_eeprom:transport";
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
                loc = "i2c_eeprom:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "I2cEepromWrite";
                      crc_width = None;
                      crc_poly = None;
                      expect_rx_words = 0;
                    };
                loc = "i2c_eeprom:session";
              };
          ];
      };
  }

(* 2b. Open-Drain I2C Master EEPROM Page Write Spec — ISA 2.5 Compacted 81-word Looped (i2c_eeprom_looped.pasm) *)
let i2c_eeprom_looped_spec : protocol_spec =
  {
    i2c_eeprom_spec with
    name = "i2c_eeprom_looped";
    wire =
      {
        i2c_eeprom_spec.wire with
        transactions =
          [
            {
              tx_name = "eeprom_page_write_looped";
              init = [];
              body =
                [
                  Start_cond { scl_ch = 1; sda_ch = 2 };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_from_fifo;
                      ack_abort_event = None;
                      loc = "i2c:dev_addr";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_from_fifo;
                      ack_abort_event = None;
                      loc = "i2c:addr_msb";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_from_fifo;
                      ack_abort_event = None;
                      loc = "i2c:addr_lsb";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_from_fifo;
                      ack_abort_event = None;
                      loc = "i2c:data0";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_from_fifo;
                      ack_abort_event = None;
                      loc = "i2c:data1";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_from_fifo;
                      ack_abort_event = None;
                      loc = "i2c:data2";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_from_fifo;
                      ack_abort_event = None;
                      loc = "i2c:data3";
                    };
                  Stop_cond { scl_ch = 1; sda_ch = 2 };
                ];
              loc = "i2c_eeprom_looped:tx";
            };
          ];
      };
  }

(* 3. SMBus Write Byte with PEC Spec (OCAML-DSL.md §6, §7.1.5) *)
let smbus_pec_write_spec : protocol_spec =
  {
    name = "smbus_pec_write";
    core_clock = mhz 40.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 100.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 200; frac = 0 };
            Channel_map { ch = 1; pin = 1; out_src = 0; oe_src = 3 };
            Channel_map { ch = 2; pin = 2; out_src = 0; oe_src = 3 };
            Crc_cfg
              {
                width = 8;
                poly = 0x07l;
                seed = 0x00l;
                expect = 0x00l;
                refin = false;
                refout = false;
                xorout = false;
              };
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 2);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states = [];
        transactions =
          [
            {
              tx_name = "write_byte_pec";
              init = [ Crc_reset_init { seed = 0x00 } ];
              body =
                [
                  Start_cond { scl_ch = 1; sda_ch = 2 };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_const 0xB4;
                      ack_abort_event = Some "Nack";
                      loc = "smbus:addr_w";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_const 0x21;
                      ack_abort_event = Some "Nack";
                      loc = "smbus:cmd";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_const 0x5A;
                      ack_abort_event = Some "Nack";
                      loc = "smbus:data";
                    };
                  Byte_tx
                    {
                      scl_ch = 1;
                      sda_ch = 2;
                      src = Byte_crc;
                      ack_abort_event = Some "Nack";
                      loc = "smbus:pec";
                    };
                  Stop_cond { scl_ch = 1; sda_ch = 2 };
                ];
              loc = "smbus_pec_write:tx";
            };
          ];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "smbus:transport";
        };
    host =
      {
        handlers =
          [
            On_event
              {
                event_name = "Nack";
                action =
                  Retry
                    {
                      backoff = Fixed_backoff;
                      slot = Some (dur_us (us 50));
                      max_attempts = 3;
                    };
                deadline = Some (dur_us (us 50));
                loc = "smbus:on_nack";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "SmbusWriteBytePec";
                      crc_width = Some 8;
                      crc_poly = Some 0x07;
                      expect_rx_words = 0;
                    };
                loc = "smbus:session";
              };
          ];
      };
  }

(* 3. 10BASE-T Ethernet Spec (OCAML-DSL.md §6) *)
let eth_10baset_spec : protocol_spec =
  let rd_pin = { name = "rd"; pin_or_sig = 2 } in
  {
    name = "eth_10baset";
    core_clock = mhz 40.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Jam (bits 32);
        Ifg (dur_bit_times (bit_times 96));
        Tp_idl { min_dur = dur_ns (ns 250); max_dur = None };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 4; frac = 0 };
            Line_mod Manchester;
            (* Timer 0 counts down. At four clocks/bit, sample count 1
               switches halves two clocks after the registered zero pulse. *)
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 1);
            Tx_shifter_ctrl 0x41;
            Tx_frame_len 32;
            Channel_map { ch = 0; pin = 0; out_src = 4; oe_src = 0 };
          ];
        link_pulse =
          Some
            {
              source = Timer1;
              width = ns 100;
              period = ms 16;
              channel = 0;
            };
        schedule_prescaler_switch = true;
        states =
          [
            {
              state_name = "Idle";
              stmts =
                [
                  On
                    {
                      cond = Tx_fifo_nonempty;
                      action = Goto "Defer";
                      deadline = None;
                      loc = "eth_10baset:Idle";
                    };
                ];
              loc = "eth_10baset:Idle";
            };
            {
              state_name = "Defer";
              stmts =
                [
                  Wait_until
                    {
                      cond =
                        Not
                          (Activity
                             {
                               pin = rd_pin;
                               window = dur_bit_times (bit_times 2);
                             });
                      timeout = None;
                      loc = "eth_10baset:Defer";
                    };
                  Goto "Transmit";
                ];
              loc = "eth_10baset:Defer";
            };
            {
              state_name = "Transmit";
              stmts =
                [
                  Stream_tx_words;
                  On
                    {
                      cond =
                        Activity
                          {
                            pin = rd_pin;
                            window = dur_bit_times (bit_times 1);
                          };
                      action = Goto "Collision";
                      deadline = Some (dur_bit_times (bit_times 1));
                      loc = "eth_10baset:Transmit.collision";
                    };
                  On
                    {
                      cond = Tx_done;
                      action = Goto "Tp_idl";
                      deadline = None;
                      loc = "eth_10baset:Transmit.done";
                    };
                ];
              loc = "eth_10baset:Transmit";
            };
            {
              state_name = "Tp_idl";
              stmts = [ Enforce "ifg"; Event "Frame_done"; Goto "Idle" ];
              loc = "eth_10baset:Tp_idl";
            };
            {
              state_name = "Collision";
              stmts =
                [
                  Abort
                    {
                      target = Abort_tx_shifter;
                      restore =
                        Some (Restore_csr (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x41));
                      then_ = [ Emit_jam ];
                      on_abort = Some Drop_pending_tx;
                      loc = "eth_10baset:Collision.abort";
                    };
                  Enforce "ifg";
                  Event "Collision";
                  Goto "Idle";
                ];
              loc = "eth_10baset:Collision";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "eth_10baset:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = Some 60;
                prepend_preamble = true;
                deadline = None;
                loc = "eth_10baset:on_send";
              };
            On_event
              {
                event_name = "Collision";
                action =
                  Retry
                    {
                      backoff = Truncated_binary_exponential;
                      slot = Some (dur_bit_times (bit_times 512));
                      max_attempts = 16;
                    };
                deadline = Some (dur_bit_times (bit_times 512));
                loc = "eth_10baset:on_collision";
              };
            On_frame
              {
                require_crc_ok = true;
                filter_dst = Some "Own_mac_or_broadcast";
                deadline = None;
                loc = "eth_10baset:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_contention_backoff
                    {
                      frame_codec = "EthernetArpFrame";
                      max_attempts = 16;
                      slot_ns = 51_200;
                    };
                loc = "eth_10baset:session";
              };
          ];
      };
  }

(* 5. Unified CAN 2.0A/2.0B (ISO 11898-1) Transceiver Spec (OCAML-DSL.md §11 C6) *)
let can_2_0b_spec : protocol_spec =
  {
    name = "can_2_0b";
    core_clock = mhz 16.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (mhz 1.0);
        Ifg (dur_bit_times (bit_times 3));
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Timer1_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0xC1;
            Tx_frame_len 0;
            Rx_shifter_ctrl 0x52;
            Rx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 2; oe_src = 2 };
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 4 };
            Crc_cfg
              {
                width = 15;
                poly = 0x4599l;
                seed = 0x0000l;
                expect = 0x0000l;
                refin = false;
                refout = true;
                xorout = false;
              };
            Csr_init (Isa_csr.CSR_STUFFER_CONFIG, 0x95);
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x05);
            Csr_init (Isa_csr.CSR_TIMER_RESYNC, 0x11);
            Csr_init (Isa_csr.CSR_TRAP_VECTOR, 136);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "Can_transceiver";
              stmts = [ Can_2_0b_transceiver ];
              loc = "can_2_0b:Can_transceiver";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "can_2_0b:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_bit_times (bit_times 11));
                loc = "can_2_0b:on_send";
              };
            On_event
              {
                event_name = "Can_error";
                action = Update_fault_counters;
                deadline = Some (dur_bit_times (bit_times 11));
                loc = "can_2_0b:fault_confinement";
              };
            On_frame
              {
                require_crc_ok = true;
                filter_dst = None;
                deadline = None;
                loc = "can_2_0b:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_can_fault_confinement
                    {
                      frame_codec = "CanFrame20B";
                      bus_off_tec_threshold = 256;
                      recovery_idle_sequences = 128;
                    };
                loc = "can_2_0b:session";
              };
          ];
      };
  }

(* 6. 4-Wire SPI NOR Flash Master Spec (spi_flash.pasm / tb_spi_flash.sv) *)
let spi_flash_spec : protocol_spec =
  {
    name = "spi_flash";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (mhz 12.5) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 4; frac = 0 };
            Tx_shifter_ctrl 0x05; (* Timer 0 clock, MSB first *)
            Tx_frame_len 8;
            Rx_shifter_ctrl 0x06; (* External SCK pin, MSB first *)
            Rx_frame_len 8;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 }; (* MOSI *)
            Channel_map { ch = 1; pin = 4; out_src = 5; oe_src = 4 }; (* SCK *)
            Channel_map { ch = 2; pin = 6; out_src = 0; oe_src = 0 }; (* CS# *)
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 5);                   (* MISO uio[5] *)
            Csr_init (Isa_csr.CSR_SHIFT_CLK_PIN, 4);                  (* SCK uio[4] *)
            Csr_init (Isa_csr.CSR_IO_SPI_MODE, 0);                    (* Mode 0: CPOL=0, CPHA=0 *)
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "Poll_burst";
              stmts =
                [
                  On
                    {
                      cond = Tx_fifo_nonempty;
                      action = Goto "Xfer_byte";
                      deadline = None;
                      loc = "spi_flash:Poll_burst";
                    };
                  Pin_drive_low 2; (* Assert CS# active low on Ch2 *)
                ];
              loc = "spi_flash:Poll_burst";
            };
            {
              state_name = "Xfer_byte";
              stmts =
                [
                  Send_tx_word;
                  On
                    {
                      cond = Tx_fifo_empty;
                      action = Goto "End_burst";
                      deadline = None;
                      loc = "spi_flash:Xfer_byte";
                    };
                  Goto "Xfer_byte";
                ];
              loc = "spi_flash:Xfer_byte";
            };
            {
              state_name = "End_burst";
              stmts =
                [
                  Pin_release_high 2; (* Release CS# high on Ch2 *)
                  Goto "Poll_burst";
                ];
              loc = "spi_flash:End_burst";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "spi_flash:transport";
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
                loc = "spi_flash:on_send";
              };
            On_frame
              {
                require_crc_ok = false;
                filter_dst = None;
                deadline = None;
                loc = "spi_flash:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "SpiFlashCmd";
                      crc_width = None;
                      crc_poly = None;
                      expect_rx_words = 1;
                    };
                loc = "spi_flash:session";
              };
          ];
      };
  }

(* 7. Dallas/Maxim 1-Wire Master Read ROM Spec (onewire_master.pasm / tb_onewire.sv) *)
let onewire_master_spec : protocol_spec =
  {
    name = "onewire_master";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 16.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 20; frac = 0 };
            Timer1_reload { cycles = 30; frac = 0 };
            Rx_shifter_ctrl 0x02;
            Rx_frame_len 8;
            Channel_map { ch = 0; pin = 0; out_src = 0; oe_src = 3 }; (* Open-drain 1-Wire DQ *)
            Crc_cfg
              {
                width = 8;
                poly = 0x31l;
                seed = 0x00l;
                expect = 0x00l;
                refin = true;
                refout = true;
                xorout = false;
              };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states = [];
        transactions =
          [
            {
              tx_name = "read_rom_0x33";
              init = [];
              body =
                [
                  Onewire_reset_presence
                    { ch = 0; reset_ticks = 24; presence_ticks = 15 };
                  Onewire_write_byte
                    {
                      ch = 0;
                      byte_val = 0x33;
                      write1_low = 1;
                      write1_high = 5;
                      write0_low = 4;
                      write0_high = 2;
                    };
                  Onewire_read_slots
                    { ch = 0; bits = 64; slot_high_ticks = 5; check_crc = true };
                ];
              loc = "onewire_master:tx";
            };
          ];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "onewire_master:transport";
        };
    host =
      {
        handlers =
          [
            On_frame
              {
                require_crc_ok = true;
                filter_dst = None;
                deadline = None;
                loc = "onewire_master:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "OnewireRom64";
                      crc_width = Some 8;
                      crc_poly = Some 0x31;
                      expect_rx_words = 2;
                    };
                loc = "onewire_master:session";
              };
          ];
      };
  }

(* SAE J2716 CRC-4 helper (polynomial x^4 + x^3 + x^2 + 1 = 0x1D, seed = 5) *)
let sae_j2716_crc4 ?(seed = 5) (nibbles : int list) : int =
  let lut =
    [| 0; 13; 7; 10; 14; 3; 9; 4; 1; 12; 6; 11; 15; 2; 8; 5 |]
  in
  List.fold_left
    (fun crc nib -> lut.((crc lxor (nib land 0x0F)) land 0x0F))
    (seed land 0x0F) nibbles

(* 8. SAE J2716 SENT Automotive Sensor Frame Spec (sent_frame.pasm / tb_sent.sv) *)
let sent_frame_spec : protocol_spec =
  let data_nibbles = [ 1; 2; 3; 4; 5; 6 ] in
  let crc4 = sae_j2716_crc4 ~seed:5 data_nibbles in
  {
    name = "sent_frame";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 333.333) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 4; frac = 0 };
            Channel_map { ch = 0; pin = 0; out_src = 0; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states = [];
        transactions =
          [
            {
              tx_name = "sent_fast_channels";
              init = [];
              body =
                [
                  Sent_sync_pulse { ch = 0; low_ticks = 5; high_ticks = 51 };
                  Sent_nibble { ch = 0; low_ticks = 5; nibble = 0 }; (* Status nibble = 0 *)
                ]
                @ List.map
                    (fun n -> Sent_nibble { ch = 0; low_ticks = 5; nibble = n })
                    data_nibbles
                @ [
                    Sent_nibble { ch = 0; low_ticks = 5; nibble = crc4 };
                    Sent_pause_pulse { ch = 0; low_ticks = 5 };
                  ];
              loc = "sent_frame:tx";
            };
          ];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "sent_frame:transport";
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
                loc = "sent_frame:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "SentFastFrame";
                      direction = `Tx_only;
                      parity_or_crc_check = false;
                    };
                loc = "sent_frame:session";
              };
          ];
      };
  }

(* 9. ANSI E1.11 DMX512 Stage Lighting Controller Spec (tb_dmx512.sv) *)
let dmx512_spec : protocol_spec =
  {
    name = "dmx512";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (baud 250_000);
        Custom_bound
          {
            name = "break";
            min_dur = dur_bit_times (bit_times 22); (* >= 88 us *)
            max_dur = None;
          };
        Custom_bound
          {
            name = "mab";
            min_dur = dur_bit_times (bit_times 2);  (* >= 8 us *)
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 200; frac = 0 }; (* 250 kbaud @ 50 MHz *)
            Tx_shifter_ctrl 0x01;
            Tx_frame_len 11; (* 8N2 slot framing: 1 start + 8 data + 2 stop *)
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "Idle";
              stmts =
                [
                  On
                    {
                      cond = Tx_fifo_nonempty;
                      action = Goto "Transmit";
                      deadline = None;
                      loc = "dmx512:Idle";
                    };
                ];
              loc = "dmx512:Idle";
            };
            {
              state_name = "Transmit";
              stmts = [ Send_tx_word; Goto "Idle" ];
              loc = "dmx512:Transmit";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "dmx512:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 44)); (* 11-bit slot = 44 us *)
                loc = "dmx512:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "DmxUniverseFrame";
                      direction = `Tx_only;
                      parity_or_crc_check = false;
                    };
                loc = "dmx512:session";
              };
          ];
      };
  }

(* 10. ISO 17987 LIN 2.2A Master Frame Spec (tb_lin.sv) *)
let lin_2_2_spec : protocol_spec =
  let reload_n, frac_f, _ppm =
    match
      solve_fractional_baud ~core_clock_hz:50_000_000 ~baud_rate:19_200
        ~prescaler_div:1
    with
    | Ok (n, f, p) -> (n, f, p)
    | Error msg -> failwith msg
  in
  {
    name = "lin_2_2";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (baud 19_200);
        Custom_bound
          {
            name = "synch_break";
            min_dur = dur_bit_times (bit_times 13); (* >= 13 dominant bits *)
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = reload_n; frac = frac_f };
            Tx_shifter_ctrl 0x01;
            Tx_frame_len 10; (* 8N1 byte framing after 14-bit break+delimiter *)
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 4 };
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "Idle";
              stmts =
                [
                  On
                    {
                      cond = Tx_fifo_nonempty;
                      action = Goto "Transmit";
                      deadline = None;
                      loc = "lin_2_2:Idle";
                    };
                ];
              loc = "lin_2_2:Idle";
            };
            {
              state_name = "Transmit";
              stmts = [ Send_tx_word; Goto "Idle" ];
              loc = "lin_2_2:Transmit";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "lin_2_2:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 520)); (* 10-bit byte @ 19.2 kbaud *)
                loc = "lin_2_2:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "LinFrame";
                      direction = `Tx_only;
                      parity_or_crc_check = false;
                    };
                loc = "lin_2_2:session";
              };
          ];
      };
  }

(* 11. USB 1.1 Low-Speed (1.5 Mbit/s) Packet Transceiver Spec (usb_ls.pasm / tb_usb_ls.sv) *)
let usb_ls_spec : protocol_spec =
  {
    name = "usb_ls";
    core_clock = mhz 24.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing =
      [
        Baud_rate (khz 1_500.0); (* 1.5 Mbit/s Low-Speed USB *)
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
            Timer0_reload { cycles = 16; frac = 0 };
            Timer1_reload { cycles = 16; frac = 0 };
            Line_mod Nrzi;
            Tx_shifter_ctrl 0xC1;
            Tx_frame_len 0;
            Rx_shifter_ctrl 0x02;
            Rx_frame_len 8;
            Channel_map { ch = 0; pin = 0; out_src = 2; oe_src = 2 }; (* D- active NRZI *)
            Channel_map { ch = 1; pin = 0; out_src = 0; oe_src = 0 }; (* D- EOP latch *)
            Channel_map { ch = 2; pin = 1; out_src = 0; oe_src = 0 }; (* D+ EOP latch *)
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
              state_name = "Usb_ls_transceiver";
              stmts = [ Usb_ls_transceiver ];
              loc = "usb_ls:Usb_ls_transceiver";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "usb_ls:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_bit_times (bit_times 7)); (* 7.5-bit turnaround = ~5 us *)
                loc = "usb_ls:on_send";
              };
            On_frame
              {
                require_crc_ok = true;
                filter_dst = None;
                deadline = Some (dur_bit_times (bit_times 7));
                loc = "usb_ls:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_control_handshake
                    {
                      token_codec = "UsbTokenPacket";
                      data_codec = "UsbSetupPacket";
                      ack_pid = 0xD2;
                      nak_pid = 0x5A;
                    };
                loc = "usb_ls:session";
              };
          ];
      };
  }

(* 12. ARM Serial Wire Debug (ADIv5.2) Packet Transceiver Spec (swd.pasm / tb_swd.sv) *)
let swd_spec : protocol_spec =
  {
    name = "swd";
    core_clock = mhz 50.0;
    host_mcu = Rp2350 { sys_clock = mhz 150.0; worst_case_latency_ns = 2_500 };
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
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 8);
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "Swd_transceiver";
              stmts = [ Swd_transceiver ];
              loc = "swd:Swd_transceiver";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "swd:transport";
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
                loc = "swd:on_send";
              };
            On_frame
              {
                require_crc_ok = true;
                filter_dst = None;
                deadline = Some (dur_us (us 15));
                loc = "swd:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_control_handshake
                    {
                      token_codec = "SwdRequestPacket";
                      data_codec = "SwdIdcodeWord";
                      ack_pid = 0x01; (* ACK_OK   = 0b001 *)
                      nak_pid = 0x02; (* ACK_WAIT = 0b010 *)
                    };
                loc = "swd:session";
              };
          ];
      };
  }

(* 13. IEEE 1149.1 JTAG TAP Controller & IDCODE Scan Spec (jtag.pasm / tb_jtag.sv) *)
let jtag_spec : protocol_spec =
  {
    name = "jtag";
    core_clock = mhz 50.0;
    host_mcu = Rp2350 { sys_clock = mhz 150.0; worst_case_latency_ns = 2_500 };
    timing =
      [
        Baud_rate (khz 3_125.0); (* 3.125 MHz TCK @ 50 MHz (16 clocks/bit) *)
        Custom_bound
          {
            name = "tap_reset";
            min_dur = dur_bit_times (bit_times 5); (* >= 5 TCK with TMS=1 *)
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0x01;
            Tx_frame_len 0;
            Rx_shifter_ctrl 0x11;
            Rx_frame_len 0;
            Channel_map { ch = 0; pin = 0; out_src = 5; oe_src = 4 }; (* uio[0] TCK *)
            Channel_map { ch = 1; pin = 1; out_src = 1; oe_src = 4 }; (* uio[1] TMS *)
            Channel_map { ch = 2; pin = 2; out_src = 0; oe_src = 4 }; (* uio[2] TDI *)
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 8);
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 3); (* uio[3] TDO *)
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "Jtag_transceiver";
              stmts = [ Jtag_transceiver ];
              loc = "jtag:Jtag_transceiver";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "jtag:transport";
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
                loc = "jtag:on_send";
              };
            On_frame
              {
                require_crc_ok = false;
                filter_dst = None;
                deadline = Some (dur_us (us 15));
                loc = "jtag:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_control_handshake
                    {
                      token_codec = "JtagTapHeader";
                      data_codec = "JtagIdcode32";
                      ack_pid = 0x01;
                      nak_pid = 0x02;
                    };
                loc = "jtag:session";
              };
          ];
      };
  }

(* 14. Bidirectional Open-Drain PS/2 Keyboard/Mouse Spec (ps2.pasm / tb_ps2.sv) *)
let ps2_spec : protocol_spec =
  {
    name = "ps2";
    core_clock = mhz 24.0;
    host_mcu = Rp2350 { sys_clock = mhz 150.0; worst_case_latency_ns = 2_500 };
    timing =
      [
        Baud_rate (khz 12.5); (* 12.5 kHz PS/2 clock -> 80 us bit period *)
        Custom_bound
          {
            name = "host_inhibit_clk_low";
            min_dur = dur_us (us 100); (* >= 100 us host clock inhibit before RTS *)
            max_dur = None;
          };
      ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 960; frac = 0 };
            Tx_shifter_ctrl 0x03;
            Tx_frame_len 11;
            Rx_shifter_ctrl 0x43;
            Rx_frame_len 11;
            Channel_map { ch = 0; pin = 0; out_src = 0; oe_src = 3 }; (* uio[0] PS2_CLK  *)
            Channel_map { ch = 1; pin = 1; out_src = 1; oe_src = 3 }; (* uio[1] PS2_DATA *)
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
            Csr_init (Isa_csr.CSR_SHIFT_CLK_PIN, 0x08);
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x01);
            Csr_init (Isa_csr.CSR_COND_PIN_SEL, 0x01);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "Ps2_transceiver";
              stmts = [ Ps2_transceiver ];
              loc = "ps2:Ps2_transceiver";
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        {
          beat_cycles = 9;
          dreq_latency_cycles = 2;
          loc = "ps2:transport";
        };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 880));
                loc = "ps2:on_send";
              };
            On_frame
              {
                require_crc_ok = true;
                filter_dst = None;
                deadline = Some (dur_us (us 880));
                loc = "ps2:on_frame";
              };
            Host_session
              {
                pattern =
                  Pat_cmd_ack_crc
                    {
                      cmd_codec = "Ps2ScanCodeFrame";
                      crc_width = Some 1;
                      crc_poly = Some 1;
                      expect_rx_words = 1;
                    };
                loc = "ps2:session";
              };
          ];
      };
  }

(* 45. Line-Rate HFT Symbol Filter -> Single-Cycle 20 ns Hardware Trigger / Glitcher
       (hft_tick_trigger.pasm — frozen Gate G1 SBB-01 sbb01_hft_filter + SBB-05
        sbb05_glitch_gen + SBB-05 sbb05_timestamp, zero RTL edits) *)
let hft_tick_trigger_spec : protocol_spec =
  {
    name = "hft_tick_trigger";
    core_clock = mhz 50.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 3_125.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Timer1_reload { cycles = 16; frac = 0 };
            Tx_shifter_ctrl 0x05;
            Tx_frame_len 18;
            Rx_shifter_ctrl 0x0E;
            Rx_frame_len 17;
            Channel_map { ch = 0; pin = 0; out_src = 1; oe_src = 1 };
            Channel_map { ch = 1; pin = 1; out_src = 4; oe_src = 4 };
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x00);
            Csr_init (Isa_csr.CSR_HFT_HASH_LO, 0xFE);
            Csr_init (Isa_csr.CSR_HFT_HASH_HI, 0xCA);
            Csr_init (Isa_csr.CSR_HFT_CFG, 0x00);
            Csr_init (Isa_csr.CSR_GLITCH_WIDTH, 0x01);
            Csr_init (Isa_csr.CSR_TIMESTAMP_CFG, 0x01);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "init";
              loc = "hft_tick_trigger:init";
              stmts =
                [
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x12);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x0E);
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x11);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TIMESTAMP_CFG, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_HFT_CFG, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OUT_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_GLITCH_TRIGGER, 0x86);
                ];
            };
            {
              state_name = "loop_top";
              loc = "hft_tick_trigger:loop_top";
              stmts =
                [
                  Branch_if
                    {
                      cond = Cond_code Isa_csr.TxFifoEmpty;
                      target = "wait_rx";
                      slot = [];
                      loc = "hft_tick_trigger:loop_top";
                    };
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x04);
                  Vliw [ Op_timer_start (Timer0, `Oneshot) ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw
                    [
                      Op_shift_load;
                      Op_tx_pop;
                      Op_timer_start (Timer0, `Periodic);
                    ];
                ];
            };
            {
              state_name = "wait_rx";
              loc = "hft_tick_trigger:wait_rx";
              stmts =
                [
                  Vliw
                    [
                      Op_wait_until Isa_csr.RxFrameDone;
                      Op_csr (Isa_csr.CSR_GLITCH_TRIGGER, 0x00);
                    ];
                  Branch_if
                    {
                      cond = Cond_code Isa_csr.GlitchTrig;
                      target = "on_match";
                      slot = [ Op_rx_push ];
                      loc = "hft_tick_trigger:wait_rx";
                    };
                ];
            };
            {
              state_name = "no_match";
              loc = "hft_tick_trigger:no_match";
              stmts =
                [
                  Branch_if
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      target = "no_match";
                      slot = [];
                      loc = "hft_tick_trigger:no_match";
                    };
                  Csr_write_stmt (Isa_csr.CSR_GLITCH_TRIGGER, 0x86);
                  Goto_slot { target = "loop_top"; slot = [] };
                ];
            };
            {
              state_name = "on_match";
              loc = "hft_tick_trigger:on_match";
              stmts =
                [
                  Branch_if
                    {
                      cond = Cond_code Isa_csr.TxFrameBusy;
                      target = "on_match";
                      slot = [];
                      loc = "hft_tick_trigger:on_match";
                    };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x51);
                  Vliw [ Op_irq_assert ];
                  Csr_write_stmt (Isa_csr.CSR_GLITCH_TRIGGER, 0x80);
                  Goto_slot { target = "loop_top"; slot = [] };
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "hft_tick_trigger:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "hft_tick_trigger:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "HftSymbolTick";
                      direction = `Full_duplex;
                      parity_or_crc_check = false;
                    };
                loc = "hft_tick_trigger:session";
              };
          ];
      };
  }

let all_specs : protocol_spec list =
  [
    uart_tx_spec;
    i2c_eeprom_spec;
    i2c_eeprom_looped_spec;
    smbus_pec_write_spec;
    eth_10baset_spec;
    can_2_0b_spec;
    spi_flash_spec;
    onewire_master_spec;
    sent_frame_spec;
    dmx512_spec;
    lin_2_2_spec;
    usb_ls_spec;
    swd_spec;
    jtag_spec;
    ps2_spec;
    hft_tick_trigger_spec;
  ]
  @ Specs_wave1.wave1_specs @ Specs_wave2.wave2_specs @ Specs_wave3.wave3_specs
  @ Specs_held_out.held_out_specs @ Specs_usb_host.usb_host_specs
  @ Specs_wave4.wave4_specs @ Specs_wave5.wave5_specs
  @ Specs_blind_trial.blind_trial_specs
