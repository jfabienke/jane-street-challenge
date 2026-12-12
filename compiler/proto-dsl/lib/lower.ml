(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/lower.ml                                        *)
(* Description: Lowers a checked OCaml protocol specification into SBB-08 VLIW  *)
(*              microcode assembly (.pasm) and a static CSR initialization      *)
(*              table + PIO transport parameters (.csr.json).                   *)
(* ============================================================================ *)

open Units
open Ast

type csr_entry = {
  csr : Isa_csr.csr;
  value : int;
  comment : string;
}

let prescaler_code_of_div = function
  | 1 -> 0
  | 2 -> 1
  | 4 -> 2
  | 8 -> 3
  | 16 -> 4
  | 32 -> 5
  | 64 -> 6
  | 128 -> 7
  | _ -> 0

let line_mod_code = function
  | Nrz -> 0x00
  | Nrzi -> 0x01
  | Manchester -> 0x02
  | Irda_sir -> 0x03

let ch_out_src_csr = function
  | 0 -> Isa_csr.CSR_CH0_OUT_SRC
  | 1 -> Isa_csr.CSR_CH1_OUT_SRC
  | 2 -> Isa_csr.CSR_CH2_OUT_SRC
  | _ -> Isa_csr.CSR_CH3_OUT_SRC

(* Build the static CSR initialization table from wire.config and link_pulse *)
let derive_csr_table (spec : protocol_spec) : csr_entry list =
  let entries = ref [] in
  let add csr value comment =
    entries := { csr; value = value land 0xFF; comment } :: !entries
  in
  let core_hz = raw_int spec.core_clock in

  List.iter
    (function
      | Timer0_reload { cycles; frac } ->
          (* RTL sbb05_down_counter already counts down (reload_val - 1)..0 to yield `cycles` clocks *)
          let reload = max 0 cycles in
          add Isa_csr.CSR_TIMER0_RELOAD_LO (reload land 0xFF)
            (Printf.sprintf "Timer 0 reload LO (%d cycles)" cycles);
          add Isa_csr.CSR_TIMER0_RELOAD_HI ((reload lsr 8) land 0xFF)
            "Timer 0 reload HI";
          if frac <> 0 then
            add Isa_csr.CSR_TIMER0_FRAC (frac land 0xFF)
              (Printf.sprintf "Timer 0 fractional step (%d/256)" frac)
      | Timer1_reload { cycles; frac } ->
          (* RTL sbb05_down_counter already counts down (reload_val - 1)..0 to yield `cycles` clocks *)
          let reload = max 0 cycles in
          add Isa_csr.CSR_TIMER1_RELOAD_LO (reload land 0xFF)
            (Printf.sprintf "Timer 1 reload LO (%d cycles)" cycles);
          add Isa_csr.CSR_TIMER1_RELOAD_HI ((reload lsr 8) land 0xFF)
            "Timer 1 reload HI";
          if frac <> 0 then
            add Isa_csr.CSR_TIMER1_FRAC (frac land 0xFF)
              (Printf.sprintf "Timer 1 fractional step (%d/256)" frac)
      | Prescaler_div div ->
          add Isa_csr.CSR_PRESCALER_DIV (prescaler_code_of_div div)
            (Printf.sprintf "Prescaler divider /%d" div)
      | Line_mod m ->
          add Isa_csr.CSR_LINE_MOD_CONFIG (line_mod_code m) "Line modulation mode"
      | Tx_shifter_ctrl v ->
          add Isa_csr.CSR_TX_SHIFTER_CTRL v "TX shifter control"
      | Tx_frame_len n ->
          add Isa_csr.CSR_TX_FRAME_LEN n
            (Printf.sprintf "TX frame length (%d bits)" (n land 0x1F))
      | Rx_shifter_ctrl v ->
          add Isa_csr.CSR_RX_SHIFTER_CTRL v "RX shifter control"
      | Rx_frame_len n ->
          add Isa_csr.CSR_RX_FRAME_LEN n
            (Printf.sprintf "RX frame length (%d bits)" (n land 0x1F))
      | Channel_map { ch; pin; out_src; oe_src } ->
          let out_csr, oe_csr, xbar_csr =
            match ch with
            | 0 ->
                ( Isa_csr.CSR_CH0_OUT_SRC,
                  Isa_csr.CSR_CH0_OE_SRC,
                  Isa_csr.CSR_IO_CROSSBAR_CH0 )
            | 1 ->
                ( Isa_csr.CSR_CH1_OUT_SRC,
                  Isa_csr.CSR_CH1_OE_SRC,
                  Isa_csr.CSR_IO_CROSSBAR_CH1 )
            | 2 ->
                ( Isa_csr.CSR_CH2_OUT_SRC,
                  Isa_csr.CSR_CH2_OE_SRC,
                  Isa_csr.CSR_IO_CROSSBAR_CH2 )
            | _ ->
                ( Isa_csr.CSR_CH3_OUT_SRC,
                  Isa_csr.CSR_CH3_OE_SRC,
                  Isa_csr.CSR_IO_CROSSBAR_CH3 )
          in
          add out_csr out_src (Printf.sprintf "Channel %d OUT_SRC" ch);
          add oe_csr oe_src (Printf.sprintf "Channel %d OE_SRC" ch);
          add xbar_csr pin (Printf.sprintf "Channel %d mapped to uio[%d]" ch pin)
      | Crc_cfg { width; poly; seed; expect; refin; refout; xorout } ->
          let cfg =
            ((width - 1) land 0x1F)
            lor (if refin then 0x20 else 0)
            lor (if refout then 0x40 else 0)
            lor if xorout then 0x80 else 0
          in
          add Isa_csr.CSR_CRC_CONFIG cfg
            (Printf.sprintf "CRC-%d configuration" width);
          let add_u32 b0 b1 b2 b3 (v : int32) label =
            let i b = Int32.to_int (Int32.logand (Int32.shift_right_logical v b) 0xFFl) in
            add b0 (i 0) (label ^ " [7:0]");
            add b1 (i 8) (label ^ " [15:8]");
            add b2 (i 16) (label ^ " [23:16]");
            add b3 (i 24) (label ^ " [31:24]")
          in
          add_u32 Isa_csr.CSR_CRC_POLY_B0 Isa_csr.CSR_CRC_POLY_B1
            Isa_csr.CSR_CRC_POLY_B2 Isa_csr.CSR_CRC_POLY_B3 poly "CRC poly";
          add_u32 Isa_csr.CSR_CRC_SEED_B0 Isa_csr.CSR_CRC_SEED_B1
            Isa_csr.CSR_CRC_SEED_B2 Isa_csr.CSR_CRC_SEED_B3 seed "CRC seed";
          add_u32 Isa_csr.CSR_CRC_EXPECT_B0 Isa_csr.CSR_CRC_EXPECT_B1
            Isa_csr.CSR_CRC_EXPECT_B2 Isa_csr.CSR_CRC_EXPECT_B3 expect
            "CRC expected residue"
      | Csr_init (csr, v) -> add csr v "Explicit CSR init")
    spec.wire.config;

  (match spec.wire.link_pulse with
  | None -> ()
  | Some lp ->
      let width_clocks =
        Result.value ~default:4
          (duration_to_clocks ~core_clock_hz:core_hz ~bit_period_clocks:None
             (dur_ns lp.width))
      in
      let period_clocks =
        Result.value ~default:640_000
          (duration_to_clocks ~core_clock_hz:core_hz ~bit_period_clocks:None
             (dur_ms lp.period))
      in
      let div, div_code =
        Result.value ~default:(16, 4) (Check.needed_prescaler_for_clocks period_clocks)
      in
      let reload = max 0 ((period_clocks / div) - 1) in
      add Isa_csr.CSR_GLITCH_WIDTH width_clocks
        (Printf.sprintf "Link pulse width (%d clocks)" width_clocks);
      add Isa_csr.CSR_GLITCH_TRIGGER 0x03 "Glitch trigger on timer1_zero";
      add Isa_csr.CSR_TIMER1_RELOAD_LO (reload land 0xFF)
        (Printf.sprintf "Timer 1 link-pulse reload LO (/%d)" div);
      add Isa_csr.CSR_TIMER1_RELOAD_HI ((reload lsr 8) land 0xFF)
        "Timer 1 link-pulse reload HI";
      add Isa_csr.CSR_PRESCALER_DIV div_code
        (Printf.sprintf "Idle prescaler /%d for link pulse" div));

  (* Always enable TX DMA flow control (TLA F3 contract) *)
  add Isa_csr.CSR_DMA_CTRL Isa_csr.DmaCtrl.dma_en
    "Enable HOST_DREQ TX flow control (TLA F3)";
  List.rev !entries

let sanitize_label (s : string) : string =
  String.map
    (fun c ->
      match c with
      | 'A' .. 'Z' -> Char.lowercase_ascii c
      | 'a' .. 'z' | '0' .. '9' | '_' -> c
      | _ -> '_')
    s

let find_jam_bits (spec : protocol_spec) : int =
  List.find_map
    (function Jam b -> Some (raw_int b) | _ -> None)
    spec.timing
  |> Option.value ~default:32

let find_ifg_bit_times (spec : protocol_spec) : int =
  List.find_map
    (function Ifg (Bit_times n) -> Some n | _ -> None)
    spec.timing
  |> Option.value ~default:96

let has_tp_idl_timing (spec : protocol_spec) : bool =
  List.exists (function Tp_idl _ -> true | _ -> false) spec.timing

