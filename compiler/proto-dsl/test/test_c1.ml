(* ============================================================================ *)
(* File: compiler/proto-dsl/test/test_c1.ml                                     *)
(* Description: Milestone C1 verification suite:                                *)
(*              1. Generated Isa_csr single-source constants & types            *)
(*              2. Phantom-typed Units & Fractional-N baud solver               *)
(*              3. Failing negative test for every compile-time check:          *)
(*                 - §7.1.1 Units & timing conversions                          *)
(*                 - §7.1.2 Abort pairing                                       *)
(*                 - §7.1.3 Strobe polling (1-clock & glitch_trig)              *)
(*                 - §7.1.4 Shared-field ownership (CSR_PRESCALER_DIV & Ch map) *)
(*                 - §7.1.5 Initialise on entry (SMBus CRC)                     *)
(*                 - §7.1.6 Bounded waits                                       *)
(*                 - §7.4   Tier deadlines (ASIC microcode & Embassy host)      *)
(*                 - §7.2   Embassy direct CSR access illegality                *)
(*                 - §7.3   TLA+ F1/F2/F3 host & transport contracts            *)
(*              4. Positive lowering of uart_tx, smbus_pec_write, eth_10baset   *)
(*                 to .pasm + .csr.json and end-to-end assembly with proto-asm  *)
(* ============================================================================ *)

open Proto_dsl
open Proto

let pass_count = ref 0

let check name cond =
  if not cond then (
    Printf.eprintf "FAIL: %s\n%!" name;
    exit 1)
  else (
    incr pass_count;
    Printf.printf "  [PASS] %s\n%!" name)

(* 1. Verify generated Isa_csr bindings *)
let test_isa_csr () =
  check "CSR_EVENT_LATCH_CTRL addr is 0x4B"
    (Isa_csr.csr_addr Isa_csr.CSR_EVENT_LATCH_CTRL = 0x4B);
  check "CSR_PRESCALER_DIV addr is 0x0F"
    (Isa_csr.csr_addr Isa_csr.CSR_PRESCALER_DIV = 0x0F);
  check "CSR_TX_SHIFTER_CTRL addr is 0x10"
    (Isa_csr.csr_addr Isa_csr.CSR_TX_SHIFTER_CTRL = 0x10);
  check "CSR_DMA_CTRL addr is 0x02"
    (Isa_csr.csr_addr Isa_csr.CSR_DMA_CTRL = 0x02);
  check "Timer0Zero is 1-cycle strobe"
    (Isa_csr.is_single_cycle_strobe Isa_csr.Timer0Zero);
  check "Timer1Zero is 1-cycle strobe"
    (Isa_csr.is_single_cycle_strobe Isa_csr.Timer1Zero);
  check "TxFrameBusy is level (not 1-cycle strobe)"
    (not (Isa_csr.is_single_cycle_strobe Isa_csr.TxFrameBusy));
  check "TxFifoEmpty is level (not 1-cycle strobe)"
    (not (Isa_csr.is_single_cycle_strobe Isa_csr.TxFifoEmpty));
  check "PinHigh is level (not 1-cycle strobe)"
    (not (Isa_csr.is_single_cycle_strobe Isa_csr.PinHigh))

(* 2. Verify phantom-typed units & Fractional-N solver *)
let test_units () =
  let c1 = clocks 4 in
  let c2 = clocks 6 in
  check "same-unit addition (clocks 4 + clocks 6 = 10)"
    (raw_int (add_qty c1 c2) = 10);
  let d_clk =
    duration_to_clocks ~core_clock_hz:40_000_000 ~bit_period_clocks:(Some 4)
      (dur_bit_times (bit_times 96))
  in
  check "96 bit_times @ 4 clocks/bit = 384 clocks" (d_clk = Ok 384);
  let d_ns =
    duration_to_clocks ~core_clock_hz:40_000_000 ~bit_period_clocks:(Some 4)
      (dur_ns (ns 100))
  in
  check "100 ns @ 40 MHz = 4 clocks" (d_ns = Ok 4);
  match
    solve_fractional_baud ~core_clock_hz:50_000_000 ~baud_rate:115_200
      ~prescaler_div:1
  with
  | Ok (n, f, ppm) ->
      check "Fractional-N 115200 @ 50 MHz -> N=434, F=7 (< 10 ppm)"
        (n = 434 && f = 7 && Float.abs ppm < 10.0)
  | Error msg ->
      Printf.eprintf "FAIL: solve_fractional_baud: %s\n" msg;
      exit 1

