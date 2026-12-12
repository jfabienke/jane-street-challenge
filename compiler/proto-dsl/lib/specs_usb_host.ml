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

(* Both PHY rates use the same receive path. Reset the autonomous CRC on
   the PID boundary (reset wins over the final registered PID sample).
   HFT + the sticky event latch compare the complete PID against both
   DATA PIDs before allowing an ACK. Keep the four-entry FIFO ABI. *)
let host_rx ~fs ~idle =
  let open Isa_csr in
  let wr r n = Csr_write_stmt (r,n) in
  let sel n = Op_csr (CSR_COND_PIN_SEL,n) in
  let br ?(slot=[]) c target =
    Branch_if {cond = Cond_code c; target; slot; loc = "usb_host:" ^ target} in
  (* Arm K-high on the cycle before testing J. The latch observes K
     on the same clock as the J comparison, even at four clocks per bit. *)
  let arm_k = Op_csr (CSR_EVENT_LATCH_CTRL,0xad) in
  let go target = Goto_slot {target; slot=[]} in
  let done_pid n = Vliw [Op_wait_until RxFrameDone; Op_crc_reset;
                         Op_csr (CSR_RX_FRAME_LEN,n)] in
  [
    Label "rx_enter";
    Vliw [Op_csr (CSR_RX_FRAME_LEN,8); Op_timer_stop Timer1];
    (* Gate the deserializer before enabling Timer 1. An EOP edge
       may have rearmed the timer during the preceding TX. *)
    wr CSR_SYNC_CTRL 0x2f;
    wr CSR_RX_SHIFTER_CTRL 0x42;
    wr CSR_COND_PIN_SEL 15;
    Vliw [Op_loop_load (if fs then 60 else 120)];
    Label "wait_sync";
    br PinHigh "sync_ok";
    Loop_decr_branch {target="wait_sync"; slot=[]};
    wr CSR_PUSH_RX_STATUS 0x12;
    go "cleanup";
    Label "sync_ok";
    wr CSR_CRC_SEED_B0 0xff;
    wr CSR_CRC_SEED_B1 0xff;
    wr CSR_COND_PIN_SEL 11;
    br PinHigh "ctrl_out" ~slot:[sel 12];
    br PinLow "hsk";
    done_pid 16;
    go "pid";
    Label "ctrl_out";
    br PinHigh "hsk";
    done_pid 0;
    Label "pid";
    Vliw [Op_rx_push; Op_csr (CSR_HFT_HASH_LO,0xc3)];
    wr CSR_EVENT_LATCH_CTRL 0xf0;
    wr CSR_HFT_HASH_LO 0x4b;
    wr CSR_COND_PIN_SEL 10;
    wr CSR_CRC_SEED_B0 0x80;
    br PinHigh "data" ~slot:[Op_csr (CSR_CRC_SEED_B1,0xd2)];
    (* Only NAK and STALL are legal handshake responses to IN. *)
    wr CSR_HFT_HASH_LO 0x5a;
    wr CSR_HFT_HASH_LO 0x1e;
    Vliw [Op_nop];
    br PinHigh "hsk_end";
    (* A bad PID can still be followed by payload. Let it drain before
       resetting the deserializer using the idle J level. *)
    Vliw [Op_csr (CSR_RX_SHIFTER_CTRL,0); Op_timer_stop Timer1];
    wr CSR_SYNC_CTRL 0;
    Vliw [Op_loop_load (if fs then 115 else 255)];
    Label "drain";
    Vliw [Op_nop];
    Vliw [Op_nop];
    Vliw [Op_nop];
    Vliw [Op_nop];
    Vliw [Op_nop];
    Loop_decr_branch {target="drain";slot=[]};
    go "reject";
    Label "hsk";
    Vliw [Op_wait_until RxFrameDone];
    Vliw [Op_rx_push];
    Label "hsk_end";
    Vliw [Op_csr (CSR_RX_SHIFTER_CTRL,0); Op_timer_stop Timer1];
    wr CSR_SYNC_CTRL 0;
    Vliw [Op_loop_load (if fs then 4 else 15)];
    Label "hsk_gap";
    Loop_decr_branch {target="hsk_gap";slot=[]};
    wr CSR_PUSH_RX_STATUS 0x10;
    go "cleanup";
    Label "data";
    wr CSR_EVENT_LATCH_CTRL 0x80;

  ] @ (if fs then [] else [
    (* LS control transfers also return the final CRC as a halfword.
       Switch to 16 bits at the boundary after the second payload word. *)
    wr CSR_COND_PIN_SEL 11;
    br PinLow "watch";
    Vliw [Op_wait_until RxFrameDone];
    Vliw [Op_rx_push];
    (* Check for a short response before switching the NEXT word to 16b. *)
    Vliw [sel 4];
    br CrcValid "candidate" ~slot:[Op_loop_load 180];
    Vliw [Op_wait_until RxFrameDone; Op_csr (CSR_RX_FRAME_LEN,16)];
    Vliw [Op_rx_push];
  ]) @ [
    Label "watch";
    wr CSR_RX_SHIFTER_CTRL 0x52;
    Vliw [Op_loop_load (if fs then 80 else 180)];
    Vliw [sel 4];
    (* Check for the USB residue while the final partial word is still
       shifting. Do not ACK a prefix whose CRC happens to match. *)
    Label "poll_crc";
    br CrcValid "candidate" ~slot:[arm_k];
    br CrcValid "candidate" ~slot:[arm_k];
    br CrcValid "candidate" ~slot:[arm_k];
    br CrcValid "candidate" ~slot:[arm_k];
    Loop_decr_branch {target="poll_crc";slot=[]};
    Label "reject";
    wr CSR_PUSH_RX_STATUS 0x13;
    Label "cleanup";
    Vliw [Op_csr (CSR_RX_SHIFTER_CTRL,0); Op_timer_stop Timer1];
    wr CSR_SYNC_CTRL 0;
    Vliw [Op_stuff_err_clr; Op_irq_assert];
    go idle;
    Label "candidate";
  ] @ (if fs then [] else [Vliw [Op_loop_load 5]; Label "tail_gap"; Loop_decr_branch {target="tail_gap"; slot=[arm_k]}]) @ [
    br PinHigh "resume" ~slot:[sel 10];
    br PinHigh "poll_crc" ~slot:[sel 4];

    br StuffErr "reject" ~slot:[Op_csr (CSR_RX_SHIFTER_CTRL,0); Op_timer_stop Timer1];
    wr CSR_SYNC_CTRL 0;
    Vliw [Op_wait_until PinHigh];
    Vliw [Op_crc_reset];
    wr CSR_TX_SHIFTER_CTRL 0x11;
    wr CSR_TX_FRAME_LEN 16;
    Vliw [Op_timer_start (Timer0, `Oneshot)];
    Vliw [Op_pace_wait Timer0];
    Vliw [Op_shift_load; Op_timer_start (Timer0, `Periodic); Op_line_mod_en; Op_stuff_en];
    Vliw [Op_pin_oe 6];
    Label "wait_ack_tx";
    br TxFrameBusy "wait_ack_tx";
    Vliw [Op_pace_wait Timer0];
    Vliw [Op_pace_wait Timer0; Op_pin_oe 6; Op_pin_out 2];
    Vliw [Op_pace_wait Timer0; Op_pin_out 6; Op_stuff_err_clr];
    wr CSR_PUSH_RX_STATUS 0x11;
    Vliw [Op_irq_assert];
    go idle;
    Label "resume";
    Goto_slot {target="poll_crc";slot=[sel 4]};
  ]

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
                  Goto_slot {target="init"; slot=[]};
                  (* A stuffing violation redirects to Word 2, even mid-wait. *)
                  Goto_slot {target="reject"; slot=[]};
                  Label "init";
                  Csr_write_stmt (Isa_csr.CSR_TRAP_VECTOR, 2);
                  Csr_write_stmt (Isa_csr.CSR_CH3_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH3, 0x07);
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_STUFFER_CONFIG, 0xB6);
                  Csr_write_stmt (Isa_csr.CSR_TX_SHIFTER_CTRL, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_TIMER_RESYNC, 0x15);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_PAT_LO, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0x0F);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B0, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B1, 0x80);
                  Csr_write_stmt (Isa_csr.CSR_CRC_EXPECT_B0, 0x0D);
                  Csr_write_stmt (Isa_csr.CSR_CRC_EXPECT_B1, 0x80);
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
                ] @ host_rx ~fs:false ~idle:"idle_arm_ka";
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
            Csr_init (Isa_csr.CSR_TIMER_RESYNC, 0x1D);
            Csr_init (Isa_csr.CSR_TIMER_SAMPLE_PT, 2);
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
                  Goto_slot {target="init"; slot=[]};
                  (* A stuffing violation redirects to Word 2, even mid-wait. *)
                  Goto_slot {target="reject"; slot=[]};
                  Label "init";
                  Csr_write_stmt (Isa_csr.CSR_TRAP_VECTOR, 2);
                  Csr_write_stmt (Isa_csr.CSR_CH3_OE_SRC, 0x02);
                  Csr_write_stmt (Isa_csr.CSR_IO_CROSSBAR_CH3, 0x07);
                  Csr_write_stmt (Isa_csr.CSR_LINE_MOD_CONFIG, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_STUFFER_CONFIG, 0xB6);
                  Csr_write_stmt (Isa_csr.CSR_DESER_IN_PIN, 0x04);
                  Csr_write_stmt (Isa_csr.CSR_TIMER_RESYNC, 0x1D);
                  Csr_write_stmt (Isa_csr.CSR_SYNC_PAT_LO, 0x01);
                  Csr_write_stmt (Isa_csr.CSR_CRC_CONFIG, 0x0F);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B0, 0x05);
                  Csr_write_stmt (Isa_csr.CSR_CRC_POLY_B1, 0x80);
                  Csr_write_stmt (Isa_csr.CSR_CRC_EXPECT_B0, 0x0D);
                  Csr_write_stmt (Isa_csr.CSR_CRC_EXPECT_B1, 0x80);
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
                  (* At four clocks per bit the extra jump and delay slot
                     lose the first SYNC sample on an early IN response.
                     Branch straight to RX and let OUT fall through. *)
                  Branch_if { cond = Cond_code Isa_csr.PinLow; target = "rx_enter"; slot = []; loc = "usb_fs_host:rx_enter" };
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
                ] @ host_rx ~fs:true ~idle:"idle_reset_rx";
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
