(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/specs_usb_host.ml                               *)
(* Description: Strongly-typed OCaml EDSL protocol specifications for the       *)
(*              Autonomous USB 1.1 Low-Speed (1.500 Mbit/s @ 24 MHz) and        *)
(*              USB 1.1/2.0 Full-Speed (12.000 Mbit/s @ 48 MHz) Host            *)
(*              Controllers targeting real HID peripherals (Raspberry Pi Mouse  *)
(*              & Raspberry Pi Keyboard built-in USB 2.0 Hub) on frozen Gate G1 *)
(*              silicon. Lowers bit-for-bit to usb_ls_host.hex & usb_fs_host.hex.*)
(* ============================================================================ *)

open Units
open Ast

(* 1. Autonomous USB 1.1 Low-Speed Host (1.500 Mbit/s @ 24 MHz, RPi Mouse) *)
let usb_ls_host_spec : protocol_spec =
  {
    name = "usb_ls_host";
    core_clock = mhz 24.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 1_500.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 16; frac = 0 };
            Timer1_reload { cycles = 16; frac = 0 };
            Line_mod Nrzi;
            Tx_shifter_ctrl 0x01;
            Tx_frame_len 0;
            Rx_shifter_ctrl 0x02;
            Rx_frame_len 8;
            Channel_map { ch = 0; pin = 4; out_src = 2; oe_src = 2 };
            Channel_map { ch = 1; pin = 4; out_src = 0; oe_src = 0 };
            Channel_map { ch = 2; pin = 5; out_src = 0; oe_src = 0 };
            Channel_map { ch = 3; pin = 7; out_src = 0; oe_src = 2 };
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x04);
            Csr_init (Isa_csr.CSR_TIMER_RESYNC, 0x15);
            Csr_init (Isa_csr.CSR_SYNC_PAT_LO, 0x01);
            Csr_init (Isa_csr.CSR_STUFFER_CONFIG, 0xB6);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "main";
              loc = "usb_ls_host:main";
              stmts =
                [
                  Label "init";
                  Csr_write_stmt (Isa_csr.CSR_CH3_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH3, 0x07);
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_STUFFER_CONFIG, 0xB6);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_TIMER_RESYNC, 0x15);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_PAT_LO, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0x0F);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B0, 0x80);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B1, 0xD2);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OE_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH2, 0x05);
                  Vliw [ Op_pin_out 0x6; Op_stuff_err_clr ];
                  Label "attach";
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x04);
                  Vliw [ Op_wait_until Isa_csr.PinHigh ];
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x05);
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "attach"; slot = []; loc = "usb_ls_host:attach" };
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0C);
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "reset_fast"; slot = []; loc = "usb_ls_host:reset_fast" };
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_LO, 0xC0);
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_HI, 0x5D);
                  Vliw [ Op_timer_start (Timer0, `Periodic) ];
                  Vliw [ Op_loop_load 100 ];
                  Label "deb_loop";
                  Vliw [ Op_pace_wait Timer0 ];
                  Loop_decr_branch { target = "deb_loop"; slot = [] };
                  Vliw [ Op_pin_oe 0x6 ];
                  Vliw [ Op_loop_load 12 ];
                  Label "rst_loop";
                  Vliw [ Op_pace_wait Timer0 ];
                  Loop_decr_branch { target = "rst_loop"; slot = [] };
                  Vliw [ Op_pin_out 0x6 ];
                  Vliw [ Op_loop_load 12 ];
                  Label "rec_loop";
                  Vliw [ Op_pace_wait Timer0 ];
                  Loop_decr_branch { target = "rec_loop"; slot = [] };
                  Goto_slot { target = "port_ready"; slot = [] };
                  Label "reset_fast";
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_LO, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_HI, 0x00);
                  Vliw [ Op_pin_oe 0x6; Op_timer_start (Timer0, `Periodic) ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_out 0x6 ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Label "port_ready";
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x04);
                  Branch_if { cond = Cond_code Isa_csr.PinLow; target = "attach"; slot = []; loc = "usb_ls_host:attach" };
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x20);
                  Vliw [ Op_irq_assert ];
                  Label "idle_arm_ka";
                  Csr_write_stmt (Isa_csr.CSR_STUFFER_CONFIG, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TIMER1_RELOAD_LO, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_LO, 0xC0);
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_HI, 0x5D);
                  Vliw [ Op_timer_start (Timer0, `Oneshot) ];
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0D);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_STUFFER_CONFIG, 0xB6);
                  Csr_write_stmt (Isa_csr.CSR_TIMER1_RELOAD_LO, 0x10);
                  Label "idle_poll";
                  Branch_if { cond = Cond_code Isa_csr.PinLow; target = "do_keepalive"; slot = []; loc = "usb_ls_host:do_keepalive" };
                  Branch_if { cond = Cond_code Isa_csr.TxFifoEmpty; target = "idle_poll"; slot = []; loc = "usb_ls_host:idle_poll" };
                  Goto_slot { target = "tx_start"; slot = [] };
                  Label "do_keepalive";
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_LO, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_HI, 0x00);
                  Vliw [ Op_pin_oe 0x6; Op_timer_start (Timer0, `Periodic) ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_oe 0x6; Op_pin_out 0x2 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_out 0x6 ];
                  Goto_slot { target = "idle_arm_ka"; slot = [] };
                  Label "tx_start";
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_LO, 0x10);
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_HI, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw [ Op_shift_load; Op_tx_pop; Op_timer_start (Timer0, `Periodic); Op_line_mod_en; Op_stuff_en ];
                  Vliw [ Op_pin_oe 0x6 ];
                  Label "wait_tok";
                  Branch_if { cond = Cond_code Isa_csr.TxFrameBusy; target = "wait_tok"; slot = []; loc = "usb_ls_host:wait_tok" };
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_oe 0x6; Op_pin_out 0x2 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_out 0x6; Op_stuff_err_clr ];
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0B);
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "flag0_hi"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x0C)]; loc = "usb_ls_host:flag0_hi" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "rx_enter"; slot = []; loc = "usb_ls_host:rx_enter" };
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0xC1);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw [ Op_shift_load; Op_tx_pop; Op_timer_start (Timer0, `Periodic); Op_line_mod_en; Op_stuff_en ];
                  Vliw [ Op_pin_oe 0x6 ];
                  Label "wait_data0";
                  Branch_if { cond = Cond_code Isa_csr.TxFrameBusy; target = "wait_data0"; slot = []; loc = "usb_ls_host:wait_data0" };
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_oe 0x6; Op_pin_out 0x2 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_out 0x6; Op_stuff_err_clr ];
                  Goto_slot { target = "rx_enter"; slot = [] };
                  Label "flag0_hi";
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "tx_out_zlp"; slot = []; loc = "usb_ls_host:tx_out_zlp" };
                  Goto_slot { target = "rx_enter"; slot = [] };
                  Label "tx_out_zlp";
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw [ Op_shift_load; Op_tx_pop; Op_timer_start (Timer0, `Periodic); Op_line_mod_en; Op_stuff_en ];
                  Vliw [ Op_pin_oe 0x6 ];
                  Label "wait_zlp";
                  Branch_if { cond = Cond_code Isa_csr.TxFrameBusy; target = "wait_zlp"; slot = []; loc = "usb_ls_host:wait_zlp" };
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_oe 0x6; Op_pin_out 0x2 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_out 0x6; Op_stuff_err_clr ];
                  Label "rx_enter";
                  Vliw [ Op_csr (Isa_csr.CSR_RX_FRAME_LEN, 0x08); Op_timer_stop Timer1 ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x2F);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0F);
                  Vliw [ Op_loop_load 120 ];
                  Label "wait_sync";
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "sync_ok"; slot = []; loc = "usb_ls_host:sync_ok" };
                  Loop_decr_branch { target = "wait_sync"; slot = [] };
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x12);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_arm_ka"; slot = [] };
                  Label "sync_ok";
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0B);
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "rx_mode_ctrl_or_out"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x0C)]; loc = "usb_ls_host:rx_mode_ctrl_or_out" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "rx_mode_hid16"; slot = []; loc = "usb_ls_host:rx_mode_hid16" };
                  Goto_slot { target = "rx_mode_hsk"; slot = [] };
                  Label "rx_mode_ctrl_or_out";
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "rx_mode_hsk"; slot = []; loc = "usb_ls_host:rx_mode_hsk" };
                  Label "rx_mode_ctrl32";
                  Vliw [ Op_wait_until Isa_csr.RxFrameDone; Op_csr (Isa_csr.CSR_RX_FRAME_LEN, 0x00) ];
                  Vliw [ Op_rx_push ];
                  Label "ctrl_w1";
                  Branch_if { cond = Cond_code Isa_csr.RxFrameDone; target = "ctrl_got_w1"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_ls_host:ctrl_got_w1" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w1"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_ls_host:ctrl_w1" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w1"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_ls_host:ctrl_w1" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w1"; slot = []; loc = "usb_ls_host:ctrl_w1" };
                  Goto_slot { target = "rx_hsk_finish"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00)] };
                  Label "ctrl_got_w1";
                  Vliw [ Op_rx_push ];
                  Label "ctrl_w2";
                  Branch_if { cond = Cond_code Isa_csr.RxFrameDone; target = "ctrl_got_w2"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_ls_host:ctrl_got_w2" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w2"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_ls_host:ctrl_w2" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w2"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_ls_host:ctrl_w2" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w2"; slot = []; loc = "usb_ls_host:ctrl_w2" };
                  Goto_slot { target = "rx_data_finish"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00)] };
                  Label "ctrl_got_w2";
                  Csr_write_stmt (Isa_csr.CSR_RX_FRAME_LEN, 0x10);
                  Vliw [ Op_rx_push ];
                  Vliw [ Op_wait_until Isa_csr.RxFrameDone ];
                  Vliw [ Op_rx_push ];
                  Goto_slot { target = "rx_wait_se0_data"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00)] };
                  Label "rx_mode_hid16";
                  Vliw [ Op_wait_until Isa_csr.RxFrameDone; Op_csr (Isa_csr.CSR_RX_FRAME_LEN, 0x10) ];
                  Vliw [ Op_rx_push ];
                  Label "hid_w1";
                  Branch_if { cond = Cond_code Isa_csr.RxFrameDone; target = "hid_got_w1"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_ls_host:hid_got_w1" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_w1"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_ls_host:hid_w1" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_w1"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_ls_host:hid_w1" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_w1"; slot = []; loc = "usb_ls_host:hid_w1" };
                  Goto_slot { target = "rx_hsk_finish"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00)] };
                  Label "hid_got_w1";
                  Vliw [ Op_rx_push ];
                  Label "hid_more";
                  Branch_if { cond = Cond_code Isa_csr.RxFrameDone; target = "hid_got_w1"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_ls_host:hid_got_w1" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_more"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_ls_host:hid_more" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_more"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_ls_host:hid_more" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_more"; slot = []; loc = "usb_ls_host:hid_more" };
                  Goto_slot { target = "rx_data_finish"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00)] };
                  Label "rx_mode_hsk";
                  Vliw [ Op_wait_until Isa_csr.RxFrameDone ];
                  Vliw [ Op_rx_push ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Label "hsk_wait_se0";
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x04);
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hsk_wait_se0"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_ls_host:hsk_wait_se0" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hsk_wait_se0"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_ls_host:hsk_wait_se0" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hsk_wait_se0"; slot = []; loc = "usb_ls_host:hsk_wait_se0" };
                  Label "rx_hsk_finish";
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x04);
                  Vliw [ Op_wait_until Isa_csr.PinHigh ];
                  Vliw [ Op_stuff_err_clr ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_arm_ka"; slot = [] };
                  Label "rx_wait_se0_data";
                  Label "data_wait_se0";
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x04);
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "data_wait_se0"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_ls_host:data_wait_se0" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "data_wait_se0"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_ls_host:data_wait_se0" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "data_wait_se0"; slot = []; loc = "usb_ls_host:data_wait_se0" };
                  Label "rx_data_finish";
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x04);
                  Vliw [ Op_wait_until Isa_csr.PinHigh ];
                  Vliw [ Op_crc_reset ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x11);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x10);
                  Vliw [ Op_timer_start (Timer0, `Oneshot) ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic); Op_line_mod_en; Op_stuff_en ];
                  Vliw [ Op_pin_oe 0x6 ];
                  Label "wait_ack_tx";
                  Branch_if { cond = Cond_code Isa_csr.TxFrameBusy; target = "wait_ack_tx"; slot = []; loc = "usb_ls_host:wait_ack_tx" };
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_oe 0x6; Op_pin_out 0x2 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_out 0x6; Op_stuff_err_clr ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x11);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_arm_ka"; slot = [] };
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "usb_ls_host:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "usb_ls_host:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "UsbLsHostFrame";
                      direction = `Full_duplex;
                      parity_or_crc_check = true;
                    };
                loc = "usb_ls_host:session";
              };
          ];
      };
  }

(* 2. Autonomous USB 1.1/2.0 Full-Speed Host (12.000 Mbit/s @ 48 MHz, RPi Keyboard Hub) *)
let usb_fs_host_spec : protocol_spec =
  {
    name = "usb_fs_host";
    core_clock = mhz 48.0;
    host_mcu = Rp2040 { sys_clock = mhz 125.0; worst_case_latency_ns = 3_000 };
    timing = [ Baud_rate (khz 12_000.0) ];
    wire =
      {
        config =
          [
            Timer0_reload { cycles = 4; frac = 0 };
            Timer1_reload { cycles = 4; frac = 0 };
            Line_mod Nrzi;
            Tx_shifter_ctrl 0x01;
            Tx_frame_len 0;
            Rx_shifter_ctrl 0x02;
            Rx_frame_len 8;
            Channel_map { ch = 0; pin = 4; out_src = 2; oe_src = 2 };
            Channel_map { ch = 1; pin = 4; out_src = 0; oe_src = 0 };
            Channel_map { ch = 2; pin = 5; out_src = 0; oe_src = 0 };
            Channel_map { ch = 3; pin = 7; out_src = 0; oe_src = 2 };
            Csr_init (Isa_csr.CSR_DESER_IN_PIN, 0x04);
            Csr_init (Isa_csr.CSR_TIMER_RESYNC, 0x15);
            Csr_init (Isa_csr.CSR_SYNC_PAT_LO, 0x01);
            Csr_init (Isa_csr.CSR_STUFFER_CONFIG, 0xB6);
          ];
        link_pulse = None;
        schedule_prescaler_switch = false;
        states =
          [
            {
              state_name = "main";
              loc = "usb_fs_host:main";
              stmts =
                [
                  Label "init";
                  Csr_write_stmt (Isa_csr.CSR_CH3_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH3, 0x07);
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_STUFFER_CONFIG, 0xB6);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_TIMER_RESYNC, 0x15);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_PAT_LO, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0x0F);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B0, 0x80);
                  Csr_write_stmt (Isa_csr.CSR_CRC_SEED_B1, 0xD2);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OUT_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH0_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_CH1_OE_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_CH2_OE_SRC, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH0, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH1, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH2, 0x05);
                  Vliw [ Op_pin_out 0x6; Op_stuff_err_clr ];
                  Label "attach";
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x04);
                  Vliw [ Op_wait_until Isa_csr.PinHigh ];
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x05);
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "attach"; slot = []; loc = "usb_fs_host:attach" };
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0C);
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "reset_fast"; slot = []; loc = "usb_fs_host:reset_fast" };
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_LO, 0x80);
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_HI, 0xBB);
                  Vliw [ Op_timer_start (Timer0, `Periodic) ];
                  Vliw [ Op_loop_load 100 ];
                  Label "deb_loop";
                  Vliw [ Op_pace_wait Timer0 ];
                  Loop_decr_branch { target = "deb_loop"; slot = [] };
                  Vliw [ Op_pin_oe 0x6; Op_loop_load 12 ];
                  Label "rst_loop";
                  Vliw [ Op_pace_wait Timer0 ];
                  Loop_decr_branch { target = "rst_loop"; slot = [] };
                  Vliw [ Op_pin_out 0x6; Op_loop_load 12 ];
                  Label "rec_loop";
                  Vliw [ Op_pace_wait Timer0 ];
                  Loop_decr_branch { target = "rec_loop"; slot = [] };
                  Goto_slot { target = "port_ready"; slot = [] };
                  Label "reset_fast";
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_LO, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_HI, 0x00);
                  Vliw [ Op_pin_oe 0x6; Op_timer_start (Timer0, `Periodic) ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_out 0x6 ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Label "port_ready";
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x04);
                  Branch_if { cond = Cond_code Isa_csr.PinLow; target = "attach"; slot = []; loc = "usb_fs_host:attach" };
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_LO, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_TIMER0_RELOAD_HI, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x21);
                  Vliw [ Op_irq_assert ];
                  Label "idle_reset_rx";
                  Csr_write_stmt (Isa_csr.CSR_STUFFER_CONFIG, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x05);
                  Vliw [ Op_nop ];
                  Vliw [ Op_nop ];
                  Vliw [ Op_nop ];
                  Vliw [ Op_nop ];
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_STUFFER_CONFIG, 0xB6);
                  Label "idle_poll";
                  Branch_if { cond = Cond_code Isa_csr.TxFifoEmpty; target = "idle_poll"; slot = []; loc = "usb_fs_host:idle_poll" };
                  Label "tx_start";
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw [ Op_shift_load; Op_tx_pop; Op_timer_start (Timer0, `Periodic); Op_line_mod_en; Op_stuff_en ];
                  Vliw [ Op_pin_oe 0x6 ];
                  Label "wait_tok";
                  Branch_if { cond = Cond_code Isa_csr.TxFrameBusy; target = "wait_tok"; slot = []; loc = "usb_fs_host:wait_tok" };
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_oe 0x6; Op_pin_out 0x2 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_out 0x6; Op_stuff_err_clr ];
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0B);
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "flag0_hi"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x0C)]; loc = "usb_fs_host:flag0_hi" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "rx_enter"; slot = []; loc = "usb_fs_host:rx_enter" };
                  Vliw [ Op_timer_start (Timer0, `Periodic) ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0xC1);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw [ Op_shift_load; Op_tx_pop; Op_timer_start (Timer0, `Periodic); Op_line_mod_en; Op_stuff_en ];
                  Vliw [ Op_pin_oe 0x6 ];
                  Label "wait_data0";
                  Branch_if { cond = Cond_code Isa_csr.TxFrameBusy; target = "wait_data0"; slot = []; loc = "usb_fs_host:wait_data0" };
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_oe 0x6; Op_pin_out 0x2 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_out 0x6; Op_stuff_err_clr ];
                  Goto_slot { target = "rx_enter"; slot = [] };
                  Label "flag0_hi";
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "tx_out_zlp"; slot = []; loc = "usb_fs_host:tx_out_zlp" };
                  Goto_slot { target = "rx_enter"; slot = [] };
                  Label "tx_out_zlp";
                  Vliw [ Op_timer_start (Timer0, `Periodic) ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x00);
                  Vliw [ Op_shift_load; Op_tx_pop; Op_timer_start (Timer0, `Periodic); Op_line_mod_en; Op_stuff_en ];
                  Vliw [ Op_pin_oe 0x6 ];
                  Label "wait_zlp";
                  Branch_if { cond = Cond_code Isa_csr.TxFrameBusy; target = "wait_zlp"; slot = []; loc = "usb_fs_host:wait_zlp" };
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_oe 0x6; Op_pin_out 0x2 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_out 0x6; Op_stuff_err_clr ];
                  Label "rx_enter";
                  Vliw [ Op_csr (Isa_csr.CSR_RX_FRAME_LEN, 0x08); Op_timer_stop Timer1 ];
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x2F);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0F);
                  Vliw [ Op_loop_load 60 ];
                  Label "wait_sync";
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "sync_ok"; slot = []; loc = "usb_fs_host:sync_ok" };
                  Loop_decr_branch { target = "wait_sync"; slot = [] };
                  Csr_write_stmt (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x12);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_reset_rx"; slot = [] };
                  Label "sync_ok";
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x0B);
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "rx_mode_ctrl_or_out"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x0C)]; loc = "usb_fs_host:rx_mode_ctrl_or_out" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "rx_mode_hid16"; slot = []; loc = "usb_fs_host:rx_mode_hid16" };
                  Goto_slot { target = "rx_mode_hsk"; slot = [] };
                  Label "rx_mode_ctrl_or_out";
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "rx_mode_hsk"; slot = []; loc = "usb_fs_host:rx_mode_hsk" };
                  Label "rx_mode_ctrl32";
                  Vliw [ Op_wait_until Isa_csr.RxFrameDone; Op_csr (Isa_csr.CSR_RX_FRAME_LEN, 0x00) ];
                  Vliw [ Op_rx_push; Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04) ];
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w1"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_fs_host:ctrl_w1" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w1"; slot = []; loc = "usb_fs_host:ctrl_w1" };
                  Goto_slot { target = "rx_hsk_finish"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00); Op_timer_stop Timer1] };
                  Label "ctrl_w1";
                  Vliw [ Op_wait_until Isa_csr.RxFrameDone ];
                  Vliw [ Op_rx_push ];
                  Label "ctrl_w2";
                  Branch_if { cond = Cond_code Isa_csr.RxFrameDone; target = "ctrl_got_w2"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_fs_host:ctrl_got_w2" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w2"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_fs_host:ctrl_w2" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w2"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_fs_host:ctrl_w2" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w2"; slot = []; loc = "usb_fs_host:ctrl_w2" };
                  Branch_if { cond = Cond_code Isa_csr.RxFrameDone; target = "rx_push_and_ack"; slot = []; loc = "usb_fs_host:rx_push_and_ack" };
                  Goto_slot { target = "rx_data_finish"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00); Op_timer_stop Timer1] };
                  Label "ctrl_got_w2";
                  Vliw [ Op_rx_push ];
                  Label "ctrl_w3";
                  Branch_if { cond = Cond_code Isa_csr.RxFrameDone; target = "ctrl_got_w3"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_fs_host:ctrl_got_w3" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w3"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_fs_host:ctrl_w3" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w3"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_fs_host:ctrl_w3" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "ctrl_w3"; slot = []; loc = "usb_fs_host:ctrl_w3" };
                  Branch_if { cond = Cond_code Isa_csr.RxFrameDone; target = "rx_push_and_ack"; slot = []; loc = "usb_fs_host:rx_push_and_ack" };
                  Goto_slot { target = "rx_data_finish"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00); Op_timer_stop Timer1] };
                  Label "ctrl_got_w3";
                  Vliw [ Op_rx_push ];
                  Goto_slot { target = "rx_wait_se0_data"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00); Op_timer_stop Timer1] };
                  Label "rx_mode_hid16";
                  Vliw [ Op_wait_until Isa_csr.RxFrameDone; Op_csr (Isa_csr.CSR_RX_FRAME_LEN, 0x10) ];
                  Vliw [ Op_rx_push; Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04) ];
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_w1"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_fs_host:hid_w1" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_w1"; slot = []; loc = "usb_fs_host:hid_w1" };
                  Goto_slot { target = "rx_hsk_finish"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00); Op_timer_stop Timer1] };
                  Label "hid_w1";
                  Vliw [ Op_wait_until Isa_csr.RxFrameDone ];
                  Label "hid_got_w1";
                  Vliw [ Op_rx_push; Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04) ];
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_more"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_fs_host:hid_more" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_more"; slot = []; loc = "usb_fs_host:hid_more" };
                  Goto_slot { target = "rx_data_finish"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00); Op_timer_stop Timer1] };
                  Label "hid_more";
                  Branch_if { cond = Cond_code Isa_csr.RxFrameDone; target = "hid_got_w1"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_fs_host:hid_got_w1" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_more"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_fs_host:hid_more" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_more"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_fs_host:hid_more" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "hid_more"; slot = []; loc = "usb_fs_host:hid_more" };
                  Branch_if { cond = Cond_code Isa_csr.RxFrameDone; target = "rx_push_and_ack"; slot = []; loc = "usb_fs_host:rx_push_and_ack" };
                  Goto_slot { target = "rx_data_finish"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00); Op_timer_stop Timer1] };
                  Label "rx_push_and_ack";
                  Vliw [ Op_rx_push ];
                  Goto_slot { target = "rx_data_finish"; slot = [Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00); Op_timer_stop Timer1] };
                  Label "rx_mode_hsk";
                  Vliw [ Op_wait_until Isa_csr.RxFrameDone; Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05) ];
                  Vliw [ Op_rx_push ];
                  Vliw [ Op_csr (Isa_csr.CSR_RX_SHIFTER_CTRL, 0x00); Op_timer_stop Timer1 ];
                  Vliw [ Op_wait_until Isa_csr.PinLow ];
                  Label "rx_hsk_finish";
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x04);
                  Vliw [ Op_wait_until Isa_csr.PinHigh ];
                  Vliw [ Op_stuff_err_clr ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x10);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_reset_rx"; slot = [] };
                  Label "rx_wait_se0_data";
                  Label "data_wait_se0";
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x04);
                  Label "data_wait_se0_chk";
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "data_wait_se0"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x05)]; loc = "usb_fs_host:data_wait_se0" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "data_wait_se0_chk"; slot = [Op_csr (Isa_csr.CSR_COND_PIN_SEL, 0x04)]; loc = "usb_fs_host:data_wait_se0_chk" };
                  Branch_if { cond = Cond_code Isa_csr.PinHigh; target = "data_wait_se0"; slot = []; loc = "usb_fs_host:data_wait_se0" };
                  Label "rx_data_finish";
                  Csr_write_stmt (Isa_csr.CSR_SYNC_CTRL, 0x00);
                  Csr_write_stmt (Isa_csr.CSR_COND_PIN_SEL, 0x04);
                  Vliw [ Op_wait_until Isa_csr.PinHigh ];
                  Vliw [ Op_crc_reset ];
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x11);
                  Csr_write_stmt (Isa_csr.CSR_TX_FRAME_LEN, 0x10);
                  Vliw [ Op_timer_start (Timer0, `Oneshot) ];
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_shift_load; Op_timer_start (Timer0, `Periodic); Op_line_mod_en; Op_stuff_en ];
                  Vliw [ Op_pin_oe 0x6 ];
                  Label "wait_ack_tx";
                  Branch_if { cond = Cond_code Isa_csr.TxFrameBusy; target = "wait_ack_tx"; slot = []; loc = "usb_fs_host:wait_ack_tx" };
                  Vliw [ Op_pace_wait Timer0 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_oe 0x6; Op_pin_out 0x2 ];
                  Vliw [ Op_pace_wait Timer0; Op_pin_out 0x6; Op_stuff_err_clr ];
                  Csr_write_stmt (Isa_csr.CSR_PUSH_RX_STATUS, 0x11);
                  Vliw [ Op_irq_assert ];
                  Goto_slot { target = "idle_reset_rx"; slot = [] };
                ];
            };
          ];
        transactions = [];
      };
    transport =
      Pio_host_bus
        { beat_cycles = 10; dreq_latency_cycles = 1; loc = "usb_fs_host:transport" };
    host =
      {
        handlers =
          [
            On_send
              {
                pad_to_bytes = None;
                prepend_preamble = false;
                deadline = Some (dur_us (us 50));
                loc = "usb_fs_host:on_send";
              };
            Host_session
              {
                pattern =
                  Pat_framed_stream
                    {
                      frame_codec = "UsbFsHostFrame";
                      direction = `Full_duplex;
                      parity_or_crc_check = true;
                    };
                loc = "usb_fs_host:session";
              };
          ];
      };
  }

let usb_host_specs : protocol_spec list = [ usb_ls_host_spec; usb_fs_host_spec ]