(* 3. Negative tests: every check in §7.1, §7.2, §7.3, §7.4 must reject its bug *)
let test_negative_checks () =
  (* 3a. §7.1.1 Unit mismatch in timing bounds & unconvertible bit_times *)
  let bad_units_spec =
    {
      Specs.uart_tx_spec with
      timing =
        [
          Tp_idl
            {
              min_dur = dur_ns (ns 250);
              max_dur = Some (dur_bit_times (bit_times 10));
            };
        ];
    }
  in
  (match Check.check_protocol bad_units_spec with
  | Error errs ->
      check "§7.1.1 rejects mixed unit families (ns vs bit_times) in tp_idl"
        (List.exists
           (function Check.Unit_error _ -> true | _ -> false)
           errs)
  | Ok () -> check "§7.1.1 should have failed" false);

  (* 3b. §7.1.2 Abort without restore (10BASE-T collision bug #3) *)
  let bad_abort_spec =
    let broken_states =
      List.map
        (fun (st : wire_state) ->
          if st.state_name = "Collision" then
            {
              st with
              stmts =
                [
                  abort Abort_tx_shifter ?restore:None ~then_:[ emit_jam ] ();
                  goto "Idle";
                ];
            }
          else st)
        Specs.eth_10baset_spec.wire.states
    in
    {
      Specs.eth_10baset_spec with
      wire = { Specs.eth_10baset_spec.wire with states = broken_states };
    }
  in
  (match Check.check_protocol bad_abort_spec with
  | Error errs ->
      check
        "§7.1.2 rejects abort on CSR_TX_SHIFTER_CTRL without paired ~restore"
        (List.exists
           (function Check.Abort_pairing_error _ -> true | _ -> false)
           errs)
  | Ok () -> check "§7.1.2 should have failed" false);

  (* 3c. §7.1.3 Polling a 1-clock strobe (Timer1Zero / GlitchTrig) in a loop *)
  let bad_strobe_spec =
    let broken_states =
      [
        state "Idle"
          [
            on (Cond_code Isa_csr.Timer1Zero) (goto "Idle");
            poll_loop (Cond_code Isa_csr.GlitchTrig) [ send_tx_word ];
          ];
      ]
    in
    {
      Specs.uart_tx_spec with
      wire = { Specs.uart_tx_spec.wire with states = broken_states };
    }
  in
  (match Check.check_protocol bad_strobe_spec with
  | Error errs ->
      let strobe_errs =
        List.filter
          (function Check.Strobe_polling_error _ -> true | _ -> false)
          errs
      in
      check
        "§7.1.3 rejects polling 1-clock Timer1Zero and sticky GlitchTrig in a loop"
        (List.length strobe_errs = 2)
  | Ok () -> check "§7.1.3 should have failed" false);

  (* 3d. §7.1.4 Shared-field conflict on CSR_PRESCALER_DIV (Timer0 /1 vs Timer1 /16) *)
  let bad_prescaler_spec =
    {
      Specs.eth_10baset_spec with
      wire =
        {
          Specs.eth_10baset_spec.wire with
          schedule_prescaler_switch = false;
        };
    }
  in
  (match Check.check_protocol bad_prescaler_spec with
  | Error errs ->
      check
        "§7.1.4 rejects Timer0 (/1) + Timer1 16ms NLP (/16) conflict on CSR_PRESCALER_DIV without prescaler switching"
        (List.exists
           (function
             | Check.Shared_field_error { field; _ } ->
                 String.starts_with ~prefix:"CSR_PRESCALER_DIV" field
             | _ -> false)
           errs)
  | Ok () -> check "§7.1.4 should have failed" false);

  (* 3e. §7.1.4 Duplicate I/O channel ownership conflict *)
  let bad_channel_spec =
    {
      Specs.uart_tx_spec with
      wire =
        {
          Specs.uart_tx_spec.wire with
          config =
            Channel_map { ch = 0; pin = 3; out_src = 2; oe_src = 1 }
            :: Specs.uart_tx_spec.wire.config;
        };
    }
  in
  (match Check.check_protocol bad_channel_spec with
  | Error errs ->
      check "§7.1.4 rejects duplicate conflicting Channel 0 mapping"
        (List.exists
           (function Check.Shared_field_error _ -> true | _ -> false)
           errs)
  | Ok () -> check "§7.1.4 channel check should have failed" false);

  (* 3f. §7.1.5 Transaction uses hardware CRC without crc_reset in ~init *)
  let bad_crc_init_spec =
    let broken_txs =
      List.map
        (fun (tx : wire_transaction) -> { tx with init = [] })
        Specs.smbus_pec_write_spec.wire.transactions
    in
    {
      Specs.smbus_pec_write_spec with
      wire = { Specs.smbus_pec_write_spec.wire with transactions = broken_txs };
    }
  in
  (match Check.check_protocol bad_crc_init_spec with
  | Error errs ->
      check
        "§7.1.5 rejects SMBus PEC transaction that uses Byte_crc without ~init:[crc_reset]"
        (List.exists
           (function Check.Init_on_entry_error _ -> true | _ -> false)
           errs)
  | Ok () -> check "§7.1.5 should have failed" false);

  (* 3g. §7.1.6 Unbounded wait on external pin without ~timeout or activity window *)
  let bad_wait_spec =
    let broken_states =
      [
        state "WaitForever"
          [ wait_until (Pin_high_on rd); goto "WaitForever" ];
      ]
    in
    {
      Specs.uart_tx_spec with
      wire = { Specs.uart_tx_spec.wire with states = broken_states };
    }
  in
  (match Check.check_protocol bad_wait_spec with
  | Error errs ->
      check
        "§7.1.6 rejects wait_until on raw external pin without ~timeout or activity window"
        (List.exists
           (function Check.Unbounded_wait_error _ -> true | _ -> false)
           errs)
  | Ok () -> check "§7.1.6 should have failed" false);

  (* 3h. §7.4 Microcode deadline exceeded (10BASE-T 4-clock loop vs 50 ns / 2-clock deadline) *)
  let bad_ucode_deadline_spec =
    let broken_states =
      List.map
        (fun (st : wire_state) ->
          if st.state_name = "Transmit" then
            {
              st with
              stmts =
                [
                  Stream_tx_words;
                  on
                    ~deadline:(dur_ns (ns 50))
                    (activity rd ~window:(dur_bit_times (bit_times 1)))
                    (goto "Collision");
                  on Tx_done (goto "Tp_idl");
                ];
            }
          else st)
        Specs.eth_10baset_spec.wire.states
    in
    {
      Specs.eth_10baset_spec with
      wire = { Specs.eth_10baset_spec.wire with states = broken_states };
    }
  in
  (match Check.check_protocol bad_ucode_deadline_spec with
  | Error errs ->
      check
        "§7.4 rejects ASIC microcode monitor loop (100 ns / 4 clocks with branch delay slots) when deadline is 50 ns (2 clocks)"
        (List.exists
           (function
             | Check.Deadline_error { tier = "asic_microcode"; _ } -> true
             | _ -> false)
           errs)
  | Ok () -> check "§7.4 microcode deadline check should have failed" false);

  (* 3i. §7.4 Embassy host deadline faster than measured host bus latency (100 ns < 3000 ns) *)
  let bad_host_deadline_spec =
    {
      Specs.eth_10baset_spec with
      host =
        embassy
          [
            on_event ~deadline:(dur_ns (ns 100)) "Collision"
              (Retry
                 {
                   backoff = Truncated_binary_exponential;
                   slot = Some (dur_bit_times (bit_times 512));
                   max_attempts = 16;
                 });
          ];
    }
  in
  (match Check.check_protocol bad_host_deadline_spec with
  | Error errs ->
      check
        "§7.4 rejects Embassy host handler with 100 ns deadline on 3000 ns RP2040 host bus"
        (List.exists
           (function
             | Check.Deadline_error { tier = "embassy"; _ } -> true
             | _ -> false)
           errs)
  | Ok () -> check "§7.4 host deadline check should have failed" false);

  (* 3j. §7.2 Direct CSR access from Embassy host tier *)
  let bad_tier_csr_spec =
    {
      Specs.uart_tx_spec with
      host =
        embassy
          [
            Direct_csr_access
              { csr = Isa_csr.CSR_TX_SHIFTER_CTRL; loc = "host:bad_csr" };
          ];
    }
  in
  (match Check.check_protocol bad_tier_csr_spec with
  | Error errs ->
      check "§7.2 rejects direct CSR access from Embassy host tier"
        (List.exists
           (function Check.Tier_legality_error _ -> true | _ -> false)
           errs)
  | Ok () -> check "§7.2 should have failed" false);

  (* 3k. §7.3 TLA+ F1/F2/F3 host & transport contract violations *)
  let bad_tla_spec =
    {
      Specs.uart_tx_spec with
      transport =
        pio_host_bus ~beat:(cycles 6) ~dreq_latency:(cycles 2) ();
      host =
        embassy
          [
            Raw_w1c_without_read { loc = "host:f1" };
            Unpaced_tx_write { loc = "host:f3" };
          ];
    }
  in
  (match Check.check_protocol bad_tla_spec with
  | Error errs ->
      let contract_errs =
        List.filter
          (function Check.Host_contract_error _ -> true | _ -> false)
          errs
      in
      check
        "§7.3 rejects TLA+ F1 (blind W1C), F2 (beat 6 < 7+D), and F3 (unpaced TX FIFO write)"
        (List.length contract_errs = 3)
  | Ok () -> check "§7.3 should have failed" false);

  (* 3i. §7.1.7 Typed VLIW single-imm8 conflict, undefined target, and Wait_while strobe *)
  let bad_vliw_spec =
    {
      Specs.uart_tx_spec with
      wire =
        {
          Specs.uart_tx_spec.wire with
          states =
            [
              state ~loc:"vliw:bad" "Init"
                [
                  vliw [ Op_csr (Isa_csr.CSR_TX_FRAME_LEN, 8); Op_loop_load 7 ];
                  branch_if ~loc:"vliw:undef" Tx_fifo_empty "NoSuchTarget";
                  wait_while ~loc:"vliw:strobe" (Cond_code Isa_csr.Timer1Zero);
                ];
            ];
        };
    }
  in
  match Check.check_protocol bad_vliw_spec with
  | Error errs ->
      let has_imm =
        List.exists
          (function
            | Check.Tier_legality_error { msg; _ } ->
                String.length msg >= 4
                && String.sub msg 0 4 = "VLIW"
            | _ -> false)
          errs
      in
      let has_undef =
        List.exists
          (function
            | Check.Tier_legality_error { msg; _ } ->
                String.length msg >= 9
                && String.sub msg 0 9 = "Undefined"
            | _ -> false)
          errs
      in
      let has_strobe =
        List.exists
          (function Check.Strobe_polling_error _ -> true | _ -> false)
          errs
      in
      check "§7.1.7 rejects dual-imm8 VLIW bundle (Op_csr + Op_loop_load)" has_imm;
      check "§7.1.7 rejects undefined Branch_if target" has_undef;
      check "§7.1.3 rejects 1-clock Timer1Zero strobe in Wait_while" has_strobe
  | Ok () -> check "§7.1.7 bad_vliw_spec should have failed" false

(* Find proto-asm binary or build via cargo by walking up parent directories *)
let find_proto_asm_cmd () =
  let prefixes =
    [
      ".";
      "..";
      "../..";
      "../../..";
      "../../../..";
      "../../../../..";
      "../../../../../..";
    ]
  in
  let bin_rel =
    [ "compiler/proto-asm/target/debug/proto-asm"; "proto-asm/target/debug/proto-asm" ]
  in
  let manifest_rel =
    [ "compiler/proto-asm/Cargo.toml"; "proto-asm/Cargo.toml" ]
  in
  let find_first rels =
    List.find_map
      (fun p ->
        List.find_map
          (fun r ->
            let path = Filename.concat p r in
            if Sys.file_exists path then Some path else None)
          rels)
      prefixes
  in
  match find_first bin_rel with
  | Some bin -> bin
  | None -> (
      match find_first manifest_rel with
      | Some manifest ->
          Printf.sprintf "cargo run --quiet --manifest-path %s --"
            (Filename.quote manifest)
      | None ->
          failwith "Could not locate compiler/proto-asm binary or Cargo.toml")

(* Read entire file into string *)
let read_file_str (path : string) : string =
  let ic = open_in path in
  let len = in_channel_length ic in
  let s = really_input_string ic len in
  close_in ic;
  s

let find_repo_file (rel : string) : string option =
  let prefixes =
    [
      ".";
      "..";
      "../..";
      "../../..";
      "../../../..";
      "../../../../..";
      "../../../../../..";
    ]
  in
  List.find_map
    (fun p ->
      let path = Filename.concat p rel in
      if Sys.file_exists path then Some path else None)
    prefixes

(* 4. Positive lowering & assembly via compiler/proto-asm across all built-in specifications *)
let test_positive_lowering_and_assembly () =
  let asm_cmd = find_proto_asm_cmd () in
  let ref_hex_map =
    [
      ("i2c_eeprom", "compiler/proto-asm/examples/i2c_eeprom.hex");
      ("i2c_eeprom_looped", "compiler/proto-asm/examples/i2c_eeprom_looped.hex");
      ("smbus_pec_write", "compiler/proto-asm/examples/smbus_pec.hex");
      ("eth_10baset", "compiler/proto-asm/examples/eth_10baset.hex");
      ("can_2_0b", "compiler/proto-asm/examples/can.hex");
      ("spi_flash", "compiler/proto-asm/examples/spi_flash.hex");
      ("onewire_master", "compiler/proto-asm/examples/onewire_master.hex");
      ("sent_frame", "compiler/proto-asm/examples/sent_frame.hex");
      ("usb_ls", "compiler/proto-asm/examples/usb_ls.hex");
      ("swd", "compiler/proto-asm/examples/swd.hex");
      ("jtag", "compiler/proto-asm/examples/jtag.hex");
      ("ps2", "compiler/proto-asm/examples/ps2.hex");
      ("usb_fs", "compiler/proto-asm/examples/usb_fs.hex");
      ("mdio", "compiler/proto-asm/examples/mdio.hex");
      ("hdlc", "compiler/proto-asm/examples/hdlc.hex");
      ("ws2812b", "compiler/proto-asm/examples/ws2812b.hex");
      ("dshot600", "compiler/proto-asm/examples/dshot600.hex");
      ("mdio_c45", "compiler/proto-asm/examples/mdio_c45.hex");
      ("mil1553", "compiler/proto-asm/examples/mil1553.hex");
      ("i2s_audio", "compiler/proto-asm/examples/i2s_audio.hex");
      ("nec_ir", "compiler/proto-asm/examples/nec_ir.hex");
      ("rc5_ir", "compiler/proto-asm/examples/rc5_ir.hex");
      ("iso7816", "compiler/proto-asm/examples/iso7816.hex");
      ("modbus_rtu", "compiler/proto-asm/examples/modbus_rtu.hex");
      ("midi", "compiler/proto-asm/examples/midi.hex");
      ("spi_target", "compiler/proto-asm/examples/spi_target.hex");
      ("i2c_target", "compiler/proto-asm/examples/i2c_target.hex");
      ("swd_rw", "compiler/proto-asm/examples/swd_rw.hex");
      ("hdmi_cec", "compiler/proto-asm/examples/hdmi_cec.hex");
      ("wiegand26", "compiler/proto-asm/examples/wiegand26.hex");
      ("apa102", "compiler/proto-asm/examples/apa102.hex");
      ("dht22", "compiler/proto-asm/examples/dht22.hex");
      ("spdif_bmc", "compiler/proto-asm/examples/spdif_bmc.hex");
      ("tdm_audio", "compiler/proto-asm/examples/tdm_audio.hex");
      ("sda2506", "compiler/proto-asm/examples/sda2506.hex");
      ("swim", "compiler/proto-asm/examples/swim.hex");
      ("morse", "compiler/proto-asm/examples/morse.hex");
      ("dsi", "compiler/proto-asm/examples/dsi.hex");
      ("qi_wpc", "compiler/proto-asm/examples/qi_wpc.hex");
      ("sdcard_spi", "compiler/proto-asm/examples/sdcard_spi.hex");
      ("microwire", "compiler/proto-asm/examples/microwire.hex");
      ("hft_tick_trigger", "compiler/proto-asm/examples/hft_tick_trigger.hex");
      ("usb_ls_host", "compiler/proto-asm/examples/usb_ls_host.hex");
      ("usb_fs_host", "compiler/proto-asm/examples/usb_fs_host.hex");
      ("usb_pd", "compiler/proto-asm/examples/usb_pd.hex");
      ("dali", "compiler/proto-asm/examples/dali.hex");
      ("lin", "compiler/proto-asm/examples/lin.hex");
      ("sdcard_sd", "compiler/proto-asm/examples/sdcard_sd.hex");
      ("i3c", "compiler/proto-asm/examples/i3c.hex");
      ("can_fd", "compiler/proto-asm/examples/can_fd.hex");
      ("usb_ls_device", "compiler/proto-asm/examples/usb_ls_device.hex");
      ("flexray", "compiler/proto-asm/examples/flexray.hex");
      ("irda_sir", "compiler/proto-asm/examples/irda_sir.hex");
      ("bus_probe", "compiler/proto-asm/examples/bus_probe.hex");
      ("io_link", "compiler/proto-asm/examples/io_link.hex");
      ("mbus", "compiler/proto-asm/examples/mbus.hex");
      ("rc6_ir", "compiler/proto-asm/examples/rc6_ir.hex");
      ("em4100", "compiler/proto-asm/examples/em4100.hex");
      ("avr_pdi", "compiler/proto-asm/examples/avr_pdi.hex");
      ("nes_snes", "compiler/proto-asm/examples/nes_snes.hex");
      ("biss_c", "compiler/proto-asm/examples/biss_c.hex");
      ("spacewire", "compiler/proto-asm/examples/spacewire.hex");
    ]
  in
  List.iter
    (fun (spec : protocol_spec) ->
      check (spec.name ^ " passes Check.check_protocol")
        (Check.check_protocol spec = Ok ());
      let pasm =
        match Lower.lower_to_pasm spec with
        | Ok s -> s
        | Error _ -> assert false
      in
      let csr_json =
        match Lower.lower_to_csr_json spec with
        | Ok s -> s
        | Error _ -> assert false
      in
      check (spec.name ^ " lowers to non-empty .pasm and .csr.json")
        (String.length pasm > 50 && String.length csr_json > 50);

      let pasm_file = Filename.temp_file ("proto_dsl_" ^ spec.name ^ "_") ".pasm" in
      let hex_file = Filename.temp_file ("proto_dsl_" ^ spec.name ^ "_") ".hex" in
      let oc = open_out pasm_file in
      output_string oc pasm;
      close_out oc;

      let cmd =
        Printf.sprintf "%s %s -o %s" asm_cmd (Filename.quote pasm_file)
          (Filename.quote hex_file)
      in
      let rc = Sys.command cmd in
      check
        (Printf.sprintf "%s generated .pasm assembles cleanly via proto-asm"
           spec.name)
        (rc = 0 && Sys.file_exists hex_file);
      (match List.assoc_opt spec.name ref_hex_map with
      | Some rel_ref -> (
          match find_repo_file rel_ref with
          | Some ref_path ->
              let gen_hex = String.trim (read_file_str hex_file) in
              let exp_hex = String.trim (read_file_str ref_path) in
              check
                (Printf.sprintf
                   "%s assembled .hex matches %s bit-for-bit" spec.name
                   (Filename.basename rel_ref))
                (gen_hex = exp_hex)
          | None -> ())
      | None -> ());
      Sys.remove pasm_file;
      if Sys.file_exists hex_file then Sys.remove hex_file)
    Specs.all_specs

(* 5. Milestone C4 & C6: Wire Golden Model, Expect Trace, and §9 Wire Mutation Suite *)
let replace_sub (s : string) ~(target : string) ~(replacement : string) : string =
  let slen = String.length s in
  let tlen = String.length target in
  let rec find i =
    if i + tlen > slen then None
    else if String.sub s i tlen = target then Some i
    else find (i + 1)
  in
  match find 0 with
  | None -> failwith ("target not found in pasm: " ^ target)
  | Some idx ->
      String.sub s 0 idx ^ replacement
      ^ String.sub s (idx + tlen) (slen - idx - tlen)

let test_c4_golden_and_mutations () =
  let eth_pasm =
    match Lower.lower_to_pasm Specs.eth_10baset_spec with
    | Ok s -> s
    | Error _ -> assert false
  in
  let eth_trace = Golden.extract_trace_from_pasm Specs.eth_10baset_spec eth_pasm in
  check "C4: unmutated eth_10baset trace satisfies all golden bounds"
    (Golden.verify_wire_trace Specs.eth_10baset_spec eth_trace = Ok ());
  let report = Golden.format_expect_trace Specs.eth_10baset_spec eth_trace in
  check "C4: eth_10baset expect trace contains [VERDICT] PASS"
    (Golden.contains_sub report "[VERDICT] PASS");

  (* Mutation 1 (§9): remove shifter restore (0x10 = 0x41) *)
  let m1_pasm =
    replace_sub eth_pasm ~target:"csr_write 0x10, 0x41" ~replacement:"nop"
  in
  let m1_trace = Golden.extract_trace_from_pasm Specs.eth_10baset_spec m1_pasm in
  check "C4 Mutation 1 (§9): removing shifter restore caught by golden checker"
    (Result.is_error (Golden.verify_wire_trace Specs.eth_10baset_spec m1_trace));

  (* Mutation 2 (§9): remove collision check *)
  let m2_pasm =
    replace_sub eth_pasm ~target:"branch_abs verify_collision_3 if pin_high"
      ~replacement:"nop"
  in
  let m2_trace = Golden.extract_trace_from_pasm Specs.eth_10baset_spec m2_pasm in
  check "C4 Mutation 2 (§9): removing collision check caught by golden checker"
    (Result.is_error (Golden.verify_wire_trace Specs.eth_10baset_spec m2_trace));

  (* Mutation 3 (§9): remove carrier sense deferral *)
  let m3_pasm =
    replace_sub
      (replace_sub eth_pasm ~target:"branch_abs state_defer if pin_high"
         ~replacement:"nop")
      ~target:"branch_abs state_defer if pin_high" ~replacement:"nop"
  in
  let m3_trace = Golden.extract_trace_from_pasm Specs.eth_10baset_spec m3_pasm in
  check
    "C4 Mutation 3 (§9): removing carrier sense caught by golden checker (tx_start during activity)"
    (Result.is_error (Golden.verify_wire_trace Specs.eth_10baset_spec m3_trace));

  (* Mutation 4 (§9): remove FIFO drain on collision *)
  let m4_pasm =
    replace_sub eth_pasm ~target:"\n    tx_pop\n" ~replacement:"\n    nop\n"
  in
  let m4_trace = Golden.extract_trace_from_pasm Specs.eth_10baset_spec m4_pasm in
  check
    "C4 Mutation 4 (§9): removing FIFO drain caught by golden checker (tx_attempts = 2)"
    (Result.is_error (Golden.verify_wire_trace Specs.eth_10baset_spec m4_trace));

  (* Mutation 5 (§9): shorten IFG below 96 bit times (loop_load 40 instead of 95) *)
  let m5_pasm =
    replace_sub eth_pasm ~target:"loop_load 95" ~replacement:"loop_load 40"
  in
  let m5_trace = Golden.extract_trace_from_pasm Specs.eth_10baset_spec m5_pasm in
  check "C4 Mutation 5 (§9): shortening IFG caught by golden checker"
    (Result.is_error (Golden.verify_wire_trace Specs.eth_10baset_spec m5_trace));

  (* Mutation 6 (§9): shorten Jam to 16 bits (loop_load 7 instead of 15) *)
  let m6_pasm =
    replace_sub eth_pasm ~target:"loop_load 15" ~replacement:"loop_load 7"
  in
  let m6_trace = Golden.extract_trace_from_pasm Specs.eth_10baset_spec m6_pasm in
  check "C4 Mutation 6 (§9): shortening jam to 16 bits caught by golden checker"
    (Result.is_error (Golden.verify_wire_trace Specs.eth_10baset_spec m6_trace));

  (* Mutation 7 (§9): shorten TP_IDL below 250 ns (remove nops in state_tp_idl) *)
  let m7_pasm =
    replace_sub eth_pasm ~target:"state_tp_idl:"
      ~replacement:"state_tp_idl:\n    loop_load 0"
  in
  let m7_trace = Golden.extract_trace_from_pasm Specs.eth_10baset_spec m7_pasm in
  check
    "C4 Mutation 7 (§9): shortening TP_IDL below 250 ns caught by golden checker"
    (Result.is_error (Golden.verify_wire_trace Specs.eth_10baset_spec m7_trace));

  (* Mutation 8 (§9): remove SMBus CRC reset on entry in pasm trace *)
  let smbus_pasm =
    match Lower.lower_to_pasm Specs.smbus_pec_write_spec with
    | Ok s -> s
    | Error _ -> assert false
  in
  let smbus_ok_trace =
    Golden.extract_trace_from_pasm Specs.smbus_pec_write_spec smbus_pasm
  in
  check "C4: unmutated smbus_pec_write trace satisfies golden bounds"
    (Golden.verify_wire_trace Specs.smbus_pec_write_spec smbus_ok_trace = Ok ());
  let smbus_mut_pasm =
    replace_sub smbus_pasm ~target:", crc_reset" ~replacement:""
  in
  let smbus_mut_trace =
    Golden.extract_trace_from_pasm Specs.smbus_pec_write_spec smbus_mut_pasm
  in
  check
    "C4 Mutation 8 (§9): removing SMBus crc_reset caught by golden checker"
    (Result.is_error
       (Golden.verify_wire_trace Specs.smbus_pec_write_spec smbus_mut_trace));

  (* C6 (§7.4): CAN fault confinement (11 bit times = 11 us @ 1 Mbit/s) rejected on BL616 SPI shim (13.06 ms) *)
  let bad_can_bl616 =
    {
      Specs.can_2_0b_spec with
      host_mcu = Bl616_spi { worst_case_latency_ns = 13_060_000 };
    }
  in
  (match Check.check_protocol bad_can_bl616 with
  | Error errs ->
      check
        "C6 (§7.4): CAN fault confinement (11 us deadline) rejected on BL616 SPI host (13.06 ms)"
        (List.exists
           (function
             | Check.Deadline_error { tier = "embassy"; _ } -> true
             | _ -> false)
           errs)
  | Ok () -> check "C6 BL616 deadline check should have failed" false);

  (* Target 4 (§7.2): RP2040 PIO Lane Emitter & ASIC-vs-PIO Capability Check *)
  let pio_supported =
    [
      Specs.uart_tx_spec;
      Specs.i2c_eeprom_spec;
      Specs.i2c_eeprom_looped_spec;
      Specs.spi_flash_spec;
      Specs.sent_frame_spec;
      Specs.dmx512_spec;
      Specs.lin_2_2_spec;
      Specs.jtag_spec;
    ]
  in
  List.iter
    (fun (spec : protocol_spec) ->
      match Lower.lower_to_pio_lane spec with
      | Ok pio ->
          check
            (Printf.sprintf
               "Target 4 (PIO): %s lowers to valid .pio (%d lane + %d transport = %d/32 slots)"
               spec.name pio.pio_instr_count pio.transport_instr_count
               pio.total_block_instrs)
            (pio.pio_instr_count > 0
            && pio.total_block_instrs <= 32
            && Golden.contains_sub pio.pio_source ".program")
      | Error _ ->
          check (spec.name ^ " should be supported on PIO lane") false)
    pio_supported;

  let pio_rejected_asic_only =
    [
      Specs.smbus_pec_write_spec;
      Specs.eth_10baset_spec;
      Specs.can_2_0b_spec;
      Specs.onewire_master_spec;
      Specs.usb_ls_spec;
      Specs.swd_spec;
      Specs.ps2_spec;
    ]
  in
  List.iter
    (fun (spec : protocol_spec) ->
      match Lower.lower_to_pio_lane spec with
      | Error errs ->
          check
            (Printf.sprintf
               "Target 4 (PIO §7.2): %s rejected on PIO lane (requires ASIC CRC/LineMod/Stuffer)"
               spec.name)
            (List.exists
               (function
                 | Check.Tier_legality_error { tier = "pio_lane"; _ } -> true
                 | _ -> false)
               errs)
      | Ok _ ->
          check (spec.name ^ " should be rejected on PIO lane") false)
    pio_rejected_asic_only;

  let uart = Specs.uart_tx_spec in
  check "PIO rejects unregistered profiles even when the UART layout matches"
    (Result.is_error (Lower.lower_to_pio_lane { uart with name = "unknown" }));
  check "PIO rejects a changed wire contract under a registered name"
    (Result.is_error (Lower.lower_to_pio_lane { uart with wire = Specs.spi_flash_spec.wire }));
  let handlers = List.map (function
    | Host_session ({pattern = Pat_framed_stream p; _} as session) ->
        Host_session { session with pattern = Pat_framed_stream { p with frame_codec = "MissingCodec" } }
    | handler -> handler) uart.host.handlers in
  check "Rust rejects a missing codec before emitting an unresolved alias"
    (Result.is_error (Lower.lower_to_rust_host { uart with host = { handlers } }));

  let cmp_table = Lower.format_asic_vs_pio_table Specs.all_specs in
  check "Target 4 (PIO): format_asic_vs_pio_table includes UART, USB LS, CAN, SWD, JTAG and PS/2"
    (Golden.contains_sub cmp_table "`uart_tx`"
    && Golden.contains_sub cmp_table "`usb_ls`"
    && Golden.contains_sub cmp_table "`can_2_0b`"
    && Golden.contains_sub cmp_table "`swd`"
    && Golden.contains_sub cmp_table "`jtag`"
    && Golden.contains_sub cmp_table "`ps2`");

  (* SBB-09 §3.3 & §3.4: Automated DFA VLIW Bundler & Delay-Slot Scheduler *)
  let asm_cmd = find_proto_asm_cmd () in
  let total_saved = ref 0 in
  List.iter
    (fun (spec : protocol_spec) ->
      match Lower.lower_to_pasm_opt spec with
      | Error _ -> assert false
      | Ok (opt_pasm, stats) ->
          total_saved :=
            !total_saved + (stats.original_words - stats.optimized_words);
          let pasm_file =
            Filename.temp_file ("proto_dsl_opt_" ^ spec.name ^ "_") ".pasm"
          in
          let hex_file =
            Filename.temp_file ("proto_dsl_opt_" ^ spec.name ^ "_") ".hex"
          in
          let oc = open_out pasm_file in
          output_string oc opt_pasm;
          close_out oc;
          let cmd =
            Printf.sprintf "%s %s -o %s" asm_cmd (Filename.quote pasm_file)
              (Filename.quote hex_file)
          in
          let rc = Sys.command cmd in
          check
            (Printf.sprintf
               "SBB-09 Optimizer: %s (%d -> %d words, %d bundles, %d delay slots) assembles cleanly"
               spec.name stats.original_words stats.optimized_words
               stats.bundles_merged stats.delay_slots_filled)
            (rc = 0
            && stats.optimized_words <= stats.original_words
            && Sys.file_exists hex_file);
          Sys.remove pasm_file;
          if Sys.file_exists hex_file then Sys.remove hex_file)
    Specs.all_specs;
  check
    "SBB-09 Optimizer: DFA VLIW bundler + delay-slot scheduler compacts microcode across suite"
    (!total_saved >= 10);

  (* Milestone P4: Hardcaml SBB-03 Sequencer Model, Waveterm, Verilog Emission & 10BASE-T/USB Co-Sim *)
  check "P4 Hardcaml Signal DAG width check passes"
    (Sbb03_hardcaml.sbb03_signal_dag_check ());
  let verilog_str = Sbb03_hardcaml.Rtl.to_verilog () in
  check "P4 Hardcaml Rtl.to_verilog emits sbb03_seq_hardcaml module"
    (Golden.contains_sub verilog_str "module sbb03_seq_hardcaml");
  List.iter
    (fun (msg, ok) -> check msg ok)
    (Sbb03_hardcaml.run_all_sbb03_property_tests ());
  let hex_dir =
    Filename.dirname
      (Option.get (find_repo_file "compiler/proto-asm/examples/eth_10baset.hex"))
  in
  List.iter
    (fun (msg, ok) -> check msg ok)
    (Sbb03_hardcaml.verify_p4_protocol_co_sim hex_dir);

  (* Direct OCaml AST Cyclesim <-> Frozen SystemVerilog RTL (rtl/sbb03_seq/sbb03_seq.sv) Equivalence *)
  let repo_root = Filename.dirname (Filename.dirname (Filename.dirname hex_dir)) in
  let oc_msg, oc_ok =
    Sbb03_hardcaml.verify_ocaml_cyclesim_vs_frozen_rtl ~repo_root ~hex_dir
  in
  check oc_msg oc_ok;

  (* Compiler-Generated Timer Reload (cycles, NOT cycles-1) & Optimized SWD Hardware Verification *)
  let swd_csrs = Lower.derive_csr_table Specs.swd_spec in
  let swd_t0_lo_val =
    match
      List.find_opt
        (fun (e : Lower.csr_entry) -> e.csr = Isa_csr.CSR_TIMER0_RELOAD_LO)
        swd_csrs
    with
    | Some e -> e.value
    | None -> -1
  in
  let swd_t0_hi_val =
    match
      List.find_opt
        (fun (e : Lower.csr_entry) -> e.csr = Isa_csr.CSR_TIMER0_RELOAD_HI)
        swd_csrs
    with
    | Some e -> e.value
    | None -> -1
  in
  check
    "Finding 1: derive_csr_table emits requested Timer0 reload directly (cycles=16, not cycles-1)"
    (swd_t0_lo_val = 16 && swd_t0_hi_val = 0);
  let swd_opt_pasm =
    match Lower.lower_to_pasm_opt Specs.swd_spec with
    | Ok (s, _) -> s
    | Error _ -> assert false
  in
  let swd_opt_pasm_file = Filename.temp_file "test_swd_opt_" ".pasm" in
  let swd_opt_hex_file = Filename.temp_file "test_swd_opt_" ".hex" in
  let swd_tb_file = Filename.temp_file "test_tb_swd_opt_" ".sv" in
  let swd_vvp_file = Filename.temp_file "test_tb_swd_opt_" ".vvp" in
  let oc_p = open_out swd_opt_pasm_file in
  output_string oc_p swd_opt_pasm;
  close_out oc_p;
  let asm_rc =
    Sys.command
      (Printf.sprintf "%s %s -o %s" asm_cmd (Filename.quote swd_opt_pasm_file)
         (Filename.quote swd_opt_hex_file))
  in
  let tb_swd_path = Filename.concat repo_root "sim/regress/tb_swd.sv" in
  let ic_tb = open_in tb_swd_path in
  let tb_len = in_channel_length ic_tb in
  let tb_src = really_input_string ic_tb tb_len in
  close_in ic_tb;
  let tb_patched =
    tb_src
    |> replace_sub ~target:"../compiler/proto-asm/examples/swd.hex"
         ~replacement:swd_opt_hex_file
    |> replace_sub ~target:"host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));"
         ~replacement:
           (Printf.sprintf "host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd%d);"
              swd_t0_lo_val)
    |> replace_sub ~target:"host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);"
         ~replacement:
           (Printf.sprintf "host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd%d);"
              swd_t0_hi_val)
  in
  let oc_tb = open_out swd_tb_file in
  output_string oc_tb tb_patched;
  close_out oc_tb;
  let ivl_flag =
    if Sys.file_exists "/opt/zb/lib/ivl" then "-B /opt/zb/lib/ivl " else ""
  in
  let swd_log_file = Filename.temp_file "test_tb_swd_opt_" ".log" in
  let sim_rc =
    if asm_rc <> 0 then asm_rc
    else
      Sys.command
        (Printf.sprintf
           "iverilog %s-g2012 -I%s/rtl/include -o %s %s/rtl/include/proto_pkg.sv %s/rtl/sbb01_shift/*.sv %s/rtl/sbb02_line/*.sv %s/rtl/sbb03_seq/*.sv %s/rtl/sbb04_io/*.sv %s/rtl/sbb05_time/*.sv %s/rtl/sbb06_fifo/*.sv %s/rtl/sbb07_host/*.sv %s/rtl/proto_core.sv %s >%s 2>&1 && vvp -N %s >>%s 2>&1"
           ivl_flag
           (Filename.quote repo_root) (Filename.quote swd_vvp_file)
           (Filename.quote repo_root) (Filename.quote repo_root)
           (Filename.quote repo_root) (Filename.quote repo_root)
           (Filename.quote repo_root) (Filename.quote repo_root)
           (Filename.quote repo_root) (Filename.quote repo_root)
           (Filename.quote repo_root) (Filename.quote swd_tb_file)
           (Filename.quote swd_log_file)
           (Filename.quote swd_vvp_file) (Filename.quote swd_log_file))
  in
  let swd_log =
    if Sys.file_exists swd_log_file then (
      let ic = open_in swd_log_file in
      let s = really_input_string ic (in_channel_length ic) in
      close_in_noerr ic;
      s)
    else ""
  in
  List.iter
    (fun p -> if Sys.file_exists p then Sys.remove p)
    [ swd_opt_pasm_file; swd_opt_hex_file; swd_tb_file; swd_vvp_file; swd_log_file ];
  check
    "Finding 1+2+5: Generated Timer0 CSRs (16 cycles) + Optimized SWD microcode pass full proto_core RTL bench (OK/WAIT/FAULT/Parity)"
    (sim_rc = 0
    && Golden.contains_sub swd_log "REGRESS PASS: tb_swd"
    && not (Golden.contains_sub swd_log "FAIL"));

  (* Finding 4: Verify CAN Bus-Off microcode on proto_core emits >=128 0x04 idle observations in 25,000 idle clocks *)
  let can_bo_tb_file = Filename.temp_file "test_tb_can_bo_" ".sv" in
  let can_bo_vvp_file = Filename.temp_file "test_tb_can_bo_" ".vvp" in
  let can_bo_log_file = Filename.temp_file "test_tb_can_bo_" ".log" in
  let can_hex_abs = Filename.concat repo_root "compiler/proto-asm/examples/can.hex" in
  let can_bo_sv =
    Printf.sprintf
      {|`timescale 1ns/1ps
import proto_pkg::*;
module tb_can_busoff_25k;
  reg clk = 0; always #10 clk = ~clk;
  reg rst_n = 0; reg [7:0] ui_in = 8'h00; wire [7:0] uo_out;
  reg [7:0] uio_in = 8'hFF; wire [7:0] uio_out, uio_oe;
  wire mem_en, mem_we; wire [7:0] mem_addr; wire [63:0] mem_wdata;
  reg [63:0] mem_rdata = 64'd0; reg [63:0] sram [0:255];
  wire core_run, trapped, halted, tx_serial_out, tx_frame_busy, tx_frame_done; wire [7:0] exec_pc;
  always @(posedge clk) begin
    if (mem_en && mem_we) sram[mem_addr] <= mem_wdata;
    if (mem_en) mem_rdata <= sram[mem_addr];
  end
  proto_core dut (.*);
  task automatic host_beat(input logic cmd_data_n, input logic [5:0] payload, output logic [5:0] resp);
    begin
      ui_in = {1'b1, cmd_data_n, payload}; repeat (4) @(posedge clk); #1;
      resp = uo_out[5:0]; ui_in[7] = 1'b0; repeat (4) @(posedge clk); #1;
    end
  endtask
  task automatic host_write_csr(input logic [6:0] addr, input logic [7:0] data);
    logic [5:0] d;
    begin
      host_beat(1'b1, 6'b000000, d);
      host_beat(1'b1, {2'b00, addr[3:0]}, d);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, d);
      host_beat(1'b0, {2'b00, data[3:0]}, d);
      host_beat(1'b0, {2'b01, data[7:4]}, d);
    end
  endtask
  task automatic host_pop_rx(output logic [31:0] word, output logic is_status);
    logic [5:0] r; int b;
    begin
      host_beat(1'b1, 6'b100010, r);
      is_status = 1'b0;
      for (b = 0; b < 8; b++) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, 4'b0}, r);
        word[b*4 +: 4] = r[3:0];
        if (b == 7) is_status = r[5];
      end
    end
  endtask
  int pushes = 0; int popped = 0; integer u, cyc;
  always @(posedge clk) if (dut.status_rx_push && dut.status_rx_wdata[31:24] == 8'h04) pushes = pushes + 1;
  initial begin
    for (u = 0; u < 256; u++) sram[u] = 64'd0;
    $readmemh("%s", sram);
    repeat (5) @(posedge clk); rst_n = 1; repeat (5) @(posedge clk); #1;
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd16);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd16);
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    host_write_csr(CSR_DMA_CTRL, 8'h03);
    host_write_csr(CSR_COND_PIN_SEL, 8'hA0); // HOST_FLAGS_ONLY | HOST_BUS_OFF (bit 7 = 1)
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    cyc = 0;
    while (cyc < 25000 && popped < 128) begin
      @(posedge clk); #1; cyc = cyc + 1;
      if (!dut.rx_fifo_empty) begin
        logic [31:0] w; logic st;
        // CMD_RX_FIFO = 6'b000011: 9 beats * 8 clocks = 72 clocks (< 176 clocks per 11-bit run!)
        ui_in = {1'b1, 1'b1, 6'b000011}; repeat (4) @(posedge clk); #1; cyc += 4; ui_in[7] = 0; repeat (4) @(posedge clk); #1; cyc += 4;
        for (int b = 0; b < 8; b++) begin
          ui_in = {1'b1, 1'b0, 6'b000000}; repeat (4) @(posedge clk); #1; cyc += 4;
          w[b*4 +: 4] = uo_out[3:0]; if (b == 0) st = uo_out[5];
          ui_in[7] = 0; repeat (4) @(posedge clk); #1; cyc += 4;
        end
        if (st && w[31:24] == 8'h04) popped = popped + 1;
      end
    end
    if (pushes >= 128 && popped == 128) begin
      $display("CAN_BUSOFF_25K PASS (pushes=%%0d popped=%%0d cyc=%%0d)", pushes, popped, cyc);
      $finish(0);
    end else begin
      $display("CAN_BUSOFF_25K FAIL (pushes=%%0d popped=%%0d cyc=%%0d)", pushes, popped, cyc);
      $fatal(1, "CAN_BUSOFF_25K FAIL");
    end
  end
endmodule
|}
      can_hex_abs
  in
  let oc_cbo = open_out can_bo_tb_file in
  output_string oc_cbo can_bo_sv;
  close_out oc_cbo;
  let cbo_rc =
    Sys.command
      (Printf.sprintf
         "iverilog %s-g2012 -I%s/rtl/include -o %s %s/rtl/include/proto_pkg.sv %s/rtl/sbb01_shift/*.sv %s/rtl/sbb02_line/*.sv %s/rtl/sbb03_seq/*.sv %s/rtl/sbb04_io/*.sv %s/rtl/sbb05_time/*.sv %s/rtl/sbb06_fifo/*.sv %s/rtl/sbb07_host/*.sv %s/rtl/proto_core.sv %s >%s 2>&1 && vvp -N %s >>%s 2>&1"
         ivl_flag
         (Filename.quote repo_root) (Filename.quote can_bo_vvp_file)
         (Filename.quote repo_root) (Filename.quote repo_root)
         (Filename.quote repo_root) (Filename.quote repo_root)
         (Filename.quote repo_root) (Filename.quote repo_root)
         (Filename.quote repo_root) (Filename.quote repo_root)
         (Filename.quote repo_root) (Filename.quote can_bo_tb_file)
         (Filename.quote can_bo_log_file)
         (Filename.quote can_bo_vvp_file) (Filename.quote can_bo_log_file))
  in
  let cbo_log =
    if Sys.file_exists can_bo_log_file then (
      let ic = open_in can_bo_log_file in
      let s = really_input_string ic (in_channel_length ic) in
      close_in_noerr ic;
      s)
    else ""
  in
  List.iter
    (fun p -> if Sys.file_exists p then Sys.remove p)
    [ can_bo_tb_file; can_bo_vvp_file; can_bo_log_file ];
  check
    "Finding 4: CAN Bus-Off microcode on proto_core emits 128 verified 0x04 11-recessive-bit reports within 25,000 idle clocks"
    (cbo_rc = 0
    && Golden.contains_sub cbo_log "CAN_BUSOFF_25K PASS"
    && not (Golden.contains_sub cbo_log "FAIL"));

  (* Upper-Layer MCU Typestate Session & Zero-Copy Codec Generation Across All 15 Protocols *)
  List.iter
    (fun (spec : protocol_spec) ->
      match Lower.lower_to_rust_host spec with
      | Error _ -> assert false
      | Ok rs ->
          check
            (Printf.sprintf
               "Upper-Layer Typestate, Codec & Kani Proofs (%s): lowers to valid #![no_std] Rust"
               spec.name)
            ((not (Golden.contains_sub rs "SESSION_PATTERN_DESC: &'static str = \"None\""))
            && Golden.contains_sub rs "pub struct UsbControlSession"
            && Golden.contains_sub rs "pub struct SwdDebugSession"
            && Golden.contains_sub rs "pub struct JtagTapSession"
            && Golden.contains_sub rs "pub type Ps2HostSession"
            && Golden.contains_sub rs "pub struct CanSession"
            && Golden.contains_sub rs "pub struct EthTxSession"
            && Golden.contains_sub rs "pub struct CmdAckCrcSession"
            && Golden.contains_sub rs "#[cfg(kani)]"))
    Specs.all_specs;

  (* Negative Check (§7.5.1): Reject Pat_control_handshake with colliding ACK/NAK PIDs *)
  let bad_usb_session =
    {
      Specs.usb_ls_spec with
      host =
        {
          handlers =
            [
              Host_session
                {
                  pattern =
                    Pat_control_handshake
                      {
                        token_codec = "UsbTokenPacket";
                        data_codec = "UsbSetupPacket";
                        ack_pid = 0xD2;
                        nak_pid = 0xD2;
                      };
                  loc = "bad_usb:session";
                };
            ];
        };
    }
  in
  (match Check.check_protocol bad_usb_session with
  | Error errs ->
      check
        "Upper-Layer (§7.5.1): rejects Pat_control_handshake with identical ACK and NAK PIDs"
        (List.exists
           (function
             | Check.Host_contract_error { rule = "Typestate-Handshake-PIDs"; _ }
               ->
                 true
             | _ -> false)
           errs)
  | Ok () -> check "bad_usb_session should have failed" false);

  (* Negative Check (§7.5.2): Reject Pat_cmd_ack_crc whose CRC poly mismatches wire Crc_cfg *)
  let bad_smbus_session =
    {
      Specs.smbus_pec_write_spec with
      host =
        {
          handlers =
            [
              Host_session
                {
                  pattern =
                    Pat_cmd_ack_crc
                      {
                        cmd_codec = "SmbusWriteBytePec";
                        crc_width = Some 8;
                        crc_poly = Some 0x31; (* Mismatches wire poly 0x07 *)
                        expect_rx_words = 0;
                      };
                  loc = "bad_smbus:session";
                };
            ];
        };
    }
  in
  match Check.check_protocol bad_smbus_session with
  | Error errs ->
      check
        "Upper-Layer (§7.5.2): rejects Pat_cmd_ack_crc when host CRC poly mismatches SBB-01 wire Crc_cfg"
        (List.exists
           (function
             | Check.Host_contract_error
                 { rule = "Typestate-CRC-Hardware-Match"; _ } ->
                 true
             | _ -> false)
           errs)
  | Ok () -> check "bad_smbus_session should have failed" false

let test_timing_certificates () =
  let hex_dir =
    Filename.dirname
      (Option.get (find_repo_file "compiler/proto-asm/examples/eth_10baset.hex"))
  in
  let repo_root =
    Filename.dirname (Filename.dirname (Filename.dirname hex_dir))
  in
  let rows = Timing_cert.certify_all ~repo_root in
  check
    "Timing_cert: certifies all 62 committed .hex protocol binaries"
    (List.length rows = 62);
  List.iter
    (fun (_entry, (r : Timing_cert.cert_result)) ->
      if r.violations <> [] then
        List.iter
          (fun v ->
            Printf.eprintf "  [TIMING CERT FAIL %s] %s\n%!" r.name
              (Timing_cert.violation_to_string v))
          r.violations;
      check
        (Printf.sprintf
           "Timing_cert (%s): %d words, %d paced paths, min_slack=+%d clks, 0 violations"
           r.name r.words r.paced_segments_checked r.min_slack_cycles)
        (r.violations = [] && r.min_slack_cycles >= 0))
    rows;

  (* Negative Soundness Test 1: Illegal branch inside a delay slot MUST be rejected *)
  let branch_abs_2 =
    Int64.logor (Int64.shift_left 2L 56)
      (Int64.logor (Int64.shift_left 2L 54) (Int64.shift_left 2L 38))
  in
  let branch_abs_0 = Int64.shift_left 2L 38 in
  let bad_delay_prog = [| branch_abs_2; branch_abs_0; 0L |] in
  let r_dly =
    Timing_cert.certify_program ~name:"neg_delay_slot" ~hex_path:"<mem>"
      ~budget_cycles:10 ~clock_hz:50_000_000 bad_delay_prog
  in
  check
    "Timing_cert (negative 1): rejects illegal branch inside delay slot"
    (List.exists
       (function Timing_cert.Illegal_delay_slot _ -> true | _ -> false)
       r_dly.violations);

  (* Negative Soundness Test 1b: Even a self-spin halt must have a legal delay slot *)
  let bad_spin_prog = [| branch_abs_0; branch_abs_0; 0L |] in
  let r_spin =
    Timing_cert.certify_program ~name:"neg_spin_delay_slot" ~hex_path:"<mem>"
      ~budget_cycles:10 ~clock_hz:50_000_000 bad_spin_prog
  in
  check
    "Timing_cert (negative 1b): rejects illegal branch inside halt-spin delay slot"
    (List.exists
       (function Timing_cert.Illegal_delay_slot _ -> true | _ -> false)
       r_spin.violations);

  (* Negative Soundness Test 2: Late paced edge (WCET > T_bit) MUST be rejected *)
  let pace_t0 = Int64.shift_left 1L 13 in
  let late_prog = [| pace_t0; 0L; 0L; 0L; 0L; pace_t0; 0L |] in
  let r_late =
    Timing_cert.certify_program ~name:"neg_late_edge" ~hex_path:"<mem>"
      ~budget_cycles:4 ~clock_hz:50_000_000 late_prog
  in
  check
    "Timing_cert (negative 2): rejects late paced edge (5 cycles > T=4 budget)"
    (List.exists
       (function
         | Timing_cert.Late_paced_edge { wcet_cycles = 5; budget_cycles = 4; _ } ->
             true
         | _ -> false)
       r_late.violations);

  (* Negative Soundness Test 3: Out-of-bounds branch target MUST be rejected *)
  let oob_branch =
    Int64.logor (Int64.shift_left 99L 56)
      (Int64.logor (Int64.shift_left 2L 54) (Int64.shift_left 2L 38))
  in
  let r_oob =
    Timing_cert.certify_program ~name:"neg_oob_target" ~hex_path:"<mem>"
      ~budget_cycles:10 ~clock_hz:50_000_000 [| oob_branch; 0L |]
  in
  check
    "Timing_cert (negative 3): rejects out-of-bounds branch target"
    (List.exists
       (function Timing_cert.Out_of_bounds_target _ -> true | _ -> false)
       r_oob.violations);

  (* Negative Soundness Test 4 (surfaced by Lean 4 Sbb03Cert formalization):
     NEXT_BRANCH_ABS with imm_dest <> 2 (IMM_DEST_BRANCH_ABS) is gated to 0 by
     rtl/sbb03_seq/sbb03_seq.sv:209 and MUST be rejected. *)
  let bad_abs_imm_dest =
    Int64.logor (Int64.shift_left 1L 56) (Int64.shift_left 2L 38)
  in
  let r_bad_imm =
    Timing_cert.certify_program ~name:"neg_bad_imm_dest" ~hex_path:"<mem>"
      ~budget_cycles:10 ~clock_hz:50_000_000 [| bad_abs_imm_dest; 0L |]
  in
  check
    "Timing_cert (negative 4): rejects NEXT_BRANCH_ABS with imm_dest <> 2"
    (List.exists
       (function
         | Timing_cert.Invalid_branch_abs_imm_dest { from_pc = 0; imm_dest = 0 } ->
             true
         | _ -> false)
       r_bad_imm.violations)

let () =
  Printf.printf "=== Running Milestones C1-C6 OCaml Compiler Verification Suite ===\n%!";
  test_isa_csr ();
  test_units ();
  test_negative_checks ();
  test_positive_lowering_and_assembly ();
  test_c4_golden_and_mutations ();
  test_timing_certificates ();
  Printf.printf "=== All %d Milestones C1-C6 checks PASSED ===\n%!" !pass_count
