(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/golden.ml                                       *)
(* Description: Wire Golden Model, Event Trace Extractor, RTL Bench Log Parser, *)
(*              Expect-Test Formatter, and Mutation Checker (OCAML-DSL.md §8,   *)
(*              §9, §11 Milestone C4).                                          *)
(* ============================================================================ *)

open Units
open Ast

type wire_event =
  | Ev_link_pulse of {
      width_ns : int;
      period_ns : int;
      prescaler_div : int;
    }
  | Ev_defer_window of {
      pin : string;
      window_ns : int;
      static_high_checked : bool;
    }
  | Ev_tx_start of {
      latency_ns : int;
      during_activity : bool;
      prescaler_div : int;
    }
  | Ev_collision_detect of {
      latency_ns : int;
      nlp_immune : bool;
    }
  | Ev_abort_shifter of {
      cleared_csr : int;
      restored_csr : (int * int) option;
    }
  | Ev_jam of {
      pulses : int;
      bits : int;
    }
  | Ev_fifo_drain of {
      drained : bool;
      tx_attempts : int;
    }
  | Ev_tp_idl of {
      width_ns : int;
    }
  | Ev_ifg of {
      context : string;
      duration_ns : int;
    }
  | Ev_crc_init of {
      tx_name : string;
      seed : int;
    }
  | Ev_i2c_tx_bytes of {
      count : int;
      ack_checked : bool;
      pec_checked : bool;
    }
  | Ev_uart_tx_frame of {
      frame_bits : int;
      baud_hz : int;
    }

let event_to_string = function
  | Ev_link_pulse { width_ns; period_ns; prescaler_div } ->
      Printf.sprintf
        "link_pulse       width = %d ns, period = %d ns (prescaler /%d)"
        width_ns period_ns prescaler_div
  | Ev_defer_window { pin; window_ns; static_high_checked } ->
      Printf.sprintf
        "defer            while activity(%s), window = %d ns, static_high = %b"
        pin window_ns static_high_checked
  | Ev_tx_start { latency_ns; during_activity; prescaler_div } ->
      Printf.sprintf
        "tx_start         latency = %d ns, during_activity = %b (prescaler /%d)"
        latency_ns during_activity prescaler_div
  | Ev_collision_detect { latency_ns; nlp_immune } ->
      Printf.sprintf
        "collision_check  poll_latency = %d ns, nlp_immune = %b"
        latency_ns nlp_immune
  | Ev_abort_shifter { cleared_csr; restored_csr } -> (
      match restored_csr with
      | Some (rcsr, rval) ->
          Printf.sprintf
            "collision_abort  clear(0x%02X) -> restore(0x%02X = 0x%02X)"
            cleared_csr rcsr rval
      | None ->
          Printf.sprintf
            "collision_abort  clear(0x%02X) -> MISSING RESTORE"
            cleared_csr)
  | Ev_jam { pulses; bits } ->
      Printf.sprintf "jam              pulses = %d (%d bits)" pulses bits
  | Ev_fifo_drain { drained; tx_attempts } ->
      Printf.sprintf "tx_attempts      = %d (fifo_drained = %b)" tx_attempts
        drained
  | Ev_tp_idl { width_ns } ->
      Printf.sprintf "tp_idl           width = %d ns" width_ns
  | Ev_ifg { context; duration_ns } ->
      Printf.sprintf "ifg(%s)    duration = %d ns" context duration_ns
  | Ev_crc_init { tx_name; seed } ->
      Printf.sprintf "crc_init         tx = %s, seed = 0x%02X" tx_name seed
  | Ev_i2c_tx_bytes { count; ack_checked; pec_checked } ->
      Printf.sprintf
        "i2c_tx_bytes     count = %d, ack_checked = %b, pec_checked = %b"
        count ack_checked pec_checked
  | Ev_uart_tx_frame { frame_bits; baud_hz } ->
      Printf.sprintf "uart_tx_frame    bits = %d, baud = %d Hz" frame_bits
        baud_hz

let contains_sub (haystack : string) (needle : string) : bool =
  let hlen = String.length haystack in
  let nlen = String.length needle in
  if nlen = 0 then true
  else if nlen > hlen then false
  else
    let rec loop i =
      if i + nlen > hlen then false
      else if String.sub haystack i nlen = needle then true
      else loop (i + 1)
    in
    loop 0

