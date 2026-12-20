(* ============================================================================ *)
(* File: compiler/proto-dsl/bin/main.ml                                         *)
(* Description: CLI for the OCaml protocol-spec compiler (proto-dsl).           *)
(* ============================================================================ *)

open Proto_dsl

let usage_msg =
  "proto-dsl --spec <name> [--out-pasm <file>] [--out-csr <file>] [--out-rust <file>] [--out-pio <file>] [--asic-vs-pio] [--print-golden] [--check-only]"

let spec_name = ref "uart_tx"
let out_pasm = ref ""
let out_csr = ref ""
let out_rust = ref ""
let out_pio = ref ""
let out_sbb03_v = ref ""
let optimize = ref false
let print_asic_vs_pio = ref false
let print_sbb03_waves = ref false
let print_golden = ref false
let check_only = ref false
let certify_all = ref false
let repo_root_arg = ref "."
let out_cert_md = ref ""

let speclist =
  [
    ("--spec", Arg.Set_string spec_name, "Built-in protocol spec to compile");
    ("--out-pasm", Arg.Set_string out_pasm, "Output path for .pasm microcode");
    ("--out-csr", Arg.Set_string out_csr, "Output path for .csr.json table");
    ("--out-rust", Arg.Set_string out_rust, "Output path for Layer-1 Rust host module");
    ("--out-pio", Arg.Set_string out_pio, "Output path for RP2040 .pio protocol lane");
    ("--emit-sbb03-verilog", Arg.Set_string out_sbb03_v, "Emit Hardcaml SBB-03 Verilog module (Milestone P4)");
    ("--print-sbb03-waves", Arg.Set print_sbb03_waves, "Print Hardcaml Waveterm ASCII waveform of SBB-03 sequencer");
    ("--optimize", Arg.Set optimize, "Run SBB-09 §3.3/§3.4 DFA VLIW bundler and delay-slot scheduler");
    ("--asic-vs-pio", Arg.Set print_asic_vs_pio, "Print ASIC-vs-PIO comparison table for all built-in specifications");
    ("--print-golden", Arg.Set print_golden, "Print golden wire expect trace");
    ("--check-only", Arg.Set check_only, "Run compile-time safety checks only");
    ("--certify-all", Arg.Set certify_all, "Run static whole-program timing & delay-slot certifier across all committed .hex programs");
    ("--repo-root", Arg.Set_string repo_root_arg, "Repository root path for --certify-all (default: .)");
    ("--out-cert-md", Arg.Set_string out_cert_md, "Write Markdown timing certificate report to file");
  ]

let write_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let () =
  Arg.parse speclist (fun _ -> ()) usage_msg;
  if !out_sbb03_v <> "" then (
    write_file !out_sbb03_v (Sbb03_hardcaml.Rtl.to_verilog ());
    if not !print_sbb03_waves && not !print_asic_vs_pio then exit 0);
  if !print_sbb03_waves then (
    let sim = Sbb03_hardcaml.Cyclesim.create () in
    let waves = Sbb03_hardcaml.Waveterm.create () in
    Sbb03_hardcaml.load_branch_test_prog sim;
    Sbb03_hardcaml.reset_sim sim;
    sim.inputs.core_run <- true;
    for _ = 1 to 14 do
      let out = Sbb03_hardcaml.Cyclesim.cycle sim in
      Sbb03_hardcaml.Waveterm.record waves ~core_run:sim.inputs.core_run out
    done;
    print_string (Sbb03_hardcaml.Waveterm.render ~max_cycles:14 waves);
    exit 0);
  if !print_asic_vs_pio then (
    print_string (Lower.format_asic_vs_pio_table Specs.all_specs);
    exit 0);
  if !certify_all then (
    let rows = Timing_cert.certify_all ~repo_root:!repo_root_arg in
    let md = Timing_cert.format_markdown_report rows in
    if !out_cert_md <> "" then write_file !out_cert_md md;
    print_string md;
    let any_fail = List.exists (fun (_, r) -> r.Timing_cert.violations <> []) rows in
    exit (if any_fail then 1 else 0));
  let spec =
    match
      List.find_opt
        (fun (s : Ast.protocol_spec) -> s.name = !spec_name)
        Specs.all_specs
    with
    | Some s -> s
    | None ->
        Printf.eprintf "Unknown --spec %S\n" !spec_name;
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
        if !optimize then
          match Lower.lower_to_pasm_opt spec with
          | Ok (s, _) -> s
          | Error _ -> assert false
        else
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
        | Error errs ->
            List.iter (fun e -> Printf.eprintf "RUST ERROR: %s\n" (Check.error_to_string e)) errs;
            exit 1
      in
      (* Check all requested targets before replacing any outputs. *)
      let lane =
        if !out_pio = "" then None
        else match Lower.lower_to_pio_lane spec with
          | Ok pio -> Some pio.pio_source
          | Error errs ->
              List.iter (fun e -> Printf.eprintf "PIO ERROR: %s\n" (Check.error_to_string e)) errs;
              exit 1
      in
      if !out_pasm <> "" then write_file !out_pasm pasm;
      if !out_csr <> "" then write_file !out_csr csr_json;
      if !out_rust <> "" then write_file !out_rust rust_host;
      Option.iter (write_file !out_pio) lane;
      if !print_golden then (
        let trace = Golden.extract_trace_from_pasm spec pasm in
        print_string (Golden.format_expect_trace spec trace));
      if
        !out_pasm = ""
        && !out_csr = ""
        && !out_rust = ""
        && !out_pio = ""
        && not !print_golden
      then print_string pasm