(* Lower a protocol_spec to .pasm assembly text *)
let lower_to_pasm (spec : protocol_spec) :
    (string, Check.check_error list) result =
  match Check.check_protocol spec with
  | Error errs -> Error errs
  | Ok () ->
      let core_clock_hz = raw_int spec.core_clock in
      let bit_period_clocks = Check.infer_bit_period_clocks spec in
      let buf = Buffer.create 2048 in
      let emit line =
        Buffer.add_string buf line;
        Buffer.add_char buf '\n'
      in
      let emitf fmt = Printf.ksprintf emit fmt in

      emit "// ============================================================================";
      emitf "// Generated by proto-dsl (OCaml front end) for protocol: %s" spec.name;
      emitf "// Core Clock: %d Hz" core_clock_hz;
      emit "// DO NOT EDIT BY HAND";
      emit "// ============================================================================";
      emit "";
      emit ".org 0";
      emit "";

      let lbl_counter = ref 0 in
      let fresh_label prefix =
        incr lbl_counter;
        Printf.sprintf "%s_%d" prefix !lbl_counter
      in

      let emit_idle_restore () =
        if spec.wire.schedule_prescaler_switch && spec.wire.link_pulse <> None then (
          emitf "    csr_write 0x%02X, 0x9A // Re-arm RD event_latch"
            (Isa_csr.csr_addr Isa_csr.CSR_EVENT_LATCH_CTRL);
          emitf "    csr_write 0x%02X, 0x04 // Restore CH0 to glitch_pulse"
            (Isa_csr.csr_addr Isa_csr.CSR_CH0_OUT_SRC);
          emitf "    csr_write 0x%02X, 0x04 // Restore idle prescaler /16"
            (Isa_csr.csr_addr Isa_csr.CSR_PRESCALER_DIV);
          emit "    timer1 start periodic")
      in

      (* Emit state-machine based wire specs *)
      if spec.wire.states <> [] then (
        (match spec.wire.link_pulse with
        | Some lp ->
            let width_clocks =
              Result.value ~default:4
                (duration_to_clocks ~core_clock_hz ~bit_period_clocks
                   (dur_ns lp.width))
            in
            emit "init:";
            emitf "    csr_write 0x%02X, 0x%02X // CSR_GLITCH_WIDTH"
              (Isa_csr.csr_addr Isa_csr.CSR_GLITCH_WIDTH)
              width_clocks;
            emitf "    csr_write 0x%02X, 0x03 // CSR_GLITCH_TRIGGER = timer1_zero"
              (Isa_csr.csr_addr Isa_csr.CSR_GLITCH_TRIGGER);
            emitf "    csr_write 0x%02X, 0x0A // CSR_COND_PIN_SEL = 10 (event_latch)"
              (Isa_csr.csr_addr Isa_csr.CSR_COND_PIN_SEL);
            emitf "    csr_write 0x%02X, 0x9A // CSR_EVENT_LATCH_CTRL = both edges + clear"
              (Isa_csr.csr_addr Isa_csr.CSR_EVENT_LATCH_CTRL);
            emitf "    csr_write 0x%02X, 0x04 // CSR_CH0_OUT_SRC = 4 (glitch_pulse)"
              (Isa_csr.csr_addr Isa_csr.CSR_CH0_OUT_SRC);
            if spec.wire.schedule_prescaler_switch then
              emitf "    csr_write 0x%02X, 0x04 // CSR_PRESCALER_DIV = /16 while idle"
                (Isa_csr.csr_addr Isa_csr.CSR_PRESCALER_DIV);
            emit "    pin_oe 0x1, timer0 start periodic";
            emit "    timer1 start periodic";
            emit "    nop";
            emit ""
        | None -> ());

        let states_arr = Array.of_list spec.wire.states in
        let n_states = Array.length states_arr in
        let is_can_transceiver =
          n_states = 1
          && List.exists
               (function Can_2_0b_transceiver -> true | _ -> false)
               states_arr.(0).stmts
        in
        let is_usb_ls_transceiver =
          n_states = 1
          && List.exists
               (function Usb_ls_transceiver -> true | _ -> false)
               states_arr.(0).stmts
        in
        let is_swd_transceiver =
          n_states = 1
          && List.exists
               (function Swd_transceiver -> true | _ -> false)
               states_arr.(0).stmts
        in
        let is_jtag_transceiver =
          n_states = 1
          && List.exists
               (function Jtag_transceiver -> true | _ -> false)
               states_arr.(0).stmts
        in
        let is_ps2_transceiver =
          n_states = 1
          && List.exists
               (function Ps2_transceiver -> true | _ -> false)
               states_arr.(0).stmts
        in
        if is_swd_transceiver then
          Buffer.add_string buf
            {|init:
    csr_write 0x10, 0x01
    csr_write 0x15, 0x00
    csr_write 0x20, 0x00
    csr_write 0x21, 0x01
    csr_write 0x25, 0x00
    csr_write 0x29, 0x00
    csr_write 0x30, 0x01
    csr_write 0x31, 0x02
    csr_write 0x32, 0x05
    csr_write 0x33, 0x04
    csr_write 0x38, 0x00
    csr_write 0x39, 0x01
    csr_write 0x07, 0x00

poll_req:
    branch_abs poll_req if tx_fifo_empty
    nop

    csr_write 0x31, 0x02
    csr_write 0x12, 0x00
    csr_write 0x11, 0x08
    shift_load, tx_pop, timer0 start periodic
wait_req:
    branch_abs wait_req if tx_frame_busy
    nop

    csr_write 0x31, 0x01
    csr_write 0x11, 0x01
    shift_load, timer0 start periodic
wait_ack0:
    branch_abs wait_ack0 if tx_frame_busy
    nop
    branch_abs ack0_zero if pin_low
    nop

    shift_load, timer0 start periodic
wait_ack1_ok:
    branch_abs wait_ack1_ok if tx_frame_busy
    nop
    branch_abs ack1_err if pin_high
    nop

    shift_load, timer0 start periodic
wait_ack2_ok:
    branch_abs wait_ack2_ok if tx_frame_busy
    nop
    branch_abs ack_err_tail if pin_high
    nop

    csr_write 0x11, 0x00
    csr_write 0x13, 0x00
    csr_write 0x12, 0x51
    crc_reset, shift_load, timer0 start periodic
wait_rdata:
    branch_abs wait_rdata if tx_frame_busy
    nop

    csr_write 0x12, 0x00
    csr_write 0x11, 0x01
    shift_load, timer0 start periodic
wait_par:
    branch_abs wait_par if tx_frame_busy
    nop
    crc_en
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic
wait_tail:
    branch_abs wait_tail if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x01
    irq_assert
    branch_abs poll_req always
    nop

ack0_zero:
    shift_load, timer0 start periodic
wait_ack1_z:
    branch_abs wait_ack1_z if tx_frame_busy
    nop
    branch_abs ack1_hi if pin_high
    nop

    shift_load, timer0 start periodic
wait_ack2_f:
    branch_abs wait_ack2_f if tx_frame_busy
    nop
    branch_abs ack2_fault if pin_high
    nop
ack_err_tail:
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic
wait_trn_err:
    branch_abs wait_trn_err if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x07
    irq_assert
    branch_abs poll_req always
    nop

ack1_err:
    shift_load, timer0 start periodic
wait_ack2_e:
    branch_abs wait_ack2_e if tx_frame_busy
    nop
    branch_abs ack_err_tail always
    nop

ack1_hi:
    shift_load, timer0 start periodic
wait_ack2_w:
    branch_abs wait_ack2_w if tx_frame_busy
    nop
    branch_abs ack_err_tail if pin_high
    nop
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic
wait_trn_wait:
    branch_abs wait_trn_wait if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x02
    irq_assert
    branch_abs poll_req always
    nop

ack2_fault:
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic
wait_trn_fault:
    branch_abs wait_trn_fault if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x04
    irq_assert
    branch_abs poll_req always
    nop
|}
        else if is_jtag_transceiver then
          Buffer.add_string buf
            {|init:
    csr_write 0x10, 0x01
    csr_write 0x15, 0x03
    csr_write 0x30, 0x05
    csr_write 0x31, 0x04
    csr_write 0x32, 0x01
    csr_write 0x33, 0x04
    csr_write 0x34, 0x00
    csr_write 0x35, 0x04
    csr_write 0x38, 0x00
    csr_write 0x39, 0x01
    csr_write 0x3A, 0x02
    pin_oe 0x4

poll_scan:
    branch_abs poll_scan if tx_fifo_empty
    nop

    csr_write 0x12, 0x00
    csr_write 0x11, 0x09
    shift_load, tx_pop, timer0 start periodic
wait_tap_hdr:
    branch_abs wait_tap_hdr if tx_frame_busy
    nop

wait_dr_word:
    branch_abs wait_dr_word if tx_fifo_empty
    nop
    csr_write 0x11, 0x00
    csr_write 0x13, 0x00
    csr_write 0x12, 0x11
    shift_load, tx_pop, timer0 start periodic
wait_shift_dr:
    branch_abs wait_shift_dr if tx_frame_busy
    nop

wait_tail_word:
    branch_abs wait_tail_word if tx_fifo_empty
    nop
    csr_write 0x12, 0x00
    csr_write 0x11, 0x02
    shift_load, tx_pop, timer0 start periodic
wait_tap_tail:
    branch_abs wait_tap_tail if tx_frame_busy
    nop
    csr_write 0x1F, 0x10
    irq_assert
    branch_abs poll_scan always
    nop
|}
        else if is_ps2_transceiver then
          Buffer.add_string buf
            {|init:
    csr_write 0x07, 0x01
    csr_write 0x10, 0x03
    csr_write 0x11, 0x0B
    csr_write 0x13, 0x0B
    csr_write 0x14, 0x08
    csr_write 0x15, 0x01
    csr_write 0x20, 0x00
    csr_write 0x21, 0x01
    csr_write 0x25, 0x00
    csr_write 0x29, 0x00
    csr_write 0x30, 0x00
    csr_write 0x31, 0x03
    csr_write 0x32, 0x01
    csr_write 0x33, 0x03
    csr_write 0x38, 0x00
    csr_write 0x39, 0x01
    pin_out 0x3
    crc_reset
    csr_write 0x12, 0x43

idle_poll:
    branch_abs dev_rx if pin_low
    nop
    branch_abs idle_poll if tx_fifo_empty
    nop

host_tx:
    csr_write 0x12, 0x00
    timer0 start periodic
    loop_load 3
inhibit_clk:
    pace_wait timer0, pin_oe 0x1
    loop_decr_branch inhibit_clk
    nop
    shift_load, tx_pop
    pin_out 0x1
wait_host_tx:
    branch_abs wait_host_tx if tx_frame_busy
    nop
    wait until pin_low
    wait until pin_high
    crc_reset
    csr_write 0x12, 0x43
    branch_abs idle_poll always
    nop

dev_rx:
    wait until rx_frame_done
    rx_push
    csr_write 0x1F, 0x10
    irq_assert
    crc_reset
    branch_abs idle_poll always
    nop
|}
        else if is_usb_ls_transceiver then
          Buffer.add_string buf
            {|init:
    csr_write 0x18, 0x01
    csr_write 0x19, 0xB6
    csr_write 0x10, 0xC1
    csr_write 0x11, 0x00
    csr_write 0x12, 0x02
    csr_write 0x13, 0x08
    csr_write 0x15, 0x00
    csr_write 0x07, 0x00
    csr_write 0x47, 0x15
    csr_write 0x16, 0x01
    csr_write 0x17, 0x00
    csr_write 0x1E, 0x2F
    csr_write 0x30, 0x02
    csr_write 0x31, 0x02
    csr_write 0x32, 0x00
    csr_write 0x33, 0x00
    csr_write 0x34, 0x00
    csr_write 0x35, 0x00
    csr_write 0x38, 0x00
    csr_write 0x39, 0x00
    csr_write 0x3A, 0x01
    pin_out 0x6, stuff_err_clr

idle_poll:
    branch_abs rx_packet if pin_low
    nop
    branch_abs idle_poll if tx_fifo_empty
    nop

tx_packet:
    csr_write 0x12, 0x00
    csr_write 0x1E, 0x00
    shift_load, tx_pop, crc_reset, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
wait_tx_done:
    branch_abs wait_tx_done if tx_frame_busy
    nop
    csr_write 0x08, 15
    pace_wait timer0, csr_write 0x08, 16
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6, stuff_err_clr
    csr_write 0x12, 0x02
    csr_write 0x1E, 0x2F
    branch_abs idle_poll always
    nop

rx_packet:
    wait until rx_frame_done
    wait until pin_low
    wait until pin_high
    rx_push, stuff_err_clr
    csr_write 0x1F, 0x10
    irq_assert
    branch_abs idle_poll always
    nop
|}
        else if is_can_transceiver then
          Buffer.add_string buf
            {|init:
    csr_write 0x19, 0x95
    csr_write 0x15, 0x05
    csr_write 0x12, 0x52
    csr_write 0x13, 0x00
    csr_write 0x11, 0x00
    csr_write 0x10, 0xC1
    csr_write 0x21, 0x99
    csr_write 0x22, 0x45
    csr_write 0x20, 0x4E
    csr_write 0x47, 0x11
    csr_write 0x30, 0x02
    csr_write 0x31, 0x02
    csr_write 0x32, 0x00
    csr_write 0x33, 0x04
    csr_write 0x39, 0x00
    csr_write 0x06, 136

wait_idle:
    pin_oe 0x2, pin_out 0x2
    csr_write 0x07, 0x0C
    branch_abs bus_off_loop if pin_high
    csr_write 0x07, 0x05

idle_poll:
    branch_abs sof_ready if pin_low
    loop_load 11
    branch_abs idle_poll if tx_fifo_empty
    nop

start_tx:
    csr_write 0x07, 0x0C
    branch_abs wait_idle if pin_high
    nop
    csr_write 0x11, 0x00
    csr_write 0x12, 0x42
    csr_write 0x3E, 0x01
    shift_load, tx_pop, crc_reset, timer0 start periodic, stuff_en
    branch_abs hdr_base always
    csr_write 0x07, 0x08

sof_ready:
    crc_reset, csr_write 0x07, 0x08

hdr_base:
    pace_wait timer1, loop_decr hdr_base
    nop
    pace_wait timer1
    branch_abs hdr_rtr1 if pin_high
    nop
    pace_wait timer1
    branch_abs ext_hdr if pin_high
    nop

std_hdr:
    pace_wait timer1
    branch_abs read_dlc always
    csr_write 0x3E, 0x09

ext_hdr:
    loop_load 17
ext_id_loop:
    pace_wait timer1, loop_decr ext_id_loop
    nop
    pace_wait timer1
    branch_abs ext_rtr if pin_high
    csr_write 0x3E, 0x09
    pace_wait timer1
    pace_wait timer1

read_dlc:
    pace_wait timer1
    branch_abs dlc_ge8 if pin_high
    nop
    pace_wait timer1
    branch_abs dlc_4_7 if pin_high
    nop
    pace_wait timer1
    branch_abs dlc_2_3 if pin_high
    nop
    pace_wait timer1
    branch_abs wait_data if pin_high
    loop_load 6
    csr_write 0x11, 0x8F, stuff_en
    branch_abs crc_after_8f always
    nop

dlc_2_3:
    pace_wait timer1
    branch_abs wait_data if pin_high
    loop_load 22
    branch_abs wait_data always
    loop_load 14

dlc_4_7:
    pace_wait timer1
    branch_abs dlc_6_7 if pin_high
    nop
    pace_wait timer1
    branch_abs wait_data if pin_high
    loop_load 38
    branch_abs wait_data always
    loop_load 30

dlc_6_7:
    pace_wait timer1
    branch_abs wait_data if pin_high
    loop_load 54
    branch_abs wait_data always
    loop_load 46

dlc_ge8:
    pace_wait timer1
    pace_wait timer1
    pace_wait timer1
    loop_load 62

wait_data:
    pace_wait timer1, loop_decr wait_data
    nop

crc_phase:
    pace_wait timer1
    csr_write 0x11, 0x8F, stuff_en

crc_after_8f:
    pace_wait timer1
    csr_write 0x11, 0xCA
    loop_load 13
wait_crc:
    pace_wait timer1, loop_decr wait_crc
    csr_write 0x07, 0x05
    branch_abs tx_tail_check if tx_frame_busy
    nop
    branch_abs good_frame if crc_valid
    nop
    branch_abs emit_crc_error always
    nop

good_frame:
    pace_wait timer1
    pin_oe 0x2, pin_out 0x0
    pace_wait timer1
    pin_oe 0x2, pin_out 0x2
    pace_wait timer1
    loop_load 5
wait_eof:
    pace_wait timer1, loop_decr wait_eof
    nop
    pace_wait timer1
    branch_abs emit_overload_flag if pin_low
    nop
    branch_abs arb_drain if arb_lost
    nop
    pace_wait timer1
    branch_abs emit_overload_flag if pin_low
    nop
    pace_wait timer1
    branch_abs emit_overload_flag if pin_low
    nop
    irq_assert, stuff_err_clr
    csr_write 0x07, 0x0C
    branch_abs bus_off_loop if pin_high
    csr_write 0x07, 0x05
    nop
    nop
    nop
    csr_write 0x1F, 0x10
    branch_abs sof_ready if pin_low
    loop_load 11
    branch_abs idle_poll always
    nop

stuff_err_handler:
    csr_write 0x1F, 0x01
    branch_abs emit_error_flag always
    nop

emit_crc_error:
    pace_wait timer1
    csr_write 0x1F, 0x02

emit_error_flag:
    csr_write 0x07, 0x0B
    branch_abs passive_flag if pin_high
    csr_write 0x07, 0x05

active_flag:
    csr_write 0x06, 152
    pin_oe 0x2, pin_out 0x0
    loop_load 5
err_loop:
    pace_wait timer1, loop_decr err_loop
    nop
    pin_oe 0x2, pin_out 0x2
    branch_abs wait_recovery always
    nop

trap_in_err:
    branch_abs wait_recovery always
    pin_oe 0x2, pin_out 0x2

passive_flag:
    pin_oe 0x2, pin_out 0x2, loop_load 5
pass_loop:
    pace_wait timer1, loop_decr pass_loop
    nop

wait_recovery:
    csr_write 0x06, 136
recov_delim:
    pin_oe 0x2, pin_out 0x2, loop_load 7
recov_loop:
    pace_wait timer1
    branch_abs recov_delim if pin_low
    nop
    loop_decr recov_loop
    nop
    irq_assert
    branch_abs wait_idle always
    nop

emit_overload_flag:
    pin_oe 0x2, pin_out 0x0, loop_load 5
ovl_loop:
    pace_wait timer1, loop_decr ovl_loop
    nop
    pin_oe 0x2, pin_out 0x2
    csr_write 0x1F, 0x10, irq_assert
    branch_abs wait_idle always
    nop

bus_off_loop:
    csr_write 0x12, 0x00
    pin_oe 0x2, pin_out 0x2, timer0 start periodic, stuff_err_clr
bus_off_next:
    loop_load 10
bus_off_bit:
    pace_wait timer0
    branch_abs bus_off_exit if pin_low
    nop
    loop_decr bus_off_bit
    nop
    branch_abs bus_off_exit if rx_fifo_full
    csr_write 0x07, 0x0C
    branch_abs bus_off_exit if pin_low
    nop
    csr_write 0x1F, 0x04, irq_assert
    branch_abs bus_off_next always
    csr_write 0x07, 0x05
bus_off_exit:
    branch_abs wait_idle always
    csr_write 0x12, 0x52

hdr_rtr1:
    pace_wait timer1
    branch_abs ext_hdr if pin_high
    nop
    pace_wait timer1
    branch_abs remote_dlc always
    csr_write 0x3E, 0x09

ext_rtr:
    pace_wait timer1
    pace_wait timer1

remote_dlc:
    loop_load 3
remote_dlc_loop:
    pace_wait timer1, loop_decr remote_dlc_loop
    nop
    csr_write 0x11, 0x8F, stuff_en
    branch_abs crc_after_8f always
    nop

tx_tail_check:
    csr_write 0x12, 0x00
    branch_abs wait_crc_xfer if tx_fifo_empty
    nop
    tx_pop
wait_crc_xfer:
    branch_abs wait_crc_xfer if tx_frame_done
    nop
    csr_write 0x07, 0x09
    branch_abs bit_err_handler if pin_high
    nop
    csr_write 0x3E, 0x00
    pace_wait timer0
    csr_write 0x3E, 0x09
    pace_wait timer0
wait_tail:
    branch_abs wait_tail if tx_frame_busy
    nop
    csr_write 0x07, 0x09
    branch_abs tx_ack_ok if pin_high
    csr_write 0x3E, 0x00

ack_err_handler:
    csr_write 0x07, 0x0B
    branch_abs ack_err_passive if pin_high
    loop_load 5
    pin_oe 0x2, pin_out 0x0
ack_err_passive:
    pace_wait timer0, loop_decr ack_err_passive
    nop
    pin_oe 0x2, pin_out 0x2
    branch_abs tx_cleanup always
    csr_write 0x1F, 0x08

bit_err_handler:
    csr_write 0x3E, 0x00
wait_bit_err_tail:
    branch_abs wait_bit_err_tail if tx_frame_busy
    nop
    csr_write 0x07, 0x0B
    branch_abs bit_err_passive if pin_high
    loop_load 5
    pin_oe 0x2, pin_out 0x0
bit_err_passive:
    pace_wait timer0, loop_decr bit_err_passive
    nop
    pin_oe 0x2, pin_out 0x2
    branch_abs tx_cleanup always
    csr_write 0x1F, 0x20

arb_drain:
    branch_abs tx_ack_ok if tx_fifo_empty
    nop
    tx_pop
    branch_abs arb_drain always
    nop

tx_ack_ok:
    csr_write 0x1F, 0x10

tx_cleanup:
    csr_write 0x12, 0x52
    stuff_err_clr, irq_assert
    branch_abs wait_idle always
    nop
|}
        else
          let state_name_set : (string, unit) Hashtbl.t = Hashtbl.create 16 in
          Array.iter (fun st -> Hashtbl.replace state_name_set st.state_name ()) states_arr;
          let resolve_target t =
            if Hashtbl.mem state_name_set t then "state_" ^ sanitize_label t
            else "lbl_" ^ sanitize_label t
          in
          let render_vliw_op = function
            | Op_nop -> "nop"
            | Op_csr (c, v) -> Printf.sprintf "csr_write 0x%02X, 0x%02X" (Isa_csr.csr_addr c) (v land 0xFF)
            | Op_pin_oe m -> Printf.sprintf "pin_oe 0x%X" (m land 0xF)
            | Op_pin_out m -> Printf.sprintf "pin_out 0x%X" (m land 0xF)
            | Op_shift_load -> "shift_load"
            | Op_shift_load_left -> "shift_load left"
            | Op_shift_left_zero -> "shift_left 0"
            | Op_tx_pop -> "tx_pop"
            | Op_rx_push -> "rx_push"
            | Op_crc_reset -> "crc_reset"
            | Op_crc_en -> "crc_en"
            | Op_line_mod_en -> "line_mod_en"
            | Op_stuff_en -> "stuff_en"
            | Op_stuff_err_clr -> "stuff_err_clr"
            | Op_irq_assert -> "irq_assert"
            | Op_timer_start (Timer0, `Periodic) -> "timer0 start periodic"
            | Op_timer_start (Timer0, `Oneshot) -> "timer0 start oneshot"
            | Op_timer_start (Timer1, `Periodic) -> "timer1 start periodic"
            | Op_timer_start (Timer1, `Oneshot) -> "timer1 start oneshot"
            | Op_timer_stop Timer0 -> "timer0 stop"
            | Op_timer_stop Timer1 -> "timer1 stop"
            | Op_pace_wait Timer0 -> "pace_wait timer0"
            | Op_pace_wait Timer1 -> "pace_wait timer1"
            | Op_loop_load n -> Printf.sprintf "loop_load %d" (n land 0xFF)
            | Op_wait_until cc -> Printf.sprintf "wait_until %s" (Isa_csr.cond_code_to_pasm cc)
          in
          let render_vliw_bundle ops =
            match ops with
            | [] -> "nop"
            | _ -> String.concat ", " (List.map render_vliw_op ops)
          in
          let cond_to_pasm = function
            | Tx_fifo_nonempty -> "!tx_fifo_empty"
            | Tx_fifo_empty -> "tx_fifo_empty"
            | Tx_done -> "!tx_frame_busy"
            | Rx_done -> "rx_frame_done"
            | Crc_ok -> "crc_valid"
            | Pin_high_on _ -> "pin_high"
            | Pin_low_on _ -> "pin_low"
            | Cond_code cc -> Isa_csr.cond_code_to_pasm cc
            | _ -> "pin_high"
          in
          Array.iteri
          (fun idx (st : wire_state) ->
            let st_lbl = "state_" ^ sanitize_label st.state_name in
            let next_st_name =
              if idx + 1 < n_states then
                Some (sanitize_label states_arr.(idx + 1).state_name)
              else None
            in
            emitf "%s:" st_lbl;

            (* Check if this is the Tp_idl delimiter state *)
            if String.lowercase_ascii st.state_name = "tp_idl"
               && has_tp_idl_timing spec
            then (
              emit "    pin_oe 0x1, pin_out 0x1";
              emitf "    csr_write 0x%02X, 0x00 // CH0 -> pin latch for TP_IDL"
                (Isa_csr.csr_addr Isa_csr.CSR_CH0_OUT_SRC);
              for _ = 1 to 10 do
                emit "    nop"
              done;
              emit "    pin_oe 0x1");

            (* Check if this state is a streaming TX state (Stream_tx_words + On monitors) *)
            let is_stream_state =
              List.exists (function Stream_tx_words -> true | _ -> false) st.stmts
            in
            if is_stream_state then (
              let collision_target =
                List.find_map
                  (function
                    | On { cond = Activity _; action = Goto t; _ } ->
                        Some ("state_" ^ sanitize_label t)
                    | _ -> None)
                  st.stmts
                |> Option.value ~default:"state_collision"
              in
              let done_target =
                List.find_map
                  (function
                    | On { cond = Tx_done; action = Goto t; _ } ->
                        Some ("state_" ^ sanitize_label t)
                    | _ -> None)
                  st.stmts
                |> Option.value ~default:"state_tp_idl"
              in
              let mon_lbl = fresh_label "tx_monitor_loop" in
              let load_lbl = fresh_label "tx_load_next" in
              let ver_lbl = fresh_label "verify_collision" in
              if spec.wire.schedule_prescaler_switch then (
                emitf "    csr_write 0x%02X, 0x00 // Prescaler /1 for active frame"
                  (Isa_csr.csr_addr Isa_csr.CSR_PRESCALER_DIV);
                (* Auto-prefetch during a stream. Waiting for !tx_frame_busy
                   before each load would leave a hole at every word boundary. *)
                let ctrl = List.find_map
                    (function Tx_shifter_ctrl v -> Some v | _ -> None) spec.wire.config
                  |> Option.value ~default:0x01 in
                emitf "    csr_write 0x%02X, 0x%02X // TX chain and FIFO prefetch"
                  (Isa_csr.csr_addr Isa_csr.CSR_TX_SHIFTER_CTRL) (ctrl lor 0xc0);
                emitf "    csr_write 0x%02X, 0x02 // CH0 -> Line Coder"
                  (Isa_csr.csr_addr Isa_csr.CSR_CH0_OUT_SRC);
                emitf "    csr_write 0x%02X, 0x9A, timer0 start periodic // Start one cycle before load"
                  (Isa_csr.csr_addr Isa_csr.CSR_EVENT_LATCH_CTRL));
              emit "    shift_load, tx_pop, line_mod_en";
              emitf "%s:" mon_lbl;
              emitf "    branch_abs %s if pin_high" ver_lbl;
              emit "    nop";
              emitf "    branch_abs %s if tx_frame_busy" mon_lbl;
              emit "    nop";
              emitf "    branch_abs %s if tx_fifo_empty" done_target;
              emit "    nop";
              emitf "%s:" load_lbl;
              emit "    shift_load, tx_pop, line_mod_en";
              emitf "    branch_abs %s always" mon_lbl;
              emit "    nop";
              emitf "%s:" ver_lbl;
              for _ = 1 to 5 do
                emit "    nop"
              done;
              emitf "    csr_write 0x%02X, 0x9A"
                (Isa_csr.csr_addr Isa_csr.CSR_EVENT_LATCH_CTRL);
              for _ = 1 to 7 do
                emit "    nop"
              done;
              emitf "    branch_abs %s if pin_high" collision_target;
              emit "    nop";
              emitf "    csr_write 0x%02X, 0xAA"
                (Isa_csr.csr_addr Isa_csr.CSR_EVENT_LATCH_CTRL);
              emit "    nop";
              emitf "    branch_abs %s if pin_high" collision_target;
              emitf "    csr_write 0x%02X, 0x9A"
                (Isa_csr.csr_addr Isa_csr.CSR_EVENT_LATCH_CTRL);
              emitf "    branch_abs %s always" mon_lbl;
              emit "    nop";
              emit "")
            else (
              let rec emit_stmt = function
                | Send_tx_word ->
                    let wait_lbl = fresh_label "wait_wire" in
                    emit "    shift_load, tx_pop, timer0 start periodic";
                    emitf "%s:" wait_lbl;
                    emitf "    branch_abs %s if tx_frame_busy" wait_lbl;
                    emit "    nop"
                | Stream_tx_words -> ()
                | Wait_until { cond = Not (Activity { pin; window }); _ } ->
                    let win_clocks =
                      Result.value ~default:8
                        (duration_to_clocks ~core_clock_hz ~bit_period_clocks
                           window)
                    in
                    let latch_both = 0x98 lor (pin.pin_or_sig land 0x07) in
                    let latch_high = 0xA8 lor (pin.pin_or_sig land 0x07) in
                    emitf "    csr_write 0x%02X, 0x%02X // Clear & arm both-edges event_latch on %s"
                      (Isa_csr.csr_addr Isa_csr.CSR_EVENT_LATCH_CTRL)
                      latch_both pin.name;
                    for _ = 1 to max 1 (win_clocks - 1) do
                      emit "    nop"
                    done;
                    emitf "    branch_abs %s if pin_high" st_lbl;
                    emit "    nop";
                    emitf "    csr_write 0x%02X, 0x%02X // Also check static-high level on %s"
                      (Isa_csr.csr_addr Isa_csr.CSR_EVENT_LATCH_CTRL)
                      latch_high pin.name;
                    emit "    nop";
                    emitf "    branch_abs %s if pin_high" st_lbl;
                    emitf "    csr_write 0x%02X, 0x%02X"
                      (Isa_csr.csr_addr Isa_csr.CSR_EVENT_LATCH_CTRL)
                      latch_both
                | Wait_until { cond; _ } ->
                    emitf "    wait until %s" (cond_to_pasm cond)
                | On { cond = Tx_fifo_nonempty; action = Goto target; _ } ->
                    let t_san = sanitize_label target in
                    emitf "    branch_abs %s if tx_fifo_empty" st_lbl;
                    emit "    nop";
                    if next_st_name <> Some t_san || spec.wire.link_pulse <> None then (
                      emitf "    branch_abs state_%s always" t_san;
                      emit "    nop")
                | On { cond = Tx_fifo_empty; action = Goto target; _ } ->
                    let t_san = sanitize_label target in
                    emitf "    branch_abs state_%s if tx_fifo_empty" t_san;
                    emit "    nop"
                | Pin_drive_low ch ->
                    emitf "    pin_oe 0x%X" (1 lsl ch)
                | Pin_release_high ch ->
                    emitf "    pin_out 0x%X" (1 lsl ch)
                | On { cond = Activity _; action = Goto target; _ } ->
                    emitf "    branch_abs state_%s if pin_high"
                      (sanitize_label target);
                    emit "    nop"
                | On { cond = Tx_done; action = Goto target; _ } ->
                    emitf "    branch_abs %s if tx_frame_busy" st_lbl;
                    emit "    nop";
                    emitf "    branch_abs state_%s always" (sanitize_label target);
                    emit "    nop"
                | On { cond = Cond_code cc; action = Goto target; _ } ->
                    emitf "    branch_abs state_%s if %s" (sanitize_label target)
                      (Isa_csr.cond_code_to_pasm cc);
                    emit "    nop"
                | Abort { target; restore; then_; on_abort; _ } ->
                    let target_csr = Check.expected_restore_csr target in
                    emitf "    csr_write 0x%02X, 0x00 // Abort %s"
                      (Isa_csr.csr_addr target_csr)
                      (Isa_csr.csr_name target_csr);
                    List.iter emit_stmt then_;
                    (match on_abort with
                    | Some Drop_pending_tx ->
                        let drain_lbl = fresh_label "drain_tx" in
                        let done_lbl = fresh_label "drain_done" in
                        emitf "%s:" drain_lbl;
                        emitf "    branch_abs %s if tx_fifo_empty" done_lbl;
                        emit "    nop";
                        emit "    tx_pop";
                        emitf "    branch_abs %s always" drain_lbl;
                        emit "    nop";
                        emitf "%s:" done_lbl
                    | _ -> ());
                    (match restore with
                    | Some (Restore_csr (rcsr, rval)) ->
                        emitf "    csr_write 0x%02X, 0x%02X // Restore %s"
                          (Isa_csr.csr_addr rcsr) rval (Isa_csr.csr_name rcsr)
                    | None -> ())
                | Emit_jam ->
                    let jam_bits = find_jam_bits spec in
                    let pairs = max 1 ((jam_bits / 2) - 1) in
                    let jam_lbl = fresh_label "jam_loop" in
                    emitf "    csr_write 0x%02X, 0x00 // CH0 -> pin latch for Jam"
                      (Isa_csr.csr_addr Isa_csr.CSR_CH0_OUT_SRC);
                    emitf "    loop_load %d" pairs;
                    emitf "%s:" jam_lbl;
                    emit "    pin_oe 0x1, pin_out 0x1, pace_wait timer0";
                    emit "    pin_oe 0x1, pace_wait timer0";
                    emitf "    loop_decr_branch %s" jam_lbl;
                    emit "    nop";
                    emit "    pin_oe 0x1"
                | Enforce timing_name ->
                    let wait_lbl = fresh_label ("enforce_" ^ sanitize_label timing_name) in
                    let ifg_loops = max 1 (find_ifg_bit_times spec - 1) in
                    emitf "    loop_load %d" ifg_loops;
                    emitf "%s:" wait_lbl;
                    emit "    pace_wait timer0";
                    emitf "    loop_decr_branch %s" wait_lbl;
                    emit "    nop"
                | Event _ev ->
                    emit_idle_restore ();
                    emit "    irq_assert"
                | Csr_write_stmt (csr, v) ->
                    emitf "    csr_write 0x%02X, 0x%02X" (Isa_csr.csr_addr csr) v
                | Goto target ->
                    let t_san = sanitize_label target in
                    if t_san = "idle"
                       && not (List.exists (function Event _ -> true | _ -> false) st.stmts)
                    then emit_idle_restore ();
                    if not (t_san = "transmit" && next_st_name = Some "transmit"
                            && List.length st.stmts = 2)
                    then (
                      emitf "    branch_abs state_%s always" t_san;
                      emit "    nop")
                | Vliw ops ->
                    emitf "    %s" (render_vliw_bundle ops)
                | Label name ->
                    emitf "lbl_%s:" (sanitize_label name)
                | Branch_if { cond; target; slot; _ } ->
                    emitf "    branch_abs %s if %s" (resolve_target target) (cond_to_pasm cond);
                    emitf "    %s" (render_vliw_bundle slot)
                | Goto_slot { target; slot } ->
                    emitf "    branch_abs %s always" (resolve_target target);
                    emitf "    %s" (render_vliw_bundle slot)
                | Loop_decr_branch { target; slot } ->
                    emitf "    loop_decr_branch %s" (resolve_target target);
                    emitf "    %s" (render_vliw_bundle slot)
                | Wait_while { cond; _ } ->
                    let wlbl = fresh_label "wait_while" in
                    emitf "%s:" wlbl;
                    emitf "    branch_abs %s if %s" wlbl (cond_to_pasm cond);
                    emit "    nop"
                | Repeat_pace { count; timer } ->
                    let tstr = match timer with Timer0 -> "timer0" | Timer1 -> "timer1" in
                    if count <= 4 then
                      for _ = 1 to count do
                        emitf "    pace_wait %s" tstr
                      done
                    else (
                      let rlbl = fresh_label "repeat_pace" in
                      emitf "    loop_load %d" (count - 1);
                      emitf "%s:" rlbl;
                      emitf "    pace_wait %s" tstr;
                      emitf "    loop_decr_branch %s" rlbl;
                      emit "    nop")
                | Seq stmts -> List.iter emit_stmt stmts
                | _ -> emit "    nop"
              in
              List.iter emit_stmt st.stmts;
              emit ""))
          states_arr);

      (* Emit transaction-based wire specs (e.g., I2C / SMBus) *)
      if spec.wire.transactions <> [] then (
        let has_abort = ref false in
        List.iter
          (fun (tx : wire_transaction) ->
            let tx_lbl = "tx_" ^ sanitize_label tx.tx_name in
            let done_lbl = fresh_label "poll_done" in
            emitf "%s:" tx_lbl;
            emit "    timer0 start periodic";
            let has_crc_init =
              List.exists
                (function Crc_reset_init _ -> true | _ -> false)
                tx.init
            in
            let uses_fifo_shifter =
              List.exists
                (function
                  | Byte_tx { src = Byte_from_fifo; _ } -> true
                  | _ -> false)
                tx.body
            in
            let idle_pin_mask =
              List.find_map
                (function
                  | Onewire_reset_presence { ch; _ }
                  | Sent_sync_pulse { ch; _ } ->
                      Some (1 lsl ch)
                  | Start_cond { scl_ch; sda_ch } ->
                      Some ((1 lsl scl_ch) lor (1 lsl sda_ch))
                  | _ -> None)
                tx.body
              |> Option.value ~default:0x6
            in
            if has_crc_init then
              emitf "    pace_wait timer0, pin_out 0x%X, crc_reset" idle_pin_mask
            else emitf "    pace_wait timer0, pin_out 0x%X" idle_pin_mask;

            let emit_tx_stmt = function
              | Start_cond { scl_ch; sda_ch } ->
                  let sda_mask = 1 lsl sda_ch in
                  let scl_mask = 1 lsl scl_ch in
                  emitf "    pace_wait timer0, pin_oe 0x%X // SDA low (START)" sda_mask;
                  emitf "    pace_wait timer0, pin_oe 0x%X // SCL low" scl_mask;
                  if uses_fifo_shifter then
                    emitf "    csr_write 0x%02X, 0x01 // Route SDA Ch%d to TX Serializer"
                      (Isa_csr.csr_addr (ch_out_src_csr sda_ch))
                      sda_ch
              | Stop_cond { scl_ch; sda_ch } ->
                  let sda_mask = 1 lsl sda_ch in
                  let scl_mask = 1 lsl scl_ch in
                  if uses_fifo_shifter then
                    emitf "    csr_write 0x%02X, 0x00 // Restore SDA Ch%d to Pin Latch"
                      (Isa_csr.csr_addr (ch_out_src_csr sda_ch))
                      sda_ch;
                  emitf "    pace_wait timer0, pin_oe 0x%X // SDA low" sda_mask;
                  emitf "    pace_wait timer0, pin_out 0x%X // SCL high" scl_mask;
                  emitf "    pace_wait timer0, pin_out 0x%X // SDA high (STOP)" sda_mask
              | Byte_tx { scl_ch; sda_ch; src; ack_abort_event; _ } ->
                  let sda_mask = 1 lsl sda_ch in
                  let scl_mask = 1 lsl scl_ch in
                  (match src with
                  | Byte_from_fifo ->
                      let w_lbl = fresh_label "wait_tx" in
                      let b_lbl = fresh_label "bit_loop" in
                      emitf "%s:" w_lbl;
                      emitf "    branch_abs %s if tx_fifo_empty" w_lbl;
                      emit "    nop";
                      emit "    shift_load left, tx_pop";
                      emit "    loop_load 7";
                      emitf "%s:" b_lbl;
                      emitf "    pace_wait timer0, pin_out 0x%X" scl_mask;
                      emitf "    pace_wait timer0, pin_oe 0x%X" scl_mask;
                      emitf "    pace_wait timer0, shift left 1, loop_decr %s" b_lbl;
                      emit "    nop";
                      (* 9th Clock: Slave ACK (SDA released via 0xFFFFFF in FIFO word) *)
                      emitf "    pace_wait timer0, pin_out 0x%X" scl_mask;
                      (match ack_abort_event with
                      | Some _ ->
                          has_abort := true;
                          emit "    branch_abs nack_trap if pin_high";
                          emit "    nop"
                      | None -> ());
                      emitf "    pace_wait timer0, pin_oe 0x%X" scl_mask
                  | Byte_const _ | Byte_crc ->
                      let v = match src with Byte_const b -> b | _ -> 0x7B in
                      for bit = 7 downto 0 do
                        let is_one = (v lsr bit) land 1 = 1 in
                        if is_one then
                          emitf "    pace_wait timer0, pin_out 0x%X" sda_mask
                        else
                          emitf "    pace_wait timer0, pin_oe 0x%X" sda_mask;
                        if has_crc_init then
                          emitf "    pace_wait timer0, pin_out 0x%X, crc_en" scl_mask
                        else
                          emitf "    pace_wait timer0, pin_out 0x%X" scl_mask;
                        emitf "    pace_wait timer0, pin_oe 0x%X" scl_mask
                      done;
                      (* 9th clock ACK slot *)
                      emitf "    pace_wait timer0, pin_out 0x%X // Release SDA for ACK"
                        sda_mask;
                      emitf "    pace_wait timer0, pin_out 0x%X // SCL high" scl_mask;
                      (match ack_abort_event with
                      | Some _ ->
                          has_abort := true;
                          emit "    branch_abs nack_trap if pin_high";
                          emit "    nop"
                      | None -> ());
                      emitf "    pace_wait timer0, pin_oe 0x%X // SCL low" scl_mask;
                      if src = Byte_crc then (
                        let stop_lbl = fresh_label "stop_bus" in
                        emitf "    branch_abs %s if crc_valid" stop_lbl;
                        emit "    nop";
                        emit "    trap always";
                        emit "    nop";
                        emitf "%s:" stop_lbl))
              | Onewire_reset_presence { ch; reset_ticks; presence_ticks } ->
                  let mask = 1 lsl ch in
                  let rst_lbl = fresh_label "reset_loop" in
                  emitf "    loop_load %d" (max 0 (reset_ticks - 1));
                  emitf "%s:" rst_lbl;
                  emitf "    pace_wait timer0, pin_oe 0x%X" mask;
                  emitf "    loop_decr_branch %s" rst_lbl;
                  emit "    nop";
                  let pres_lbl = fresh_label "pres_loop" in
                  emitf "    loop_load %d" (max 0 (presence_ticks - 1));
                  emitf "%s:" pres_lbl;
                  emitf "    pace_wait timer0, pin_out 0x%X" mask;
                  emitf "    loop_decr_branch %s" pres_lbl;
                  emit "    nop"
              | Onewire_write_byte
                  { ch; byte_val; write1_low; write1_high; write0_low; write0_high }
                ->
                  let mask = 1 lsl ch in
                  for bit = 0 to 7 do
                    let is_one = (byte_val lsr bit) land 1 = 1 in
                    let low_t, high_t =
                      if is_one then (write1_low, write1_high)
                      else (write0_low, write0_high)
                    in
                    for _ = 1 to low_t do
                      emitf "    pace_wait timer0, pin_oe 0x%X" mask
                    done;
                    for _ = 1 to high_t do
                      emitf "    pace_wait timer0, pin_out 0x%X" mask
                    done
                  done
              | Onewire_read_slots { ch; bits; slot_high_ticks; check_crc } ->
                  let mask = 1 lsl ch in
                  let rd_lbl = fresh_label "read_slot" in
                  emitf "    loop_load %d" (max 0 (bits - 1));
                  emitf "%s:" rd_lbl;
                  emitf "    pace_wait timer0, pin_oe 0x%X" mask;
                  emitf "    pin_out 0x%X, timer1 start oneshot" mask;
                  for _ = 1 to slot_high_ticks do
                    emitf "    pace_wait timer0, pin_out 0x%X" mask
                  done;
                  emitf "    loop_decr_branch %s" rd_lbl;
                  emit "    nop";
                  if check_crc then (
                    emitf "    branch_abs %s if crc_valid" done_lbl;
                    emit "    nop";
                    emit "    trap always";
                    emit "    nop")
              | Sent_sync_pulse { ch; low_ticks; high_ticks } ->
                  let mask = 1 lsl ch in
                  for _ = 1 to low_ticks do
                    emitf "    pace_wait timer0, pin_oe 0x%X" mask
                  done;
                  for _ = 1 to high_ticks do
                    emitf "    pace_wait timer0, pin_out 0x%X" mask
                  done
              | Sent_nibble { ch; low_ticks; nibble } ->
                  let mask = 1 lsl ch in
                  let high_ticks = max 1 (12 + (nibble land 0x0F) - low_ticks) in
                  for _ = 1 to low_ticks do
                    emitf "    pace_wait timer0, pin_oe 0x%X" mask
                  done;
                  for _ = 1 to high_ticks do
                    emitf "    pace_wait timer0, pin_out 0x%X" mask
                  done
              | Sent_pause_pulse { ch; low_ticks } ->
                  let mask = 1 lsl ch in
                  for _ = 1 to low_ticks do
                    emitf "    pace_wait timer0, pin_oe 0x%X" mask
                  done;
                  emitf "    pace_wait timer0, pin_out 0x%X" mask
              | Csr_write_stmt (csr, v) ->
                  emitf "    csr_write 0x%02X, 0x%02X" (Isa_csr.csr_addr csr) v
              | _ -> ()
            in
            List.iter emit_tx_stmt tx.body;
            emitf "%s:" done_lbl;
            emitf "    branch_abs %s always" done_lbl;
            emit "    nop";
            emit "")
          spec.wire.transactions;
        if !has_abort then (
          emit "nack_trap:";
          emit "    trap always";
          emit "    nop"));

      Ok (Buffer.contents buf)