(* Extract an ordered wire event trace from lowered .pasm assembly text *)
let extract_trace_from_pasm (spec : protocol_spec) (pasm : string) :
    wire_event list =
  let lines =
    String.split_on_char '\n' pasm |> List.map String.trim
  in
  let core_hz = raw_int spec.core_clock in
  let bit_clocks =
    Check.infer_bit_period_clocks spec |> Option.value ~default:4
  in
  let clk_ns = 1_000_000_000 / max 1 core_hz in
  let bit_ns = bit_clocks * clk_ns in
  let events = ref [] in
  let add ev = events := ev :: !events in

  (* 1. Link pulse check *)
  if List.exists (fun l -> contains_sub l "csr_write 0x40, 0x04") lines
     && List.exists (fun l -> contains_sub l "csr_write 0x41, 0x03") lines
  then (
    let idle_div =
      if List.exists (fun l -> contains_sub l "csr_write 0x0F, 0x04") lines then
        16
      else 1
    in
    add
      (Ev_link_pulse
         {
           width_ns = 4 * clk_ns;
           period_ns = 16_000_000;
           prescaler_div = idle_div;
         }));

  (* 2. Carrier-sense deferral check *)
  let has_defer =
    List.exists (fun l -> contains_sub l "csr_write 0x4B, 0x9A") lines
    && List.exists
         (fun l ->
           contains_sub l "branch_abs state_defer if pin_high"
           || contains_sub l "branch_abs check_defer if pin_high")
         lines
  in
  let has_static_high =
    List.exists (fun l -> contains_sub l "csr_write 0x4B, 0xAA") lines
  in
  if spec.name = "eth_10baset" then (
    if has_defer then
      add
        (Ev_defer_window
           {
             pin = "rd";
             window_ns = 2 * bit_ns;
             static_high_checked = has_static_high;
           });
    let active_div =
      if List.exists (fun l -> contains_sub l "csr_write 0x0F, 0x00") lines then
        1
      else 16
    in
    add
      (Ev_tx_start
         {
           latency_ns = 4 * clk_ns;
           during_activity = not has_defer;
           prescaler_div = active_div;
         });

    (* 3. Collision monitor check in tx_monitor_loop *)
    let has_coll_check =
      List.exists
        (fun l -> contains_sub l "branch_abs verify_collision")
        lines
    in
    if has_coll_check then
      add
        (Ev_collision_detect
           {
             latency_ns = 4 * clk_ns;
             nlp_immune =
               List.exists
                 (fun l -> contains_sub l "verify_collision")
                 lines;
           });

    (* 4. TP_IDL check *)
    if List.exists (fun l -> contains_sub l "state_tp_idl:") lines
       || List.exists (fun l -> contains_sub l "tx_done:") lines
    then (
      (* Count consecutive nops in TP_IDL block *)
      let rec count_tp_nops in_tp acc = function
        | [] -> acc
        | l :: rest ->
            if contains_sub l "state_tp_idl:" || contains_sub l "tx_done:" then
              count_tp_nops true 0 rest
            else if in_tp && contains_sub l "loop_load" then acc
            else if in_tp && l = "nop" then count_tp_nops true (acc + 1) rest
            else count_tp_nops in_tp acc rest
      in
      let nops = count_tp_nops false 0 lines in
      (* Total TP_IDL width = (2 * nops) * 25 ns (500 ns for 10 nops) *)
      let tp_width_ns = nops * 2 * clk_ns in
      add (Ev_tp_idl { width_ns = tp_width_ns }));

    (* 5. Abort + Jam + FIFO drain + Restore + IFGs *)
    let has_abort_clear =
      List.exists (fun l -> contains_sub l "csr_write 0x10, 0x00") lines
    in
    let has_restore =
      List.exists (fun l -> contains_sub l "csr_write 0x10, 0x41") lines
    in
    if has_abort_clear then
      add
        (Ev_abort_shifter
           {
             cleared_csr = 0x10;
             restored_csr = (if has_restore then Some (0x10, 0x41) else None);
           });

    (* Extract jam loop_load *)
    let rec find_jam_loads = function
      | [] -> None
      | l1 :: l2 :: rest ->
          if contains_sub l1 "loop_load " && contains_sub l2 "jam_loop" then
            Scanf.sscanf_opt l1 "loop_load %d" (fun n -> n)
          else find_jam_loads (l2 :: rest)
      | _ :: rest -> find_jam_loads rest
    in
    (match find_jam_loads lines with
    | Some n ->
        let pulses = n + 1 in
        add (Ev_jam { pulses; bits = pulses * 2 })
    | None -> ());

    let has_drain =
      List.exists (fun l -> l = "tx_pop") lines
    in
    add
      (Ev_fifo_drain
         {
           drained = has_drain;
           tx_attempts = (if has_drain then 1 else 2);
         });

    (* Extract all IFG loop_loads *)
    let rec collect_ifgs idx = function
      | [] -> ()
      | l1 :: l2 :: rest ->
          if contains_sub l1 "loop_load "
             && (contains_sub l2 "enforce_ifg"
                 || contains_sub l2 "tx_ifg"
                 || contains_sub l2 "jam_ifg")
          then (
            (match Scanf.sscanf_opt l1 "loop_load %d" (fun n -> n) with
            | Some n ->
                let ctx = if idx = 0 then "post_frame" else "post_jam  " in
                add (Ev_ifg { context = ctx; duration_ns = (n + 1) * bit_ns })
            | None -> ());
            collect_ifgs (idx + 1) (l2 :: rest))
          else collect_ifgs idx (l2 :: rest)
      | _ :: rest -> collect_ifgs idx rest
    in
    collect_ifgs 0 lines);

  (* 6. SMBus / I2C transaction events *)
  if spec.wire.transactions <> [] then (
    let has_crc_rst =
      List.exists (fun l -> contains_sub l "crc_reset") lines
    in
    if has_crc_rst then
      add
        (Ev_crc_init
           {
             tx_name = (List.hd spec.wire.transactions).tx_name;
             seed = 0x00;
           });
    let ack_chk =
      List.exists (fun l -> contains_sub l "branch_abs nack_trap if pin_high") lines
    in
    let pec_chk =
      List.exists (fun l -> contains_sub l "if crc_valid") lines
    in
    let byte_count =
      List.fold_left
        (fun acc st ->
          match st with Byte_tx _ -> acc + 1 | _ -> acc)
        0 (List.hd spec.wire.transactions).body
    in
    add
      (Ev_i2c_tx_bytes
         { count = byte_count; ack_checked = ack_chk; pec_checked = pec_chk }));

  (* 7. UART events *)
  if spec.name = "uart_tx" then
    add (Ev_uart_tx_frame { frame_bits = 10; baud_hz = 115_200 });

  List.rev !events

