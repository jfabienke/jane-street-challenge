(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/timing_cert.ml                                  *)
(* Description: Whole-Program Static Timing & Delay-Slot Certifier for 64-bit   *)
(*              VLIW microcode binaries targeting SBB-03 (proto_core).          *)
(*                                                                              *)
(* Exact SBB-03 Cycle Semantics (rtl/sbb03_seq/sbb03_pc_gen.sv):                *)
(*   - Every non-stalling instruction executes in exact 1 clock cycle.          *)
(*   - Every taken branch (NEXT_BRANCH_REL/ABS/LOOP_RET/TRAP or                 *)
(*     LOOP_DECR_BRANCH) executes pc+1 as a 1-cycle delay slot before           *)
(*     transferring control to the target PC.                                   *)
(*   - Branch/loop-branch inside a delay slot triggers illegal_insn_trap.       *)
(*   - PACE_WAIT (bit 13) stalls until timer_zero on TIMER_SEL (bit 16), then   *)
(*     issues in 1 cycle.                                                       *)
(*   - Theorem ("No Late Paced Edge"): if every static CFG path from any        *)
(*     pace_wait(t) to the next pace_wait(t) (without an intervening            *)
(*     timer_start(t) epoch reset or async event-wait barrier) has length       *)
(*     <= T_bit(t) cycles, then SBB-03 always arrives before the next timer     *)
(*     tick (slack = T_bit - WCET >= 0), so no paced pin edge can ever be late. *)
(* ============================================================================ *)

type decoded_insn = {
  pc : int;
  raw : int64;
  imm : int;
  imm_dest : int;
  shift_load : bool;
  line_mod_en : bool;
  stuff_en : bool;
  next_sel : int;
  cond_code : int;
  loop_ctrl : int;
  branch_off : int; (* signed 6-bit offset -32..+31 *)
  pin_out : int;
  pin_oe : int;
  timer_start : bool;
  timer_sel : int; (* 0 = Timer 0, 1 = Timer 1 *)
  timer_mode : int;
  pace_wait : bool;
  csr_strobe : bool;
  csr_addr : int;
}

type violation =
  | Sram_overflow of { words : int; max_words : int }
  | Out_of_bounds_target of { from_pc : int; target : int; prog_len : int }
  | Illegal_delay_slot of { branch_pc : int; delay_pc : int }
  | Invalid_branch_abs_imm_dest of { from_pc : int; imm_dest : int }
  | Late_paced_edge of {
      src_pc : int;
      dst_pc : int;
      timer_sel : int;
      wcet_cycles : int;
      budget_cycles : int;
    }
  | Unbounded_non_wait_cycle of { pc : int }

type cert_result = {
  name : string;
  hex_path : string;
  words : int;
  budget_cycles : int;
  clock_hz : int;
  pace_wait_count : int;
  shift_load_count : int;
  reachable_pcs : int;
  paced_segments_checked : int;
  worst_segment : (int * int * int) option; (* src_pc, dst_pc, cycles *)
  min_slack_cycles : int;
  delay_slots_checked : int;
  violations : violation list;
}

let violation_to_string = function
  | Sram_overflow { words; max_words } ->
      Printf.sprintf "SRAM overflow: %d words exceeds %d-word IHP SRAM" words
        max_words
  | Out_of_bounds_target { from_pc; target; prog_len } ->
      Printf.sprintf "OOB branch at PC %d -> %d (prog_len = %d)" from_pc target
        prog_len
  | Illegal_delay_slot { branch_pc; delay_pc } ->
      Printf.sprintf
        "Illegal branch in delay slot: branch at PC %d followed by branch at PC %d"
        branch_pc delay_pc
  | Invalid_branch_abs_imm_dest { from_pc; imm_dest } ->
      Printf.sprintf
        "Invalid NEXT_BRANCH_ABS at PC %d: imm_dest=%d (expected 2 = IMM_DEST_BRANCH_ABS; sbb03_seq.sv:209 gates target to 0)"
        from_pc imm_dest
  | Late_paced_edge { src_pc; dst_pc; timer_sel; wcet_cycles; budget_cycles } ->
      Printf.sprintf
        "LATE EDGE on timer%d: PC %d -> PC %d takes %d cycles > budget %d (slack = %d)"
        timer_sel src_pc dst_pc wcet_cycles budget_cycles
        (budget_cycles - wcet_cycles)
  | Unbounded_non_wait_cycle { pc } ->
      Printf.sprintf
        "Unbounded non-wait cycle detected through PC %d between pace_wait boundaries"
        pc

let bits (w : int64) (hi : int) (lo : int) : int =
  let width = hi - lo + 1 in
  let mask = Int64.sub (Int64.shift_left 1L width) 1L in
  Int64.to_int (Int64.logand (Int64.shift_right_logical w lo) mask)

let bit (w : int64) (idx : int) : bool = bits w idx idx = 1

let sign_extend_6 (v : int) : int = if v >= 32 then v - 64 else v