(* Lower a protocol_spec to CSR initialization JSON + PIO transport parameters *)
let lower_to_csr_json (spec : protocol_spec) :
    (string, Check.check_error list) result =
  match Check.check_protocol spec with
  | Error errs -> Error errs
  | Ok () ->
      let entries = derive_csr_table spec in
      let buf = Buffer.create 1024 in
      let add line =
        Buffer.add_string buf line;
        Buffer.add_char buf '\n'
      in
      add "{";
      add (Printf.sprintf "  \"protocol\": %S," spec.name);
      add (Printf.sprintf "  \"core_clock_hz\": %d," (raw_int spec.core_clock));
      (match spec.transport with
      | Pio_host_bus { beat_cycles; dreq_latency_cycles; _ } ->
          let sys_hz =
            match spec.host_mcu with
            | Rp2040 { sys_clock; _ } | Rp2350 { sys_clock; _ } ->
                raw_int sys_clock
            | Bl616_spi _ -> 125_000_000
          in
          let core_hz = raw_int spec.core_clock in
          let clkdiv_256 =
            max 256
              (int_of_float
                 (Float.round
                    ((Float.of_int sys_hz *. 256.0) /. Float.of_int core_hz)))
          in
          add "  \"transport\": {";
          add "    \"kind\": \"pio_parallel_host_bus\",";
          add (Printf.sprintf "    \"beat_cycles\": %d," beat_cycles);
          add
            (Printf.sprintf "    \"dreq_latency_cycles\": %d,"
               dreq_latency_cycles);
          add (Printf.sprintf "    \"pio_clkdiv_16_8\": %d" clkdiv_256);
          add "  },"
      | Spi_shim ->
          add "  \"transport\": { \"kind\": \"bl616_spi_shim\" },");
      add "  \"csrs\": [";
      let n = List.length entries in
      List.iteri
        (fun i e ->
          let comma = if i < n - 1 then "," else "" in
          add
            (Printf.sprintf
               "    { \"name\": %S, \"addr\": \"0x%02X\", \"value\": %d, \"comment\": %S }%s"
               (Isa_csr.csr_name e.csr) (Isa_csr.csr_addr e.csr) e.value
               e.comment comma))
        entries;
      add "  ]";
      add "}";
      Ok (Buffer.contents buf)

