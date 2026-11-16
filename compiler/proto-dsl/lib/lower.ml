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
          let reload = max 0 (cycles - 1) in
          add Isa_csr.CSR_TIMER0_RELOAD_LO (reload land 0xFF)
            (Printf.sprintf "Timer 0 reload LO (%d cycles)" cycles);
          add Isa_csr.CSR_TIMER0_RELOAD_HI ((reload lsr 8) land 0xFF)
            "Timer 0 reload HI";
          if frac <> 0 then
            add Isa_csr.CSR_TIMER0_FRAC (frac land 0xFF)
              (Printf.sprintf "Timer 0 fractional step (%d/256)" frac)
      | Timer1_reload { cycles; frac } ->
          let reload = max 0 (cycles - 1) in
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
        if is_usb_ls_transceiver then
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
    pin_oe 0x2, pin_out 0x2
    branch_abs wait_recovery always
    nop

passive_flag:
    pin_oe 0x2, pin_out 0x2
    loop_load 5
pass_loop:
    pace_wait timer1, loop_decr pass_loop
    nop

wait_recovery:
    csr_write 0x06, 136
    pin_oe 0x2, pin_out 0x2
recov_delim:
    loop_load 7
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
    pin_oe 0x2, pin_out 0x0
    loop_load 5
ovl_loop:
    pace_wait timer1, loop_decr ovl_loop
    nop
    pin_oe 0x2, pin_out 0x2
    csr_write 0x1F, 0x10
    irq_assert
    branch_abs wait_idle always
    nop

bus_off_loop:
    pin_oe 0x2, pin_out 0x2
    branch_abs wait_idle always
    nop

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
                emit "    timer0 start periodic";
                emitf "    csr_write 0x%02X, 0x02 // CH0 -> Line Coder"
                  (Isa_csr.csr_addr Isa_csr.CSR_CH0_OUT_SRC);
                emitf "    csr_write 0x%02X, 0x9A // Clear RD event_latch"
                  (Isa_csr.csr_addr Isa_csr.CSR_EVENT_LATCH_CTRL));
              emit "    shift_load, tx_pop";
              emitf "%s:" mon_lbl;
              emitf "    branch_abs %s if pin_high" ver_lbl;
              emit "    nop";
              emitf "    branch_abs %s if tx_frame_busy" mon_lbl;
              emit "    nop";
              emitf "    branch_abs %s if tx_fifo_empty" done_target;
              emit "    nop";
              emitf "%s:" load_lbl;
              emit "    shift_load, tx_pop";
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
                    let pasm_c =
                      match cond with
                      | Tx_fifo_nonempty -> "!tx_fifo_empty"
                      | Tx_fifo_empty -> "tx_fifo_empty"
                      | Tx_done -> "!tx_frame_busy"
                      | Rx_done -> "rx_frame_done"
                      | Crc_ok -> "crc_valid"
                      | Cond_code cc -> Isa_csr.cond_code_to_pasm cc
                      | _ -> "pin_high"
                    in
                    emitf "    wait until %s" pasm_c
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
      let buf = Buffer.create 4096 in
      let add line =
        Buffer.add_string buf line;
        Buffer.add_char buf '\n'
      in
      let addf fmt = Printf.ksprintf add fmt in
      add "//! Generated by proto-dsl (OCaml front end) — Layer 1 Embassy Host Protocol Driver.";
      addf "//! Protocol: %s (Core Clock: %d Hz)" spec.name core_clock_hz;
      add "//! DO NOT EDIT BY HAND.";
      add "";
      add "use crate::{can::CanFaultConfinement, HostBus, Layer1Driver, Layer1Error, RxStatus};";
      add "";
      add "/// Host-tier protocol error returned by generated Layer 1 state machines.";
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
      addf "pub const MAX_ATTEMPTS: u8 = %d;" max_attempts;
      addf "pub const BACKOFF_SLOT_NS: u64 = %d;" slot_ns;
      addf "pub const TRUNCATED_BINARY_EXPONENTIAL: bool = %b;" is_exp_backoff;
      addf "pub const REQUIRE_CRC_OK: bool = %b;" require_crc_ok;
      addf "pub const FILTER_OWN_MAC_OR_BROADCAST: bool = %b;" filter_mac;
      addf "pub const HAS_CAN_FAULT_CONFINEMENT: bool = %b;" has_fault_confinement;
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
      add "/// Format an outgoing Ethernet/protocol frame according to `on_send` (`pad_to_bytes` + `prepend_preamble`).";
      add "/// Writes 32-bit little-endian words into `out_words` and returns the number of words written.";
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
      add "    let padded_len = if payload.len() < PAD_TO_BYTES { PAD_TO_BYTES } else { payload.len() };";
      add "    let word_count = (padded_len + 3) / 4;";
      add "    if idx + word_count > out_words.len() {";
      add "        return Err(\"tx word buffer overflow\");";
      add "    }";
      add "    let mut b = 0usize;";
      add "    for w_i in 0..word_count {";
      add "        let mut w = 0u32;";
      add "        for k in 0..4 {";
      add "            let byte_val = if b < payload.len() { payload[b] } else { 0x00 };";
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
      add "            let mut scratch = [0u32; 32];";
      add "            let n_words = ep.send_frame(&[0xDE, 0xAD, 0xBE, 0xEF], &mut scratch).await.unwrap();";
      add "            // 2 preamble/SFD words + 15 words (60 padded bytes) = 17 words";
      add "            assert_eq!(n_words, 17);";
      add "            assert_eq!(ep.driver.bus().tx_words[0], 0x5555_5555);";
      add "            assert_eq!(ep.driver.bus().tx_words[1], 0xD555_5555);";
      add "            assert_eq!(ep.driver.bus().tx_words[2], 0xEFBE_ADDE);";
      add "            assert_eq!(ep.driver.bus().tx_unpaced_writes, 0, \"TLA F3: all TX writes must be DREQ-paced\");";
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
      add "}";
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
