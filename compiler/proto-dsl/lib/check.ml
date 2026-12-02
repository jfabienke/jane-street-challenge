(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/check.ml                                        *)
(* Description: Compile-time safety checker implementing all six wire checks    *)
(*              (§7.1), tier legality (§7.2), TLA+ host contracts (§7.3), and   *)
(*              tier deadline verification (§7.4) from OCAML-DSL.md.            *)
(* ============================================================================ *)

open Units
open Ast

type check_error =
  | Unit_error of { loc : string; msg : string }
  | Abort_pairing_error of { loc : string; msg : string }
  | Strobe_polling_error of { loc : string; msg : string }
  | Shared_field_error of {
      loc : string;
      field : string;
      owner1 : string;
      val1 : string;
      owner2 : string;
      val2 : string;
      msg : string;
    }
  | Init_on_entry_error of {
      loc : string;
      tx_name : string;
      resource : string;
      msg : string;
    }
  | Unbounded_wait_error of { loc : string; msg : string }
  | Deadline_error of {
      loc : string;
      tier : string;
      action : string;
      actual_ns : int;
      deadline_ns : int;
      msg : string;
    }
  | Tier_legality_error of { loc : string; tier : string; msg : string }
  | Host_contract_error of { loc : string; rule : string; msg : string }

let error_to_string = function
  | Unit_error { loc; msg } ->
      Printf.sprintf "[Unit_error @ %s] %s" loc msg
  | Abort_pairing_error { loc; msg } ->
      Printf.sprintf "[Abort_pairing_error @ %s] %s" loc msg
  | Strobe_polling_error { loc; msg } ->
      Printf.sprintf "[Strobe_polling_error @ %s] %s" loc msg
  | Shared_field_error { loc; msg; _ } ->
      Printf.sprintf "[Shared_field_error @ %s] %s" loc msg
  | Init_on_entry_error { loc; msg; _ } ->
      Printf.sprintf "[Init_on_entry_error @ %s] %s" loc msg
  | Unbounded_wait_error { loc; msg } ->
      Printf.sprintf "[Unbounded_wait_error @ %s] %s" loc msg
  | Deadline_error { loc; msg; _ } ->
      Printf.sprintf "[Deadline_error @ %s] %s" loc msg
  | Tier_legality_error { loc; msg; _ } ->
      Printf.sprintf "[Tier_legality_error @ %s] %s" loc msg
  | Host_contract_error { loc; msg; _ } ->
      Printf.sprintf "[Host_contract_error @ %s] %s" loc msg

(* Extract the bit period in core clocks from wire config or baud_rate decl *)
let infer_bit_period_clocks (spec : protocol_spec) : int option =
  let core_hz = raw_int spec.core_clock in
  let from_cfg =
    List.find_map
      (function
        | Timer0_reload { cycles; _ } -> Some cycles
        | _ -> None)
      spec.wire.config
  in
  match from_cfg with
  | Some c -> Some c
  | None ->
      List.find_map
        (function
          | Baud_rate b ->
              let b_hz = raw_int b in
              if b_hz > 0 then Some (max 1 (core_hz / b_hz)) else None
          | _ -> None)
        spec.timing

(* Determine minimum prescaler divider (1, 2, 4, 8, 16, 32, 64, 128) needed so
   a timer reload fits in a 16-bit counter (1..65535). *)
let needed_prescaler_for_clocks (total_clocks : int) : (int * int, string) result =
  let divs = [ (1, 0); (2, 1); (4, 2); (8, 3); (16, 4); (32, 5); (64, 6); (128, 7) ] in
  match
    List.find_opt
      (fun (d, _code) ->
        let reload = (total_clocks + d - 1) / d in
        reload >= 1 && reload <= 65535)
      divs
  with
  | Some (d, code) -> Ok (d, code)
  | None ->
      Error
        (Printf.sprintf
           "period of %d clocks exceeds 16-bit timer range even at max prescaler /128"
           total_clocks)