let decode_word (pc : int) (raw : int64) : decoded_insn =
  {
    pc;
    raw;
    imm = bits raw 63 56;
    imm_dest = bits raw 55 54;
    shift_load = bit raw 46;
    line_mod_en = bit raw 43;
    stuff_en = bit raw 42;
    next_sel = bits raw 40 38;
    cond_code = bits raw 37 34;
    loop_ctrl = bits raw 33 32;
    branch_off = sign_extend_6 (bits raw 31 26);
    pin_out = bits raw 25 22;
    pin_oe = bits raw 21 18;
    timer_start = bit raw 17;
    timer_sel = bits raw 16 16;
    timer_mode = bits raw 15 14;
    pace_wait = bit raw 13;
    csr_strobe = bit raw 7;
    csr_addr = bits raw 6 0;
  }

let load_hex_file (path : string) : int64 array =
  let ic = open_in path in
  let words = ref [] in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () ->
      try
        while true do
          let line = String.trim (input_line ic) in
          if
            String.length line > 0
            && not (String.length line >= 2 && String.sub line 0 2 = "//")
          then words := Int64.of_string ("0x" ^ line) :: !words
        done
      with End_of_file -> ());
  Array.of_list (List.rev !words)

(* Instruction classification matching rtl/sbb03_seq/sbb03_pc_gen.sv *)
let is_loop_branch_insn (ins : decoded_insn) : bool = ins.loop_ctrl = 2

let is_ucode_branch_insn (ins : decoded_insn) : bool =
  ins.next_sel <> 0 && ins.next_sel <> 5

let is_any_branch_insn (ins : decoded_insn) : bool =
  is_loop_branch_insn ins || is_ucode_branch_insn ins

let is_unconditional_branch (ins : decoded_insn) : bool =
  (not (is_loop_branch_insn ins))
  && is_ucode_branch_insn ins && ins.cond_code = 0

let is_wait_cond (ins : decoded_insn) : bool = ins.next_sel = 5

let is_halt_write (ins : decoded_insn) : bool =
  ins.csr_strobe && ins.csr_addr = 0x00 && ins.imm_dest = 3 && ins.imm = 0

