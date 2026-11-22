(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/proto.ml                                        *)
(* Description: Public EDSL facade (`let open Proto in ...`) matching           *)
(*              OCAML-DSL.md §6.                                                *)
(* ============================================================================ *)

include Units
include Ast
module Isa_csr = Isa_csr
module Check = Check
module Lower = Lower
module Golden = Golden
module Specs = Specs

let cycles = clocks

let rp2040 ?(worst_case_latency_ns = 3_000) ~(sys_clock : hz qty) () : host_mcu =
  Rp2040 { sys_clock; worst_case_latency_ns }

let rp2350 ?(worst_case_latency_ns = 2_500) ~(sys_clock : hz qty) () : host_mcu =
  Rp2350 { sys_clock; worst_case_latency_ns }

let bl616_spi ?(worst_case_latency_ns = 13_060_000) () : host_mcu =
  Bl616_spi { worst_case_latency_ns }

let jam (b : bits qty) : timing_decl = Jam b
let ifg (d : duration) : timing_decl = Ifg d
let tp_idl ~min ?max () : timing_decl = Tp_idl { min_dur = min; max_dur = max }
let baud_rate (b : hz qty) : timing_decl = Baud_rate b

let timer0_reload ?(frac = 0) (c : clocks qty) : wire_config =
  Timer0_reload { cycles = raw_int c; frac }

let timer1_reload ?(frac = 0) (c : clocks qty) : wire_config =
  Timer1_reload { cycles = raw_int c; frac }

let prescaler_div (d : int) : wire_config = Prescaler_div d
let line_mod (m : line_mod_mode) : wire_config = Line_mod m
let tx_shifter_ctrl (v : int) : wire_config = Tx_shifter_ctrl v
let tx_frame_len (n : int) : wire_config = Tx_frame_len n
let rx_shifter_ctrl (v : int) : wire_config = Rx_shifter_ctrl v
let rx_frame_len (n : int) : wire_config = Rx_frame_len n

let channel_map ~ch ~pin ~out_src ~oe_src : wire_config =
  Channel_map { ch; pin; out_src; oe_src }

let crc_config ~width ~poly ~seed ~expect ?(refin = false) ?(refout = false)
    ?(xorout = false) () : wire_config =
  Crc_cfg { width; poly; seed; expect; refin; refout; xorout }

let csr (c : Isa_csr.csr) (v : int) : restore_spec = Restore_csr (c, v)

let hw_pulse ?(channel = 0) ~(source : timer_id) ~(width : ns qty)
    ~(period : ms qty) () : link_pulse_spec =
  { source; width; period; channel }

let pin (name : string) (idx : int) : pin_ref = { name; pin_or_sig = idx }
let rd : pin_ref = pin "rd" 2
let sda : pin_ref = pin "sda" 3

let activity (p : pin_ref) ~(window : duration) : cond_expr =
  Activity { pin = p; window }

let not_cond (c : cond_expr) : cond_expr = Not c

let state ?(loc = "state") (name : string) (stmts : wire_stmt list) : wire_state =
  { state_name = name; stmts; loc }

let on ?(loc = "on") ?deadline (cond : cond_expr) (action : wire_stmt) :
    wire_stmt =
  On { cond; action; deadline; loc }

let wait_until ?(loc = "wait_until") ?timeout (cond : cond_expr) : wire_stmt =
  Wait_until { cond; timeout; loc }

let poll_loop ?(loc = "poll_loop") ?timeout (cond : cond_expr)
    (body : wire_stmt list) : wire_stmt =
  Poll_loop { cond; body; timeout; loc }

let goto (target : string) : wire_stmt = Goto target
let stream_tx_words : wire_stmt = Stream_tx_words
let send_tx_word : wire_stmt = Send_tx_word

let abort ?(loc = "abort") ?restore ?on_abort (target : abort_target)
    ~(then_ : wire_stmt list) () : wire_stmt =
  Abort { target; restore; then_; on_abort; loc }

let emit_jam : wire_stmt = Emit_jam
let enforce (name : string) : wire_stmt = Enforce name
let event (name : string) : wire_stmt = Event name

let crc_reset ~(seed : int) : wire_stmt = Crc_reset_init { seed }

let transaction ?(loc = "transaction") ~(name : string) ~(init : wire_stmt list)
    (body : wire_stmt list) : wire_transaction =
  { tx_name = name; init; body; loc }

let start ?(scl_ch = 1) ?(sda_ch = 2) () : wire_stmt =
  Start_cond { scl_ch; sda_ch }

let stop ?(scl_ch = 1) ?(sda_ch = 2) () : wire_stmt =
  Stop_cond { scl_ch; sda_ch }

let byte ?(loc = "byte") ?(scl_ch = 1) ?(sda_ch = 2) ?ack_abort_event
    (src : byte_source) : wire_stmt =
  Byte_tx { scl_ch; sda_ch; src; ack_abort_event; loc }

let pin_drive_low (ch : int) : wire_stmt = Pin_drive_low ch
let pin_release_high (ch : int) : wire_stmt = Pin_release_high ch

let vliw (ops : vliw_op list) : wire_stmt = Vliw ops
let csr_w (c : Isa_csr.csr) (v : int) : wire_stmt = Csr_write_stmt (c, v)
let lbl (name : string) : wire_stmt = Label name