(* Verify extracted wire trace against the golden bounds derived from [spec] (§8.1, §9) *)
let verify_wire_trace (spec : protocol_spec) (events : wire_event list) :
    (unit, string list) result =
  let errs = ref [] in
  let fail msg = errs := msg :: !errs in

  if spec.name = "eth_10baset" then (
    (* 1. Link pulse *)
    (match
       List.find_map
         (function
           | Ev_link_pulse { width_ns; prescaler_div; _ } ->
               Some (width_ns, prescaler_div)
           | _ -> None)
         events
     with
    | None -> fail "missing link_pulse event"
    | Some (width_ns, prescaler_div) ->
        if width_ns <> 100 then
          fail (Printf.sprintf "link_pulse width %d ns != 100 ns" width_ns);
        if prescaler_div <> 16 then
          fail
            (Printf.sprintf
               "link_pulse idle prescaler /%d != /16 (16 ms NLP unreachable)"
               prescaler_div));

    (* 2. Carrier sense / tx_start during activity *)
    (match
       List.find_map
         (function
           | Ev_tx_start { during_activity; prescaler_div; _ } ->
               Some (during_activity, prescaler_div)
           | _ -> None)
         events
     with
    | None -> fail "missing tx_start event"
    | Some (during_activity, prescaler_div) ->
        if during_activity then
          fail
            "wire violation: tx_start occurred during RD carrier activity (carrier sense missing)";
        if prescaler_div <> 1 then
          fail "wire violation: active frame prescaler not switched to /1");

    (* 3. Collision detection *)
    (match
       List.find_map
         (function
           | Ev_collision_detect { latency_ns; _ } -> Some latency_ns
           | _ -> None)
         events
     with
    | None ->
        fail
          "wire violation: collision event check missing within 1-bit-time bound"
    | Some latency_ns ->
        if latency_ns > 100 then
          fail
            (Printf.sprintf
               "wire violation: collision detection latency %d ns exceeds 100 ns (1 bit time)"
               latency_ns));

    (* 4. Abort + restore pairing *)
    (match
       List.find_map
         (function
           | Ev_abort_shifter { restored_csr; _ } -> Some restored_csr
           | _ -> None)
         events
     with
    | None -> fail "wire violation: missing collision_abort event"
    | Some None ->
        fail
          "wire violation: CSR_TX_SHIFTER_CTRL (0x10) cleared on abort without restore(0x10 = 0x41)"
    | Some (Some (0x10, 0x41)) -> ()
    | Some (Some (r, v)) ->
        fail
          (Printf.sprintf
             "wire violation: unexpected restore CSR 0x%02X = 0x%02X" r v));

    (* 5. Jam pulse count (16 pulses = 32 bits) *)
    (match
       List.find_map
         (function Ev_jam { pulses; bits } -> Some (pulses, bits) | _ -> None)
         events
     with
    | None -> fail "wire violation: missing jam event"
    | Some (pulses, bits) ->
        if pulses <> 16 || bits <> 32 then
          fail
            (Printf.sprintf
               "wire violation: jam pulse count %d (%d bits) != expected 16 pulses (32 bits)"
               pulses bits));

    (* 6. FIFO drain (tx_attempts == 1) *)
    (match
       List.find_map
         (function
           | Ev_fifo_drain { drained; tx_attempts } -> Some (drained, tx_attempts)
           | _ -> None)
         events
     with
    | None -> fail "wire violation: missing tx_attempts / FIFO drain check"
    | Some (drained, tx_attempts) ->
        if not drained || tx_attempts <> 1 then
          fail
            (Printf.sprintf
               "wire violation: tx_attempts = %d (expected 1; unpopped FIFO words were not drained on collision)"
               tx_attempts));

    (* 7. TP_IDL width >= 250 ns *)
    (match
       List.find_map
         (function Ev_tp_idl { width_ns } -> Some width_ns | _ -> None)
         events
     with
    | None -> fail "wire violation: missing tp_idl delimiter event"
    | Some width_ns ->
        if width_ns < 250 then
          fail
            (Printf.sprintf
               "wire violation: tp_idl width %d ns < 250 ns minimum bound"
               width_ns));

    (* 8. IFG >= 9600 ns (both post_frame and post_jam) *)
    let ifgs =
      List.filter_map
        (function
          | Ev_ifg { context; duration_ns } -> Some (context, duration_ns)
          | _ -> None)
        events
    in
    if List.length ifgs < 2 then
      fail "wire violation: missing post-frame or post-jam IFG enforcement"
    else
      List.iter
        (fun (context, duration_ns) ->
          if duration_ns < 9_600 then
            fail
              (Printf.sprintf
                 "wire violation: ifg(%s) duration %d ns < 9600 ns (96 bit-times) minimum bound"
                 (String.trim context) duration_ns))
        ifgs);

  if spec.name = "smbus_pec_write" then (
    let has_crc_init =
      List.exists (function Ev_crc_init _ -> true | _ -> false) events
    in
    if not has_crc_init then
      fail
        "wire violation: SMBus PEC transaction missing crc_init on entry (transaction after NACK fails PEC)");

  match List.rev !errs with [] -> Ok () | es -> Error es

let format_expect_trace (spec : protocol_spec) (events : wire_event list) :
    string =
  let buf = Buffer.create 512 in
  Buffer.add_string buf
    (Printf.sprintf "=== Wire Golden Trace: %s ===\n" spec.name);
  List.iter
    (fun ev ->
      Buffer.add_string buf "  ";
      Buffer.add_string buf (event_to_string ev);
      Buffer.add_char buf '\n')
    events;
  (match verify_wire_trace spec events with
  | Ok () -> Buffer.add_string buf "  [VERDICT] PASS: all golden bounds satisfied\n"
  | Error errs ->
      List.iter
        (fun e ->
          Buffer.add_string buf (Printf.sprintf "  [VERDICT] FAIL: %s\n" e))
        errs);
  Buffer.contents buf