(* Check 1 (§7.1.1): Units & timing conversions *)
let check_units (spec : protocol_spec) (bit_period_clocks : int option) :
    check_error list =
  let core_clock_hz = raw_int spec.core_clock in
  let errs = ref [] in
  let add_err loc msg = errs := Unit_error { loc; msg } :: !errs in
  let check_dur loc d =
    match duration_to_clocks ~core_clock_hz ~bit_period_clocks d with
    | Ok _ -> ()
    | Error m -> add_err loc m
  in
  List.iter
    (function
      | Jam b ->
          if raw_int b <= 0 then
            add_err spec.name "jam bit count must be positive"
      | Ifg d -> check_dur (spec.name ^ ":timing.ifg") d
      | Tp_idl { min_dur; max_dur } -> (
          check_dur (spec.name ^ ":timing.tp_idl.min") min_dur;
          match max_dur with
          | None -> ()
          | Some mx ->
              if not (same_unit_family min_dur mx) then
                add_err (spec.name ^ ":timing.tp_idl")
                  (Printf.sprintf
                     "unit mismatch in tp_idl bounds: min (%s) and max (%s) use incompatible unit families without explicit conversion"
                     (duration_to_string min_dur)
                     (duration_to_string mx))
              else check_dur (spec.name ^ ":timing.tp_idl.max") mx)
      | Baud_rate b ->
          if raw_int b <= 0 then
            add_err (spec.name ^ ":timing.baud") "baud rate must be > 0"
      | Custom_bound { name; min_dur; max_dur } -> (
          let loc = spec.name ^ ":timing." ^ name in
          check_dur loc min_dur;
          match max_dur with
          | None -> ()
          | Some mx ->
              if not (same_unit_family min_dur mx) then
                add_err loc
                  (Printf.sprintf
                     "unit mismatch in %s bounds: min (%s) and max (%s) use incompatible unit families without explicit conversion"
                     name
                     (duration_to_string min_dur)
                     (duration_to_string mx))
              else check_dur loc mx))
    spec.timing;
  let rec check_cond_units loc = function
    | Activity { window; _ } -> check_dur loc window
    | Not c -> check_cond_units loc c
    | _ -> ()
  in
  let rec check_stmt_units = function
    | On { cond; action; deadline; loc } ->
        check_cond_units loc cond;
        Option.iter (check_dur loc) deadline;
        check_stmt_units action
    | Wait_until { cond; timeout; loc } ->
        check_cond_units loc cond;
        Option.iter (check_dur loc) timeout
    | Poll_loop { cond; body; timeout; loc } ->
        check_cond_units loc cond;
        Option.iter (check_dur loc) timeout;
        List.iter check_stmt_units body
    | Abort { then_; _ } -> List.iter check_stmt_units then_
    | Seq stmts -> List.iter check_stmt_units stmts
    | _ -> ()
  in
  List.iter
    (fun st -> List.iter check_stmt_units st.stmts)
    spec.wire.states;
  List.iter
    (fun tx ->
      List.iter check_stmt_units tx.init;
      List.iter check_stmt_units tx.body)
    spec.wire.transactions;
  List.rev !errs

(* Check 2 (§7.1.2): Abort pairing *)
let expected_restore_csr = function
  | Abort_tx_shifter -> Isa_csr.CSR_TX_SHIFTER_CTRL
  | Abort_rx_shifter -> Isa_csr.CSR_RX_SHIFTER_CTRL
  | Abort_csr csr -> csr

let check_abort_pairing (spec : protocol_spec) : check_error list =
  let errs = ref [] in
  let rec visit = function
    | Abort { target; restore; then_; loc; _ } ->
        let req_csr = expected_restore_csr target in
        (match restore with
        | None ->
            errs :=
              Abort_pairing_error
                {
                  loc;
                  msg =
                    Printf.sprintf
                      "abort clears %s (0x%02X) without declaring a ~restore:(csr %s <val>) in the same block (§7.1.2)"
                      (Isa_csr.csr_name req_csr)
                      (Isa_csr.csr_addr req_csr)
                      (Isa_csr.csr_name req_csr);
                }
              :: !errs
        | Some (Restore_csr (restored_csr, _val)) ->
            if restored_csr <> req_csr then
              errs :=
                Abort_pairing_error
                  {
                    loc;
                    msg =
                      Printf.sprintf
                        "abort target requires restoring %s (0x%02X), but restore specifies %s (0x%02X) (§7.1.2)"
                        (Isa_csr.csr_name req_csr)
                        (Isa_csr.csr_addr req_csr)
                        (Isa_csr.csr_name restored_csr)
                        (Isa_csr.csr_addr restored_csr);
                  }
                :: !errs);
        List.iter visit then_
    | On { action; _ } -> visit action
    | Poll_loop { body; _ } -> List.iter visit body
    | Seq stmts -> List.iter visit stmts
    | _ -> ()
  in
  List.iter (fun st -> List.iter visit st.stmts) spec.wire.states;
  List.iter
    (fun tx ->
      List.iter visit tx.init;
      List.iter visit tx.body)
    spec.wire.transactions;
  List.rev !errs