let branch_if ?(loc = "branch_if") ?(slot = []) (cond : cond_expr)
    (target : string) : wire_stmt =
  Branch_if { cond; target; slot; loc }

let goto_slot ?(slot = []) (target : string) : wire_stmt =
  Goto_slot { target; slot }

let loop_decr ?(slot = []) (target : string) : wire_stmt =
  Loop_decr_branch { target; slot }

let wait_while ?(loc = "wait_while") (cond : cond_expr) : wire_stmt =
  Wait_while { cond; loc }

let repeat_pace ?(timer = Timer0) (count : int) : wire_stmt =
  Repeat_pace { count; timer }

let onewire_reset_presence ?(ch = 0) ~(reset_ticks : int)
    ~(presence_ticks : int) () : wire_stmt =
  Onewire_reset_presence { ch; reset_ticks; presence_ticks }

let onewire_write_byte ?(ch = 0) ?(write1_low = 1) ?(write1_high = 5)
    ?(write0_low = 4) ?(write0_high = 2) (byte_val : int) : wire_stmt =
  Onewire_write_byte
    { ch; byte_val; write1_low; write1_high; write0_low; write0_high }

let onewire_read_slots ?(ch = 0) ?(slot_high_ticks = 5) ?(check_crc = true)
    (bits : int) : wire_stmt =
  Onewire_read_slots { ch; bits; slot_high_ticks; check_crc }

let sent_sync_pulse ?(ch = 0) ?(low_ticks = 5) ?(high_ticks = 51) () : wire_stmt
    =
  Sent_sync_pulse { ch; low_ticks; high_ticks }

let sent_nibble ?(ch = 0) ?(low_ticks = 5) (nibble : int) : wire_stmt =
  Sent_nibble { ch; low_ticks; nibble = nibble land 0x0F }

let sent_pause_pulse ?(ch = 0) ?(low_ticks = 5) () : wire_stmt =
  Sent_pause_pulse { ch; low_ticks }

let asic ?(config = []) ?link_pulse ?(schedule_prescaler_switch = false)
    ?(transactions = []) (states : wire_state list) : wire_spec =
  { config; link_pulse; schedule_prescaler_switch; states; transactions }

let pio_host_bus ?(loc = "transport") ~(beat : clocks qty)
    ~(dreq_latency : clocks qty) () : transport_spec =
  Pio_host_bus
    {
      beat_cycles = raw_int beat;
      dreq_latency_cycles = raw_int dreq_latency;
      loc;
    }

let embassy (handlers : host_stmt list) : host_spec = { handlers }

let on_send ?(loc = "on_send") ?pad_to_bytes ?(prepend_preamble = false)
    ?deadline () : host_stmt =
  On_send { pad_to_bytes; prepend_preamble; deadline; loc }

let on_event ?(loc = "on_event") ?deadline (event_name : string)
    (action : host_action) : host_stmt =
  On_event { event_name; action; deadline; loc }

let on_frame ?(loc = "on_frame") ?(require_crc_ok = true) ?filter_dst ?deadline
    () : host_stmt =
  On_frame { require_crc_ok; filter_dst; deadline; loc }

let session_control_handshake ?(loc = "session_control_handshake")
    ~(token_codec : string) ~(data_codec : string) ~(ack_pid : int)
    ~(nak_pid : int) () : host_stmt =
  Host_session
    {
      pattern =
        Pat_control_handshake { token_codec; data_codec; ack_pid; nak_pid };
      loc;
    }

let session_contention_backoff ?(loc = "session_contention_backoff")
    ~(frame_codec : string) ~(max_attempts : int) ~(slot_ns : int) () :
    host_stmt =
  Host_session
    {
      pattern =
        Pat_contention_backoff { frame_codec; max_attempts; slot_ns };
      loc;
    }

let session_can_fault ?(loc = "session_can_fault") ~(frame_codec : string)
    ?(bus_off_tec_threshold = 256) ?(recovery_idle_sequences = 128) () :
    host_stmt =
  Host_session
    {
      pattern =
        Pat_can_fault_confinement
          { frame_codec; bus_off_tec_threshold; recovery_idle_sequences };
      loc;
    }

let session_cmd_ack_crc ?(loc = "session_cmd_ack_crc") ~(cmd_codec : string)
    ?crc_width ?crc_poly ~(expect_rx_words : int) () : host_stmt =
  Host_session
    {
      pattern =
        Pat_cmd_ack_crc { cmd_codec; crc_width; crc_poly; expect_rx_words };
      loc;
    }

let session_framed_stream ?(loc = "session_framed_stream")
    ~(frame_codec : string)
    ~(direction : [ `Tx_only | `Rx_only | `Full_duplex ])
    ~(parity_or_crc_check : bool) () : host_stmt =
  Host_session
    {
      pattern =
        Pat_framed_stream { frame_codec; direction; parity_or_crc_check };
      loc;
    }

let protocol (name : string) ~(core_clock : hz qty) ~(host_mcu : host_mcu)
    ?(timing = []) ~(wire : wire_spec)
    ?(transport =
      pio_host_bus ~beat:(cycles 9) ~dreq_latency:(cycles 2) ())
    ~(host : host_spec) () : protocol_spec =
  { name; core_clock; host_mcu; timing; wire; transport; host }
