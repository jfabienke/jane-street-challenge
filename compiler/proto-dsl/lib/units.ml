(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/units.ml                                        *)
(* Description: Phantom-typed physical units (clocks, ns, us, ms, bit_times,    *)
(*              bits, bytes, hz), clock-aware conversions, and Fractional-N     *)
(*              baud solver (§7.1.1).                                           *)
(* ============================================================================ *)

type clocks
type ns
type us
type ms
type bit_times
type bits
type bytes
type hz

type 'u qty = Qty of int

let clocks (n : int) : clocks qty = Qty n
let ns (n : int) : ns qty = Qty n
let us (n : int) : us qty = Qty n
let ms (n : int) : ms qty = Qty n
let bit_times (n : int) : bit_times qty = Qty n
let bits (n : int) : bits qty = Qty n
let bytes (n : int) : bytes qty = Qty n

let mhz (f : float) : hz qty = Qty (int_of_float (Float.round (f *. 1_000_000.0)))
let khz (f : float) : hz qty = Qty (int_of_float (Float.round (f *. 1_000.0)))
let baud (n : int) : hz qty = Qty n

let raw_int (Qty n : 'u qty) : int = n

(* Same-unit operations: mixing e.g. [clocks qty] and [ns qty] is a static
   OCaml type error because the type variable ['u] is unified across operands. *)
let add_qty (Qty a : 'u qty) (Qty b : 'u qty) : 'u qty = Qty (a + b)
let sub_qty (Qty a : 'u qty) (Qty b : 'u qty) : 'u qty = Qty (a - b)
let cmp_qty (Qty a : 'u qty) (Qty b : 'u qty) : int = Int.compare a b

(* Runtime duration representation for AST nodes that can be specified in any
   timing unit and converted once the protocol's core clock and bit period are
   known. *)
type duration =
  | Clocks of int
  | Ns of int
  | Us of int
  | Ms of int
  | Bit_times of int
  | Raw_uncalibrated of string * int

let dur_clocks (Qty n : clocks qty) : duration = Clocks n
let dur_ns (Qty n : ns qty) : duration = Ns n
let dur_us (Qty n : us qty) : duration = Us n
let dur_ms (Qty n : ms qty) : duration = Ms n
let dur_bit_times (Qty n : bit_times qty) : duration = Bit_times n

let duration_to_string = function
  | Clocks n -> Printf.sprintf "%d clocks" n
  | Ns n -> Printf.sprintf "%d ns" n
  | Us n -> Printf.sprintf "%d us" n
  | Ms n -> Printf.sprintf "%d ms" n
  | Bit_times n -> Printf.sprintf "%d bit_times" n
  | Raw_uncalibrated (u, n) -> Printf.sprintf "%d %s (uncalibrated)" n u

let same_unit_family (d1 : duration) (d2 : duration) : bool =
  match (d1, d2) with
  | Clocks _, Clocks _ -> true
  | (Ns _ | Us _ | Ms _), (Ns _ | Us _ | Ms _) -> true
  | Bit_times _, Bit_times _ -> true
  | _ -> false

(* Convert a [duration] to integer clock cycles given [core_clock_hz] and
   optional [bit_period_clocks]. Rejects non-positive durations, uncalibrated
   units, or [Bit_times] when no bit clock is configured. *)
let duration_to_clocks ~(core_clock_hz : int) ~(bit_period_clocks : int option)
    (d : duration) : (int, string) result =
  if core_clock_hz <= 0 then
    Error "core_clock_hz must be positive"
  else
    match d with
    | Clocks c ->
        if c <= 0 then Error (Printf.sprintf "clock count must be > 0 (got %d)" c)
        else Ok c
    | Ns n ->
        if n <= 0 then Error (Printf.sprintf "ns duration must be > 0 (got %d)" n)
        else
          let exact = (Float.of_int n *. Float.of_int core_clock_hz) /. 1_000_000_000.0 in
          let c = int_of_float (Float.round exact) in
          if c <= 0 then
            Error
              (Printf.sprintf
                 "%d ns is shorter than 1 core clock at %d Hz" n core_clock_hz)
          else Ok c
    | Us u ->
        if u <= 0 then Error (Printf.sprintf "us duration must be > 0 (got %d)" u)
        else
          let exact = (Float.of_int u *. Float.of_int core_clock_hz) /. 1_000_000.0 in
          let c = int_of_float (Float.round exact) in
          if c <= 0 then Error "duration rounds to 0 clocks" else Ok c
    | Ms m ->
        if m <= 0 then Error (Printf.sprintf "ms duration must be > 0 (got %d)" m)
        else
          let exact = (Float.of_int m *. Float.of_int core_clock_hz) /. 1_000.0 in
          let c = int_of_float (Float.round exact) in
          if c <= 0 then Error "duration rounds to 0 clocks" else Ok c
    | Bit_times bt -> (
        if bt <= 0 then
          Error (Printf.sprintf "bit_times must be > 0 (got %d)" bt)
        else
          match bit_period_clocks with
          | None ->
              Error
                (Printf.sprintf
                   "cannot convert %d bit_times to clocks: no bit rate or timer0_reload declared"
                   bt)
          | Some bpc ->
              if bpc <= 0 then Error "bit_period_clocks must be > 0"
              else Ok (bt * bpc))
    | Raw_uncalibrated (u, n) ->
        Error
          (Printf.sprintf
             "unit mismatch: uncalibrated quantity '%d %s' mixed with typed timing without conversion"
             n u)

let duration_to_ns ~(core_clock_hz : int) ~(bit_period_clocks : int option)
    (d : duration) : (int, string) result =
  match d with
  | Ns n -> if n <= 0 then Error "ns duration must be > 0" else Ok n
  | Us u -> if u <= 0 then Error "us duration must be > 0" else Ok (u * 1_000)
  | Ms m -> if m <= 0 then Error "ms duration must be > 0" else Ok (m * 1_000_000)
  | Clocks _ | Bit_times _ | Raw_uncalibrated _ -> (
      match duration_to_clocks ~core_clock_hz ~bit_period_clocks d with
      | Error e -> Error e
      | Ok c ->
          let ns_f = (Float.of_int c *. 1_000_000_000.0) /. Float.of_int core_clock_hz in
          Ok (max 1 (int_of_float (Float.round ns_f))))

(* Fractional-N Baud Solver (SBB-05 §2):
   Synthesizes average period T = N + F/256 prescaled cycles.
   Returns (reload_n, frac_f, ppm_error). *)
let solve_fractional_baud ~(core_clock_hz : int) ~(baud_rate : int)
    ~(prescaler_div : int) : (int * int * float, string) result =
  if core_clock_hz <= 0 || baud_rate <= 0 || prescaler_div <= 0 then
    Error "core_clock_hz, baud_rate, and prescaler_div must be positive"
  else
    let exact =
      Float.of_int core_clock_hz
      /. (Float.of_int prescaler_div *. Float.of_int baud_rate)
    in
    let n = int_of_float (Float.floor exact) in
    let rem = exact -. Float.of_int n in
    let f_raw = int_of_float (Float.round (rem *. 256.0)) in
    let n, f = if f_raw >= 256 then (n + 1, 0) else (n, f_raw) in
    if n < 1 || n > 65535 then
      Error
        (Printf.sprintf
           "solved integer reload N=%d out of 16-bit range (1..65535)" n)
    else
      let actual = Float.of_int n +. (Float.of_int f /. 256.0) in
      let ppm = ((actual -. exact) /. exact) *. 1_000_000.0 in
      Ok (n, f, ppm)
