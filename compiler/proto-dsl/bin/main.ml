(* ============================================================================ *)
(* File: compiler/proto-dsl/bin/main.ml                                         *)
(* Description: CLI for the OCaml protocol-spec compiler (proto-dsl).           *)
(* ============================================================================ *)

open Proto_dsl

let usage_msg =
  "proto-dsl --spec <uart_tx|i2c_eeprom|smbus_pec_write|eth_10baset|can_2_0b> [--out-pasm <file>] [--out-csr <file>] [--out-rust <file>] [--print-golden] [--check-only]"

let spec_name = ref "uart_tx"
let out_pasm = ref ""
let out_csr = ref ""
let out_rust = ref ""
let print_golden = ref false
let check_only = ref false

let speclist =
  [
    ("--spec", Arg.Set_string spec_name, "Built-in protocol spec to compile");
    ("--out-pasm", Arg.Set_string out_pasm, "Output path for .pasm microcode");
    ("--out-csr", Arg.Set_string out_csr, "Output path for .csr.json table");
    ("--out-rust", Arg.Set_string out_rust, "Output path for Layer-1 Rust host module");
    ("--print-golden", Arg.Set print_golden, "Print golden wire expect trace");
    ("--check-only", Arg.Set check_only, "Run compile-time safety checks only");
  ]

let write_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let () =
  Arg.parse speclist (fun _ -> ()) usage_msg;
  let spec =
    match !spec_name with
    | "uart_tx" -> Specs.uart_tx_spec
    | "i2c_eeprom" -> Specs.i2c_eeprom_spec
    | "smbus_pec_write" -> Specs.smbus_pec_write_spec
    | "eth_10baset" -> Specs.eth_10baset_spec
    | "can_2_0b" -> Specs.can_2_0b_spec
    | other ->
        Printf.eprintf
          "Unknown --spec %S (available: uart_tx, i2c_eeprom, smbus_pec_write, eth_10baset, can_2_0b)\n"
          other;
        exit 2
  in
  match Check.check_protocol spec with
  | Error errs ->
      List.iter
        (fun e -> Printf.eprintf "ERROR: %s\n" (Check.error_to_string e))
        errs;
      exit 1
  | Ok () ->
      if !check_only then (
        Printf.printf "OK: %s passed all wire, deadline, and host contract checks.\n"
          spec.name;
        exit 0);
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
      let rust_host =
        match Lower.lower_to_rust_host spec with
        | Ok s -> s
        | Error _ -> assert false
      in
      if !out_pasm <> "" then write_file !out_pasm pasm;
      if !out_csr <> "" then write_file !out_csr csr_json;
      if !out_rust <> "" then write_file !out_rust rust_host;
      if !print_golden then (
        let trace = Golden.extract_trace_from_pasm spec pasm in
        print_string (Golden.format_expect_trace spec trace));
      if !out_pasm = "" && !out_csr = "" && !out_rust = "" && not !print_golden
      then print_string pasm