(* Check 3 (§7.1.3): Strobe polling *)
let rec cond_polls_single_cycle_strobe = function
  | Cond_code cc when Isa_csr.is_single_cycle_strobe cc ->
      Some (Isa_csr.cond_code_to_pasm cc)
  | Cond_code Isa_csr.GlitchTrig ->
      Some "glitch_trig (sticky with clear_glitch_trig tied low; not re-armable in a loop)"
  | Not c -> cond_polls_single_cycle_strobe c
  | _ -> None

let spec_clears_glitch_trig (spec : protocol_spec) : bool =
  let op_clears = function
    | Op_csr (Isa_csr.CSR_GLITCH_TRIGGER, v) -> (v land 0x80) <> 0
    | _ -> false
  in
  let rec stmt_clears = function
    | Csr_write_stmt (Isa_csr.CSR_GLITCH_TRIGGER, v) -> (v land 0x80) <> 0
    | Vliw ops -> List.exists op_clears ops
    | Branch_if { slot; _ } | Goto_slot { slot; _ } | Loop_decr_branch { slot; _ } ->
        List.exists op_clears slot
    | Abort { then_; _ } | Seq then_ -> List.exists stmt_clears then_
    | Poll_loop { body; _ } -> List.exists stmt_clears body
    | On { action; _ } -> stmt_clears action
    | _ -> false
  in
  List.exists (fun st -> List.exists stmt_clears st.stmts) spec.wire.states
  || List.exists
       (fun tx ->
         List.exists stmt_clears tx.init || List.exists stmt_clears tx.body)
       spec.wire.transactions

let check_strobe_polling (spec : protocol_spec) : check_error list =
  let errs = ref [] in
  let clears_glitch = spec_clears_glitch_trig spec in
  let rec visit = function
    | Poll_loop { cond; body; loc; _ } ->
        (match cond_polls_single_cycle_strobe cond with
        | Some strobe_name ->
            errs :=
              Strobe_polling_error
                {
                  loc;
                  msg =
                    Printf.sprintf
                      "1-clock strobe '%s' cannot be polled from a loop (phase-aliasing hazard); use hw_pulse (glitch generator) or activity (CSR_EVENT_LATCH_CTRL, 0x4B) (§7.1.3)"
                      strobe_name;
                }
              :: !errs
        | None -> ());
        List.iter visit body
    | On { cond; action; loc; _ } ->
        (match cond_polls_single_cycle_strobe cond with
        | Some strobe_name ->
            errs :=
              Strobe_polling_error
                {
                  loc;
                  msg =
                    Printf.sprintf
                      "1-clock strobe '%s' cannot be polled in a state loop; use hw_pulse or activity (CSR_EVENT_LATCH_CTRL, 0x4B) (§7.1.3)"
                      strobe_name;
                }
              :: !errs
        | None -> ());
        visit action
    | Wait_while { cond; loc } ->
        (match cond_polls_single_cycle_strobe cond with
        | Some strobe_name ->
            errs :=
              Strobe_polling_error
                {
                  loc;
                  msg =
                    Printf.sprintf
                      "1-clock strobe '%s' cannot be polled in wait_while (§7.1.3)"
                      strobe_name;
                }
              :: !errs
        | None -> ())
    | Branch_if { cond; loc; _ } -> (
        match cond with
        | Cond_code Isa_csr.GlitchTrig when clears_glitch -> ()
        | _ -> (
            match cond_polls_single_cycle_strobe cond with
            | Some strobe_name ->
                errs :=
                  Strobe_polling_error
                    {
                      loc;
                      msg =
                        Printf.sprintf
                          "1-clock strobe '%s' cannot be polled in branch_if (§7.1.3)"
                          strobe_name;
                    }
                  :: !errs
            | None -> ()))
    | Abort { then_; _ } -> List.iter visit then_
    | Seq stmts -> List.iter visit stmts
    | _ -> ()
  in
  List.iter (fun st -> List.iter visit st.stmts) spec.wire.states;
  List.iter (fun tx -> List.iter visit tx.body) spec.wire.transactions;
  List.rev !errs