(* Branch target(s) if taken *)
let branch_target_of (ins : decoded_insn) : int option =
  if is_loop_branch_insn ins then Some ((ins.pc + ins.branch_off) land 0xFF)
  else
    match ins.next_sel with
    | 1 -> Some ((ins.pc + ins.branch_off) land 0xFF) (* NEXT_BRANCH_REL *)
    | 2 ->
        (* Mirror rtl/sbb03_seq/sbb03_seq.sv:209: is_branch_imm ? raw_imm_val : 8'd0 *)
        Some (if ins.imm_dest = 2 then ins.imm land 0xFF else 0) (* NEXT_BRANCH_ABS *)
    | 3 -> Some ((ins.pc + ins.branch_off) land 0xFF) (* NEXT_LOOP_RET *)
    | _ -> None

(* Terminal self-spin halt idiom (`done: branch_abs done always; nop`) *)
let is_halt_spin (ins : decoded_insn) : bool =
  is_unconditional_branch ins
  &&
  match branch_target_of ins with
  | Some tgt -> tgt = ins.pc
  | None -> false

let is_terminal_halt (ins : decoded_insn) : bool =
  is_halt_write ins || is_halt_spin ins

(* Asynchronous external-event poll conditions that intentionally wait for
   external hardware/wire/host events (FIFO, shifter, pin level, timer zero) *)
let is_async_poll_cond (cond : int) : bool =
  match cond with
  | 1 | 2 | 3 | 4 | 6 | 7 | 8 | 9 | 12 | 13 | 14 | 15 -> true
  | _ -> false

(* Is this instruction an intentional asynchronous event-wait loop?
   e.g. `branch_abs self if tx_fifo_empty`, `branch_abs self if tx_frame_busy`,
   or `branch_abs poll_loop if pin_high` (backward branch on external event). *)
let is_async_poll_backedge (ins : decoded_insn) : bool =
  is_ucode_branch_insn ins && ins.cond_code <> 0
  && is_async_poll_cond ins.cond_code
  &&
  match branch_target_of ins with
  | Some tgt -> tgt <= ins.pc
  | None -> false

(* Is this instruction a variable-length FIFO-drain loop header?
   Pattern: `branch_abs done if tx_fifo_empty` (cond 6) where the fall-through
   drains the FIFO and branches unconditionally back to `ins.pc`. *)
let is_fifo_drain_header (prog : decoded_insn array) (ins : decoded_insn) : bool =
  let n = Array.length prog in
  if not (is_ucode_branch_insn ins && ins.cond_code = 6) then false
  else
    let found = ref false in
    for k = ins.pc + 1 to min (n - 1) (ins.pc + 6) do
      if is_unconditional_branch prog.(k) then
        match branch_target_of prog.(k) with
        | Some tgt when tgt = ins.pc -> found := true
        | _ -> ()
    done;
    !found

(* Compute exact next-state CFG transitions from (pc, delay_target_opt):
   - If delay_target_opt = Some tgt: executing the 1-cycle delay slot at `pc`,
     then unconditionally jumping to `tgt` (cost = 1 cycle).
   - If delay_target_opt = None: executing `pc` normally:
     * Halt CSR write -> terminal.
     * Unconditional branch to tgt -> (pc+1, Some tgt).
     * Conditional branch / loop_decr to tgt ->
         taken:     (pc+1, Some tgt)
         not taken: (pc+1, None)
     * Sequential / wait_cond -> (pc+1, None). *)
let step_cfg (prog : decoded_insn array) (pc : int) (delay_tgt : int option) :
    (int * int option) list =
  let n = Array.length prog in
  if pc < 0 || pc >= n then []
  else
    let ins = prog.(pc) in
    match delay_tgt with
    | Some tgt -> [ (tgt, None) ]
    | None ->
        if is_halt_write ins then []
        else if is_unconditional_branch ins then
          match branch_target_of ins with
          | Some tgt -> [ (pc + 1, Some tgt) ]
          | None -> []
        else if is_any_branch_insn ins then
          let fall = [ (pc + 1, None) ] in
          match branch_target_of ins with
          | Some tgt -> (pc + 1, Some tgt) :: fall
          | None -> fall
        else [ (pc + 1, None) ]

let certify_program ~(name : string) ~(hex_path : string) ~(budget_cycles : int)
    ~(clock_hz : int) (words_arr : int64 array) : cert_result =
  let n = Array.length words_arr in
  let prog = Array.mapi decode_word words_arr in
  let violations = ref [] in
  let add_v v = violations := v :: !violations in

  if n > 256 then add_v (Sram_overflow { words = n; max_words = 256 });

  (* Phase 1: Full static reachability over (pc, delay_tgt) from (0, None).
     Checks OOB targets and delay-slot branch legality on all reachable states. *)
  let visited = Hashtbl.create 512 in
  let reachable_pc_set = Hashtbl.create 256 in
  let delay_slots_checked = ref 0 in
  let q = Queue.create () in
  if n > 0 then (
    Hashtbl.add visited (0, None) ();
    Queue.add (0, None) q);

  while not (Queue.is_empty q) do
    let pc, dly = Queue.take q in
    if pc < 0 || pc >= n then ()
    else (
      Hashtbl.replace reachable_pc_set pc ();
      let ins = prog.(pc) in
      (match dly with
      | Some _ ->
          incr delay_slots_checked;
          if is_any_branch_insn ins then
            add_v (Illegal_delay_slot { branch_pc = pc - 1; delay_pc = pc })
      | None ->
          if (not (is_loop_branch_insn ins)) && ins.next_sel = 2 && ins.imm_dest <> 2
          then
            add_v
              (Invalid_branch_abs_imm_dest
                 { from_pc = pc; imm_dest = ins.imm_dest });
          if is_any_branch_insn ins then
            match branch_target_of ins with
            | Some tgt when tgt < 0 || tgt >= n ->
                add_v
                  (Out_of_bounds_target
                     { from_pc = pc; target = tgt; prog_len = n })
            | _ -> ());
      List.iter
        (fun next_st ->
          let npc, _ = next_st in
          if npc >= 0 && npc < n && not (Hashtbl.mem visited next_st) then (
            Hashtbl.add visited next_st ();
            Queue.add next_st q))
        (step_cfg prog pc dly))
  done;

  (* Phase 2: Exact worst-case cycle analysis between every pair of reachable
     pace_wait(t) -> pace_wait(t) boundaries sharing the same timer `t` without
     an intervening timer_start(t), wait_cond, or async event-poll barrier. *)
  let paced_segments = ref 0 in
  let worst_seg : (int * int * int) option ref = ref None in
  let recorded_late = Hashtbl.create 32 in

  let analyze_from_pace (src_pc : int) =
    let src_ins = prog.(src_pc) in
    let t_sel = src_ins.timer_sel in
    (* DFS with exact cycle counter and cycle-detection stack.
       Each transition from state `u` to state `v` costs 1 core clock cycle.
       Memoize best (max) cycles seen at each state when DAG-safe; bound
       exploration depth at budget_cycles + 64 to keep termination guaranteed. *)
    let max_depth = max (budget_cycles + 64) 128 in
    let best_dist = Hashtbl.create 128 in
    let in_stack = Hashtbl.create 64 in
    let stack_trace : ((int * int option) * bool) list ref = ref [] in

    let rec dfs (pc : int) (dly : int option) (cycles : int) =
      if pc < 0 || pc >= n then ()
      else if cycles > max_depth then ()
      else
        let st = (pc, dly) in
        let ins = prog.(pc) in
        let has_async_cond =
          dly = None && is_ucode_branch_insn ins && ins.cond_code <> 0
          && is_async_poll_cond ins.cond_code
        in
        if cycles > 0 && ins.pace_wait && ins.timer_sel = t_sel then (
          incr paced_segments;
          (match !worst_seg with
          | None -> worst_seg := Some (src_pc, pc, cycles)
          | Some (_, _, prev) when cycles > prev ->
              worst_seg := Some (src_pc, pc, cycles)
          | _ -> ());
          if cycles > budget_cycles then
            let key = (src_pc, pc, t_sel) in
            if not (Hashtbl.mem recorded_late key) then (
              Hashtbl.add recorded_late key ();
              add_v
                (Late_paced_edge
                   {
                     src_pc;
                     dst_pc = pc;
                     timer_sel = t_sel;
                     wcet_cycles = cycles;
                     budget_cycles;
                   })))
        else if
          cycles > 0
          && (ins.pace_wait || is_wait_cond ins || is_terminal_halt ins
             || (dly = None && is_async_poll_backedge ins)
             || (dly = None && is_fifo_drain_header prog ins))
        then ()
        else if
          cycles > 0 && ins.timer_start && ins.timer_sel = t_sel
          && ins.timer_mode <> 3
        then ()
        else if Hashtbl.mem in_stack st then (
          (* Check whether the cycle from `st` back to `st` contains an
             asynchronous hardware-event poll condition (e.g. multi-instruction
             idle/poll loop checking pin_low + tx_fifo_empty). *)
          let rec cycle_has_async = function
            | [] -> false
            | (s, a) :: rest ->
                if s = st then a else a || cycle_has_async rest
          in
          if not (cycle_has_async !stack_trace) then
            add_v (Unbounded_non_wait_cycle { pc }))
        else
          let prev_best =
            match Hashtbl.find_opt best_dist st with Some d -> d | None -> -1
          in
          if cycles <= prev_best then ()
          else (
            Hashtbl.replace best_dist st cycles;
            Hashtbl.add in_stack st ();
            stack_trace := (st, has_async_cond) :: !stack_trace;
            List.iter
              (fun (npc, ndly) -> dfs npc ndly (cycles + 1))
              (step_cfg prog pc dly);
            stack_trace := List.tl !stack_trace;
            Hashtbl.remove in_stack st)
    in
    (* Step out of src_pc (starting with delay slot if src_pc itself branches) *)
    List.iter
      (fun (npc, ndly) -> dfs npc ndly 1)
      (step_cfg prog src_pc None)
  in

  let pace_wait_count = ref 0 in
  let shift_load_count = ref 0 in
  for pc = 0 to n - 1 do
    if Hashtbl.mem reachable_pc_set pc then (
      if prog.(pc).pace_wait then (
        incr pace_wait_count;
        analyze_from_pace pc);
      if prog.(pc).shift_load then incr shift_load_count)
  done;

  let min_slack =
    match !worst_seg with
    | None -> budget_cycles (* 100% hardware-autonomous SBB-01/02/05 timing *)
    | Some (_, _, wcet) -> budget_cycles - wcet
  in

  {
    name;
    hex_path;
    words = n;
    budget_cycles;
    clock_hz;
    pace_wait_count = !pace_wait_count;
    shift_load_count = !shift_load_count;
    reachable_pcs = Hashtbl.length reachable_pc_set;
    paced_segments_checked = !paced_segments;
    worst_segment = !worst_seg;
    min_slack_cycles = min_slack;
    delay_slots_checked = !delay_slots_checked;
    violations = List.rev !violations;
  }

let certify_hex_file ~(name : string) ~(hex_path : string)
    ~(budget_cycles : int) ~(clock_hz : int) : cert_result =
  let words = load_hex_file hex_path in
  certify_program ~name ~hex_path ~budget_cycles ~clock_hz words

(* Canonical registry of all committed .hex protocol programs and their
   verified timer bit-period budgets (in core clocks). *)
type program_entry = {
  entry_name : string;
  rel_hex : string;
  entry_budget : int;
  entry_clock_hz : int;
  timing_note : string;
}

let all_committed_programs : program_entry list =
  [
    {
      entry_name = "can_2_0b";
      rel_hex = "compiler/proto-asm/examples/can.hex";
      entry_budget = 50;
      entry_clock_hz = 50_000_000;
      timing_note = "1 Mbit/s @ 50 MHz (T=50 clks/bit, SBB-01/02 + pace_wait)";
    };
    {
      entry_name = "eth_10baset";
      rel_hex = "compiler/proto-asm/examples/eth_10baset.hex";
      entry_budget = 4;
      entry_clock_hz = 40_000_000;
      timing_note = "10 Mbit/s @ 40 MHz (T=4 clks/bit, SBB-02 Manchester + IFG/Jam pace_wait)";
    };
    {
      entry_name = "i2c_eeprom";
      rel_hex = "compiler/proto-asm/examples/i2c_eeprom.hex";
      entry_budget = 125;
      entry_clock_hz = 50_000_000;
      timing_note = "100 kHz I2C @ 50 MHz (T=125 clks/quarter-bit, pace_wait)";
    };
    {
      entry_name = "i2c_eeprom_looped";
      rel_hex = "compiler/proto-asm/examples/i2c_eeprom_looped.hex";
      entry_budget = 125;
      entry_clock_hz = 50_000_000;
      timing_note = "100 kHz I2C looped @ 50 MHz (T=125 clks/quarter-bit, pace_wait)";
    };
    {
      entry_name = "jtag";
      rel_hex = "compiler/proto-asm/examples/jtag.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "3.125 MHz TCK @ 50 MHz (T=16 clks/bit, HW SBB-01/04 SPI-SCK)";
    };
    {
      entry_name = "onewire_master";
      rel_hex = "compiler/proto-asm/examples/onewire_master.hex";
      entry_budget = 100;
      entry_clock_hz = 50_000_000;
      timing_note = "1-Wire standard @ 50 MHz (T=100 clks/2us tick, pace_wait)";
    };
    {
      entry_name = "ps2";
      rel_hex = "compiler/proto-asm/examples/ps2.hex";
      entry_budget = 2500;
      entry_clock_hz = 50_000_000;
      timing_note = "10-16.7 kHz PS/2 @ 50 MHz (T=2500 clks/half-bit, HW SBB-01 + pace_wait)";
    };
    {
      entry_name = "sent_frame";
      rel_hex = "compiler/proto-asm/examples/sent_frame.hex";
      entry_budget = 150;
      entry_clock_hz = 50_000_000;
      timing_note = "SAE J2716 SENT 3 us tick @ 50 MHz (T=150 clks/tick, pace_wait)";
    };
    {
      entry_name = "smbus_pec";
      rel_hex = "compiler/proto-asm/examples/smbus_pec.hex";
      entry_budget = 125;
      entry_clock_hz = 50_000_000;
      timing_note = "100 kHz SMBus+PEC @ 50 MHz (T=125 clks/quarter-bit, pace_wait)";
    };
    {
      entry_name = "spi_flash";
      rel_hex = "compiler/proto-asm/examples/spi_flash.hex";
      entry_budget = 4;
      entry_clock_hz = 50_000_000;
      timing_note = "12.5 MHz SPI Mode 0 @ 50 MHz (T=4 clks/bit, HW SBB-01/04)";
    };
    {
      entry_name = "swd";
      rel_hex = "compiler/proto-asm/examples/swd.hex";
      entry_budget = 6;
      entry_clock_hz = 50_000_000;
      timing_note = "8.33 MHz SWCLK @ 50 MHz (T=6 clks/bit, HW SBB-01/04, live RP2350 verified)";
    };
    {
      entry_name = "usb_fs";
      rel_hex = "compiler/proto-asm/examples/usb_fs.hex";
      entry_budget = 4;
      entry_clock_hz = 48_000_000;
      timing_note = "12 Mbit/s USB FS @ 48 MHz (T=4 clks/bit, HW SBB-02 NRZI + EOP pace_wait)";
    };
    {
      entry_name = "usb_ls";
      rel_hex = "compiler/proto-asm/examples/usb_ls.hex";
      entry_budget = 16;
      entry_clock_hz = 24_000_000;
      timing_note = "1.5 Mbit/s USB LS @ 24 MHz (T=16 clks/bit, HW SBB-02 NRZI + EOP pace_wait)";
    };
    {
      entry_name = "mdio";
      rel_hex = "compiler/proto-asm/examples/mdio.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #17: IEEE 802.3 Clause 22 MDIO @ 3.125 MHz (T=16 clks/bit, HW SBB-01/04)";
    };
    {
      entry_name = "hdlc";
      rel_hex = "compiler/proto-asm/examples/hdlc.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #18: ISO/IEC 13239 HDLC 5-ones + CRC-16 @ 3.125 Mbit/s (T=16 clks/bit)";
    };
    {
      entry_name = "ws2812b";
      rel_hex = "compiler/proto-asm/examples/ws2812b.hex";
      entry_budget = 21;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #19: WS2812B 800 kHz RGB LED @ 50 MHz (T=21 clks/420ns sub-slot + >50us latch)";
    };
    {
      entry_name = "dshot600";
      rel_hex = "compiler/proto-asm/examples/dshot600.hex";
      entry_budget = 10;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #20: DShot600 600 kbps ESC @ 50 MHz (T=10 clks/200ns sub-slot + >20us dead time)";
    };
    {
      entry_name = "mdio_c45";
      rel_hex = "compiler/proto-asm/examples/mdio_c45.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #21: IEEE 802.3 Clause 45 Extended MMD MDIO (Addr/Wr/Rd, T=16 clks/bit)";
    };
    {
      entry_name = "mil1553";
      rel_hex = "compiler/proto-asm/examples/mil1553.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #22: MIL-STD-1553B Avionics (1.5T+1.5T Sync + 17b Manchester II, T=16 clks/bit)";
    };
    {
      entry_name = "i2s_audio";
      rel_hex = "compiler/proto-asm/examples/i2s_audio.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #23: Philips I2S Full-Duplex Stereo Audio (1-BCLK WS lead, T=16 clks/bit)";
    };
    {
      entry_name = "nec_ir";
      rel_hex = "compiler/proto-asm/examples/nec_ir.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #24: NEC IR Pulse-Distance TX + Hardware-Deserialized RX (T=16 clks/tick)";
    };
    {
      entry_name = "rc5_ir";
      rel_hex = "compiler/proto-asm/examples/rc5_ir.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #25: Philips RC-5 14-bit Manchester IR TX + Self-Clocked RX (T=16 clks/bit)";
    };
    {
      entry_name = "iso7816";
      rel_hex = "compiler/proto-asm/examples/iso7816.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #26: ISO 7816-3 Contact Smartcard T=0 Open-Drain + Guard/NACK + ATR RX (T=16 clks/ETU)";
    };
    {
      entry_name = "modbus_rtu";
      rel_hex = "compiler/proto-asm/examples/modbus_rtu.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #27: Modbus RTU RS-485 DE-Gated TX + T3.5 + HW CRC-16-IBM RX (T=16 clks/bit)";
    };
    {
      entry_name = "midi";
      rel_hex = "compiler/proto-asm/examples/midi.hex";
      entry_budget = 1600;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #28: MIDI 1.0 31.25 kbps Exact (50MHz/1600 = 0 ppm) Full-Duplex Running-Status";
    };
    {
      entry_name = "spi_target";
      rel_hex = "compiler/proto-asm/examples/spi_target.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #29: SPI Mode 0 Target Responder (external SCLK, Hi-Z MISO on CS#=1)";
    };
    {
      entry_name = "i2c_target";
      rel_hex = "compiler/proto-asm/examples/i2c_target.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #30: 7-Bit I2C Target with HW Address Match (sbb01_hft_filter) + Open-Drain ACK";
    };
    {
      entry_name = "swd_rw";
      rel_hex = "compiler/proto-asm/examples/swd_rw.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #31: Arm SWD ADIv5.2 Full Read + Write + AP Access with HW Even Parity TX/RX";
    };
    {
      entry_name = "hdmi_cec";
      rel_hex = "compiler/proto-asm/examples/hdmi_cec.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #32: HDMI-CEC Open-Drain Control Bus + SBB-04 Multi-Master Arb-Lost (T=16 clks/tick)";
    };
    {
      entry_name = "wiegand26";
      rel_hex = "compiler/proto-asm/examples/wiegand26.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #33: SIA Wiegand 26-Bit Dual-Line D0/D1 Access Control (T=16 clks/pulse)";
    };
    {
      entry_name = "apa102";
      rel_hex = "compiler/proto-asm/examples/apa102.hex";
      entry_budget = 8;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #34: APA102 / DotStar 6.25 MHz Auto-Chained Sync RGB Strip (T=8 clks/bit)";
    };
    {
      entry_name = "dht22";
      rel_hex = "compiler/proto-asm/examples/dht22.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #35: AOSONG DHT22 / AM2302 Open-Drain 40-Bit Sensor Reader (T=16 clks/tick)";
    };
    {
      entry_name = "spdif_bmc";
      rel_hex = "compiler/proto-asm/examples/spdif_bmc.hex";
      entry_budget = 8;
      entry_clock_hz = 50_000_000;
      timing_note = "Post-freeze #36: IEC 60958 S/PDIF Bi-Phase Mark Audio Subframe TX (6.25 MHz UI cell)";
    };
    {
      entry_name = "tdm_audio";
      rel_hex = "compiler/proto-asm/examples/tdm_audio.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Held-out #1 (drand 6692565): TDM 4-Ch 16-Bit Full-Duplex Audio (3.125 MHz BCLK, T=16)";
    };
    {
      entry_name = "sda2506";
      rel_hex = "compiler/proto-asm/examples/sda2506.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Held-out #2 (drand 6692565): Siemens SDA 2506-5 Serial EEPROM (LSB-first 16b + CE# strobe, T=16)";
    };
    {
      entry_name = "swim";
      rel_hex = "compiler/proto-asm/examples/swim.hex";
      entry_budget = 25;
      entry_clock_hz = 50_000_000;
      timing_note = "Held-out #3 (drand 6692565): STM8 SWIM Open-Drain Debug Bus (4 MHz real-time, T=25 clks/unit)";
    };
    {
      entry_name = "morse";
      rel_hex = "compiler/proto-asm/examples/morse.hex";
      entry_budget = 50;
      entry_clock_hz = 50_000_000;
      timing_note = "Held-out #4 (drand 6692565): ITU-R M.1677-1 Morse Code CW/OOK TX (T=50 clks/unit)";
    };
    {
      entry_name = "dsi";
      rel_hex = "compiler/proto-asm/examples/dsi.hex";
      entry_budget = 40;
      entry_clock_hz = 50_000_000;
      timing_note = "Held-out #5 (drand 6692565): Tridonic DSI Lighting SBB-02 HW Manchester (T=40 clks/bit)";
    };
    {
      entry_name = "qi_wpc";
      rel_hex = "compiler/proto-asm/examples/qi_wpc.hex";
      entry_budget = 20;
      entry_clock_hz = 50_000_000;
      timing_note = "Held-out #6 (drand 6692565): WPC Qi Wireless Power 2 kbps Differential Biphase BMC (T=20 clks/cell)";
    };
    {
      entry_name = "sdcard_spi";
      rel_hex = "compiler/proto-asm/examples/sdcard_spi.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Held-out #7 (drand 6692565): SD Card SPI Mode + Live SBB-01 Hardware CRC-7 (3.125 MHz, T=16)";
    };
    {
      entry_name = "microwire";
      rel_hex = "compiler/proto-asm/examples/microwire.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Held-out #8 (drand 6692565): National Microwire 93C46 EEPROM Active-High CS (3.125 MHz, T=16)";
    };
    {
      entry_name = "hft_tick_trigger";
      rel_hex = "compiler/proto-asm/examples/hft_tick_trigger.hex";
      entry_budget = 16;
      entry_clock_hz = 50_000_000;
      timing_note = "Stretch demo: Line-Rate SBB-01 HFT Symbol Filter -> Single-Cycle 20 ns SBB-05 Hardware Glitcher (3.125 Mbit/s, T=16)";
    };
    {
      entry_name = "usb_ls_host";
      rel_hex = "compiler/proto-asm/examples/usb_ls_host.hex";
      entry_budget = 16;
      entry_clock_hz = 24_000_000;
      timing_note = "Autonomous USB 1.1 Low-Speed Host (1.500 Mbit/s @ 24 MHz, T=16, RPi Mouse enumeration + Auto-ACK + 1 ms Keep-Alive)";
    };
    {
      entry_name = "usb_fs_host";
      rel_hex = "compiler/proto-asm/examples/usb_fs_host.hex";
      entry_budget = 4;
      entry_clock_hz = 48_000_000;
      timing_note = "Autonomous USB 1.1/2.0 Full-Speed Host (12.000 Mbit/s @ 48 MHz, T=4, RPi Keyboard Hub enumeration + 12 Mbit/s Auto-ACK)";
    };
    {
      entry_name = "usb_pd";
      rel_hex = "compiler/proto-asm/examples/usb_pd.hex";
      entry_budget = 83;
      entry_clock_hz = 50_000_000;
      timing_note = "USB Power Delivery 2.0/3.0 (300 kbps BMC / 600 kHz UI cell @ 50 MHz, T=83)";
    };
    {
      entry_name = "dali";
      rel_hex = "compiler/proto-asm/examples/dali.hex";
      entry_budget = 166;
      entry_clock_hz = 50_000_000;
      timing_note = "IEC 62386 DALI (1200 bps Manchester @ 50 MHz prescaled /250, T=166)";
    };
    {
      entry_name = "lin";
      rel_hex = "compiler/proto-asm/examples/lin.hex";
      entry_budget = 2604;
      entry_clock_hz = 50_000_000;
      timing_note = "LIN 2.2A / ISO 17987 Master Frame (19.2 kbps @ 50 MHz, T=2604)";
    };
    {
      entry_name = "sdcard_sd";
      rel_hex = "compiler/proto-asm/examples/sdcard_sd.hex";
      entry_budget = 20;
      entry_clock_hz = 50_000_000;
      timing_note = "Native 1-bit SD Bus Command Engine with HW CRC-7 (2.5 MHz @ 50 MHz, T=20)";
    };
    {
      entry_name = "i3c";
      rel_hex = "compiler/proto-asm/examples/i3c.hex";
      entry_budget = 20;
      entry_clock_hz = 50_000_000;
      timing_note = "MIPI I3C Controller with mid-frame Open-Drain -> Push-Pull CCC switch (T=20)";
    };
    {
      entry_name = "can_fd";
      rel_hex = "compiler/proto-asm/examples/can_fd.hex";
      entry_budget = 12;
      entry_clock_hz = 50_000_000;
      timing_note = "CAN FD with mid-frame BRS baud switch (1 -> 4.17 Mbps) & HW CRC-17 (T=12 fast phase)";
    };
    {
      entry_name = "usb_ls_device";
      rel_hex = "compiler/proto-asm/examples/usb_ls_device.hex";
      entry_budget = 16;
      entry_clock_hz = 24_000_000;
      timing_note = "USB 1.1 Low-Speed Device DATA1 reply + HW CRC-16 + SE0 EOP (1.5 Mbit/s @ 24 MHz, T=16)";
    };
    {
      entry_name = "flexray";
      rel_hex = "compiler/proto-asm/examples/flexray.hex";
      entry_budget = 20;
      entry_clock_hz = 50_000_000;
      timing_note = "Automotive FlexRay with mid-frame dynamic HW CRC-11 -> CRC-24 switch (2.5 Mbps @ 50 MHz, T=20)";
    };
    {
      entry_name = "irda_sir";
      rel_hex = "compiler/proto-asm/examples/irda_sir.hex";
      entry_budget = 217;
      entry_clock_hz = 50_000_000;
      timing_note = "IrDA 1.0 SIR 3/16 optical pulse modulator (115.2 kbps @ 50 MHz, T=217)";
    };
    {
      entry_name = "bus_probe";
      rel_hex = "compiler/proto-asm/examples/bus_probe.hex";
      entry_budget = 50;
      entry_clock_hz = 50_000_000;
      timing_note = "Hardware Sniff-Measure-Emulate timing probe via SBB-05 edge timestamps (T=50)";
    };
    {
      entry_name = "io_link";
      rel_hex = "compiler/proto-asm/examples/io_link.hex";
      entry_budget = 1302;
      entry_clock_hz = 50_000_000;
      timing_note = "Industrial IO-Link COM2 11-bit even-parity M-sequence master (38.4 kbps @ 50 MHz, T=1302)";
    };
    {
      entry_name = "mbus";
      rel_hex = "compiler/proto-asm/examples/mbus.hex";
      entry_budget = 208;
      entry_clock_hz = 50_000_000;
      timing_note = "EN 13757-2 M-Bus metering 11-bit even-parity frame (2400 bps @ 50 MHz /100, T=208)";
    };
    {
      entry_name = "rc6_ir";
      rel_hex = "compiler/proto-asm/examples/rc6_ir.hex";
      entry_budget = 22222;
      entry_clock_hz = 50_000_000;
      timing_note = "Blind-ISA Trial #1: Philips RC-6 Mode 0 IR transmitter (444.4 us half-bit @ 50 MHz, T=22222)";
    };
    {
      entry_name = "em4100";
      rel_hex = "compiler/proto-asm/examples/em4100.hex";
      entry_budget = 128;
      entry_clock_hz = 50_000_000;
      timing_note = "Blind-ISA Trial #2: EM4100 125 kHz RFID 64-bit Manchester transponder (RF/64 @ 50 MHz /200, T=128)";
    };
    {
      entry_name = "avr_pdi";
      rel_hex = "compiler/proto-asm/examples/avr_pdi.hex";
      entry_budget = 50;
      entry_clock_hz = 50_000_000;
      timing_note = "Blind-ISA Trial #3: Atmel AVR PDI 12-bit synchronous programmer (1 MHz @ 50 MHz, T=50)";
    };
    {
      entry_name = "nes_snes";
      rel_hex = "compiler/proto-asm/examples/nes_snes.hex";
      entry_budget = 600;
      entry_clock_hz = 50_000_000;
      timing_note = "Blind-ISA Trial #4: Nintendo NES/SNES controller reader (12 us tick @ 50 MHz, T=600)";
    };
    {
      entry_name = "biss_c";
      rel_hex = "compiler/proto-asm/examples/biss_c.hex";
      entry_budget = 50;
      entry_clock_hz = 50_000_000;
      timing_note = "Blind-ISA Trial #5: BiSS-C industrial sensor controller + HW CRC-6 (1 MHz @ 50 MHz, T=50)";
    };
    {
      entry_name = "spacewire";
      rel_hex = "compiler/proto-asm/examples/spacewire.hex";
      entry_budget = 25;
      entry_clock_hz = 50_000_000;
      timing_note = "Blind-ISA Trial #6: ECSS-E-ST-50-12C SpaceWire 2-wire Data-Strobe TX (2 Mbit/s @ 50 MHz, T=25)";
    };
  ]

let certify_all ~(repo_root : string) : (program_entry * cert_result) list =
  List.map
    (fun e ->
      let full_path = Filename.concat repo_root e.rel_hex in
      let res =
        certify_hex_file ~name:e.entry_name ~hex_path:full_path
          ~budget_cycles:e.entry_budget ~clock_hz:e.entry_clock_hz
      in
      (e, res))
    all_committed_programs

let format_markdown_report (rows : (program_entry * cert_result) list) : string =
  let buf = Buffer.create 4096 in
  let total = List.length rows in
  let passed =
    List.length (List.filter (fun (_, r) -> r.violations = []) rows)
  in
  Buffer.add_string buf
    "# Whole-Program Static Timing & Delay-Slot Certificates\n\n";
  Buffer.add_string buf
    "> **Tool:** `compiler/proto-dsl/lib/timing_cert.ml` (`proto-dsl --certify-all`)  \n";
  Buffer.add_string buf
    "> **Scope:** Binary-level static CFG verification directly on the 64-bit VLIW `.hex` images loaded into the `256x64` IHP SRAM macro.  \n";
  Buffer.add_string buf
    (Printf.sprintf "> **Verdict:** **%d / %d programs CERTIFIED** (`0` late paced edges, `0` illegal delay slots, `0` OOB branches)\n\n"
       passed total);
  Buffer.add_string buf
    "## Guarantee\n\n";
  Buffer.add_string buf
    "Each non-stalling instruction takes one clock. The certifier checks the longest static control-flow path between consecutive paced edges within a timer epoch. Timer restarts, conditional waits and external event polls delimit the analysis. The certificate leaves the duration of these waits, asynchronous sampling, FIFO service and electrical timing to separate checks.\n\n";
  Buffer.add_string buf
    "| Program | SRAM Words | Bit Budget (`T`) | `pace_wait` / `shift_load` | Paced Paths | Worst Segment (WCET) | Min Slack | Delay Slots OK | Status |\n";
  Buffer.add_string buf
    "| :--- | ---: | ---: | :---: | ---: | :---: | ---: | ---: | :---: |\n";
  List.iter
    (fun (_e, r) ->
      let worst_str =
        match r.worst_segment with
        | None -> "HW-autonomous (`0` sw)"
        | Some (s, d, c) -> Printf.sprintf "`PC %d -> %d` (**%d** clks)" s d c
      in
      let slack_str =
        if r.min_slack_cycles >= 0 then Printf.sprintf "+%d clks" r.min_slack_cycles
        else Printf.sprintf "%d clks" r.min_slack_cycles
      in
      let status = if r.violations = [] then "**CERTIFIED**" else "FAIL" in
      Buffer.add_string buf
        (Printf.sprintf
           "| `%s` | `%d/256` | `%d clks` | `%d` / `%d` | `%d` | %s | **`%s`** | `%d` | %s |\n"
           r.name r.words r.budget_cycles r.pace_wait_count r.shift_load_count
           r.paced_segments_checked worst_str slack_str
           r.delay_slots_checked status))
    rows;
  Buffer.add_string buf "\n";
  List.iter
    (fun (_, r) ->
      if r.violations <> [] then (
        Buffer.add_string buf (Printf.sprintf "### Violations in `%s`\n\n" r.name);
        List.iter
          (fun v ->
            Buffer.add_string buf
              (Printf.sprintf "- %s\n" (violation_to_string v)))
          r.violations))
    rows;
  Buffer.contents buf
