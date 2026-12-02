(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/ast.ml                                          *)
(* Description: Typed AST for multi-tier protocol specifications (ASIC wire,    *)
(*              RP2040 PIO transport, and Embassy async Rust host on Layer 1)   *)
(*              built on the generated Isa_csr types (OCAML-DSL.md §4-§7).      *)
(* ============================================================================ *)

open Units

type host_mcu =
  | Rp2040 of {
      sys_clock : hz qty;
      worst_case_latency_ns : int; (* FOUNDATIONS F1: ~3000 ns (3.0 us) default *)
    }
  | Rp2350 of {
      sys_clock : hz qty;
      worst_case_latency_ns : int;
    }
  | Bl616_spi of {
      worst_case_latency_ns : int; (* FOUNDATIONS F1: 13_060_000 ns (13.06 ms) *)
    }

type timing_decl =
  | Jam of bits qty
  | Ifg of duration
  | Tp_idl of { min_dur : duration; max_dur : duration option }
  | Baud_rate of hz qty
  | Custom_bound of { name : string; min_dur : duration; max_dur : duration option }

type line_mod_mode =
  | Nrz
  | Nrzi
  | Manchester
  | Irda_sir

type timer_id =
  | Timer0
  | Timer1

type link_pulse_spec = {
  source : timer_id;
  width : ns qty;
  period : ms qty;
  channel : int;
}

type wire_config =
  | Timer0_reload of { cycles : int; frac : int }
  | Timer1_reload of { cycles : int; frac : int }
  | Prescaler_div of int (* 1, 2, 4, 8, 16, 32, 64, 128 *)
  | Line_mod of line_mod_mode
  | Tx_shifter_ctrl of int
  | Tx_frame_len of int
  | Rx_shifter_ctrl of int
  | Rx_frame_len of int
  | Channel_map of { ch : int; pin : int; out_src : int; oe_src : int }
  | Crc_cfg of {
      width : int;
      poly : int32;
      seed : int32;
      expect : int32;
      refin : bool;
      refout : bool;
      xorout : bool;
    }
  | Csr_init of Isa_csr.csr * int

type pin_ref = {
  name : string;
  pin_or_sig : int; (* 0..7 external uio pin, 8..15 internal signal *)
}

type cond_expr =
  | Cond_code of Isa_csr.cond_code
  | Tx_fifo_nonempty
  | Tx_fifo_empty
  | Tx_done
  | Rx_done
  | Crc_ok
  | Pin_high_on of pin_ref
  | Pin_low_on of pin_ref
  | Activity of { pin : pin_ref; window : duration }
  | Not of cond_expr

type abort_target =
  | Abort_tx_shifter
  | Abort_rx_shifter
  | Abort_csr of Isa_csr.csr

type restore_spec =
  | Restore_csr of Isa_csr.csr * int

type abort_policy =
  | Drop_pending_tx
  | Keep_pending_tx

type byte_source =
  | Byte_const of int
  | Byte_from_fifo
  | Byte_crc

(** Typed, non-branching single-cycle SBB-08 VLIW micro-operations.
    Because branch/loop instructions are NOT members of [vliw_op], delay-slot
    branch hazards are unrepresentable by construction in the OCaml type system. *)
type vliw_op =
  | Op_nop
  | Op_csr of Isa_csr.csr * int
  | Op_pin_oe of int
  | Op_pin_out of int
  | Op_shift_load
  | Op_shift_load_left
  | Op_shift_left_zero
  | Op_tx_pop
  | Op_rx_push
  | Op_crc_reset
  | Op_crc_en
  | Op_line_mod_en
  | Op_stuff_en
  | Op_stuff_err_clr
  | Op_irq_assert
  | Op_timer_start of timer_id * [ `Periodic | `Oneshot ]
  | Op_timer_stop of timer_id
  | Op_pace_wait of timer_id
  | Op_loop_load of int
  | Op_wait_until of Isa_csr.cond_code