(* Check 4 (§7.1.4): Resource & shared-field ownership (including CSR_PRESCALER_DIV) *)
let check_shared_fields (spec : protocol_spec) : check_error list =
  let errs = ref [] in
  let core_hz = raw_int spec.core_clock in

  (* 4a. Check duplicate I/O channel ownership *)
  let seen_channels : (int, int * int) Hashtbl.t = Hashtbl.create 4 in
  List.iter
    (function
      | Channel_map { ch; pin; out_src; _ } -> (
          if ch < 0 || ch > 3 then
            errs :=
              Tier_legality_error
                {
                  loc = spec.name ^ ":wire.config";
                  tier = "asic";
                  msg = Printf.sprintf "I/O channel %d out of range (0..3)" ch;
                }
              :: !errs
          else
            match Hashtbl.find_opt seen_channels ch with
            | Some (prev_pin, prev_src)
              when prev_pin <> pin || prev_src <> out_src ->
                errs :=
                  Shared_field_error
                    {
                      loc = spec.name ^ ":wire.config";
                      field = Printf.sprintf "Channel %d" ch;
                      owner1 = Printf.sprintf "pin=%d,out_src=%d" prev_pin prev_src;
                      val1 = string_of_int prev_src;
                      owner2 = Printf.sprintf "pin=%d,out_src=%d" pin out_src;
                      val2 = string_of_int out_src;
                      msg =
                        Printf.sprintf
                          "resource ownership conflict on I/O Channel %d: mapped to both (pin %d, out_src %d) and (pin %d, out_src %d) (§7.1.4)"
                          ch prev_pin prev_src pin out_src;
                    }
                  :: !errs
            | _ -> Hashtbl.replace seen_channels ch (pin, out_src))
      | _ -> ())
    spec.wire.config;

  (* 4b. Check shared CSR_PRESCALER_DIV between Timer 0 and Timer 1 *)
  let t0_req =
    List.find_map
      (function
        | Timer0_reload { cycles; _ } -> (
            match needed_prescaler_for_clocks cycles with
            | Ok (div, _code) -> Some ("Timer0 (bit clock)", div)
            | Error _ -> None)
        | _ -> None)
      spec.wire.config
  in
  let t1_req =
    match spec.wire.link_pulse with
    | Some lp when lp.source = Timer1 -> (
        match
          duration_to_clocks ~core_clock_hz:core_hz ~bit_period_clocks:None
            (dur_ms lp.period)
        with
        | Ok period_clocks -> (
            match needed_prescaler_for_clocks period_clocks with
            | Ok (div, _code) ->
                Some
                  ( Printf.sprintf "Timer1 (hw_pulse %d ms)" (raw_int lp.period),
                    div )
            | Error msg ->
                errs :=
                  Tier_legality_error
                    { loc = spec.name ^ ":link_pulse"; tier = "asic"; msg }
                  :: !errs;
                None)
        | Error _ -> None)
    | _ ->
        List.find_map
          (function
            | Timer1_reload { cycles; _ } -> (
                match needed_prescaler_for_clocks cycles with
                | Ok (div, _code) -> Some ("Timer1", div)
                | Error _ -> None)
            | _ -> None)
          spec.wire.config
  in
  (match (t0_req, t1_req) with
  | Some (owner1, div1), Some (owner2, div2) when div1 <> div2 ->
      if not spec.wire.schedule_prescaler_switch then
        errs :=
          Shared_field_error
            {
              loc = spec.name ^ ":wire";
              field = "CSR_PRESCALER_DIV (0x0F)";
              owner1;
              val1 = Printf.sprintf "/%d" div1;
              owner2;
              val2 = Printf.sprintf "/%d" div2;
              msg =
                Printf.sprintf
                  "shared CSR field conflict on CSR_PRESCALER_DIV (0x0F): %s requires /%d while %s requires /%d, and state-boundary prescaler switching is not enabled (§7.1.4)"
                  owner1 div1 owner2 div2;
            }
          :: !errs
  | _ -> ());
  List.rev !errs