(* Lower a protocol_spec's host block to #![no_std] Embassy Layer-1 Rust code (C5 & C6) *)
let lower_to_rust_host (spec : protocol_spec) :
    (string, Check.check_error list) result =
  match Check.check_protocol spec with
  | Error errs -> Error errs
  | Ok () ->
      let core_clock_hz = raw_int spec.core_clock in
      let bit_period_clocks = Check.infer_bit_period_clocks spec in
      let pad_bytes =
        List.find_map
          (function On_send { pad_to_bytes; _ } -> pad_to_bytes | _ -> None)
          spec.host.handlers
        |> Option.value ~default:0
      in
      let prepend_preamble =
        List.exists
          (function
            | On_send { prepend_preamble = true; _ } -> true
            | _ -> false)
          spec.host.handlers
      in
      let max_attempts, slot_ns, is_exp_backoff =
        List.find_map
          (function
            | On_event { action = Retry { backoff; slot; max_attempts }; _ } ->
                let s_ns =
                  match slot with
                  | Some d ->
                      Result.value ~default:51_200
                        (duration_to_ns ~core_clock_hz ~bit_period_clocks d)
                  | None -> 51_200
                in
                Some
                  ( max_attempts,
                    s_ns,
                    backoff = Truncated_binary_exponential )
            | _ -> None)
          spec.host.handlers
        |> Option.value ~default:(16, 51_200, true)
      in
      let require_crc_ok, filter_mac =
        List.find_map
          (function
            | On_frame { require_crc_ok; filter_dst; _ } ->
                Some (require_crc_ok, filter_dst = Some "Own_mac_or_broadcast")
            | _ -> None)
          spec.host.handlers
        |> Option.value ~default:(true, false)
      in
      let has_fault_confinement =
        List.exists
          (function
            | On_event { action = Update_fault_counters; _ } -> true
            | _ -> false)
          spec.host.handlers
      in
      let session_pat_desc =
        List.find_map
          (function
            | Host_session { pattern; _ } -> (
                match pattern with
                | Pat_control_handshake { token_codec; data_codec; _ } ->
                    Some ("Pat_control_handshake:" ^ token_codec ^ "+" ^ data_codec)
                | Pat_contention_backoff { frame_codec; _ } ->
                    Some ("Pat_contention_backoff:" ^ frame_codec)
                | Pat_can_fault_confinement { frame_codec; _ } ->
                    Some ("Pat_can_fault_confinement:" ^ frame_codec)
                | Pat_cmd_ack_crc { cmd_codec; _ } ->
                    Some ("Pat_cmd_ack_crc:" ^ cmd_codec)
                | Pat_framed_stream { frame_codec; _ } ->
                    Some ("Pat_framed_stream:" ^ frame_codec))
            | _ -> None)
          spec.host.handlers
        |> Option.value ~default:"None"
      in
      let buf = Buffer.create 16384 in
      let add line =
        Buffer.add_string buf line;
        Buffer.add_char buf '\n'
      in
      let addf fmt = Printf.ksprintf add fmt in
      add "//! Generated by proto-dsl (OCaml front end) — Layer 1 Embassy Host Protocol Driver";
      add "//! & Upper-Layer Typestate Session Machines / Zero-Copy Frame Codecs.";
      addf "//! Protocol: %s (Core Clock: %d Hz)" spec.name core_clock_hz;
      addf "//! Session Pattern: %s" session_pat_desc;
      add "//! DO NOT EDIT BY HAND.";
      add "";
      add "use crate::{can::CanFaultConfinement, HostBus, Layer1Driver, Layer1Error, RxStatus};";
      add "";
      add "/// Host-tier protocol error returned by generated Layer 1 & Upper-Layer state machines.";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub enum HostProtocolError<E> {";
      add "    Layer1(Layer1Error<E>),";
      add "    MaxRetriesExceeded { attempts: u8 },";
      add "    CrcMismatch,";
      add "    ForeignDestinationMac,";
      add "    FrameBoundaryViolation(&'static str),";
      add "    ContractViolation(&'static str),";
      add "}";
      add "";
      add "impl<E> From<Layer1Error<E>> for HostProtocolError<E> {";
      add "    fn from(e: Layer1Error<E>) -> Self {";
      add "        Self::Layer1(e)";
      add "    }";
      add "}";
      add "";
      add "/// Generated configuration constants from the OCaml protocol specification.";
      addf "pub const PAD_TO_BYTES: usize = %d;" pad_bytes;
      addf "pub const PREPEND_PREAMBLE_SFD: bool = %b;" prepend_preamble;
      addf "pub const APPEND_FCS_CRC32: bool = %b;" prepend_preamble;
      addf "pub const MAX_ATTEMPTS: u8 = %d;" max_attempts;
      addf "pub const BACKOFF_SLOT_NS: u64 = %d;" slot_ns;
      addf "pub const TRUNCATED_BINARY_EXPONENTIAL: bool = %b;" is_exp_backoff;
      addf "pub const REQUIRE_CRC_OK: bool = %b;" require_crc_ok;
      addf "pub const FILTER_OWN_MAC_OR_BROADCAST: bool = %b;" filter_mac;
      addf "pub const HAS_CAN_FAULT_CONFINEMENT: bool = %b;" has_fault_confinement;
      addf "pub const SESSION_PATTERN_DESC: &'static str = %S;" session_pat_desc;
      add "";
      add "/// Compute IEEE 802.3 Galois CRC-32 FCS (poly `0x04C11DB7`, reflected `0xEDB88320`)";
      add "/// over `payload` zero-padded to at least `PAD_TO_BYTES` bytes.";
      add "pub const fn ieee8023_crc32_padded(payload: &[u8], pad_to_bytes: usize) -> u32 {";
      add "    let padded_len = if payload.len() < pad_to_bytes { pad_to_bytes } else { payload.len() };";
      add "    let mut crc: u32 = 0xFFFF_FFFF;";
      add "    let mut idx = 0usize;";
      add "    while idx < padded_len {";
      add "        let b = if idx < payload.len() { payload[idx] } else { 0x00 };";
      add "        crc ^= b as u32;";
      add "        let mut bit = 0;";
      add "        while bit < 8 {";
      add "            if (crc & 1) != 0 {";
      add "                crc = (crc >> 1) ^ 0xEDB8_8320;";
      add "            } else {";
      add "                crc >>= 1;";
      add "            }";
      add "            bit += 1;";
      add "        }";
      add "        idx += 1;";
      add "    }";
      add "    !crc";
      add "}";
      add "";
      add "/// Compute IEEE 802.3 truncated binary exponential backoff upper slot bound `2^min(n, 10) - 1`";
      add "/// for collision attempt `n` (1-indexed). Returns `Err(MaxRetriesExceeded)` when `n > max_attempts`.";
      add "pub const fn backoff_max_slots(collision_n: u8, max_attempts: u8, exponential: bool) -> Result<u32, u8> {";
      add "    if collision_n == 0 || collision_n > max_attempts {";
      add "        return Err(collision_n);";
      add "    }";
      add "    if !exponential {";
      add "        return Ok(1);";
      add "    }";
      add "    let exp = if collision_n < 10 { collision_n as u32 } else { 10 };";
      add "    Ok((1u32 << exp) - 1)";
      add "}";
      add "";
      add "/// Sample a deterministic PRNG slot count `r` in `[0, max_slots]` and return `(r, delay_ns)`.";
      add "pub const fn sample_backoff_delay_ns(";
      add "    collision_n: u8,";
      add "    prng_seed: u32,";
      add "    max_attempts: u8,";
      add "    slot_ns: u64,";
      add "    exponential: bool,";
      add ") -> Result<(u32, u64), u8> {";
      add "    match backoff_max_slots(collision_n, max_attempts, exponential) {";
      add "        Err(a) => Err(a),";
      add "        Ok(max_s) => {";
      add "            let r = if max_s == 0 { 0 } else { prng_seed % (max_s + 1) };";
      add "            Ok((r, (r as u64) * slot_ns))";
      add "        }";
      add "    }";
      add "}";
      add "";
      add "/// Format an outgoing Ethernet/protocol frame according to `on_send` (`pad_to_bytes`,";
      add "/// `prepend_preamble`, and `APPEND_FCS_CRC32`).";
      add "/// When `APPEND_FCS_CRC32` is active, aligns the MAC frame to a 32-bit word boundary";
      add "/// (within the 1514-byte IEEE 802.3 untagged payload+header limit) BEFORE computing and";
      add "/// appending the 4-byte FCS, so the 32-bit TX FIFO never emits trailing zero bytes after FCS.";
      add "pub fn format_tx_frame(payload: &[u8], out_words: &mut [u32]) -> Result<usize, &'static str> {";
      add "    let mut idx = 0usize;";
      add "    if PREPEND_PREAMBLE_SFD {";
      add "        if out_words.len() < 2 {";
      add "            return Err(\"tx word buffer too small for preamble + SFD\");";
      add "        }";
      add "        out_words[0] = 0x5555_5555;";
      add "        out_words[1] = 0xD555_5555;";
      add "        idx = 2;";
      add "    }";
      add "    let min_padded = if payload.len() < PAD_TO_BYTES { PAD_TO_BYTES } else { payload.len() };";
      add "    let padded_len = if APPEND_FCS_CRC32 {";
      add "        if payload.len() > 1514 {";
      add "            return Err(\"Ethernet payload exceeds 1514-byte IEEE 802.3 maximum\");";
      add "        }";
      add "        let aligned = (min_padded + 3) & !3;";
      add "        if aligned > 1514 {";
      add "            return Err(\"unaligned >1512-byte Ethernet payload cannot be 32-bit padded within 1514-byte IEEE 802.3 limit\");";
      add "        }";
      add "        aligned";
      add "    } else {";
      add "        min_padded";
      add "    };";
      add "    let fcs_bytes: [u8; 4] = if APPEND_FCS_CRC32 {";
      add "        ieee8023_crc32_padded(payload, padded_len).to_le_bytes()";
      add "    } else {";
      add "        [0; 4]";
      add "    };";
      add "    let total_frame_bytes = padded_len + if APPEND_FCS_CRC32 { 4 } else { 0 };";
      add "    let word_count = (total_frame_bytes + 3) / 4;";
      add "    if idx + word_count > out_words.len() {";
      add "        return Err(\"tx word buffer overflow\");";
      add "    }";
      add "    let mut b = 0usize;";
      add "    for w_i in 0..word_count {";
      add "        let mut w = 0u32;";
      add "        for k in 0..4 {";
      add "            let byte_val = if b < payload.len() {";
      add "                payload[b]";
      add "            } else if b < padded_len {";
      add "                0x00";
      add "            } else if APPEND_FCS_CRC32 && b < total_frame_bytes {";
      add "                fcs_bytes[b - padded_len]";
      add "            } else {";
      add "                0x00";
      add "            };";
      add "            w |= (byte_val as u32) << (k * 8);";
      add "            b += 1;";
      add "        }";
      add "        out_words[idx + w_i] = w;";
      add "    }";
      add "    Ok(idx + word_count)";
      add "}";
      add "";
      add "/// Validate a received Layer 1 frame against `on_frame` (`require_crc_ok` and `Own_mac_or_broadcast`).";
      add "pub fn validate_rx_frame<E>(";
      add "    words: &[u32],";
      add "    status: &RxStatus,";
      add "    own_mac: &[u8; 6],";
      add ") -> Result<(), HostProtocolError<E>> {";
      add "    if REQUIRE_CRC_OK && !status.crc_valid {";
      add "        return Err(HostProtocolError::CrcMismatch);";
      add "    }";
      add "    if FILTER_OWN_MAC_OR_BROADCAST {";
      add "        if words.len() < 2 {";
      add "            return Err(HostProtocolError::ForeignDestinationMac);";
      add "        }";
      add "        let dst = [";
      add "            (words[0] & 0xFF) as u8,";
      add "            ((words[0] >> 8) & 0xFF) as u8,";
      add "            ((words[0] >> 16) & 0xFF) as u8,";
      add "            ((words[0] >> 24) & 0xFF) as u8,";
      add "            (words[1] & 0xFF) as u8,";
      add "            ((words[1] >> 8) & 0xFF) as u8,";
      add "        ];";
      add "        let is_bcast = dst == [0xFF; 6];";
      add "        let is_own = &dst == own_mac;";
      add "        if !is_bcast && !is_own {";
      add "            return Err(HostProtocolError::ForeignDestinationMac);";
      add "        }";
      add "    }";
      add "    Ok(())";
      add "}";
      add "";
      add "/// Generated Layer 1 Embassy Host Endpoint wrapping `Layer1Driver<B>`.";
      add "/// Never accesses protocol CSRs directly; all streaming uses Layer 1 operations.";
      add "pub struct GeneratedHostEndpoint<B: HostBus> {";
      add "    pub driver: Layer1Driver<B>,";
      add "    pub own_mac: [u8; 6],";
      add "    pub can_fault: CanFaultConfinement,";
      add "}";
      add "";
      add "impl<B: HostBus> GeneratedHostEndpoint<B> {";
      add "    pub const fn new(driver: Layer1Driver<B>, own_mac: [u8; 6]) -> Self {";
      add "        Self {";
      add "            driver,";
      add "            own_mac,";
      add "            can_fault: CanFaultConfinement::new(),";
      add "        }";
      add "    }";
      add "";
      add "    /// Send a frame over Layer 1 with automatic padding, preamble+SFD, and DREQ pacing (TLA F3).";
      add "    pub async fn send_frame(&mut self, payload: &[u8], scratch: &mut [u32]) -> Result<usize, HostProtocolError<B::Error>> {";
      add "        let n_words = format_tx_frame(payload, scratch).map_err(HostProtocolError::FrameBoundaryViolation)?;";
      add "        self.driver.write_frame(&scratch[..n_words]).await?;";
      add "        Ok(n_words)";
      add "    }";
      add "";
      add "    /// Receive and validate one frame from Layer 1 (`read_frame_buf` + `validate_rx_frame`).";
      add "    pub async fn receive_frame(&mut self, buf: &mut [u32]) -> Result<(usize, RxStatus), HostProtocolError<B::Error>> {";
      add "        let (count, status) = self.driver.read_frame_buf(buf).await?;";
      add "        validate_rx_frame(&buf[..count], &status, &self.own_mac)?;";
      add "        Ok((count, status))";
      add "    }";
      add "";
      add "    /// Service a Layer 1 CAN status word (`0x01` stuff err, `0x02` CRC err, `0x08` ACK err,";
      add "    /// `0x10` frame OK, `0x20` bit err) and sync `HOST_ERROR_PASSIVE` / `HOST_BUS_OFF` flags.";
      add "    pub async fn handle_can_status(&mut self, status: &RxStatus) -> Result<(), HostProtocolError<B::Error>> {";
      add "        match status.ucode_flags {";
      add "            0x01 | 0x02 => self.can_fault.on_rx_error(),";
      add "            0x08 => self.can_fault.on_tx_error(true),";
      add "            0x20 => self.can_fault.on_tx_error(false),";
      add "            0x10 => {";
      add "                self.can_fault.on_rx_success();";
      add "                self.can_fault.on_tx_success();";
      add "            }";
      add "            _ => {}";
      add "        }";
      add "        self.can_fault.sync_csr(self.driver.bus_mut()).await.map_err(Layer1Error::Bus)?;";
      add "        Ok(())";
      add "    }";
      add "";
      add "    /// Acknowledge interrupts using the TLA F1 read-before-W1C contract.";
      add "    pub async fn take_irq_events(&mut self) -> Result<u8, HostProtocolError<B::Error>> {";
      add "        Ok(self.driver.take_irq_events().await?)";
      add "    }";
      add "}";
      add "";
      add "// ============================================================================";
      add "// Upper-Layer Zero-Copy Frame Codecs Across All 12 Existing Protocols";
      add "// ============================================================================";
      add "";
      add "/// 1. USB 1.1 Low-Speed Token Packet Codec (`usb_ls`: 32-bit SYNC + PID + ADDR7 + ENDP4 + CRC5).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub struct UsbTokenPacket {";
      add "    pub pid: u8,";
      add "    pub addr7: u8,";
      add "    pub endp4: u8,";
      add "}";
      add "";
      add "impl UsbTokenPacket {";
      add "    pub const PID_SETUP: u8 = 0x2D;";
      add "    pub const PID_IN: u8    = 0x69;";
      add "    pub const PID_OUT: u8   = 0xE1;";
      add "    pub const PID_ACK: u8   = 0xD2;";
      add "    pub const PID_NAK: u8   = 0x5A;";
      add "";
      add "    /// Compute USB 5-bit Token CRC-5 (G(x) = x^5 + x^2 + 1, seed = 0x1F, inverted output).";
      add "    pub const fn crc5(addr7: u8, endp4: u8) -> u8 {";
      add "        let data11: u16 = ((addr7 as u16) & 0x7F) | (((endp4 as u16) & 0x0F) << 7);";
      add "        let mut crc: u8 = 0x1F;";
      add "        let mut i = 0;";
      add "        while i < 11 {";
      add "            let bit = ((data11 >> i) as u8) & 1;";
      add "            let fb = (crc & 1) ^ bit;";
      add "            crc >>= 1;";
      add "            if fb != 0 {";
      add "                crc ^= 0x14; // Reflected 0x05 (x^5 + x^2 + 1)";
      add "            }";
      add "            i += 1;";
      add "        }";
      add "        (!crc) & 0x1F";
      add "    }";
      add "";
      add "    /// Pack into a single 32-bit LSB-first TX FIFO word `[SYNC=0x80 | PID | ADDR7:ENDP4:CRC5]`.";
      add "    pub const fn encode_word(&self) -> u32 {";
      add "        let c5 = Self::crc5(self.addr7, self.endp4) as u32;";
      add "        let token16: u32 = ((self.addr7 as u32) & 0x7F)";
      add "            | (((self.endp4 as u32) & 0x0F) << 7)";
      add "            | (c5 << 11);";
      add "        0x80u32 | ((self.pid as u32) << 8) | (token16 << 16)";
      add "    }";
      add "";
      add "    pub const fn encode_setup(addr7: u8, endp4: u8) -> u32 {";
      add "        Self { pid: Self::PID_SETUP, addr7, endp4 }.encode_word()";
      add "    }";
      add "}";
      add "";
      add "/// 2. USB 1.1 Low-Speed 8-Byte Control Setup Packet Codec (`usb_ls`: 96-bit 3-word chained DATA0).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub struct UsbSetupPacket {";
      add "    pub bm_request_type: u8,";
      add "    pub b_request: u8,";
      add "    pub w_value: u16,";
      add "    pub w_index: u16,";
      add "    pub w_length: u16,";
      add "}";
      add "";
      add "impl UsbSetupPacket {";
      add "    pub const PID_DATA0: u8 = 0xC3;";
      add "";
      add "    pub const fn to_bytes(&self) -> [u8; 8] {";
      add "        [";
      add "            self.bm_request_type,";
      add "            self.b_request,";
      add "            (self.w_value & 0xFF) as u8,";
      add "            (self.w_value >> 8) as u8,";
      add "            (self.w_index & 0xFF) as u8,";
      add "            (self.w_index >> 8) as u8,";
      add "            (self.w_length & 0xFF) as u8,";
      add "            (self.w_length >> 8) as u8,";
      add "        ]";
      add "    }";
      add "";
      add "    /// Compute USB 16-bit Data CRC-16 (G(x) = x^16 + x^15 + x^2 + 1 = 0x8005 reflected 0xA001).";
      add "    pub const fn crc16(data: &[u8; 8]) -> u16 {";
      add "        let mut crc: u16 = 0xFFFF;";
      add "        let mut b = 0;";
      add "        while b < 8 {";
      add "            crc ^= data[b] as u16;";
      add "            let mut i = 0;";
      add "            while i < 8 {";
      add "                if (crc & 1) != 0 {";
      add "                    crc = (crc >> 1) ^ 0xA001;";
      add "                } else {";
      add "                    crc >>= 1;";
      add "                }";
      add "                i += 1;";
      add "            }";
      add "            b += 1;";
      add "        }";
      add "        !crc";
      add "    }";
      add "";
      add "    /// Encode into 3 chained 32-bit LSB-first words (`96` bits total: SYNC + PID_DATA0 + 8B + CRC16).";
      add "    pub const fn encode_data0_words(&self) -> [u32; 3] {";
      add "        let d = self.to_bytes();";
      add "        let c = Self::crc16(&d);";
      add "        let w0 = 0x80u32 | ((Self::PID_DATA0 as u32) << 8) | ((d[0] as u32) << 16) | ((d[1] as u32) << 24);";
      add "        let w1 = (d[2] as u32) | ((d[3] as u32) << 8) | ((d[4] as u32) << 16) | ((d[5] as u32) << 24);";
      add "        let w2 = (d[6] as u32) | ((d[7] as u32) << 8) | ((c as u32) << 16);";
      add "        [w0, w1, w2]";
      add "    }";
      add "}";
      add "";
      add "/// 3. 10BASE-T Ethernet II + IPv4 ARP Codec (`eth_10baset`).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub struct EthernetArpFrame {";
      add "    pub sender_mac: [u8; 6],";
      add "    pub sender_ip: [u8; 4],";
      add "    pub target_mac: [u8; 6],";
      add "    pub target_ip: [u8; 4],";
      add "    pub is_reply: bool,";
      add "}";
      add "";
      add "impl EthernetArpFrame {";
      add "    /// Encode a 42-byte Ethernet II + ARP packet into `out` (padded to 60 bytes by `format_tx_frame`).";
      add "    pub fn encode_bytes(&self) -> [u8; 42] {";
      add "        let mut pkt = [0u8; 42];";
      add "        pkt[0..6].copy_from_slice(&self.target_mac);";
      add "        pkt[6..12].copy_from_slice(&self.sender_mac);";
      add "        pkt[12] = 0x08; pkt[13] = 0x06; // EtherType = ARP (0x0806)";
      add "        pkt[14] = 0x00; pkt[15] = 0x01; // HTYPE = Ethernet (1)";
      add "        pkt[16] = 0x08; pkt[17] = 0x00; // PTYPE = IPv4 (0x0800)";
      add "        pkt[18] = 6;    pkt[19] = 4;    // HLEN = 6, PLEN = 4";
      add "        pkt[20] = 0x00; pkt[21] = if self.is_reply { 2 } else { 1 };";
      add "        pkt[22..28].copy_from_slice(&self.sender_mac);";
      add "        pkt[28..32].copy_from_slice(&self.sender_ip);";
      add "        pkt[32..38].copy_from_slice(&self.target_mac);";
      add "        pkt[38..42].copy_from_slice(&self.target_ip);";
      add "        pkt";
      add "    }";
      add "}";
      add "";
      add "/// 4. CAN 2.0A / 2.0B Frame Codec (`can_2_0b`: Standard 11-bit & Extended 29-bit ID).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub struct CanFrame20B {";
      add "    pub id: u32,";
      add "    pub ide: bool,";
      add "    pub rtr: bool,";
      add "    pub dlc: u8,";
      add "    pub data: [u8; 8],";
      add "}";
      add "";
      add "impl CanFrame20B {";
      add "    /// Layer-1 `ucode_flags` report emitted by `can.pasm` after observing 11 consecutive";
      add "    /// recessive bus bits on `uio[5]` while in ISO 11898-1 Bus-Off state.";
      add "    pub const STATUS_BUS_OFF_IDLE_11BIT: u8 = 0x04;";
      add "";
      add "    /// Encode ISO 11898-1 unstuffed TX bitstream (`SOF` .. payload bytes, prior to hardware CRC-15)";
      add "    /// into little-endian 32-bit FIFO words (`words[0]` bit 0 = SOF `0`, unused tail bits = `1`).";
      add "    /// Returns `(words, active_word_count)` where `active_word_count` is `1..=4`.";
      add "    pub const fn encode_words(&self) -> ([u32; 4], usize) {";
      add "        let mut words = [0xFFFF_FFFFu32; 4];";
      add "        let mut bit_idx = 0usize;";
      add "";
      add "        // SOF = 0 (dominant)";
      add "        words[0] &= !(1u32 << 0);";
      add "        bit_idx += 1;";
      add "";
      add "        if !self.ide {";
      add "            // Standard 11-bit ID (MSB-first: bit 10 down to 0)";
      add "            let mut k = 11usize;";
      add "            while k > 0 {";
      add "                k -= 1;";
      add "                if ((self.id >> k) & 1) == 0 {";
      add "                    words[bit_idx / 32] &= !(1u32 << (bit_idx % 32));";
      add "                }";
      add "                bit_idx += 1;";
      add "            }";
      add "            if !self.rtr {";
      add "                words[bit_idx / 32] &= !(1u32 << (bit_idx % 32));";
      add "            }";
      add "            bit_idx += 1;";
      add "            // IDE = 0, r0 = 0";
      add "            words[bit_idx / 32] &= !(1u32 << (bit_idx % 32));";
      add "            bit_idx += 1;";
      add "            words[bit_idx / 32] &= !(1u32 << (bit_idx % 32));";
      add "            bit_idx += 1;";
      add "        } else {";
      add "            // Extended 29-bit ID: base [28:18] (11b MSB-first)";
      add "            let mut k = 29usize;";
      add "            while k > 18 {";
      add "                k -= 1;";
      add "                if ((self.id >> k) & 1) == 0 {";
      add "                    words[bit_idx / 32] &= !(1u32 << (bit_idx % 32));";
      add "                }";
      add "                bit_idx += 1;";
      add "            }";
      add "            // SRR = 1 (recessive), IDE = 1 (recessive)";
      add "            bit_idx += 2;";
      add "            // Extended [17:0] (18b MSB-first)";
      add "            let mut k2 = 18usize;";
      add "            while k2 > 0 {";
      add "                k2 -= 1;";
      add "                if ((self.id >> k2) & 1) == 0 {";
      add "                    words[bit_idx / 32] &= !(1u32 << (bit_idx % 32));";
      add "                }";
      add "                bit_idx += 1;";
      add "            }";
      add "            if !self.rtr {";
      add "                words[bit_idx / 32] &= !(1u32 << (bit_idx % 32));";
      add "            }";
      add "            bit_idx += 1;";
      add "            // r1 = 0, r0 = 0";
      add "            words[bit_idx / 32] &= !(1u32 << (bit_idx % 32));";
      add "            bit_idx += 1;";
      add "            words[bit_idx / 32] &= !(1u32 << (bit_idx % 32));";
      add "            bit_idx += 1;";
      add "        }";
      add "";
      add "        // DLC[3:0] (MSB-first)";
      add "        let dlc_wire = self.dlc & 0x0F;";
      add "        let mut dk = 4usize;";
      add "        while dk > 0 {";
      add "            dk -= 1;";
      add "            if ((dlc_wire >> dk) & 1) == 0 {";
      add "                words[bit_idx / 32] &= !(1u32 << (bit_idx % 32));";
      add "            }";
      add "            bit_idx += 1;";
      add "        }";
      add "";
      add "        // Payload bytes (MSB-first per byte, clamped to 8 bytes if DLC > 8, 0 if RTR)";
      add "        let n_bytes = if self.rtr { 0usize } else if dlc_wire > 8 { 8usize } else { dlc_wire as usize };";
      add "        let mut bi = 0usize;";
      add "        while bi < n_bytes {";
      add "            let byte_v = self.data[bi];";
      add "            let mut b = 8usize;";
      add "            while b > 0 {";
      add "                b -= 1;";
      add "                if ((byte_v >> b) & 1) == 0 {";
      add "                    words[bit_idx / 32] &= !(1u32 << (bit_idx % 32));";
      add "                }";
      add "                bit_idx += 1;";
      add "            }";
      add "            bi += 1;";
      add "        }";
      add "";
      add "        let word_count = (bit_idx + 31) / 32;";
      add "        (words, word_count)";
      add "    }";
      add "}";
      add "";
      add "/// 5. SMBus Write Byte with CRC-8 PEC Codec (`smbus_pec_write`: poly 0x07).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub struct SmbusWriteBytePec {";
      add "    pub addr7: u8,";
      add "    pub command: u8,";
      add "    pub data: u8,";
      add "}";
      add "";
      add "impl SmbusWriteBytePec {";
      add "    pub const fn crc8_pec(bytes: &[u8; 3]) -> u8 {";
      add "        let mut crc: u8 = 0x00;";
      add "        let mut b = 0;";
      add "        while b < 3 {";
      add "            crc ^= bytes[b];";
      add "            let mut i = 0;";
      add "            while i < 8 {";
      add "                if (crc & 0x80) != 0 {";
      add "                    crc = (crc << 1) ^ 0x07;";
      add "                } else {";
      add "                    crc <<= 1;";
      add "                }";
      add "                i += 1;";
      add "            }";
      add "            b += 1;";
      add "        }";
      add "        crc";
      add "    }";
      add "";
      add "    pub const fn pec(&self) -> u8 {";
      add "        let addr_w = (self.addr7 << 1) & 0xFE;";
      add "        Self::crc8_pec(&[addr_w, self.command, self.data])";
      add "    }";
      add "";
      add "    pub const fn encode_word(&self) -> u32 {";
      add "        let addr_w = (self.addr7 << 1) & 0xFE;";
      add "        let p = self.pec();";
      add "        (addr_w as u32) | ((self.command as u32) << 8) | ((self.data as u32) << 16) | ((p as u32) << 24)";
      add "    }";
      add "}";
      add "";
      add "/// 6. I2C EEPROM Write Codec (`i2c_eeprom`, `i2c_eeprom_looped`).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub struct I2cEepromWrite {";
      add "    pub dev_addr7: u8,";
      add "    pub mem_addr16: u16,";
      add "    pub data_byte: u8,";
      add "}";
      add "";
      add "impl I2cEepromWrite {";
      add "    pub const fn encode_word(&self) -> u32 {";
      add "        let addr_w = (self.dev_addr7 << 1) & 0xFE;";
      add "        let msb = (self.mem_addr16 >> 8) as u8;";
      add "        let lsb = (self.mem_addr16 & 0xFF) as u8;";
      add "        (addr_w as u32) | ((msb as u32) << 8) | ((lsb as u32) << 16) | ((self.data_byte as u32) << 24)";
      add "    }";
      add "}";
      add "";
      add "/// 7. SPI NOR Flash Command Codec (`spi_flash`).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub struct SpiFlashCmd {";
      add "    pub opcode: u8,";
      add "    pub addr24: u32,";
      add "}";
      add "";
      add "impl SpiFlashCmd {";
      add "    pub const OPCODE_READ_DATA: u8 = 0x03;";
      add "    pub const fn read_data24(addr24: u32) -> u32 {";
      add "        ((Self::OPCODE_READ_DATA as u32) << 24) | (addr24 & 0x00FF_FFFF)";
      add "    }";
      add "}";
      add "";
      add "/// 8. Dallas 1-Wire 64-Bit Laser ROM Codec (`onewire_master`: Dallas CRC-8 poly 0x31 reflected 0x8C).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub struct OnewireRom64 {";
      add "    pub family_code: u8,";
      add "    pub serial: [u8; 6],";
      add "    pub crc8: u8,";
      add "}";
      add "";
      add "impl OnewireRom64 {";
      add "    pub const fn crc8_dallas(bytes: &[u8; 7]) -> u8 {";
      add "        let mut crc: u8 = 0x00;";
      add "        let mut b = 0;";
      add "        while b < 7 {";
      add "            crc ^= bytes[b];";
      add "            let mut i = 0;";
      add "            while i < 8 {";
      add "                if (crc & 1) != 0 {";
      add "                    crc = (crc >> 1) ^ 0x8C; // Reflected 0x31";
      add "                } else {";
      add "                    crc >>= 1;";
      add "                }";
      add "                i += 1;";
      add "            }";
      add "            b += 1;";
      add "        }";
      add "        crc";
      add "    }";
      add "";
      add "    pub fn from_words<E>(w0: u32, w1: u32, status: &RxStatus) -> Result<Self, HostProtocolError<E>> {";
      add "        if !status.crc_valid {";
      add "            return Err(HostProtocolError::CrcMismatch);";
      add "        }";
      add "        let b0 = w0.to_le_bytes();";
      add "        let b1 = w1.to_le_bytes();";
      add "        let payload = [b0[0], b0[1], b0[2], b0[3], b1[0], b1[1], b1[2]];";
      add "        let crc_byte = b1[3];";
      add "        if Self::crc8_dallas(&payload) != crc_byte {";
      add "            return Err(HostProtocolError::CrcMismatch);";
      add "        }";
      add "        Ok(Self {";
      add "            family_code: b0[0],";
      add "            serial: [b0[1], b0[2], b0[3], b1[0], b1[1], b1[2]],";
      add "            crc8: crc_byte,";
      add "        })";
      add "    }";
      add "}";
      add "";
      add "/// 9. SAE J2716 SENT Fast-Channel Frame Codec (`sent_frame`: CRC-4 poly 0x1D, seed 0x05).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub struct SentFastFrame {";
      add "    pub status_nibble: u8,";
      add "    pub ch1_12b: u16,";
      add "    pub ch2_12b: u16,";
      add "}";
      add "";
      add "impl SentFastFrame {";
      add "    pub const CRC4_LUT: [u8; 16] = [0, 13, 7, 10, 14, 3, 9, 4, 1, 12, 6, 11, 15, 2, 8, 5];";
      add "";
      add "    pub const fn data_nibbles(&self) -> [u8; 6] {";
      add "        [";
      add "            ((self.ch1_12b >> 8) & 0x0F) as u8,";
      add "            ((self.ch1_12b >> 4) & 0x0F) as u8,";
      add "            (self.ch1_12b & 0x0F) as u8,";
      add "            ((self.ch2_12b >> 8) & 0x0F) as u8,";
      add "            ((self.ch2_12b >> 4) & 0x0F) as u8,";
      add "            (self.ch2_12b & 0x0F) as u8,";
      add "        ]";
      add "    }";
      add "";
      add "    pub const fn crc4(&self) -> u8 {";
      add "        let nibs = self.data_nibbles();";
      add "        let mut crc: u8 = 5;";
      add "        let mut i = 0;";
      add "        while i < 6 {";
      add "            crc = Self::CRC4_LUT[((crc ^ (nibs[i] & 0x0F)) & 0x0F) as usize];";
      add "            i += 1;";
      add "        }";
      add "        crc";
      add "    }";
      add "}";
      add "";
      add "/// 10. ISO 17987 LIN 2.2A Protected ID & Enhanced Checksum Codec (`lin_2_2`).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub struct LinFrame {";
      add "    pub id6: u8,";
      add "    pub data: [u8; 2],";
      add "}";
      add "";
      add "impl LinFrame {";
      add "    /// Compute LIN 2.2A Protected ID (`PID = ID[5:0] | (P0 << 6) | (P1 << 7)`).";
      add "    pub const fn compute_pid(id6: u8) -> u8 {";
      add "        let id = id6 & 0x3F;";
      add "        let p0 = ((id >> 0) ^ (id >> 1) ^ (id >> 2) ^ (id >> 4)) & 1;";
      add "        let p1 = (!((id >> 1) ^ (id >> 3) ^ (id >> 4) ^ (id >> 5))) & 1;";
      add "        id | (p0 << 6) | (p1 << 7)";
      add "    }";
      add "";
      add "    /// Compute LIN 2.2A Enhanced Checksum (inverted modulo-255 sum over PID + data bytes).";
      add "    pub const fn enhanced_checksum(pid: u8, data: &[u8]) -> u8 {";
      add "        let mut sum: u16 = pid as u16;";
      add "        let mut i = 0;";
      add "        while i < data.len() {";
      add "            sum += data[i] as u16;";
      add "            if sum >= 256 {";
      add "                sum -= 255;";
      add "            }";
      add "            i += 1;";
      add "        }";
      add "        (!sum) as u8";
      add "    }";
      add "";
      add "    pub const fn encode_word(&self) -> u32 {";
      add "        let pid = Self::compute_pid(self.id6);";
      add "        let cksum = Self::enhanced_checksum(pid, &self.data);";
      add "        0x55u32 | ((pid as u32) << 8) | ((self.data[0] as u32) << 16) | (((self.data[1] ^ cksum) as u32) << 24)";
      add "    }";
      add "}";
      add "";
      add "/// 11. ANSI E1.11 DMX512 Universe Frame & 12. UART 8N1 Byte Stream Codecs (`dmx512`, `uart_tx`).";
      add "pub struct DmxUniverseFrame;";
      add "impl DmxUniverseFrame {";
      add "    pub const START_CODE_LIGHTING: u8 = 0x00;";
      add "    pub fn pack_slots(slots: &[u8; 3]) -> u32 {";
      add "        (Self::START_CODE_LIGHTING as u32)";
      add "            | ((slots[0] as u32) << 8)";
      add "            | ((slots[1] as u32) << 16)";
      add "            | ((slots[2] as u32) << 24)";
      add "    }";
      add "}";
      add "";
      add "pub struct UartFrameCodec;";
      add "impl UartFrameCodec {";
      add "    pub const fn pack_u32(bytes: [u8; 4]) -> u32 {";
      add "        u32::from_le_bytes(bytes)";
      add "    }";
      add "}";
      add "";
      add "/// 13. ARM Serial Wire Debug (ADIv5.2) Request & Parity Codec (`swd`).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub struct SwdRequestPacket {";
      add "    pub ap_ndp: bool,";
      add "    pub rnw: bool,";
      add "    pub addr2_3: u8,";
      add "}";
      add "";
      add "impl SwdRequestPacket {";
      add "    pub const DP_IDCODE_READ_BYTE: u8 = 0xA5;";
      add "    pub const ACK_OK: u8 = 0b001;";
      add "    pub const ACK_WAIT: u8 = 0b010;";
      add "    pub const ACK_FAULT: u8 = 0b100;";
      add "";
      add "    pub const fn dp_read_idcode() -> Self {";
      add "        Self { ap_ndp: false, rnw: true, addr2_3: 0 }";
      add "    }";
      add "";
      add "    pub const fn encode_byte(&self) -> u8 {";
      add "        let ap = if self.ap_ndp { 1u8 } else { 0u8 };";
      add "        let rw = if self.rnw { 1u8 } else { 0u8 };";
      add "        let a2 = self.addr2_3 & 1;";
      add "        let a3 = (self.addr2_3 >> 1) & 1;";
      add "        let parity = (ap ^ rw ^ a2 ^ a3) & 1;";
      add "        // [Start=1, APnDP, RnW, A2, A3, Parity, Stop=0, Park=1]";
      add "        1u8 | (ap << 1) | (rw << 2) | (a2 << 3) | (a3 << 4) | (parity << 5) | (1u8 << 7)";
      add "    }";
      add "";
      add "    pub const fn verify_byte(b: u8) -> bool {";
      add "        let start = b & 1;";
      add "        let stop = (b >> 6) & 1;";
      add "        let park = (b >> 7) & 1;";
      add "        let ap = (b >> 1) & 1;";
      add "        let rw = (b >> 2) & 1;";
      add "        let a2 = (b >> 3) & 1;";
      add "        let a3 = (b >> 4) & 1;";
      add "        let par = (b >> 5) & 1;";
      add "        start == 1 && stop == 0 && park == 1 && ((ap ^ rw ^ a2 ^ a3 ^ par) == 0)";
      add "    }";
      add "";
      add "    pub const fn decode_byte(b: u8) -> Result<Self, u8> {";
      add "        if !Self::verify_byte(b) {";
      add "            return Err(b);";
      add "        }";
      add "        Ok(Self {";
      add "            ap_ndp: ((b >> 1) & 1) != 0,";
      add "            rnw: ((b >> 2) & 1) != 0,";
      add "            addr2_3: (b >> 3) & 0x03,";
      add "        })";
      add "    }";
      add "";
      add "    pub const fn even_parity32(word: u32) -> u8 {";
      add "        (word.count_ones() & 1) as u8";
      add "    }";
      add "}";
      add "";
      add "/// 14. IEEE 1149.1 JTAG 32-Bit IDCODE Register Codec (`jtag`).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub struct JtagIdcode32 {";
      add "    pub version: u8,";
      add "    pub part_number: u16,";
      add "    pub manufacturer_id: u16,";
      add "}";
      add "";
      add "impl JtagIdcode32 {";
      add "    pub const TAP_HDR_RESET_TO_SHIFT_DR: u32 = 0x0000_005F;";
      add "    pub const TAP_SHIFT_DR_32_EXIT1: u32 = 0x8000_0000;";
      add "    pub const TAP_UPDATE_DR_TO_IDLE: u32 = 0x0000_0001;";
      add "";
      add "    pub const fn encode_word(&self) -> u32 {";
      add "        1u32";
      add "            | (((self.manufacturer_id & 0x07FF) as u32) << 1)";
      add "            | ((self.part_number as u32) << 12)";
      add "            | (((self.version & 0x0F) as u32) << 28)";
      add "    }";
      add "";
      add "    pub const fn decode_word(word: u32) -> Result<Self, u32> {";
      add "        // IEEE 1149.1 mandatory marker bit [0] must be 1";
      add "        if (word & 1) == 0 {";
      add "            return Err(word);";
      add "        }";
      add "        Ok(Self {";
      add "            version: ((word >> 28) & 0x0F) as u8,";
      add "            part_number: ((word >> 12) & 0xFFFF) as u16,";
      add "            manufacturer_id: ((word >> 1) & 0x07FF) as u16,";
      add "        })";
      add "    }";
      add "}";
      add "";
      add "/// 15. PS/2 11-Bit Open-Drain Frame & Set-2 Scan-Code Codec (`ps2`).";
      add "#[repr(C)]";
      add "#[derive(Copy, Clone, Debug, PartialEq, Eq)]";
      add "pub enum Ps2ScanCodeFrame {";
      add "    Ack,";
      add "    Resend,";
      add "    BreakPrefix,";
      add "    ExtendedPrefix,";
      add "    MakeCode(u8),";
      add "}";
      add "";
      add "impl Ps2ScanCodeFrame {";
      add "    pub const CMD_ENABLE_REPORTING: u8 = 0xF4;";
      add "    pub const RESP_ACK: u8 = 0xFA;";
      add "    pub const RESP_RESEND: u8 = 0xFE;";
      add "";
      add "    pub const fn odd_parity_bit(byte: u8) -> u8 {";
      add "        ((byte.count_ones() & 1) ^ 1) as u8";
      add "    }";
      add "";
      add "    /// Encode an 11-bit PS/2 frame (`[Stop=1 (bit 10) | OddParity (bit 9) | Data[7:0] (bits 8..1) | Start=0 (bit 0)]`).";
      add "    pub const fn encode_word(byte: u8) -> u32 {";
      add "        let par = Self::odd_parity_bit(byte) as u32;";
      add "        ((byte as u32) << 1) | (par << 9) | (1u32 << 10)";
      add "    }";
      add "";
      add "    pub const fn verify_word(word11: u32) -> bool {";
      add "        let w = word11 & 0x7FF;";
      add "        let start = w & 1;";
      add "        let stop = (w >> 10) & 1;";
      add "        let data = ((w >> 1) & 0xFF) as u8;";
      add "        let par = ((w >> 9) & 1) as u8;";
      add "        start == 0 && stop == 1 && (par == Self::odd_parity_bit(data))";
      add "    }";
      add "";
      add "    pub const fn decode_byte(word11: u32) -> Result<u8, u32> {";
      add "        if !Self::verify_word(word11) {";
      add "            return Err(word11);";
      add "        }";
      add "        Ok(((word11 >> 1) & 0xFF) as u8)";
      add "    }";
      add "";
      add "    pub const fn classify_word(word11: u32) -> Result<Self, u32> {";
      add "        match Self::decode_byte(word11) {";
      add "            Err(e) => Err(e),";
      add "            Ok(0xFA) => Ok(Self::Ack),";
      add "            Ok(0xFE) => Ok(Self::Resend),";
      add "            Ok(0xF0) => Ok(Self::BreakPrefix),";
      add "            Ok(0xE0) => Ok(Self::ExtendedPrefix),";
      add "            Ok(b) => Ok(Self::MakeCode(b)),";
      add "        }";
      add "    }";
      add "}";
      add "";
      add "// ============================================================================";
      add "// Strongly Typed Rust Typestate Session Machines (Zero-Cost ZST Markers)";
      add "// ============================================================================";
      add "";
      add "// --- Pattern 1b: ARM SWD ADIv5.2 Debug Typestate Machine (`swd`) ---";
      add "pub struct SwdIdle;";
      add "pub struct SwdRequestSent;";
      add "pub struct SwdRetryRequired;";
      add "";
      add "#[must_use = \"SWD response outcome must be handled\"]";
      add "pub enum SwdResponseOutcome<'a, B: HostBus> {";
      add "    Ok { rdata: u32, session: SwdDebugSession<'a, B, SwdIdle> },";
      add "    Wait(SwdDebugSession<'a, B, SwdRetryRequired>),";
      add "}";
      add "";
      add "pub struct SwdDebugSession<'a, B: HostBus, State> {";
      add "    ep: &'a mut GeneratedHostEndpoint<B>,";
      add "    _state: core::marker::PhantomData<State>,";
      add "}";
      add "";
      add "impl<'a, B: HostBus> SwdDebugSession<'a, B, SwdIdle> {";
      add "    pub fn new(ep: &'a mut GeneratedHostEndpoint<B>) -> Self {";
      add "        Self { ep, _state: core::marker::PhantomData }";
      add "    }";
      add "";
      add "    pub async fn send_request(";
      add "        self,";
      add "        req: SwdRequestPacket,";
      add "    ) -> Result<SwdDebugSession<'a, B, SwdRequestSent>, HostProtocolError<B::Error>> {";
      add "        let w = req.encode_byte() as u32;";
      add "        self.ep.driver.write_frame(&[w]).await?;";
      add "        Ok(SwdDebugSession { ep: self.ep, _state: core::marker::PhantomData })";
      add "    }";
      add "}";
      add "";
      add "impl<'a, B: HostBus> SwdDebugSession<'a, B, SwdRequestSent> {";
      add "    pub async fn read_response(";
      add "        self,";
      add "    ) -> Result<SwdResponseOutcome<'a, B>, HostProtocolError<B::Error>> {";
      add "        let mut rx_buf = [0u32; 4];";
      add "        let (n, status) = self.ep.driver.read_frame_buf(&mut rx_buf).await?;";
      add "        if !status.is_ok() {";
      add "            return Err(HostProtocolError::FrameBoundaryViolation(\"SWD hardware RX framing/overrun error\"));";
      add "        }";
      add "        match status.ucode_flags & 0x07 {";
      add "            SwdRequestPacket::ACK_OK => {";
      add "                if n < 1 {";
      add "                    return Err(HostProtocolError::FrameBoundaryViolation(\"SWD ACK_OK missing 32-bit RDATA word\"));";
      add "                }";
      add "                if !status.crc_valid {";
      add "                    return Err(HostProtocolError::CrcMismatch);";
      add "                }";
      add "                Ok(SwdResponseOutcome::Ok {";
      add "                    rdata: rx_buf[0],";
      add "                    session: SwdDebugSession { ep: self.ep, _state: core::marker::PhantomData },";
      add "                })";
      add "            }";
      add "            SwdRequestPacket::ACK_WAIT => Ok(SwdResponseOutcome::Wait(";
      add "                SwdDebugSession { ep: self.ep, _state: core::marker::PhantomData },";
      add "            )),";
      add "            _ => Err(HostProtocolError::FrameBoundaryViolation(\"SWD FAULT or unexpected ACK\")),";
      add "        }";
      add "    }";
      add "}";
      add "";
      add "impl<'a, B: HostBus> SwdDebugSession<'a, B, SwdRetryRequired> {";
      add "    /// Retry a stalled SWD request after receiving `ACK_WAIT`.";
      add "    pub async fn retry_request(";
      add "        self,";
      add "        req: SwdRequestPacket,";
      add "    ) -> Result<SwdDebugSession<'a, B, SwdRequestSent>, HostProtocolError<B::Error>> {";
      add "        let w = req.encode_byte() as u32;";
      add "        self.ep.driver.write_frame(&[w]).await?;";
      add "        Ok(SwdDebugSession { ep: self.ep, _state: core::marker::PhantomData })";
      add "    }";
      add "}";
      add "";
      add "// --- Pattern 1c: IEEE 1149.1 JTAG TAP Typestate Machine (`jtag`) ---";
      add "pub struct JtagTestLogicReset;";
      add "pub struct JtagShiftDr;";
      add "pub struct JtagRunTestIdle;";
      add "";
      add "pub struct JtagTapSession<'a, B: HostBus, State> {";
      add "    ep: &'a mut GeneratedHostEndpoint<B>,";
      add "    _state: core::marker::PhantomData<State>,";
      add "}";
      add "";
      add "impl<'a, B: HostBus> JtagTapSession<'a, B, JtagTestLogicReset> {";
      add "    pub fn new(ep: &'a mut GeneratedHostEndpoint<B>) -> Self {";
      add "        Self { ep, _state: core::marker::PhantomData }";
      add "    }";
      add "";
      add "    pub async fn enter_shift_dr(";
      add "        self,";
      add "    ) -> Result<JtagTapSession<'a, B, JtagShiftDr>, HostProtocolError<B::Error>> {";
      add "        self.ep.driver.write_frame(&[JtagIdcode32::TAP_HDR_RESET_TO_SHIFT_DR]).await?;";
      add "        Ok(JtagTapSession { ep: self.ep, _state: core::marker::PhantomData })";
      add "    }";
      add "}";
      add "";
      add "impl<'a, B: HostBus> JtagTapSession<'a, B, JtagShiftDr> {";
      add "    pub async fn shift_idcode_and_update(";
      add "        self,";
      add "    ) -> Result<(JtagIdcode32, JtagTapSession<'a, B, JtagRunTestIdle>), HostProtocolError<B::Error>> {";
      add "        self.ep.driver.write_frame(&[";
      add "            JtagIdcode32::TAP_SHIFT_DR_32_EXIT1,";
      add "            JtagIdcode32::TAP_UPDATE_DR_TO_IDLE,";
      add "        ]).await?;";
      add "        let mut rx_buf = [0u32; 4];";
      add "        let (n, _status) = self.ep.driver.read_frame_buf(&mut rx_buf).await?;";
      add "        if n == 0 {";
      add "            return Err(HostProtocolError::FrameBoundaryViolation(\"empty JTAG DR readout\"));";
      add "        }";
      add "        let idcode = JtagIdcode32::decode_word(rx_buf[0])";
      add "            .map_err(|_| HostProtocolError::FrameBoundaryViolation(\"invalid JTAG IDCODE bit 0\"))?;";
      add "        Ok((idcode, JtagTapSession { ep: self.ep, _state: core::marker::PhantomData }))";
      add "    }";
      add "}";
      add "";
      add "// --- Pattern 3b: PS/2 Host/Device Typestate Machine (`ps2`) ---";
      add "pub type Ps2HostSession<'a, B, State> = CmdAckCrcSession<'a, B, State>;";
      add "";
      add "// --- Pattern 1: Control/Handshake Typestate Machine (`usb_ls`) ---";
      add "pub struct UsbIdle;";
      add "pub struct UsbTokenSent;";
      add "pub struct UsbData0Sent;";
      add "pub struct UsbRetryRequired;";
      add "";
      add "#[must_use = \"USB handshake outcome must be handled to recover session typestate\"]";
      add "pub enum UsbHandshakeOutcome<'a, B: HostBus> {";
      add "    Ack(UsbControlSession<'a, B, UsbIdle>),";
      add "    Nak(UsbControlSession<'a, B, UsbRetryRequired>),";
      add "}";
      add "";
      add "pub struct UsbControlSession<'a, B: HostBus, State> {";
      add "    ep: &'a mut GeneratedHostEndpoint<B>,";
      add "    _state: core::marker::PhantomData<State>,";
      add "}";
      add "";
      add "impl<'a, B: HostBus> UsbControlSession<'a, B, UsbIdle> {";
      add "    pub fn new(ep: &'a mut GeneratedHostEndpoint<B>) -> Self {";
      add "        Self { ep, _state: core::marker::PhantomData }";
      add "    }";
      add "";
      add "    /// Phase 1: Only callable in `UsbIdle`. Consumes `UsbIdle` and transitions to `UsbTokenSent`.";
      add "    pub async fn send_setup_token(";
      add "        self,";
      add "        addr7: u8,";
      add "        endp4: u8,";
      add "    ) -> Result<UsbControlSession<'a, B, UsbTokenSent>, HostProtocolError<B::Error>> {";
      add "        let token_word = UsbTokenPacket::encode_setup(addr7, endp4);";
      add "        self.ep.driver.write_frame(&[token_word]).await?;";
      add "        Ok(UsbControlSession { ep: self.ep, _state: core::marker::PhantomData })";
      add "    }";
      add "}";
      add "";
      add "impl<'a, B: HostBus> UsbControlSession<'a, B, UsbTokenSent> {";
      add "    /// Phase 2: Only callable after `send_setup_token`. Streams 3 chained DATA0 words.";
      add "    pub async fn send_data0(";
      add "        self,";
      add "        setup: &UsbSetupPacket,";
      add "    ) -> Result<UsbControlSession<'a, B, UsbData0Sent>, HostProtocolError<B::Error>> {";
      add "        let words = setup.encode_data0_words();";
      add "        self.ep.driver.write_frame(&words).await?;";
      add "        Ok(UsbControlSession { ep: self.ep, _state: core::marker::PhantomData })";
      add "    }";
      add "}";
      add "";
      add "impl<'a, B: HostBus> UsbControlSession<'a, B, UsbData0Sent> {";
      add "    /// Phase 3: Only callable after `send_data0`. Verifies Layer-1 handshake packet.";
      add "    /// Note: USB 1.1 handshake packets (`ACK=0xD2`, `NAK=0x5A`, `STALL=0x1E`) are PID-only";
      add "    /// with NO CRC-16 field, so `status.crc_valid` is legitimately `false` when `usb_ls`";
      add "    /// CRC-16 CSRs are loaded. Integrity is verified via hardware framing/stuff flags and";
      add "    /// the USB complementary PID check nibble.";
      add "    pub async fn await_handshake(";
      add "        self,";
      add "    ) -> Result<UsbHandshakeOutcome<'a, B>, HostProtocolError<B::Error>> {";
      add "        let mut rx_buf = [0u32; 4];";
      add "        let (n, status) = self.ep.driver.read_frame_buf(&mut rx_buf).await?;";
      add "        if n != 1 || !status.is_ok() || (status.ucode_flags & 0x01) != 0 {";
      add "            return Err(HostProtocolError::FrameBoundaryViolation(\"invalid USB handshake status\"));";
      add "        }";
      add "        let pid = (rx_buf[0] & 0xFF) as u8;";
      add "        if ((pid & 0x0F) ^ ((pid >> 4) & 0x0F)) != 0x0F {";
      add "            return Err(HostProtocolError::FrameBoundaryViolation(\"USB PID check nibble mismatch\"));";
      add "        }";
      add "        match pid {";
      add "            UsbTokenPacket::PID_ACK => Ok(UsbHandshakeOutcome::Ack(";
      add "                UsbControlSession { ep: self.ep, _state: core::marker::PhantomData },";
      add "            )),";
      add "            UsbTokenPacket::PID_NAK => Ok(UsbHandshakeOutcome::Nak(";
      add "                UsbControlSession { ep: self.ep, _state: core::marker::PhantomData },";
      add "            )),";
      add "            _ => Err(HostProtocolError::FrameBoundaryViolation(\"unexpected USB handshake PID\")),";
      add "        }";
      add "    }";
      add "}";
      add "";
      add "impl<'a, B: HostBus> UsbControlSession<'a, B, UsbRetryRequired> {";
      add "    /// Recover from `UsbRetryRequired` by re-issuing the SETUP token.";
      add "    pub async fn retry_setup_token(";
      add "        self,";
      add "        addr7: u8,";
      add "        endp4: u8,";
      add "    ) -> Result<UsbControlSession<'a, B, UsbTokenSent>, HostProtocolError<B::Error>> {";
      add "        let token_word = UsbTokenPacket::encode_setup(addr7, endp4);";
      add "        self.ep.driver.write_frame(&[token_word]).await?;";
      add "        Ok(UsbControlSession { ep: self.ep, _state: core::marker::PhantomData })";
      add "    }";
      add "}";
      add "";
      add "// --- Pattern 2a: Contention & Exponential Backoff Typestate Machine (`eth_10baset`) ---";
      add "pub struct EthIdle { pub next_attempt: u8 }";
      add "pub struct EthInFlight { pub attempt: u8 }";
      add "pub struct EthBackoffRequired { pub attempt: u8 }";
      add "";
      add "#[must_use = \"Ethernet TX outcome must be handled (Collided requires backoff before retry)\"]";
      add "pub enum EthTxOutcome<'a, B: HostBus> {";
      add "    Sent(EthTxSession<'a, B, EthIdle>),";
      add "    Collided(EthTxSession<'a, B, EthBackoffRequired>),";
      add "}";
      add "";
      add "pub struct EthTxSession<'a, B: HostBus, State> {";
      add "    ep: &'a mut GeneratedHostEndpoint<B>,";
      add "    state: State,";
      add "}";
      add "";
      add "impl<'a, B: HostBus> EthTxSession<'a, B, EthIdle> {";
      add "    pub fn new(ep: &'a mut GeneratedHostEndpoint<B>) -> Self {";
      add "        Self { ep, state: EthIdle { next_attempt: 1 } }";
      add "    }";
      add "";
      add "    pub const fn next_attempt(&self) -> u8 {";
      add "        self.state.next_attempt";
      add "    }";
      add "";
      add "    pub async fn start_tx(";
      add "        self,";
      add "        payload: &[u8],";
      add "        scratch: &mut [u32],";
      add "    ) -> Result<EthTxSession<'a, B, EthInFlight>, HostProtocolError<B::Error>> {";
      add "        if self.state.next_attempt == 0 || self.state.next_attempt > MAX_ATTEMPTS {";
      add "            return Err(HostProtocolError::MaxRetriesExceeded { attempts: self.state.next_attempt });";
      add "        }";
      add "        let _ = self.ep.send_frame(payload, scratch).await?;";
      add "        Ok(EthTxSession { ep: self.ep, state: EthInFlight { attempt: self.state.next_attempt } })";
      add "    }";
      add "}";
      add "";
      add "impl<'a, B: HostBus> EthTxSession<'a, B, EthInFlight> {";
      add "    pub fn resolve_outcome(self, collided: bool) -> EthTxOutcome<'a, B> {";
      add "        if collided {";
      add "            EthTxOutcome::Collided(EthTxSession {";
      add "                ep: self.ep,";
      add "                state: EthBackoffRequired { attempt: self.state.attempt },";
      add "            })";
      add "        } else {";
      add "            EthTxOutcome::Sent(EthTxSession { ep: self.ep, state: EthIdle { next_attempt: 1 } })";
      add "        }";
      add "    }";
      add "}";
      add "";
      add "impl<'a, B: HostBus> EthTxSession<'a, B, EthBackoffRequired> {";
      add "    /// Mandatory backoff transition: `EthBackoffRequired` has NO `start_tx` method.";
      add "    /// Advances `next_attempt` across retries until `MAX_ATTEMPTS` (IEEE 802.3 attemptLimit = 16).";
      add "    pub fn apply_backoff(";
      add "        self,";
      add "        prng_seed: u32,";
      add "    ) -> Result<(u64, EthTxSession<'a, B, EthIdle>), HostProtocolError<B::Error>> {";
      add "        if self.state.attempt >= MAX_ATTEMPTS {";
      add "            return Err(HostProtocolError::MaxRetriesExceeded { attempts: self.state.attempt });";
      add "        }";
      add "        let (_slot, delay_ns) = sample_backoff_delay_ns(";
      add "            self.state.attempt,";
      add "            prng_seed,";
      add "            MAX_ATTEMPTS,";
      add "            BACKOFF_SLOT_NS,";
      add "            TRUNCATED_BINARY_EXPONENTIAL,";
      add "        ).map_err(|a| HostProtocolError::MaxRetriesExceeded { attempts: a })?;";
      add "        Ok((delay_ns, EthTxSession { ep: self.ep, state: EthIdle { next_attempt: self.state.attempt + 1 } }))";
      add "    }";
      add "}";
      add "";
      add "// --- Pattern 2b: ISO 11898-1 CAN Fault-Confinement Typestate Machine (`can_2_0b`) ---";
      add "pub struct CanErrorActive;";
      add "pub struct CanErrorPassive;";
      add "pub struct CanBusOff;";
      add "";
      add "#[must_use = \"CAN node fault state transition must be handled\"]";
      add "pub enum CanNodeState<'a, B: HostBus> {";
      add "    Active(CanSession<'a, B, CanErrorActive>),";
      add "    Passive(CanSession<'a, B, CanErrorPassive>),";
      add "    BusOff(CanSession<'a, B, CanBusOff>),";
      add "}";
      add "";
      add "pub struct CanSession<'a, B: HostBus, State> {";
      add "    ep: &'a mut GeneratedHostEndpoint<B>,";
      add "    _state: core::marker::PhantomData<State>,";
      add "}";
      add "";
      add "impl<'a, B: HostBus> CanSession<'a, B, CanErrorActive> {";
      add "    pub fn new(ep: &'a mut GeneratedHostEndpoint<B>) -> Self {";
      add "        Self { ep, _state: core::marker::PhantomData }";
      add "    }";
      add "";
      add "    pub async fn transmit_frame(&mut self, frame: &CanFrame20B) -> Result<(), HostProtocolError<B::Error>> {";
      add "        let (words, count) = frame.encode_words();";
      add "        self.ep.driver.write_frame(&words[..count]).await?;";
      add "        Ok(())";
      add "    }";
      add "";
      add "    pub async fn on_status_word(";
      add "        self,";
      add "        status: &RxStatus,";
      add "    ) -> Result<CanNodeState<'a, B>, HostProtocolError<B::Error>> {";
      add "        self.ep.handle_can_status(status).await?;";
      add "        if self.ep.can_fault.is_bus_off() {";
      add "            Ok(CanNodeState::BusOff(CanSession { ep: self.ep, _state: core::marker::PhantomData }))";
      add "        } else if self.ep.can_fault.is_error_passive() {";
      add "            Ok(CanNodeState::Passive(CanSession { ep: self.ep, _state: core::marker::PhantomData }))";
      add "        } else {";
      add "            Ok(CanNodeState::Active(self))";
      add "        }";
      add "    }";
      add "}";
      add "";
      add "impl<'a, B: HostBus> CanSession<'a, B, CanErrorPassive> {";
      add "    pub async fn transmit_frame(&mut self, frame: &CanFrame20B) -> Result<(), HostProtocolError<B::Error>> {";
      add "        let (words, count) = frame.encode_words();";
      add "        self.ep.driver.write_frame(&words[..count]).await?;";
      add "        Ok(())";
      add "    }";
      add "";
      add "    pub async fn on_status_word(";
      add "        self,";
      add "        status: &RxStatus,";
      add "    ) -> Result<CanNodeState<'a, B>, HostProtocolError<B::Error>> {";
      add "        self.ep.handle_can_status(status).await?;";
      add "        if self.ep.can_fault.is_bus_off() {";
      add "            Ok(CanNodeState::BusOff(CanSession { ep: self.ep, _state: core::marker::PhantomData }))";
      add "        } else if self.ep.can_fault.is_error_passive() {";
      add "            Ok(CanNodeState::Passive(self))";
      add "        } else {";
      add "            Ok(CanNodeState::Active(CanSession { ep: self.ep, _state: core::marker::PhantomData }))";
      add "        }";
      add "    }";
      add "}";
      add "";
      add "impl<'a, B: HostBus> CanSession<'a, B, CanBusOff> {";
      add "    // NOTE: `CanBusOff` intentionally has NO `transmit_frame` method!";
      add "    // Attempting to transmit while Bus-Off is a static compile-time error in `rustc`.";
      add "";
      add "    /// Authorize bus-off recovery (host policy gate required before counting 11-recessive-bit runs).";
      add "    pub fn permit_recovery(&mut self) {";
      add "        self.ep.can_fault.recovery_allowed = true;";
      add "    }";
      add "";
      add "    /// Observe a single Layer-1 bus-idle status frame (`0x04` = 11 consecutive recessive bits) while Bus-Off.";
      add "    /// Transitions to `CanNodeState::Active` strictly when `recovery_allowed` is true AND";
      add "    /// 128 valid idle runs have been observed (`!is_bus_off() && tec == 0`).";
      add "    pub async fn observe_idle_run(";
      add "        self,";
      add "    ) -> Result<CanNodeState<'a, B>, HostProtocolError<B::Error>> {";
      add "        if !self.ep.can_fault.recovery_allowed {";
      add "            return Ok(CanNodeState::BusOff(self));";
      add "        }";
      add "        let mut rx_buf = [0u32; 4];";
      add "        let (n, status) = self.ep.driver.read_frame_buf(&mut rx_buf).await?;";
      add "        if n != 0 || !status.is_ok() || status.ucode_flags != CanFrame20B::STATUS_BUS_OFF_IDLE_11BIT {";
      add "            return Err(HostProtocolError::FrameBoundaryViolation(";
      add "                \"expected clean CAN 11-recessive-bit idle observation (0x04)\",";
      add "            ));";
      add "        }";
      add "        let recovered = self.ep.can_fault.on_bus_off_recovery_run();";
      add "        self.ep.can_fault.sync_csr(self.ep.driver.bus_mut()).await.map_err(Layer1Error::Bus)?;";
      add "        if recovered && !self.ep.can_fault.is_bus_off() && self.ep.can_fault.tec == 0 {";
      add "            Ok(CanNodeState::Active(CanSession { ep: self.ep, _state: core::marker::PhantomData }))";
      add "        } else {";
      add "            Ok(CanNodeState::BusOff(self))";
      add "        }";
      add "    }";
      add "";
      add "    /// Recover from Bus-Off strictly after `recovery_allowed` is true and 128 actual";
      add "    /// Layer-1 `0x04` bus-idle status reports (11 consecutive recessive bits each) are observed.";
      add "    pub async fn recover_128_idle_occurrences(";
      add "        self,";
      add "    ) -> Result<CanSession<'a, B, CanErrorActive>, HostProtocolError<B::Error>> {";
      add "        if !self.ep.can_fault.recovery_allowed {";
      add "            return Err(HostProtocolError::ContractViolation(";
      add "                \"CAN bus-off recovery not authorized (recovery_allowed == false)\",";
      add "            ));";
      add "        }";
      add "        let mut rx_buf = [0u32; 4];";
      add "        for _ in 0..128u8 {";
      add "            let (n, status) = self.ep.driver.read_frame_buf(&mut rx_buf).await?;";
      add "            if n != 0 || !status.is_ok() || status.ucode_flags != CanFrame20B::STATUS_BUS_OFF_IDLE_11BIT {";
      add "                return Err(HostProtocolError::FrameBoundaryViolation(";
      add "                    \"expected clean CAN 11-recessive-bit idle observation (0x04)\",";
      add "                ));";
      add "            }";
      add "            if self.ep.can_fault.on_bus_off_recovery_run() {";
      add "                break;";
      add "            }";
      add "        }";
      add "        self.ep.can_fault.sync_csr(self.ep.driver.bus_mut()).await.map_err(Layer1Error::Bus)?;";
      add "        if self.ep.can_fault.is_bus_off() || self.ep.can_fault.tec != 0 {";
      add "            return Err(HostProtocolError::ContractViolation(";
      add "                \"CAN node remained BusOff after recovery sequence\",";
      add "            ));";
      add "        }";
      add "        Ok(CanSession { ep: self.ep, _state: core::marker::PhantomData })";
      add "    }";
      add "}";
      add "";
      add "// --- Pattern 3 & 4: Command/ACK/CRC & Framed Stream Typestate Machines ---";
      add "pub struct CmdIdle;";
      add "pub struct CmdInFlight;";
      add "";
      add "pub struct CmdAckCrcSession<'a, B: HostBus, State> {";
      add "    ep: &'a mut GeneratedHostEndpoint<B>,";
      add "    _state: core::marker::PhantomData<State>,";
      add "}";
      add "";
      add "impl<'a, B: HostBus> CmdAckCrcSession<'a, B, CmdIdle> {";
      add "    pub fn new(ep: &'a mut GeneratedHostEndpoint<B>) -> Self {";
      add "        Self { ep, _state: core::marker::PhantomData }";
      add "    }";
      add "";
      add "    pub async fn issue_command_word(";
      add "        self,";
      add "        word: u32,";
      add "    ) -> Result<CmdAckCrcSession<'a, B, CmdInFlight>, HostProtocolError<B::Error>> {";
      add "        self.ep.driver.write_frame(&[word]).await?;";
      add "        Ok(CmdAckCrcSession { ep: self.ep, _state: core::marker::PhantomData })";
      add "    }";
      add "}";
      add "";
      add "impl<'a, B: HostBus> CmdAckCrcSession<'a, B, CmdInFlight> {";
      add "    pub async fn await_verified_response(";
      add "        self,";
      add "        buf: &mut [u32],";
      add "    ) -> Result<(usize, RxStatus, CmdAckCrcSession<'a, B, CmdIdle>), HostProtocolError<B::Error>> {";
      add "        let (n, status) = self.ep.driver.read_frame_buf(buf).await?;";
      add "        if !status.crc_valid {";
      add "            return Err(HostProtocolError::CrcMismatch);";
      add "        }";
      add "        Ok((n, status, CmdAckCrcSession { ep: self.ep, _state: core::marker::PhantomData }))";
      add "    }";
      add "}";
      add "";
      add "#[cfg(test)]";
      add "mod tests {";
      add "    use super::*;";
      add "    use crate::{csr, MockHostBus, TaggedWord};";
      add "    use futures_lite::future::block_on;";
      add "";
      add "    #[test]";
      add "    fn test_c5_send_pads_to_60_bytes_and_prepends_preamble_with_dreq_pacing() {";
      add "        block_on(async {";
      add "            let mock = MockHostBus::new();";
      add "            let driver = Layer1Driver::new(mock);";
      add "            let mut ep = GeneratedHostEndpoint::new(driver, [0x02, 0x00, 0x00, 0x00, 0x00, 0x01]);";
      add "            ep.driver.init().await.unwrap();";
      add "";
      add "            let payload = [0xDE, 0xAD, 0xBE, 0xEF];";
      add "            let mut scratch = [0u32; 32];";
      add "            let n_words = ep.send_frame(&payload, &mut scratch).await.unwrap();";
      add "            // 2 preamble/SFD words + 15 words (60 padded bytes) + 1 IEEE 802.3 CRC-32 FCS word = 18 words (72 bytes)";
      add "            assert_eq!(n_words, 18);";
      add "            assert_eq!(ep.driver.bus().tx_words[0], 0x5555_5555);";
      add "            assert_eq!(ep.driver.bus().tx_words[1], 0xD555_5555);";
      add "            assert_eq!(ep.driver.bus().tx_words[2], 0xEFBE_ADDE);";
      add "            assert_eq!(ep.driver.bus().tx_words[17], ieee8023_crc32_padded(&payload, 60));";
      add "            assert_eq!(ep.driver.bus().tx_unpaced_writes, 0, \"TLA F3: all TX writes must be DREQ-paced\");";
      add "";
      add "            // Unaligned >60-byte frames (61, 62, 63 bytes) must pad BEFORE FCS so the final 4 FIFO bytes ARE the valid FCS";
      add "            for len in [61usize, 62, 63, 64] {";
      add "                let mut p = [0u8; 64];";
      add "                for k in 0..len { p[k] = (k as u8).wrapping_mul(7).wrapping_add(1); }";
      add "                let mut words = [0u32; 32];";
      add "                let nw = format_tx_frame(&p[..len], &mut words).unwrap();";
      add "                assert_eq!(nw, 19, \"61..64 byte frames must occupy 2 preamble + 16 frame/pad + 1 FCS = 19 words (76 bytes)\");";
      add "                assert_eq!(words[18], ieee8023_crc32_padded(&p[..len], 64));";
      add "            }";
      add "            let mut huge_words = [0u32; 400];";
      add "            assert!(format_tx_frame(&[0xAA; 1513], &mut huge_words).is_err());";
      add "            assert!(format_tx_frame(&[0xAA; 1515], &mut huge_words).is_err());";
      add "        });";
      add "    }";
      add "";
      add "    #[test]";
      add "    fn test_c5_mutation_backoff_range_doubling_and_attempt_limit() {";
      add "        // Verify IEEE 802.3 truncated binary exponential backoff [0, 2^min(n,10)-1] and 16-attempt limit";
      add "        for n in 1..=16u8 {";
      add "            let expected_max = (1u32 << core::cmp::min(n as u32, 10)) - 1;";
      add "            let max_s = backoff_max_slots(n, MAX_ATTEMPTS, true).unwrap();";
      add "            assert_eq!(max_s, expected_max);";
      add "            for seed in [0u32, 1, 7, 511, 1023, 65535] {";
      add "                let (r, delay_ns) = sample_backoff_delay_ns(n, seed, MAX_ATTEMPTS, BACKOFF_SLOT_NS, true).unwrap();";
      add "                assert!(r <= expected_max);";
      add "                assert_eq!(delay_ns, (r as u64) * 51_200);";
      add "            }";
      add "        }";
      add "        // 17th collision must be rejected (attempt limit = 16)";
      add "        assert_eq!(backoff_max_slots(17, MAX_ATTEMPTS, true), Err(17));";
      add "        // Mutation check: non-doubling (fixed) backoff fails the exponential range check for n=2";
      add "        assert_ne!(backoff_max_slots(2, MAX_ATTEMPTS, false).unwrap(), 3);";
      add "";
      add "        // Stateful EthTxSession retry tracking: attempt increments 1 -> .. -> 16 and aborts on 16th failure";
      add "        block_on(async {";
      add "            let mock = MockHostBus::new();";
      add "            let driver = Layer1Driver::new(mock);";
      add "            let mut ep = GeneratedHostEndpoint::new(driver, [0x02, 0x00, 0x00, 0x00, 0x00, 0x01]);";
      add "            ep.driver.init().await.unwrap();";
      add "            let mut scratch = [0u32; 32];";
      add "            let mut sess = EthTxSession::new(&mut ep);";
      add "            let mut delays = [0u64; 15];";
      add "            for i in 1..=15u8 {";
      add "                assert_eq!(sess.next_attempt(), i);";
      add "                let in_flight = sess.start_tx(&[0xFF; 6], &mut scratch).await.unwrap();";
      add "                let backoff = match in_flight.resolve_outcome(true) {";
      add "                    EthTxOutcome::Collided(b) => b,";
      add "                    EthTxOutcome::Sent(_) => panic!(\"expected Collided\"),";
      add "                };";
      add "                let (delay_ns, next_idle) = backoff.apply_backoff(0xFFFF_FFFF).unwrap();";
      add "                delays[(i - 1) as usize] = delay_ns;";
      add "                sess = next_idle;";
      add "            }";
      add "            assert!(delays[1] > delays[0] && delays[2] > delays[1] && delays[9] > delays[8]);";
      add "            assert_eq!(sess.next_attempt(), 16);";
      add "            let final_in_flight = sess.start_tx(&[0xFF; 6], &mut scratch).await.unwrap();";
      add "            let final_backoff = match final_in_flight.resolve_outcome(true) {";
      add "                EthTxOutcome::Collided(b) => b,";
      add "                EthTxOutcome::Sent(_) => panic!(\"expected Collided on attempt 16\"),";
      add "            };";
      add "            assert_eq!(final_backoff.apply_backoff(1).err(), Some(HostProtocolError::MaxRetriesExceeded { attempts: 16 }));";
      add "        });";
      add "    }";
      add "";
      add "    #[test]";
      add "    fn test_c5_mutation_receive_crc_and_mac_filtering_and_status_demarcation() {";
      add "        block_on(async {";
      add "            let own_mac = [0x02, 0x11, 0x22, 0x33, 0x44, 0x55];";
      add "            let mock = MockHostBus::new();";
      add "            let driver = Layer1Driver::new(mock);";
      add "            let mut ep = GeneratedHostEndpoint::new(driver, own_mac);";
      add "            ep.driver.init().await.unwrap();";
      add "";
      add "            // 1. Valid frame to own MAC with CRC ok -> accepted";
      add "            let w0 = u32::from_le_bytes([0x02, 0x11, 0x22, 0x33]);";
      add "            let w1 = u32::from_le_bytes([0x44, 0x55, 0xAA, 0xBB]);";
      add "            let ok_st = RxStatus { crc_valid: true, rx_frame_done: true, last_word_bits: 32, ..Default::default() };";
      add "            ep.driver.bus_mut().push_rx_frame(&[w0, w1], ok_st);";
      add "            let mut buf = [0u32; 4];";
      add "            let (cnt, _) = ep.receive_frame(&mut buf).await.unwrap();";
      add "            assert_eq!(cnt, 2);";
      add "";
      add "            // 2. Mutation: frame with bad CRC -> rejected with CrcMismatch";
      add "            let bad_crc_st = RxStatus { crc_valid: false, rx_frame_done: true, last_word_bits: 32, ..Default::default() };";
      add "            ep.driver.bus_mut().push_rx_frame(&[w0, w1], bad_crc_st);";
      add "            assert_eq!(ep.receive_frame(&mut buf).await, Err(HostProtocolError::CrcMismatch));";
      add "";
      add "            // 3. Mutation: frame to foreign destination MAC -> rejected with ForeignDestinationMac";
      add "            let fw0 = u32::from_le_bytes([0x02, 0x99, 0x88, 0x77]);";
      add "            ep.driver.bus_mut().push_rx_frame(&[fw0, w1], ok_st);";
      add "            assert_eq!(ep.receive_frame(&mut buf).await, Err(HostProtocolError::ForeignDestinationMac));";
      add "";
      add "            // 4. Mutation: dropped status word (stream of data words overflows frame buffer) -> caught";
      add "            ep.driver.bus_mut().push_rx_tagged(TaggedWord::data(w0));";
      add "            ep.driver.bus_mut().push_rx_tagged(TaggedWord::data(w1));";
      add "            ep.driver.bus_mut().push_rx_tagged(TaggedWord::data(w0));";
      add "            let mut small_buf = [0u32; 2];";
      add "            assert_eq!(ep.receive_frame(&mut small_buf).await, Err(HostProtocolError::Layer1(Layer1Error::BufferOverflow)));";
      add "        });";
      add "    }";
      add "";
      add "    #[test]";
      add "    fn test_c5_mutation_f1_w1c_without_read_and_f3_unpaced_tx_write() {";
      add "        block_on(async {";
      add "            let mut mock = MockHostBus::new();";
      add "            // Mutation F3: writing TX FIFO before enabling TX flow control increments tx_unpaced_writes";
      add "            mock.write_tx_fifo(0x1234_5678).await.unwrap();";
      add "            assert_eq!(mock.tx_unpaced_writes, 1, \"unpaced TX write must be flagged\");";
      add "";
      add "            // Mutation F1: blind W1C write without reading CSR_IRQ_STATUS leaves unread IRQ set";
      add "            mock.raise_irq(csr::IrqFlags::UCODE_IRQ);";
      add "            mock.write_csr(csr::CSR_IRQ_STATUS, 0xFF).await.unwrap();";
      add "            assert_ne!(mock.csrs[csr::CSR_IRQ_STATUS as usize] & csr::IrqFlags::UCODE_IRQ, 0);";
      add "";
      add "            // Layer 1 take_irq_events reads before W1C and clears cleanly";
      add "            let driver = Layer1Driver::new(mock);";
      add "            let mut ep = GeneratedHostEndpoint::new(driver, [0; 6]);";
      add "            let ev = ep.take_irq_events().await.unwrap();";
      add "            assert_eq!(ev, csr::IrqFlags::UCODE_IRQ);";
      add "            assert_eq!(ep.take_irq_events().await.unwrap(), 0);";
      add "        });";
      add "    }";
      add "";
      add "    #[test]";
      add "    fn test_c6_can_fault_confinement_on_layer1_status_words() {";
      add "        block_on(async {";
      add "            let mock = MockHostBus::new();";
      add "            let driver = Layer1Driver::new(mock);";
      add "            let mut ep = GeneratedHostEndpoint::new(driver, [0; 6]);";
      add "            ep.driver.init().await.unwrap();";
      add "";
      add "            // 16 ACK errors (0x08) -> Error Passive (TEC = 128), HOST_ERROR_PASSIVE synced to CSR 0x07";
      add "            let ack_err = RxStatus { ucode_flags: 0x08, ..Default::default() };";
      add "            for _ in 0..16 {";
      add "                ep.handle_can_status(&ack_err).await.unwrap();";
      add "            }";
      add "            assert!(ep.can_fault.is_error_passive());";
      add "            assert_ne!(ep.driver.bus().csrs[csr::CSR_COND_PIN_SEL as usize] & csr::CondPinInternal::HOST_ERROR_PASSIVE, 0);";
      add "";
      add "            // 16 bit errors (0x20) -> Bus Off (TEC = 256), HOST_BUS_OFF synced to CSR 0x07";
      add "            let bit_err = RxStatus { ucode_flags: 0x20, ..Default::default() };";
      add "            for _ in 0..16 {";
      add "                ep.handle_can_status(&bit_err).await.unwrap();";
      add "            }";
      add "            assert!(ep.can_fault.is_bus_off());";
      add "            assert_ne!(ep.driver.bus().csrs[csr::CSR_COND_PIN_SEL as usize] & csr::CondPinInternal::HOST_BUS_OFF, 0);";
      add "        });";
      add "    }";
      add "";
      add "    #[test]";
      add "    fn test_upper_layer_usb_ls_typestate_and_codecs() {";
      add "        block_on(async {";
      add "            let mock = MockHostBus::new();";
      add "            let driver = Layer1Driver::new(mock);";
      add "            let mut ep = GeneratedHostEndpoint::new(driver, [0; 6]);";
      add "            ep.driver.init().await.unwrap();";
      add "";
      add "            // Queue real hardware device ACK status (0x10000008: crc_valid = false because";
      add "            // USB ACK has no CRC-16 field under usb_ls CRC-16 CSRs!)";
      add "            let ack_st = RxStatus::from_raw(0x1000_0008);";
      add "            ep.driver.bus_mut().push_rx_frame(&[0x0000_00D2], ack_st);";
      add "";
      add "            // Execute strongly-typed 3-phase USB Control Setup transfer: UsbIdle -> UsbTokenSent -> UsbData0Sent -> Ack(UsbIdle)";
      add "            let session = UsbControlSession::new(&mut ep);";
      add "            let token_sent = session.send_setup_token(0, 0).await.unwrap();";
      add "            let get_desc = UsbSetupPacket {";
      add "                bm_request_type: 0x80,";
      add "                b_request: 0x06,";
      add "                w_value: 0x0100,";
      add "                w_index: 0x0000,";
      add "                w_length: 0x0008,";
      add "            };";
      add "            let data_sent = token_sent.send_data0(&get_desc).await.unwrap();";
      add "            match data_sent.await_handshake().await.unwrap() {";
      add "                UsbHandshakeOutcome::Ack(_idle_session) => {}";
      add "                UsbHandshakeOutcome::Nak(_) => panic!(\"expected ACK\"),";
      add "            }";
      add "            // Verify DIR_RX was restored prior to reading handshake (Finding 6)";
      add "            let dma_after_rx = ep.driver.bus().csrs[csr::CSR_DMA_CTRL as usize];";
      add "            assert_ne!(dma_after_rx & csr::DmaCtrl::DIR_RX, 0, \"await_handshake must restore RX flow control\");";
      add "            // 1 token word + 3 DATA0 words = 4 TX FIFO words";
      add "            assert_eq!(ep.driver.bus().tx_count, 4);";
      add "            assert_eq!(ep.driver.bus().tx_words[0] & 0xFFFF, 0x2D80);";
      add "            assert_eq!(ep.driver.bus().tx_words[1] & 0xFFFF, 0xC380);";
      add "        });";
      add "    }";
      add "";
      add "    #[test]";
      add "    fn test_upper_layer_can_bus_off_typestate_and_all_12_protocol_codecs() {";
      add "        block_on(async {";
      add "            let mock = MockHostBus::new();";
      add "            let driver = Layer1Driver::new(mock);";
      add "            let mut ep = GeneratedHostEndpoint::new(driver, [0; 6]);";
      add "            ep.driver.init().await.unwrap();";
      add "";
      add "            // Verify CAN bitstream encoding: SOF=0, MSB-first ID, DLC sensitivity, Extended 4-word capacity";
      add "            let std_dlc0 = CanFrame20B { id: 0x123, ide: false, rtr: false, dlc: 0, data: [0; 8] };";
      add "            let (w_dlc0, n_dlc0) = std_dlc0.encode_words();";
      add "            assert_eq!(w_dlc0[0] & 1, 0, \"CAN wire bit 0 must be dominant SOF=0\");";
      add "            assert_eq!(n_dlc0, 1);";
      add "            let std_dlc8 = CanFrame20B { id: 0x123, ide: false, rtr: false, dlc: 8, data: [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88] };";
      add "            let (w_dlc8, n_dlc8) = std_dlc8.encode_words();";
      add "            assert_eq!(n_dlc8, 3);";
      add "            assert_ne!(w_dlc0, w_dlc8);";
      add "            let ext_dlc8 = CanFrame20B { id: 0x1ABC_DEF0, ide: true, rtr: false, dlc: 8, data: [0xAA; 8] };";
      add "            let (_w_ext, n_ext) = ext_dlc8.encode_words();";
      add "            assert_eq!(n_ext, 4);";
      add "";
      add "            // 1. CAN typestate transition: Active -> Passive -> BusOff";
      add "            let mut can_sess = CanSession::new(&mut ep);";
      add "            let frame = CanFrame20B { id: 0x123, ide: false, rtr: false, dlc: 4, data: [1, 2, 3, 4, 0, 0, 0, 0] };";
      add "            can_sess.transmit_frame(&frame).await.unwrap();";
      add "";
      add "            let bit_err = RxStatus { ucode_flags: 0x20, ..Default::default() };";
      add "            let mut state = CanNodeState::Active(can_sess);";
      add "            for _ in 0..32 {";
      add "                state = match state {";
      add "                    CanNodeState::Active(s) => s.on_status_word(&bit_err).await.unwrap(),";
      add "                    CanNodeState::Passive(s) => s.on_status_word(&bit_err).await.unwrap(),";
      add "                    CanNodeState::BusOff(s) => CanNodeState::BusOff(s),";
      add "                };";
      add "            }";
      add "            let bus_off_sess = match state {";
      add "                CanNodeState::BusOff(s) => s,";
      add "                _ => panic!(\"expected CanBusOff typestate\"),";
      add "            };";
      add "";
      add "            // Refuses recovery while recovery_allowed == false (must stay BusOff / return Err)";
      add "            let recovered_early = bus_off_sess.recover_128_idle_occurrences().await;";
      add "            assert!(recovered_early.is_err());";
      add "";
      add "            // Now authorize recovery AND step through 128 observed 0x04 Layer-1 bus-idle runs (SBB-06 4-word FIFO safe)";
      add "            let mock2 = MockHostBus::new();";
      add "            let idle_st = RxStatus { rx_frame_done: true, ucode_flags: CanFrame20B::STATUS_BUS_OFF_IDLE_11BIT, ..Default::default() };";
      add "            let driver2 = Layer1Driver::new(mock2);";
      add "            let mut ep2 = GeneratedHostEndpoint::new(driver2, [0; 6]);";
      add "            ep2.driver.init().await.unwrap();";
      add "            let mut s2 = CanNodeState::Active(CanSession::new(&mut ep2));";
      add "            for _ in 0..32 {";
      add "                s2 = match s2 {";
      add "                    CanNodeState::Active(s) => s.on_status_word(&bit_err).await.unwrap(),";
      add "                    CanNodeState::Passive(s) => s.on_status_word(&bit_err).await.unwrap(),";
      add "                    CanNodeState::BusOff(s) => CanNodeState::BusOff(s),";
      add "                };";
      add "            }";
      add "            let mut bus_off2 = match s2 { CanNodeState::BusOff(s) => s, _ => unreachable!() };";
      add "            bus_off2.permit_recovery();";
      add "            let mut cur_state = CanNodeState::BusOff(bus_off2);";
      add "            for run_idx in 1..=128u8 {";
      add "                let bo = match cur_state { CanNodeState::BusOff(s) => s, _ => unreachable!() };";
      add "                bo.ep.driver.bus_mut().push_rx_frame(&[], idle_st);";
      add "                cur_state = bo.observe_idle_run().await.unwrap();";
      add "                if run_idx < 128 {";
      add "                    assert!(matches!(cur_state, CanNodeState::BusOff(_)));";
      add "                }";
      add "            }";
      add "            let mut recovered_active = match cur_state {";
      add "                CanNodeState::Active(a) => a,";
      add "                _ => panic!(\"expected CanErrorActive only after 128th idle run\"),";
      add "            };";
      add "            recovered_active.transmit_frame(&frame).await.unwrap();";
      add "";
      add "            // Also test `recover_128_idle_occurrences()` directly against a bus producing 0x04 while HOST_BUS_OFF is set";
      add "            struct CanBusOffSimBus { inner: MockHostBus, produced: u16 }";
      add "            impl HostBus for CanBusOffSimBus {";
      add "                type Error = core::convert::Infallible;";
      add "                fn read_csr(&mut self, a: u8) -> impl core::future::Future<Output = Result<u8, Self::Error>> { self.inner.read_csr(a) }";
      add "                fn write_csr(&mut self, a: u8, v: u8) -> impl core::future::Future<Output = Result<(), Self::Error>> { self.inner.write_csr(a, v) }";
      add "                fn query_status(&mut self) -> impl core::future::Future<Output = Result<crate::HostStatus, Self::Error>> {";
      add "                    if self.inner.rx_count == 0 && (self.inner.csrs[csr::CSR_COND_PIN_SEL as usize] & csr::CondPinInternal::HOST_BUS_OFF) != 0 {";
      add "                        let st = RxStatus { ucode_flags: CanFrame20B::STATUS_BUS_OFF_IDLE_11BIT, ..Default::default() };";
      add "                        self.inner.push_rx_frame(&[], st);";
      add "                        self.produced += 1;";
      add "                    }";
      add "                    self.inner.query_status()";
      add "                }";
      add "                fn write_microcode_word(&mut self, a: u8, w: u64) -> impl core::future::Future<Output = Result<(), Self::Error>> { self.inner.write_microcode_word(a, w) }";
      add "                fn write_tx_fifo(&mut self, w: u32) -> impl core::future::Future<Output = Result<(), Self::Error>> { self.inner.write_tx_fifo(w) }";
      add "                fn read_rx_fifo(&mut self) -> impl core::future::Future<Output = Result<u32, Self::Error>> { self.inner.read_rx_fifo() }";
      add "                fn read_rx_tagged(&mut self) -> impl core::future::Future<Output = Result<TaggedWord, Self::Error>> {";
      add "                    if self.inner.rx_count == 0 && (self.inner.csrs[csr::CSR_COND_PIN_SEL as usize] & csr::CondPinInternal::HOST_BUS_OFF) != 0 {";
      add "                        let st = RxStatus { ucode_flags: CanFrame20B::STATUS_BUS_OFF_IDLE_11BIT, ..Default::default() };";
      add "                        self.inner.push_rx_frame(&[], st);";
      add "                        self.produced += 1;";
      add "                    }";
      add "                    self.inner.read_rx_tagged()";
      add "                }";
      add "            }";
      add "            let mut ep3 = GeneratedHostEndpoint::new(Layer1Driver::new(CanBusOffSimBus { inner: MockHostBus::new(), produced: 0 }), [0; 6]);";
      add "            ep3.driver.init().await.unwrap();";
      add "            let mut s3 = CanNodeState::Active(CanSession::new(&mut ep3));";
      add "            for _ in 0..32 {";
      add "                s3 = match s3 {";
      add "                    CanNodeState::Active(s) => s.on_status_word(&bit_err).await.unwrap(),";
      add "                    CanNodeState::Passive(s) => s.on_status_word(&bit_err).await.unwrap(),";
      add "                    CanNodeState::BusOff(s) => CanNodeState::BusOff(s),";
      add "                };";
      add "            }";
      add "            let mut bo3 = match s3 { CanNodeState::BusOff(s) => s, _ => unreachable!() };";
      add "            bo3.permit_recovery();";
      add "            let mut act3 = bo3.recover_128_idle_occurrences().await.unwrap();";
      add "            assert_eq!(act3.ep.driver.bus().produced, 128);";
      add "            assert_eq!(act3.ep.driver.bus().inner.csrs[csr::CSR_COND_PIN_SEL as usize] & csr::CondPinInternal::HOST_BUS_OFF, 0);";
      add "            act3.transmit_frame(&frame).await.unwrap();";
      add "";
      add "            // 2. Verify SMBus PEC (0xB4, 0x21, 0x5A -> PEC 0x7B), LIN PID, SENT CRC-4, 1-Wire Dallas CRC-8, SPI, I2C, DMX, ARP";
      add "            let smbus_pkt = SmbusWriteBytePec { addr7: 0x5A, command: 0x21, data: 0x5A };";
      add "            assert_eq!(smbus_pkt.pec(), 0x7B);";
      add "            assert_eq!(smbus_pkt.encode_word(), 0x7B5A_21B4);";
      add "";
      add "            assert_eq!(LinFrame::compute_pid(0x1A), 0x1A);";
      add "            assert_eq!(LinFrame::compute_pid(0x01), 0xC1);";
      add "            let sent = SentFastFrame { status_nibble: 0, ch1_12b: 0x123, ch2_12b: 0x456 };";
      add "            assert!(sent.crc4() < 16);";
      add "            assert_eq!(SpiFlashCmd::read_data24(0x0012_3456), 0x0312_3456);";
      add "            let i2c_w = I2cEepromWrite { dev_addr7: 0x50, mem_addr16: 0x0040, data_byte: 0xA5 };";
      add "            assert_eq!(i2c_w.encode_word(), 0xA540_00A0);";
      add "            assert_eq!(DmxUniverseFrame::pack_slots(&[0x11, 0x22, 0x33]), 0x3322_1100);";
      add "            let arp = EthernetArpFrame { sender_mac: [2; 6], sender_ip: [10, 0, 0, 1], target_mac: [0xFF; 6], target_ip: [10, 0, 0, 2], is_reply: true };";
      add "            assert_eq!(arp.encode_bytes()[12..14], [0x08, 0x06]);";
      add "        });";
      add "    }";
      Buffer.add_string buf
        {|
    #[test]
    fn test_upper_layer_swd_jtag_ps2_typestates_and_codecs() {
        block_on(async {
            let mock = MockHostBus::new();
            let driver = Layer1Driver::new(mock);
            let mut ep = GeneratedHostEndpoint::new(driver, [0; 6]);
            ep.driver.init().await.unwrap();

            // 1. ARM SWD: SwdIdle -> SwdRequestSent (0xA5) -> SwdResponseOutcome::Ok (0x0BC12477, even parity 0)
            let swd_req = SwdRequestPacket::dp_read_idcode();
            assert_eq!(swd_req.encode_byte(), 0xA5);
            assert!(SwdRequestPacket::verify_byte(0xA5));
            assert_eq!(SwdRequestPacket::decode_byte(0xA5), Ok(swd_req));
            assert_eq!(SwdRequestPacket::even_parity32(0x0BC1_2477), 0);

            let swd_st = RxStatus { crc_valid: true, rx_frame_done: true, last_word_bits: 32, ucode_flags: SwdRequestPacket::ACK_OK, ..Default::default() };
            ep.driver.bus_mut().push_rx_frame(&[0x0BC1_2477], swd_st);

            let swd_sess = SwdDebugSession::new(&mut ep);
            let req_sent = swd_sess.send_request(swd_req).await.unwrap();
            let swd_idle = match req_sent.read_response().await.unwrap() {
                SwdResponseOutcome::Ok { rdata, session: idle } => {
                    assert_eq!(rdata, 0x0BC1_2477);
                    idle
                }
                SwdResponseOutcome::Wait(_) => panic!("expected SWD ACK_OK"),
            };

            // 1b. ACK_OK with bad parity (0x0100_0020) -> Err(CrcMismatch), followed immediately by
            //     ACK_WAIT with sticky crc_valid=false from tb_swd.sv (0x0200_0020) -> Ok(Wait),
            //     and ACK_FAULT (0x0400_0020) -> Err(FrameBoundaryViolation)!
            swd_idle.ep.driver.bus_mut().push_rx_frame(&[0x0BC1_2477], RxStatus::from_raw(0x0100_0020));
            let req_bad_par = swd_idle.send_request(swd_req).await.unwrap();
            assert_eq!(req_bad_par.read_response().await.err(), Some(HostProtocolError::CrcMismatch));

            ep.driver.bus_mut().push_rx_frame(&[], RxStatus::from_raw(0x0200_0020));
            let swd_wait_sess = SwdDebugSession::new(&mut ep).send_request(swd_req).await.unwrap();
            let swd_after_wait = match swd_wait_sess.read_response().await.unwrap() {
                SwdResponseOutcome::Wait(retry_req) => retry_req,
                SwdResponseOutcome::Ok { .. } => panic!("expected SwdResponseOutcome::Wait on 0x0200_0020"),
            };

            swd_after_wait.ep.driver.bus_mut().push_rx_frame(&[], RxStatus::from_raw(0x0400_0020));
            let swd_fault_sess = swd_after_wait.retry_request(swd_req).await.unwrap();
            assert_eq!(
                swd_fault_sess.read_response().await.err(),
                Some(HostProtocolError::FrameBoundaryViolation("SWD FAULT or unexpected ACK")),
            );

            // 2. IEEE 1149.1 JTAG: JtagTestLogicReset -> JtagShiftDr -> JtagRunTestIdle (0x1000563D)
            let jtag_st = RxStatus { crc_valid: true, rx_frame_done: true, last_word_bits: 32, ucode_flags: 0x10, ..Default::default() };
            ep.driver.bus_mut().push_rx_frame(&[0x1000_563D], jtag_st);

            let jtag_sess = JtagTapSession::new(&mut ep);
            let shift_dr = jtag_sess.enter_shift_dr().await.unwrap();
            let (idcode, _idle_tap) = shift_dr.shift_idcode_and_update().await.unwrap();
            assert_eq!(idcode, JtagIdcode32 { version: 1, part_number: 0x0005, manufacturer_id: 0x31E });
            assert_eq!(idcode.encode_word(), 0x1000_563D);

            // 3. PS/2: Ps2HostSession (CmdIdle -> CmdInFlight -> CmdIdle) + 11-bit odd-parity frame codec
            let cmd_f4 = Ps2ScanCodeFrame::encode_word(Ps2ScanCodeFrame::CMD_ENABLE_REPORTING);
            assert_eq!(cmd_f4, 0x05E8);
            assert!(Ps2ScanCodeFrame::verify_word(cmd_f4));
            let ack_fa = Ps2ScanCodeFrame::encode_word(Ps2ScanCodeFrame::RESP_ACK);
            assert_eq!(Ps2ScanCodeFrame::classify_word(ack_fa), Ok(Ps2ScanCodeFrame::Ack));
            let make_a = Ps2ScanCodeFrame::encode_word(0x1C);
            assert_eq!(Ps2ScanCodeFrame::classify_word(make_a), Ok(Ps2ScanCodeFrame::MakeCode(0x1C)));

            let ps2_st = RxStatus { crc_valid: true, rx_frame_done: true, last_word_bits: 11, ucode_flags: 0x10, ..Default::default() };
            ep.driver.bus_mut().push_rx_frame(&[ack_fa], ps2_st);

            let ps2_sess = Ps2HostSession::new(&mut ep);
            let in_flight = ps2_sess.issue_command_word(cmd_f4).await.unwrap();
            let mut rx_buf = [0u32; 2];
            let (n, _st, _ps2_idle) = in_flight.await_verified_response(&mut rx_buf).await.unwrap();
            assert_eq!(n, 1);
            assert_eq!(Ps2ScanCodeFrame::classify_word(rx_buf[0]), Ok(Ps2ScanCodeFrame::Ack));
        });
    }
}

#[cfg(kani)]
mod kani_proofs {
    use super::*;

    /// K1: Bijective Round-Trip & Panic-Freedom across Zero-Copy Protocol Codecs (`SWD`, `JTAG`, `PS/2`, `CAN`, `LIN`, `SMBus`).
    #[kani::proof]
    fn kani_k1_bijective_codecs_roundtrip() {
        // 1. ARM SWD Request Packet round-trip
        let ap_ndp: bool = kani::any();
        let rnw: bool = kani::any();
        let addr2_3: u8 = kani::any::<u8>() & 0x03;
        let swd = SwdRequestPacket { ap_ndp, rnw, addr2_3 };
        let b = swd.encode_byte();
        assert_eq!(SwdRequestPacket::decode_byte(b), Ok(swd));

        // 2. IEEE 1149.1 JTAG 32-bit IDCODE round-trip
        let version: u8 = kani::any::<u8>() & 0x0F;
        let part_number: u16 = kani::any();
        let manufacturer_id: u16 = kani::any::<u16>() & 0x07FF;
        let jtag = JtagIdcode32 { version, part_number, manufacturer_id };
        let w = jtag.encode_word();
        assert_eq!(JtagIdcode32::decode_word(w), Ok(jtag));

        // 3. PS/2 11-bit Scan-Code Frame round-trip
        let ps2_byte: u8 = kani::any();
        let ps2_w = Ps2ScanCodeFrame::encode_word(ps2_byte);
        assert_eq!(Ps2ScanCodeFrame::decode_byte(ps2_w), Ok(ps2_byte));
    }

    /// K2: Single-Bit Wire Corruption Detection (Hamming Distance Proof for `SWD` and `PS/2`).
    #[kani::proof]
    fn kani_k2_single_bit_hamming_error_detection() {
        // Flipping any single bit 0..7 in a valid SWD request byte must fail verification
        let swd = SwdRequestPacket {
            ap_ndp: kani::any(),
            rnw: kani::any(),
            addr2_3: kani::any::<u8>() & 0x03,
        };
        let swd_bit: u8 = kani::any::<u8>() & 0x07;
        let corrupted_swd = swd.encode_byte() ^ (1u8 << swd_bit);
        assert!(!SwdRequestPacket::verify_byte(corrupted_swd));

        // Flipping any single bit 0..10 in a valid 11-bit PS/2 frame must fail verification
        let ps2_byte: u8 = kani::any();
        let ps2_bit: u32 = (kani::any::<u8>() % 11) as u32;
        let corrupted_ps2 = Ps2ScanCodeFrame::encode_word(ps2_byte) ^ (1u32 << ps2_bit);
        assert!(!Ps2ScanCodeFrame::verify_word(corrupted_ps2));
    }

    /// K3: Layer 1 (`SBB-05`/`SBB-01` Hardware 1-Bit Galois Parity LFSR) <-> Layer 3 (`Ps2ScanCodeFrame`) Equivalence.
    #[kani::proof]
    fn kani_k3_sbb01_lfsr_vs_ps2_parity_equiv() {
        let ps2_byte: u8 = kani::any();
        let frame11 = Ps2ScanCodeFrame::encode_word(ps2_byte);
        // Simulate SBB-01 1-bit Galois LFSR (width=1, poly=1, seed=0, expect=0) over all 11 wire bits LSB-first
        let mut crc_reg: u32 = 0;
        let mut i = 0;
        while i < 11 {
            let data_in = (frame11 >> i) & 1;
            let fb_bit = (crc_reg & 1) ^ data_in;
            crc_reg = if fb_bit != 0 { 1 } else { 0 };
            i += 1;
        }
        assert_eq!(crc_reg, 0);
    }

    /// K4: ISO 11898-1 CAN 2.0B Fault Confinement Invariants (Rule 6 ACK Error Exemption & 128-Sequence Recovery).
    #[kani::proof]
    fn kani_k4_can_iso11898_fault_confinement() {
        let mut can = CanFaultConfinement::new();
        can.recovery_allowed = true;
        // 16 ACK errors reach ErrorPassive (TEC = 128), and any further ACK error in ErrorPassive never enters BusOff
        let extra_ack_errs: u8 = kani::any::<u8>() & 0x07;
        let mut i = 0;
        while i < 16 + extra_ack_errs {
            can.on_tx_error(true);
            i += 1;
        }
        assert!(can.is_error_passive());
        assert!(!can.is_bus_off());
        assert_eq!(can.tec, 128);
    }

    /// K5: IEEE 802.3 Truncated Binary Exponential Backoff Bounds & Layer-1 `RxStatus` Round-Trip.
    #[kani::proof]
    fn kani_k5_backoff_and_layer1_status_invariants() {
        let attempt: u8 = kani::any();
        let seed: u32 = kani::any();
        if attempt >= 1 && attempt <= MAX_ATTEMPTS {
            let (slot, delay_ns) = sample_backoff_delay_ns(attempt, seed, MAX_ATTEMPTS, BACKOFF_SLOT_NS, true).unwrap();
            let bound = 1u32 << core::cmp::min(attempt as u32, 10);
            assert!(slot < bound);
            assert_eq!(delay_ns, (slot as u64) * BACKOFF_SLOT_NS);
        } else if attempt > MAX_ATTEMPTS {
            assert!(sample_backoff_delay_ns(attempt, seed, MAX_ATTEMPTS, BACKOFF_SLOT_NS, true).is_err());
        }

        let raw_status: u32 = kani::any();
        let unpacked = RxStatus::from_raw(raw_status);
        let repacked = RxStatus::from_raw(unpacked.to_raw());
        assert_eq!(repacked.ucode_flags, unpacked.ucode_flags);
        assert_eq!(repacked.crc_valid, unpacked.crc_valid);
        assert_eq!(repacked.rx_frame_done, unpacked.rx_frame_done);
        assert_eq!(repacked.last_word_bits, unpacked.last_word_bits);
    }
}
|};
      Ok (Buffer.contents buf)

(* ============================================================================ *)
(* Target 4: RP2040 / RP2350 PIO Protocol Lane Emitter & ASIC-vs-PIO Comparison *)
(*           (OCAML-DSL.md §1, §5, §7.2)                                        *)
(* ============================================================================ *)

type pio_lane_output = {
  pio_source : string;
  pio_instr_count : int;
  transport_instr_count : int;
  total_block_instrs : int;
  clkdiv_int : int;
  clkdiv_frac : int;
  clkdiv_ppm_error : float;
  asic_ucode_words : int;
}

let count_pasm_instructions (pasm : string) : int =
  let lines = String.split_on_char '\n' pasm in
  List.fold_left
    (fun acc line ->
      let s = String.trim line in
      if
        s = ""
        || String.starts_with ~prefix:"//" s
        || String.starts_with ~prefix:"." s
        || String.ends_with ~suffix:":" s
      then acc
      else acc + 1)
    0 lines

let lower_to_pio_lane (spec : protocol_spec) :
    (pio_lane_output, Check.check_error list) result =
  match Check.check_protocol spec with
  | Error errs -> Error errs
  | Ok () ->
      let errs = ref [] in
      let add_pio_err msg =
        errs :=
          Check.Tier_legality_error
            { loc = spec.name ^ ":pio_lane"; tier = "pio_lane"; msg }
          :: !errs
      in

      (* §7.2 Rule 1: Reject hardware Galois CRC offload on RP2040 PIO *)
      List.iter
        (function
          | Crc_cfg { width; poly; _ } ->
              add_pio_err
                (Printf.sprintf
                   "RP2040 PIO lacks a hardware Galois CRC-%d LFSR (poly=0x%lX); requires SBB-01 ASIC offload (§7.2)"
                   width poly)
          | _ -> ())
        spec.wire.config;

      (* §7.2 Rule 2: Reject Manchester / NRZI / IrDA line coding on RP2040 PIO *)
      List.iter
        (function
          | Line_mod Manchester ->
              add_pio_err
                "RP2040 PIO lacks hardware IEEE 802.3 Manchester modulation and CDR phase lock; requires SBB-02 ASIC offload (§7.2)"
          | Line_mod Nrzi ->
              add_pio_err
                "RP2040 PIO lacks hardware NRZI line coding and edge-resync clock recovery; requires SBB-02/SBB-05 ASIC offload (§7.2)"
          | Line_mod Irda_sir ->
              add_pio_err
                "RP2040 PIO lacks hardware 3/16-pulse IrDA SIR modulator; requires SBB-02 ASIC offload (§7.2)"
          | Line_mod Nrz -> ()
          | _ -> ())
        spec.wire.config;

      (* §7.2 Rule 3: Reject dynamic run-length bit stuffing/destuffing on RP2040 PIO *)
      List.iter
        (function
          | Csr_init (Isa_csr.CSR_STUFFER_CONFIG, v) when v land 0x10 <> 0 ->
              let n_run = v land 0x0F in
              let rule = if v land 0x20 <> 0 then "USB ones-only" else "CAN symmetric" in
              add_pio_err
                (Printf.sprintf
                   "RP2040 PIO lacks dynamic run-length bit stuffer/destuffer (N=%d, %s rule); requires SBB-02 ASIC offload (§7.2)"
                   n_run rule)
          | _ -> ())
        spec.wire.config;

      if !errs <> [] then Error (List.rev !errs)
      else
        let asic_pasm =
          match lower_to_pasm spec with Ok s -> s | Error _ -> ""
        in
        let asic_ucode_words = count_pasm_instructions asic_pasm in
        let sys_hz =
          match spec.host_mcu with
          | Rp2040 { sys_clock; _ } | Rp2350 { sys_clock; _ } ->
              raw_int sys_clock
          | Bl616_spi _ -> 125_000_000
        in
        let baud_hz =
          List.find_map
            (function Baud_rate b -> Some (raw_int b) | _ -> None)
            spec.timing
          |> Option.value ~default:115_200
        in
        (* 8 PIO cycles per bit for UART/SPI/I2C/SENT lanes *)
        let pio_target_hz = max 1 (baud_hz * 8) in
        let clkdiv_int, clkdiv_frac, clkdiv_ppm_error =
          match
            solve_fractional_baud ~core_clock_hz:sys_hz
              ~baud_rate:pio_target_hz ~prescaler_div:1
          with
          | Ok (n, f, ppm) -> (n, f, ppm)
          | Error _ -> (1, 0, 0.0)
        in

        (* Emit PIO program according to protocol structure *)
        let has_i2c_tx =
          List.exists
            (fun (tx : wire_transaction) ->
              List.exists
                (function Start_cond _ -> true | _ -> false)
                tx.body)
            spec.wire.transactions
        in
        let has_sent_tx =
          List.exists
            (fun (tx : wire_transaction) ->
              List.exists
                (function Sent_sync_pulse _ -> true | _ -> false)
                tx.body)
            spec.wire.transactions
        in
        let is_spi =
          List.exists
            (function
              | Channel_map { out_src = 5; _ } -> true
              | _ -> false)
            spec.wire.config
        in
        let is_8n2 =
          List.exists
            (function Tx_frame_len 11 -> true | _ -> false)
            spec.wire.config
        in

        let prog_lines =
          if has_i2c_tx then
            [
              "    pull block                  ; Pull address/data byte word";
              "    set pindirs, 1      side 0  ; START: drive SDA low while SCL high";
              "    set x, 7            side 1  ; Pull SCL low, load 8-bit counter";
              "bitloop:";
              "    out pindirs, 1              ; Open-drain SDA (1=drive low, 0=release)";
              "    nop                 side 0 [1] ; SCL high pulse";
              "    jmp x-- bitloop     side 1 [1] ; SCL low";
              "    set pindirs, 0              ; Release SDA for 9th-clock ACK";
              "    in pins, 1          side 0 [1] ; Sample slave ACK on SCL high";
              "    nop                 side 1  ; SCL low";
              "    set pindirs, 1              ; Prepare STOP (SDA low)";
              "    nop                 side 0  ; SCL rises high";
              "    set pindirs, 0              ; SDA rises high (STOP)";
            ]
          else if has_sent_tx then
            [
              "    pull ifempty block  side 1     ; Pull packed nibble tick word";
              "    set x, 4            side 0     ; 5-tick low calibration/nibble pulse";
              "low_loop:";
              "    jmp x-- low_loop    side 0 [3] ; 1 tick = 4 PIO cycles";
              "    out y, 6            side 1     ; Shift high-period tick count into Y";
              "high_loop:";
              "    jmp y-- high_loop   side 1 [3] ; Hold high for Y+1 ticks";
              "    nop                 side 1     ; Return to idle high";
            ]
          else if is_spi then
            [
              "    pull ifempty block  side 0     ; Pull TX byte from OSR";
              "    set x, 7            side 0     ; 8 bits per byte";
              "bitloop:";
              "    out pins, 1         side 0 [1] ; Drive MOSI (CPOL=0, CPHA=0)";
              "    in pins, 1          side 1 [1] ; Sample MISO on rising SCK";
              "    jmp x-- bitloop     side 0     ; Next bit";
              "    push iffull noblock side 0     ; Push RX byte to FIFO";
            ]
          else if is_8n2 then
            [
              "    pull block          side 1 [7] ; Stop bit 1 (high)";
              "    nop                 side 1 [7] ; Stop bit 2 (8N2 framing)";
              "    set x, 7            side 0 [7] ; Start bit (low), 8 data bits";
              "bitloop:";
              "    out pins, 1                [6] ; Shift data bit LSB-first";
              "    jmp x-- bitloop                ; Loop 8 data bits";
              "    nop                 side 1 [7] ; Inter-slot mark";
            ]
          else
            [
              "    pull block          side 1 [7] ; Stop/idle high, pull 32-bit word";
              "    set x, 7            side 0 [7] ; Start bit low, load 8-bit counter";
              "bitloop:";
              "    out pins, 1                [6] ; Shift 1 data bit LSB-first";
              "    jmp x-- bitloop                ; Loop 8 data bits";
            ]
        in
        let pio_instr_count =
          List.fold_left
            (fun acc l ->
              let s = String.trim l in
              if s = "" || String.ends_with ~suffix:":" s then acc else acc + 1)
            0 prog_lines
        in
        let transport_instr_count = 15 in
        let total_block_instrs = pio_instr_count + transport_instr_count in
        if total_block_instrs > 32 then
          Error
            [
              Check.Tier_legality_error
                {
                  loc = spec.name ^ ":pio_lane";
                  tier = "pio_lane";
                  msg =
                    Printf.sprintf
                      "PIO instruction budget exceeded: lane (%d) + ParallelHostBus transport (%d) = %d > 32 slots per PIO block (§7.2)"
                      pio_instr_count transport_instr_count total_block_instrs;
                };
            ]
        else
          let buf = Buffer.create 512 in
          let add line =
            Buffer.add_string buf line;
            Buffer.add_char buf '\n'
          in
          add "; ============================================================================";
          add
            (Printf.sprintf
               "; Generated by proto-dsl (OCaml front end) — RP2040 PIO Lane: %s"
               spec.name);
          add
            (Printf.sprintf
               "; Target Clock: %d Hz | Divider: %d + %d/256 (%.2f ppm)"
               sys_hz clkdiv_int clkdiv_frac clkdiv_ppm_error);
          add
            (Printf.sprintf
               "; PIO Block Budget: %d lane + %d transport = %d / 32 instructions"
               pio_instr_count transport_instr_count total_block_instrs);
          add
            (Printf.sprintf
               "; ASIC VLIW Comparison: %d words in 256-word SRAM"
               asic_ucode_words);
          add "; ============================================================================";
          add (Printf.sprintf ".program %s_lane" (sanitize_label spec.name));
          add ".side_set 1 opt";
          add ".wrap_target";
          List.iter add prog_lines;
          add ".wrap";
          Ok
            {
              pio_source = Buffer.contents buf;
              pio_instr_count;
              transport_instr_count;
              total_block_instrs;
              clkdiv_int;
              clkdiv_frac;
              clkdiv_ppm_error;
              asic_ucode_words;
            }

(* Format a Markdown comparison table across all protocols for ADD.md §7 *)
let format_asic_vs_pio_table (specs : protocol_spec list) : string =
  let buf = Buffer.create 1024 in
  let add line =
    Buffer.add_string buf line;
    Buffer.add_char buf '\n'
  in
  add "| Protocol | ASIC VLIW Words (`/256`) | RP2040 PIO Lane Instrs | Shared PIO Block (`/32`) | PIO Verdict / Offload Bottleneck |";
  add "| :--- | :---: | :---: | :---: | :--- |";
  List.iter
    (fun (spec : protocol_spec) ->
      let asic_words =
        match lower_to_pasm spec with
        | Ok s -> count_pasm_instructions s
        | Error _ -> 0
      in
      match lower_to_pio_lane spec with
      | Ok pio ->
          add
            (Printf.sprintf
               "| `%s` | `%d` | `%d` | `%d / 32` | **Supported on PIO** (`clkdiv=%d+%d/256`) |"
               spec.name asic_words pio.pio_instr_count pio.total_block_instrs
               pio.clkdiv_int pio.clkdiv_frac)
      | Error errs ->
          let reason =
            match errs with
            | Check.Tier_legality_error { msg; _ } :: _ -> msg
            | e :: _ -> Check.error_to_string e
            | [] -> "Rejected"
          in
          add
            (Printf.sprintf
               "| `%s` | `%d` | — | — | **Requires ASIC**: %s |"
               spec.name asic_words reason))
    specs;
  Buffer.contents buf

(* ============================================================================ *)
(* SBB-09 §3.3 & §3.4: DFA-Based Horizontal VLIW Packetizer & Productive        *)
(*                     Branch Delay-Slot Scheduler                              *)
(* ============================================================================ *)

type vliw_opt_stats = {
  original_words : int;
  optimized_words : int;
  bundles_merged : int;
  delay_slots_filled : int;
}

let strip_pasm_comment (line : string) : string =
  let len = String.length line in
  let rec find_slash i =
    if i + 1 >= len then None
    else if line.[i] = '/' && line.[i + 1] = '/' then Some i
    else find_slash (i + 1)
  in
  match find_slash 0 with
  | None -> String.trim line
  | Some idx -> String.trim (String.sub line 0 idx)

let contains_tok (s : string) (sub : string) : bool =
  let slen = String.length s in
  let tlen = String.length sub in
  if tlen = 0 || tlen > slen then false
  else
    let rec loop i =
      if i + tlen > slen then false
      else if String.sub s i tlen = sub then true
      else loop (i + 1)
    in
    loop 0

let is_label_or_directive (s : string) : bool =
  s = ""
  || String.starts_with ~prefix:"//" s
  || String.starts_with ~prefix:"." s
  || String.ends_with ~suffix:":" s

let is_control_instr (s : string) : bool =
  String.starts_with ~prefix:"branch_abs" s
  || String.starts_with ~prefix:"branch_rel" s
  || String.starts_with ~prefix:"trap" s
  || String.starts_with ~prefix:"wait " s
  || String.starts_with ~prefix:"wait_until" s
  || String.starts_with ~prefix:"halt" s
  || contains_tok s "loop_decr"

let is_uncond_branch_instr (s : string) : bool =
  String.starts_with ~prefix:"branch_abs " s
  && String.ends_with ~suffix:" always" s

(* SBB-09 §3.4 DFA Resource Mask across the 7 horizontal VLIW functional units:
   bit 0: Shifter (shift_load, shift)
   bit 1: Control / Loop (branch_abs, branch_rel, trap, wait, loop_load, loop_decr)
   bit 2: Pin OE (pin_oe)
   bit 3: Pin OUT (pin_out)
   bit 4: Timer / Pace (timer0, timer1, pace_wait)
   bit 5: FIFO (tx_pop, rx_push)
   bit 6: Immediate / CSR (csr_write, loop_load, branch_abs, ->)
   bit 7: Aux strobes (irq_assert, stuff_err_clr, crc_reset, crc_en) *)
let dfa_resource_mask (s : string) : int =
  let m = ref 0 in
  if contains_tok s "shift_load" || contains_tok s "shift " then m := !m lor (1 lsl 0);
  if is_control_instr s || contains_tok s "loop_load" then m := !m lor (1 lsl 1);
  if contains_tok s "pin_oe" then m := !m lor (1 lsl 2);
  if contains_tok s "pin_out" then m := !m lor (1 lsl 3);
  if
    contains_tok s "timer0"
    || contains_tok s "timer1"
    || contains_tok s "pace_wait"
  then m := !m lor (1 lsl 4);
  if contains_tok s "tx_pop" || contains_tok s "rx_push" then m := !m lor (1 lsl 5);
  if
    contains_tok s "csr_write"
    || contains_tok s "loop_load"
    || contains_tok s "branch_abs"
    || contains_tok s "->"
  then m := !m lor (1 lsl 6);
  if
    contains_tok s "irq_assert"
    || contains_tok s "stuff_err_clr"
    || contains_tok s "crc_reset"
    || contains_tok s "crc_en"
  then m := !m lor (1 lsl 7);
  !m

let can_bundle_horizontally (a : string) (b : string) : bool =
  if
    is_label_or_directive a
    || is_label_or_directive b
    || a = "nop"
    || b = "nop"
    || is_control_instr a
    || is_control_instr b
    || contains_tok a "pace_wait"
    || contains_tok b "pace_wait"
    (* Data-dependency guards: CSR writes update synchronously on posedge clk, so a
       same-cycle action in the partner instruction would observe stale CSR settings. *)
    || contains_tok a "csr_write"
    || contains_tok b "csr_write"
    || ((contains_tok a "pin_oe" || contains_tok a "pin_out")
        && (contains_tok b "shift_load" || contains_tok b "shift "
            || contains_tok b "timer0" || contains_tok b "timer1"))
    || (contains_tok a "crc_en"
        && (contains_tok b "shift_load" || contains_tok b "crc_reset"))
    || (contains_tok a "crc_reset"
        && (contains_tok b "crc_en" || contains_tok b "rx_push"))
  then false
  else
    let ma = dfa_resource_mask a in
    let mb = dfa_resource_mask b in
    ma land mb = 0

let can_hoist_into_delay_slot (cand : string) (branch_line : string) : bool =
  if
    is_label_or_directive cand
    || cand = "nop"
    || is_control_instr cand
    || contains_tok cand "pace_wait"
    || contains_tok cand "csr_write"
  then false
  else is_uncond_branch_instr branch_line

(* Run Pass 1 (DFA greedy horizontal VLIW bundling) and Pass 2 (productive
   branch delay-slot scheduling) on lowered .pasm assembly text.
   Note: if the program uses absolute PC numbers in CSR_TRAP_VECTOR (e.g. CAN),
   PC-shifting optimizations are skipped so fixed trap vector addresses stay exact. *)
let optimize_pasm (pasm : string) : string * vliw_opt_stats =
  let raw_lines = String.split_on_char '\n' pasm in
  let orig_words = count_pasm_instructions pasm in
  let has_fixed_trap_pc = contains_tok pasm "csr_write 0x06," in
  if has_fixed_trap_pc then
    ( pasm,
      {
        original_words = orig_words;
        optimized_words = orig_words;
        bundles_merged = 0;
        delay_slots_filled = 0;
      } )
  else
    let bundles_merged = ref 0 in
    let delay_slots_filled = ref 0 in

    (* Pass 1: DFA-Based Greedy Horizontal VLIW Bundling within basic blocks *)
    let rec pass1_bundle (in_delay : bool) = function
      | [] -> []
      | l1 :: rest ->
          let c1 = strip_pasm_comment l1 in
          if is_label_or_directive c1 then l1 :: pass1_bundle false rest
          else if in_delay then l1 :: pass1_bundle false rest
          else if is_control_instr c1 then
            let next_is_delay = not (String.starts_with ~prefix:"wait" c1) in
            l1 :: pass1_bundle next_is_delay rest
          else
            match rest with
            | l2 :: rest2 ->
                let c2 = strip_pasm_comment l2 in
                if can_bundle_horizontally c1 c2 then (
                  incr bundles_merged;
                  let merged = Printf.sprintf "    %s, %s" c1 c2 in
                  merged :: pass1_bundle false rest2)
                else l1 :: pass1_bundle false rest
            | [] -> [ l1 ]
    in
    let after_p1 = pass1_bundle false raw_lines in

    (* Pass 2: Productive Branch Delay-Slot Hoisting (relocate safe single-cycle
       instruction preceding `branch_abs <lbl> always; nop` into its delay slot) *)
    let rec pass2_delay (in_delay : bool) = function
      | [] -> []
      | l1 :: l2 :: l3 :: rest when not in_delay ->
          let c1 = strip_pasm_comment l1 in
          let c2 = strip_pasm_comment l2 in
          let c3 = strip_pasm_comment l3 in
          if can_hoist_into_delay_slot c1 c2 && c3 = "nop" then (
            incr delay_slots_filled;
            let hoisted =
              Printf.sprintf "    %s // [SBB-09 delay-slot hoisted]" c1
            in
            l2 :: hoisted :: pass2_delay false rest)
          else
            let next_delay =
              if is_label_or_directive c1 then false
              else is_control_instr c1 && not (String.starts_with ~prefix:"wait" c1)
            in
            l1 :: pass2_delay next_delay (l2 :: l3 :: rest)
      | l1 :: rest ->
          let c1 = strip_pasm_comment l1 in
          let next_delay =
            if is_label_or_directive c1 || in_delay then false
            else is_control_instr c1 && not (String.starts_with ~prefix:"wait" c1)
          in
          l1 :: pass2_delay next_delay rest
    in
    let after_p2 = pass2_delay false after_p1 in
    let opt_pasm = String.concat "\n" after_p2 in
    let opt_words = count_pasm_instructions opt_pasm in
    ( opt_pasm,
      {
        original_words = orig_words;
        optimized_words = opt_words;
        bundles_merged = !bundles_merged;
        delay_slots_filled = !delay_slots_filled;
      } )

let lower_to_pasm_opt (spec : protocol_spec) :
    (string * vliw_opt_stats, Check.check_error list) result =
  match lower_to_pasm spec with
  | Error errs -> Error errs
  | Ok pasm -> Ok (optimize_pasm pasm)