type wire_stmt =
  | On of {
      cond : cond_expr;
      action : wire_stmt;
      deadline : duration option;
      loc : string;
    }
  | Wait_until of {
      cond : cond_expr;
      timeout : duration option;
      loc : string;
    }
  | Poll_loop of {
      cond : cond_expr;
      body : wire_stmt list;
      timeout : duration option;
      loc : string;
    }
  | Goto of string
  | Stream_tx_words
  | Send_tx_word
  | Abort of {
      target : abort_target;
      restore : restore_spec option;
      then_ : wire_stmt list;
      on_abort : abort_policy option;
      loc : string;
    }
  | Emit_jam
  | Enforce of string
  | Event of string
  | Csr_write_stmt of Isa_csr.csr * int
  | Crc_reset_init of { seed : int }
  | Start_cond of { scl_ch : int; sda_ch : int }
  | Stop_cond of { scl_ch : int; sda_ch : int }
  | Byte_tx of {
      scl_ch : int;
      sda_ch : int;
      src : byte_source;
      ack_abort_event : string option;
      loc : string;
    }
  | Pin_drive_low of int
  | Pin_release_high of int
  | Onewire_reset_presence of {
      ch : int;
      reset_ticks : int;
      presence_ticks : int;
    }
  | Onewire_write_byte of {
      ch : int;
      byte_val : int;
      write1_low : int;
      write1_high : int;
      write0_low : int;
      write0_high : int;
    }
  | Onewire_read_slots of {
      ch : int;
      bits : int;
      slot_high_ticks : int;
      check_crc : bool;
    }
  | Sent_sync_pulse of {
      ch : int;
      low_ticks : int;
      high_ticks : int;
    }
  | Sent_nibble of {
      ch : int;
      low_ticks : int;
      nibble : int;
    }
  | Sent_pause_pulse of {
      ch : int;
      low_ticks : int;
    }
  | Usb_ls_transceiver
  | Can_2_0b_transceiver
  | Swd_transceiver
  | Jtag_transceiver
  | Ps2_transceiver
  | Vliw of vliw_op list
  | Label of string
  | Branch_if of {
      cond : cond_expr;
      target : string;
      slot : vliw_op list;
      loc : string;
    }
  | Goto_slot of {
      target : string;
      slot : vliw_op list;
    }
  | Loop_decr_branch of {
      target : string;
      slot : vliw_op list;
    }
  | Wait_while of {
      cond : cond_expr;
      loc : string;
    }
  | Repeat_pace of {
      count : int;
      timer : timer_id;
    }
  | Seq of wire_stmt list

type wire_state = {
  state_name : string;
  stmts : wire_stmt list;
  loc : string;
}

type wire_transaction = {
  tx_name : string;
  init : wire_stmt list;
  body : wire_stmt list;
  loc : string;
}

type wire_spec = {
  config : wire_config list;
  link_pulse : link_pulse_spec option;
  schedule_prescaler_switch : bool;
  states : wire_state list;
  transactions : wire_transaction list;
}

type transport_spec =
  | Pio_host_bus of {
      beat_cycles : int;
      dreq_latency_cycles : int;
      loc : string;
    }
  | Spi_shim

type backoff_kind =
  | Fixed_backoff
  | Truncated_binary_exponential

type host_action =
  | Retry of {
      backoff : backoff_kind;
      slot : duration option;
      max_attempts : int;
    }
  | Update_fault_counters
  | Report_event

type session_pattern =
  | Pat_control_handshake of {
      token_codec : string;
      data_codec : string;
      ack_pid : int;
      nak_pid : int;
    }
  | Pat_contention_backoff of {
      frame_codec : string;
      max_attempts : int;
      slot_ns : int;
    }
  | Pat_can_fault_confinement of {
      frame_codec : string;
      bus_off_tec_threshold : int;
      recovery_idle_sequences : int;
    }
  | Pat_cmd_ack_crc of {
      cmd_codec : string;
      crc_width : int option;
      crc_poly : int option;
      expect_rx_words : int;
    }
  | Pat_framed_stream of {
      frame_codec : string;
      direction : [ `Tx_only | `Rx_only | `Full_duplex ];
      parity_or_crc_check : bool;
    }

type host_stmt =
  | On_send of {
      pad_to_bytes : int option;
      prepend_preamble : bool;
      deadline : duration option;
      loc : string;
    }
  | On_event of {
      event_name : string;
      action : host_action;
      deadline : duration option;
      loc : string;
    }
  | On_frame of {
      require_crc_ok : bool;
      filter_dst : string option;
      deadline : duration option;
      loc : string;
    }
  | Host_session of {
      pattern : session_pattern;
      loc : string;
    }
  | Direct_csr_access of {
      csr : Isa_csr.csr;
      loc : string;
    }
  | Raw_w1c_without_read of { loc : string }
  | Unpaced_tx_write of { loc : string }

type host_spec = {
  handlers : host_stmt list;
}

type protocol_spec = {
  name : string;
  core_clock : hz qty;
  host_mcu : host_mcu;
  timing : timing_decl list;
  wire : wire_spec;
  transport : transport_spec;
  host : host_spec;
}