(* Check 5 (§7.1.5): Initialise on entry *)
let check_init_on_entry (spec : protocol_spec) : check_error list =
  let errs = ref [] in
  let rec body_uses_crc = function
    | Byte_tx { src = Byte_crc; _ } -> true
    | On { cond = Crc_ok; _ } -> true
    | On { action; _ } -> body_uses_crc action
    | Wait_until { cond = Crc_ok; _ } -> true
    | Poll_loop { body; _ } | Abort { then_ = body; _ } | Seq body ->
        List.exists body_uses_crc body
    | _ -> false
  in
  let rec init_resets_crc = function
    | Crc_reset_init _ -> true
    | Seq stmts -> List.exists init_resets_crc stmts
    | _ -> false
  in
  List.iter
    (fun tx ->
      if List.exists body_uses_crc tx.body && not (List.exists init_resets_crc tx.init)
      then
        errs :=
          Init_on_entry_error
            {
              loc = tx.loc;
              tx_name = tx.tx_name;
              resource = "SBB-01 CRC accumulator (crc_reset)";
              msg =
                Printf.sprintf
                  "transaction '%s' uses hardware CRC (byte_crc / crc_ok) without initializing it on entry via ~init:[ crc_reset ~seed:... ]; state from an aborted prior transaction would corrupt the residue (§7.1.5)"
                  tx.tx_name;
            }
          :: !errs)
    spec.wire.transactions;
  List.rev !errs

(* Check 6 (§7.1.6): Bounded waits *)
let cond_has_bounded_exit = function
  | Cond_code Isa_csr.Always -> false
  | Not (Cond_code Isa_csr.Always) -> false
  | Activity _ -> true (* activity window has an explicit duration *)
  | _ -> true

let check_bounded_waits (spec : protocol_spec) : check_error list =
  let errs = ref [] in
  let rec visit = function
    | Wait_until { cond; timeout; loc } -> (
        if not (cond_has_bounded_exit cond) then
          errs :=
            Unbounded_wait_error
              {
                loc;
                msg =
                  "wait_until has a constant/unbounded condition with no exit path (§7.1.6)";
              }
            :: !errs
        else
          match (cond, timeout) with
          | (Pin_high_on _ | Pin_low_on _), None ->
              errs :=
                Unbounded_wait_error
                  {
                    loc;
                    msg =
                      "wait_until on an external pin level has no ~timeout bound or activity window (§7.1.6)";
                  }
                :: !errs
          | _ -> ())
    | Poll_loop { cond; body; timeout; loc } ->
        if timeout = None && not (cond_has_bounded_exit cond) then
          errs :=
            Unbounded_wait_error
              {
                loc;
                msg =
                  "poll_loop has no exit condition and no ~timeout bound (§7.1.6)";
              }
            :: !errs;
        List.iter visit body
    | On { action; _ } -> visit action
    | Abort { then_; _ } -> List.iter visit then_
    | Seq stmts -> List.iter visit stmts
    | _ -> ()
  in
  List.iter (fun st -> List.iter visit st.stmts) spec.wire.states;
  List.iter (fun tx -> List.iter visit tx.body) spec.wire.transactions;
  List.rev !errs

(* Check 7 (§7.4): Deadlines and tier placement *)
let host_worst_case_latency_ns = function
  | Rp2040 { worst_case_latency_ns; _ } -> worst_case_latency_ns
  | Rp2350 { worst_case_latency_ns; _ } -> worst_case_latency_ns
  | Bl616_spi { worst_case_latency_ns } -> worst_case_latency_ns

(* Lowered microcode path length in core clocks for an 'On' monitor check in a
   state loop: each branch instruction in a monitor loop costs 2 clocks
   (branch_abs + 1 delay-slot NOP), so a state with K monitor checks takes
   2*K clocks per pass (e.g., 2 branches = 4 clocks per pass in 10BASE-T). *)
let state_monitor_loop_clocks (st : wire_state) : int =
  let count_on =
    List.fold_left
      (fun acc stmt ->
        match stmt with
        | On _ -> acc + 2 (* branch + 1-cycle delay slot *)
        | _ -> acc)
      0 st.stmts
  in
  max 2 count_on

let check_deadlines (spec : protocol_spec) (bit_period_clocks : int option) :
    check_error list =
  let errs = ref [] in
  let core_clock_hz = raw_int spec.core_clock in

  (* 7a. ASIC microcode deadlines *)
  List.iter
    (fun st ->
      let loop_clocks = state_monitor_loop_clocks st in
      let actual_ns =
        int_of_float
          (Float.round
             ((Float.of_int loop_clocks *. 1_000_000_000.0)
             /. Float.of_int core_clock_hz))
      in
      List.iter
        (function
          | On { deadline = Some dl; loc; _ } -> (
              match
                duration_to_clocks ~core_clock_hz ~bit_period_clocks dl
              with
              | Ok dl_clocks ->
                  if loop_clocks > dl_clocks then
                    let dl_ns =
                      Result.value ~default:0
                        (duration_to_ns ~core_clock_hz ~bit_period_clocks dl)
                    in
                    errs :=
                      Deadline_error
                        {
                          loc;
                          tier = "asic_microcode";
                          action = st.state_name;
                          actual_ns;
                          deadline_ns = dl_ns;
                          msg =
                            Printf.sprintf
                              "ASIC microcode state '%s' monitor path takes %d clocks (%d ns at %d MHz, including branch delay slots), exceeding deadline of %d clocks (%d ns) (§7.4)"
                              st.state_name loop_clocks actual_ns
                              (core_clock_hz / 1_000_000)
                              dl_clocks dl_ns;
                        }
                      :: !errs
              | Error _ -> ())
          | _ -> ())
        st.stmts)
    spec.wire.states;

  (* 7b. Embassy host tier deadlines (compared against F1 measured host latency) *)
  let host_lat_ns = host_worst_case_latency_ns spec.host_mcu in
  let check_host_dl loc action_name = function
    | None -> ()
    | Some dl -> (
        match duration_to_ns ~core_clock_hz ~bit_period_clocks dl with
        | Ok dl_ns ->
            if host_lat_ns > dl_ns then
              errs :=
                Deadline_error
                  {
                    loc;
                    tier = "embassy";
                    action = action_name;
                    actual_ns = host_lat_ns;
                    deadline_ns = dl_ns;
                    msg =
                      Printf.sprintf
                        "host action '%s' placed on Embassy tier has deadline %d ns, which is faster than the measured worst-case host latency of %d ns (§7.4)"
                        action_name dl_ns host_lat_ns;
                  }
                :: !errs
        | Error _ -> ())
  in
  List.iter
    (function
      | On_send { deadline; loc; _ } -> check_host_dl loc "on_send" deadline
      | On_event { event_name; deadline; loc; _ } ->
          check_host_dl loc ("on_event:" ^ event_name) deadline
      | On_frame { deadline; loc; _ } -> check_host_dl loc "on_frame" deadline
      | _ -> ())
    spec.host.handlers;
  List.rev !errs

(* Check 8 & 9 (§7.2, §7.3): Tier legality & TLA+ host contracts *)
let check_host_and_transport (spec : protocol_spec) : check_error list =
  let errs = ref [] in

  (* Transport beat check (TLA finding F2: Th + Tl >= 7 + D) *)
  (match spec.transport with
  | Pio_host_bus { beat_cycles; dreq_latency_cycles; loc } ->
      let min_beat = 7 + dreq_latency_cycles in
      if beat_cycles < min_beat then
        errs :=
          Host_contract_error
            {
              loc;
              rule = "TLA-F2 (Th + Tl >= 7 + D)";
              msg =
                Printf.sprintf
                  "PIO host-bus beat timing (%d cycles) violates TLA+ F2 contract: beat must be >= 7 + D (%d cycles for dreq_latency D=%d) (§7.3)"
                  beat_cycles min_beat dreq_latency_cycles;
            }
          :: !errs
  | Spi_shim -> ());

  (* Host handlers: Embassy tier legality & F1/F3 contracts *)
  List.iter
    (function
      | Direct_csr_access { csr; loc } ->
          errs :=
            Tier_legality_error
              {
                loc;
                tier = "embassy";
                msg =
                  Printf.sprintf
                    "Embassy host code accesses protocol CSR %s (0x%02X) directly; generated host code must use Layer 1 frame-stream operations only (§7.2)"
                    (Isa_csr.csr_name csr) (Isa_csr.csr_addr csr);
              }
            :: !errs
      | Raw_w1c_without_read { loc } ->
          errs :=
            Host_contract_error
              {
                loc;
                rule = "TLA-F1 (Read CSR_IRQ_STATUS before W1C)";
                msg =
                  "blind W1C write to CSR_IRQ_STATUS without preceding read violates TLA+ F1 exactly-once interrupt contract (§7.3)";
              }
            :: !errs
      | Unpaced_tx_write { loc } ->
          errs :=
            Host_contract_error
              {
                loc;
                rule = "TLA-F3 (Pace TX FIFO writes on HOST_DREQ)";
                msg =
                  "TX FIFO write without HOST_DREQ flow-control pacing violates TLA+ F3 no-overflow contract (§7.3)";
              }
            :: !errs
      | Host_session { pattern; loc } -> (
          match pattern with
          | Pat_control_handshake { ack_pid; nak_pid; _ } ->
              if
                ack_pid <= 0 || ack_pid > 0xFF || nak_pid <= 0
                || nak_pid > 0xFF || ack_pid = nak_pid
              then
                errs :=
                  Host_contract_error
                    {
                      loc;
                      rule = "Typestate-Handshake-PIDs";
                      msg =
                        Printf.sprintf
                          "Control-handshake typestate session requires distinct valid 8-bit ACK (0x%02X) and NAK (0x%02X) PIDs (§7.5)"
                          ack_pid nak_pid;
                    }
                  :: !errs
          | Pat_contention_backoff { max_attempts; slot_ns; _ } ->
              if max_attempts < 1 || slot_ns <= 0 then
                errs :=
                  Host_contract_error
                    {
                      loc;
                      rule = "Typestate-Backoff-Bounds";
                      msg =
                        "Contention-backoff typestate session requires max_attempts >= 1 and slot_ns > 0 (§7.5)";
                    }
                  :: !errs
          | Pat_can_fault_confinement
              { bus_off_tec_threshold; recovery_idle_sequences; _ } ->
              if bus_off_tec_threshold < 128 || recovery_idle_sequences < 1 then
                errs :=
                  Host_contract_error
                    {
                      loc;
                      rule = "Typestate-CAN-Fault-Bounds";
                      msg =
                        "CAN fault-confinement typestate session requires bus_off_tec_threshold >= 128 and recovery_idle_sequences >= 1 (§7.5)";
                    }
                  :: !errs
          | Pat_cmd_ack_crc { crc_width = Some w; crc_poly = Some p; _ } ->
              let has_matching_wire_crc =
                List.exists
                  (function
                    | Crc_cfg { width; poly; _ } ->
                        width = w && Int32.to_int poly = p
                    | _ -> false)
                  spec.wire.config
              in
              if not has_matching_wire_crc then
                errs :=
                  Host_contract_error
                    {
                      loc;
                      rule = "Typestate-CRC-Hardware-Match";
                      msg =
                        Printf.sprintf
                          "Upper-layer typestate session expects hardware CRC-%d (poly=0x%X) in RxStatus.crc_valid, but wire block does not configure matching SBB-01 Crc_cfg (§7.5)"
                          w p;
                    }
                  :: !errs
          | Pat_cmd_ack_crc _ | Pat_framed_stream _ -> ())
      | _ -> ())
    spec.host.handlers;

  List.rev !errs

(* Check 7 (§7.1.7): Typed VLIW bundle encoding & branch target resolution *)
let check_vliw_and_targets (spec : protocol_spec) : check_error list =
  let errs = ref [] in
  let valid_targets : (string, unit) Hashtbl.t = Hashtbl.create 32 in
  let rec collect_labels = function
    | Label name -> Hashtbl.replace valid_targets name ()
    | Seq stmts -> List.iter collect_labels stmts
    | Abort { then_; _ } -> List.iter collect_labels then_
    | Poll_loop { body; _ } -> List.iter collect_labels body
    | On { action; _ } -> collect_labels action
    | _ -> ()
  in
  List.iter
    (fun (st : wire_state) ->
      Hashtbl.replace valid_targets st.state_name ();
      List.iter collect_labels st.stmts)
    spec.wire.states;

  let check_bundle loc ops =
    let imm_users =
      List.fold_left
        (fun acc op ->
          match op with
          | Op_csr _ | Op_loop_load _ -> acc + 1
          | _ -> acc)
        0 ops
    in
    if imm_users > 1 then
      errs :=
        Tier_legality_error
          {
            loc;
            tier = "asic";
            msg =
              "VLIW bundle uses more than one immediate-bearing op (Op_csr / Op_loop_load); SBB-08 has one imm8 field (§7.1.7)";
          }
        :: !errs;
    List.iter
      (function
        | Op_loop_load n when n < 0 || n > 255 ->
            errs :=
              Tier_legality_error
                {
                  loc;
                  tier = "asic";
                  msg = Printf.sprintf "Op_loop_load %d out of 8-bit range 0..255" n;
                }
              :: !errs
        | Op_pin_oe m when m < 0 || m > 15 ->
            errs :=
              Tier_legality_error
                {
                  loc;
                  tier = "asic";
                  msg = Printf.sprintf "Op_pin_oe 0x%X out of 4-bit range 0..15" m;
                }
              :: !errs
        | Op_pin_out m when m < 0 || m > 15 ->
            errs :=
              Tier_legality_error
                {
                  loc;
                  tier = "asic";
                  msg = Printf.sprintf "Op_pin_out 0x%X out of 4-bit range 0..15" m;
                }
              :: !errs
        | _ -> ())
      ops
  in

  let check_target loc target =
    if not (Hashtbl.mem valid_targets target) then
      errs :=
        Tier_legality_error
          {
            loc;
            tier = "asic";
            msg = Printf.sprintf "Undefined branch target '%s' (§7.1.7)" target;
          }
        :: !errs
  in

  let rec visit loc = function
    | Vliw ops -> check_bundle loc ops
    | Branch_if { target; slot; loc = bloc; _ } ->
        check_target bloc target;
        check_bundle bloc slot
    | Goto_slot { target; slot } ->
        check_target loc target;
        check_bundle loc slot
    | Loop_decr_branch { target; slot } ->
        check_target loc target;
        check_bundle loc slot
    | Repeat_pace { count; _ } when count < 1 ->
        errs :=
          Tier_legality_error
            { loc; tier = "asic"; msg = "Repeat_pace count must be >= 1" }
          :: !errs
    | Seq stmts -> List.iter (visit loc) stmts
    | Abort { then_; _ } -> List.iter (visit loc) then_
    | Poll_loop { body; _ } -> List.iter (visit loc) body
    | On { action; _ } -> visit loc action
    | _ -> ()
  in
  List.iter (fun (st : wire_state) -> List.iter (visit st.loc) st.stmts) spec.wire.states;
  List.rev !errs

let check_protocol (spec : protocol_spec) : (unit, check_error list) result =
  let bit_period_clocks = infer_bit_period_clocks spec in
  let all_errors =
    List.concat
      [
        check_units spec bit_period_clocks;
        check_abort_pairing spec;
        check_strobe_polling spec;
        check_shared_fields spec;
        check_init_on_entry spec;
        check_bounded_waits spec;
        check_vliw_and_targets spec;
        check_deadlines spec bit_period_clocks;
        check_host_and_transport spec;
      ]
  in
  match all_errors with [] -> Ok () | errs -> Error errs
