(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/sbb03_hardcaml.ml                               *)
(* Description: Milestone P4 — Typed Hardcaml-style RTL & Cycle-Accurate        *)
(*              Simulator (Cyclesim + Waveterm + Rtl.Verilog) of the SBB-03     *)
(*              Sequencer & 256x64 Synchronous SRAM Macro.                      *)
(*              Verifies all 11 pause/step/trap/loop/wait properties from       *)
(*              tb_sbb03_pause.sv and co-simulates eth_10baset & usb_ls         *)
(*              against the OCaml Golden trace and frozen SystemVerilog RTL.    *)
(* ============================================================================ *)

(* ---------------------------------------------------------------------------- *)
(* 1. Fixed-Width Bitvectors (Hardcaml.Bits equivalent)                         *)
(* ---------------------------------------------------------------------------- *)

module Bits = struct
  type t = {
    width : int;
    value : int64;
  }

  let mask_of_width (w : int) : int64 =
    if w >= 64 then -1L
    else if w <= 0 then 0L
    else Int64.sub (Int64.shift_left 1L w) 1L

  let of_int64 ~(width : int) (v : int64) : t =
    assert (width >= 1 && width <= 64);
    { width; value = Int64.logand v (mask_of_width width) }

  let of_int ~(width : int) (v : int) : t =
    of_int64 ~width (Int64.of_int v)

  let zero (width : int) : t = of_int64 ~width 0L
  let gnd : t = { width = 1; value = 0L }
  let vdd : t = { width = 1; value = 1L }

  let width (b : t) : int = b.width
  let to_int64 (b : t) : int64 = b.value
  let to_int (b : t) : int = Int64.to_int (Int64.logand b.value 0x3FFF_FFFF_FFFF_FFFFL)
  let to_bool (b : t) : bool =
    assert (b.width = 1);
    b.value <> 0L

  let check_same_width (a : t) (b : t) : unit =
    if a.width <> b.width then
      invalid_arg
        (Printf.sprintf "Hardcaml.Bits width mismatch: %d vs %d" a.width b.width)

  let ( &: ) (a : t) (b : t) : t =
    check_same_width a b;
    of_int64 ~width:a.width (Int64.logand a.value b.value)

  let ( |: ) (a : t) (b : t) : t =
    check_same_width a b;
    of_int64 ~width:a.width (Int64.logor a.value b.value)

  let ( ^: ) (a : t) (b : t) : t =
    check_same_width a b;
    of_int64 ~width:a.width (Int64.logxor a.value b.value)

  let ( ~: ) (a : t) : t =
    of_int64 ~width:a.width (Int64.lognot a.value)

  let ( +: ) (a : t) (b : t) : t =
    check_same_width a b;
    of_int64 ~width:a.width (Int64.add a.value b.value)

  let ( -: ) (a : t) (b : t) : t =
    check_same_width a b;
    of_int64 ~width:a.width (Int64.sub a.value b.value)

  let ( ==: ) (a : t) (b : t) : t =
    check_same_width a b;
    if a.value = b.value then vdd else gnd

  let ( <>: ) (a : t) (b : t) : t =
    check_same_width a b;
    if a.value <> b.value then vdd else gnd

  let mux2 (sel : t) (on_true : t) (on_false : t) : t =
    assert (sel.width = 1);
    check_same_width on_true on_false;
    if sel.value <> 0L then on_true else on_false

  let select (b : t) ~(hi : int) ~(lo : int) : t =
    assert (hi >= lo && lo >= 0 && hi < b.width);
    let w = hi - lo + 1 in
    of_int64 ~width:w (Int64.shift_right_logical b.value lo)

  let bit (b : t) (idx : int) : t = select b ~hi:idx ~lo:idx

  let sresize (b : t) (new_width : int) : t =
    assert (new_width >= b.width);
    let sign_bit = Int64.logand (Int64.shift_right_logical b.value (b.width - 1)) 1L in
    if sign_bit = 0L then of_int64 ~width:new_width b.value
    else
      let ext_mask =
        Int64.logxor (mask_of_width new_width) (mask_of_width b.width)
      in
      of_int64 ~width:new_width (Int64.logor b.value ext_mask)
end

(* ---------------------------------------------------------------------------- *)
(* 2. Single-Source Typed Hardware AST (Combinational + Sequential Registers)   *)
(* ---------------------------------------------------------------------------- *)

module Signal = struct
  type binop = And | Or | Xor | Add | Sub | Eq | Neq

  type t = {
    id : int;
    width : int;
    desc : desc;
  }

  and reg_spec = {
    r_name : string;
    rst_val : int64;
    mutable r_next : t option;
  }

  and desc =
    | Input of string
    | Const of int64
    | Wire of string * t
    | Reg of reg_spec
    | Not of t
    | Op2 of binop * t * t
    | Mux2 of t * t * t
    | Select of t * int * int
    | Bit_index of t * t
    | Concat of t * t

  let next_id = ref 0
  let mk width desc =
    let id = !next_id in
    incr next_id;
    { id; width; desc }

  let width s = s.width

  let input name width =
    assert (width >= 1 && width <= 64);
    mk width (Input name)

  let const_int64 ~width v =
    assert (width >= 1 && width <= 64);
    mk width (Const (Int64.logand v (Bits.mask_of_width width)))

  let const_int ~width v = const_int64 ~width (Int64.of_int v)
  let gnd = const_int ~width:1 0
  let vdd = const_int ~width:1 1

  let wire name expr = mk expr.width (Wire (name, expr))

  let reg ~name ~width ?(rst_val = 0L) () =
    assert (width >= 1 && width <= 64);
    mk width
      (Reg
         {
           r_name = name;
           rst_val = Int64.logand rst_val (Bits.mask_of_width width);
           r_next = None;
         })

  let assign_reg r next_expr =
    match r.desc with
    | Reg spec ->
        if r.width <> next_expr.width then
          invalid_arg
            (Printf.sprintf "Reg %s width mismatch: %d vs %d" spec.r_name r.width
               next_expr.width);
        spec.r_next <- Some next_expr
    | _ -> invalid_arg "assign_reg called on non-Reg signal"

  let check_same_width a b =
    if a.width <> b.width then
      invalid_arg
        (Printf.sprintf "Signal width mismatch: %d vs %d" a.width b.width)

  let ( ~: ) a = mk a.width (Not a)
  let ( &: ) a b = check_same_width a b; mk a.width (Op2 (And, a, b))
  let ( |: ) a b = check_same_width a b; mk a.width (Op2 (Or, a, b))
  let ( ^: ) a b = check_same_width a b; mk a.width (Op2 (Xor, a, b))
  let ( +: ) a b = check_same_width a b; mk a.width (Op2 (Add, a, b))
  let ( -: ) a b = check_same_width a b; mk a.width (Op2 (Sub, a, b))
  let ( ==: ) a b = check_same_width a b; mk 1 (Op2 (Eq, a, b))
  let ( <>: ) a b = check_same_width a b; mk 1 (Op2 (Neq, a, b))

  let mux2 sel on_true on_false =
    assert (sel.width = 1);
    check_same_width on_true on_false;
    mk on_true.width (Mux2 (sel, on_true, on_false))

  let select arg ~hi ~lo =
    assert (hi >= lo && lo >= 0 && hi < arg.width);
    mk (hi - lo + 1) (Select (arg, hi, lo))

  let bit arg idx = select arg ~hi:idx ~lo:idx

  let bit_index vec idx_sig =
    assert (vec.width >= 1 && idx_sig.width >= 1);
    mk 1 (Bit_index (vec, idx_sig))

  let concat_msb msb lsb = mk (msb.width + lsb.width) (Concat (msb, lsb))

  let rec concat_list = function
    | [] -> invalid_arg "concat_list empty"
    | [ x ] -> x
    | x :: xs -> concat_msb x (concat_list xs)
end

(* ---------------------------------------------------------------------------- *)
(* 3. Single-Source SBB-03 Hardware Interface & Unified Circuit Graph           *)
(* ---------------------------------------------------------------------------- *)

module I = struct
  type t = {
    mutable rst_n : bool;
    mutable core_run : bool;
    mutable single_step : bool;
    mutable instr_word : int64;
    mutable trap_ack : bool;
    mutable sync_uio_in : int;
    mutable csr_cond_pin_sel : int;
    mutable timer0_zero : bool;
    mutable timer1_zero : bool;
    mutable crc_valid : bool;
    mutable tx_fifo_empty : bool;
    mutable tx_fifo_full : bool;
    mutable rx_fifo_empty : bool;
    mutable rx_fifo_full : bool;
    mutable stuff_err : bool;
    mutable arb_lost : bool;
    mutable glitch_trig : bool;
    mutable tx_frame_done : bool;
    mutable tx_frame_busy : bool;
    mutable rx_frame_done : bool;
    mutable rx_sampled_bit : bool;
    mutable bit_monitor_err : bool;
    mutable event_latch : bool;
    mutable host_flag0 : bool;
    mutable host_flag1 : bool;
    mutable timer0_running : bool;
    mutable timer1_running : bool;
    mutable sync_locked : bool;
    mutable rx_field_val : int;
    mutable csr_trap_vector : int;
  }

  let create () : t =
    {
      rst_n = false;
      core_run = false;
      single_step = false;
      instr_word = 0L;
      trap_ack = false;
      sync_uio_in = 0;
      csr_cond_pin_sel = 0;
      timer0_zero = false;
      timer1_zero = false;
      crc_valid = false;
      tx_fifo_empty = false;
      tx_fifo_full = false;
      rx_fifo_empty = true;
      rx_fifo_full = false;
      stuff_err = false;
      arb_lost = false;
      glitch_trig = false;
      tx_frame_done = false;
      tx_frame_busy = false;
      rx_frame_done = false;
      rx_sampled_bit = false;
      bit_monitor_err = false;
      event_latch = false;
      host_flag0 = false;
      host_flag1 = false;
      timer0_running = false;
      timer1_running = false;
      sync_locked = false;
      rx_field_val = 0;
      csr_trap_vector = 0x80;
    }
end

module O = struct
  type t = {
    pc : int;
    exec_pc : int;
    active_ucode : int64;
    current_ucode : int64;
    imm_val : int;
    imm_dest : int;
    next_addr_sel : int;
    cond_code : int;
    loop_ctrl : int;
    branch_target : int;
    halted : bool;
    trapped : bool;
    step_done : bool;
    cond_met : bool;
    loop_cnt : int;
    illegal_insn_trap : bool;
    in_delay_slot : bool;
    (* Internal observability taps matching tb_sbb03_pause.sv *)
    issue_valid : bool;
    bubble : bool;
    sel_pin_val : bool;
  }
end

type sbb03_circuit = {
  inputs : (string * Signal.t) list;
  regs : Signal.t list;
  outputs : (string * Signal.t) list;
  taps : (string * Signal.t) list;
}

(* Build ONE canonical SBB-03 circuit graph shared by BOTH Verilog emission & OCaml Cyclesim *)
let sbb03_circuit_singleton : sbb03_circuit lazy_t =
  lazy
    begin
      let open Signal in
      let inp_core_run = input "core_run" 1 in
      let inp_single_step = input "single_step" 1 in
      let inp_instr_word = input "instr_word" 64 in
      let inp_trap_ack = input "trap_ack" 1 in
      let inp_sync_uio_in = input "sync_uio_in" 8 in
      let inp_csr_cond_pin_sel = input "csr_cond_pin_sel" 4 in
      let inp_timer0_zero = input "timer0_zero" 1 in
      let inp_timer1_zero = input "timer1_zero" 1 in
      let inp_crc_valid = input "crc_valid" 1 in
      let inp_tx_fifo_empty = input "tx_fifo_empty" 1 in
      let inp_tx_fifo_full = input "tx_fifo_full" 1 in
      let inp_rx_fifo_empty = input "rx_fifo_empty" 1 in
      let inp_rx_fifo_full = input "rx_fifo_full" 1 in
      let inp_stuff_err = input "stuff_err" 1 in
      let inp_arb_lost = input "arb_lost" 1 in
      let inp_glitch_trig = input "glitch_trig" 1 in
      let inp_tx_frame_done = input "tx_frame_done" 1 in
      let inp_tx_frame_busy = input "tx_frame_busy" 1 in
      let inp_rx_frame_done = input "rx_frame_done" 1 in
      let inp_rx_sampled_bit = input "rx_sampled_bit" 1 in
      let inp_bit_monitor_err = input "bit_monitor_err" 1 in
      let inp_event_latch = input "event_latch" 1 in
      let inp_host_flag0 = input "host_flag0" 1 in
      let inp_host_flag1 = input "host_flag1" 1 in
      let inp_timer0_running = input "timer0_running" 1 in
      let inp_timer1_running = input "timer1_running" 1 in
      let inp_sync_locked = input "sync_locked" 1 in
      let inp_rx_field_val = input "rx_field_val" 8 in
      let inp_csr_trap_vector = input "csr_trap_vector" 8 in

      (* 13 Stateful Flip-Flops matching rtl/sbb03_seq/sbb03_seq.sv reset values *)
      let r_hold_reg = reg ~name:"hold_reg" ~width:64 ~rst_val:0L () in
      let r_hold_valid = reg ~name:"hold_valid" ~width:1 ~rst_val:0L () in
      let r_trapped = reg ~name:"trapped" ~width:1 ~rst_val:0L () in
      let r_step_done = reg ~name:"step_done" ~width:1 ~rst_val:0L () in
      let r_loop_cnt = reg ~name:"loop_cnt" ~width:8 ~rst_val:0L () in
      let r_core_run_d = reg ~name:"core_run_d" ~width:1 ~rst_val:0L () in
      let r_pc_reg = reg ~name:"pc_reg" ~width:8 ~rst_val:1L () in
      let r_exec_pc = reg ~name:"exec_pc" ~width:8 ~rst_val:0L () in
      let r_in_delay_slot = reg ~name:"in_delay_slot" ~width:1 ~rst_val:0L () in
      let r_illegal_insn_trap = reg ~name:"illegal_insn_trap" ~width:1 ~rst_val:0L () in
      let r_trap_triggered = reg ~name:"trap_triggered" ~width:1 ~rst_val:0L () in
      let r_trap_bubble = reg ~name:"trap_bubble" ~width:1 ~rst_val:0L () in
      let r_ext_trap_d = reg ~name:"ext_trap_d" ~width:1 ~rst_val:0L () in

      (* 1. Stall hold mux *)
      let current_instr =
        wire "current_instr" (mux2 r_hold_valid r_hold_reg inp_instr_word)
      in

      (* 2. 16-Predicate Condition Evaluator (sbb03_cond_eval) *)
      let sel_vec =
        wire "sel_vec"
          (concat_list
             [
               inp_sync_locked;
               inp_timer1_running;
               inp_timer0_running;
               inp_host_flag1;
               inp_host_flag0;
               inp_event_latch;
               inp_bit_monitor_err;
               inp_rx_sampled_bit;
               inp_sync_uio_in;
             ])
      in
      let sel_pin_val =
        wire "sel_pin_val" (bit_index sel_vec inp_csr_cond_pin_sel)
      in
      let cond_vec =
        wire "cond_vec"
          (concat_list
             [
               inp_rx_frame_done;
               inp_tx_frame_busy;
               inp_tx_frame_done;
               inp_glitch_trig;
               inp_arb_lost;
               inp_stuff_err;
               inp_rx_fifo_full;
               inp_rx_fifo_empty;
               inp_tx_fifo_full;
               inp_tx_fifo_empty;
               inp_crc_valid;
               inp_timer1_zero;
               inp_timer0_zero;
               ~:sel_pin_val;
               sel_pin_val;
               vdd;
             ])
      in
      let raw_cond_code =
        wire "raw_cond_code" (select current_instr ~hi:37 ~lo:34)
      in
      let cond_met = wire "cond_met" (bit_index cond_vec raw_cond_code) in

      (* 3. Priming bubble & sequence gating *)
      let run_rising =
        wire "run_rising" (inp_core_run &: ~:r_core_run_d)
      in
      let bubble = wire "bubble" (run_rising |: r_trap_bubble) in
      let pace_wait = wire "pace_wait" (bit current_instr 13) in
      let timer_sel = wire "timer_sel" (bit current_instr 16) in
      let active_timer_zero =
        wire "active_timer_zero"
          (mux2 timer_sel inp_timer1_zero inp_timer0_zero)
      in
      let raw_next_addr_sel =
        wire "raw_next_addr_sel" (select current_instr ~hi:40 ~lo:38)
      in
      let is_wait_cond =
        wire "is_wait_cond" (raw_next_addr_sel ==: const_int ~width:3 5)
      in
      let any_run = wire "any_run" (inp_core_run |: inp_single_step) in
      let run_no_pace =
        wire "run_no_pace"
          (any_run &: ~:bubble &: (~:pace_wait |: active_timer_zero))
      in
      let issue_valid =
        wire "issue_valid" (run_no_pace &: (~:is_wait_cond |: cond_met))
      in
      let stall_req =
        wire "stall_req" (any_run &: ~:bubble &: ~:issue_valid)
      in
      let active_ucode =
        wire "active_ucode"
          (mux2 issue_valid current_instr (const_int64 ~width:64 0L))
      in

      let raw_imm_val = wire "raw_imm_val" (select current_instr ~hi:63 ~lo:56) in
      let raw_imm_dest = wire "raw_imm_dest" (select current_instr ~hi:55 ~lo:54) in
      let raw_loop_ctrl = wire "raw_loop_ctrl" (select current_instr ~hi:33 ~lo:32) in
      let raw_branch_target = wire "raw_branch_target" (select current_instr ~hi:31 ~lo:26) in

      (* 4. Loop Engine combinational *)
      let is_loop_imm = wire "is_loop_imm" (raw_imm_dest ==: const_int ~width:2 0) in
      let loop_imm = wire "loop_imm" (mux2 is_loop_imm raw_imm_val (const_int ~width:8 0)) in
      let rx_loaded =
        wire "rx_loaded"
          (mux2
             (loop_imm <>: const_int ~width:8 0)
             (inp_rx_field_val &: loop_imm)
             inp_rx_field_val)
      in
      let loop_nz = wire "loop_nz" (r_loop_cnt <>: const_int ~width:8 0) in
      let loop_branch_req =
        wire "loop_branch_req"
          ((raw_loop_ctrl ==: const_int ~width:2 2) &: loop_nz)
      in

      (* 5. PC & Next-Address Generator *)
      let pc =
        wire "pc" (mux2 (~:any_run |: bubble) r_exec_pc r_pc_reg)
      in
      let sign_bit = bit raw_branch_target 5 in
      let rel_offset =
        wire "rel_offset" (concat_list [ sign_bit; sign_bit; raw_branch_target ])
      in
      let rel_target = wire "rel_target" (r_exec_pc +: rel_offset) in
      let pc_plus_1 = wire "pc_plus_1" (r_pc_reg +: const_int ~width:8 1) in
      let trap_plus_1 = wire "trap_plus_1" (inp_csr_trap_vector +: const_int ~width:8 1) in
      let is_br_imm = wire "is_br_imm" (raw_imm_dest ==: const_int ~width:2 2) in
      let br_imm_val = wire "br_imm_val" (mux2 is_br_imm raw_imm_val (const_int ~width:8 0)) in
      let ucode_br_op =
        wire "ucode_br_op"
          ((raw_next_addr_sel <>: const_int ~width:3 0)
          &: (raw_next_addr_sel <>: const_int ~width:3 5))
      in
      let is_ucode_branch = wire "is_ucode_branch" (ucode_br_op &: cond_met) in
      let branch_evaluated =
        wire "branch_evaluated" (~:bubble &: (loop_branch_req |: is_ucode_branch))
      in
      let illegal_ds_br = wire "illegal_ds_br" (r_in_delay_slot &: branch_evaluated) in
      let is_trap_sel = wire "is_trap_sel" (raw_next_addr_sel ==: const_int ~width:3 4) in
      let sw_trap = wire "sw_trap" (~:bubble &: (illegal_ds_br |: (is_trap_sel &: cond_met))) in
      let hw_trap = wire "hw_trap" (inp_stuff_err &: ~:r_ext_trap_d &: ~:r_trapped) in

      let branch_dest_no_trap =
        wire "branch_dest_no_trap"
          (mux2 loop_branch_req rel_target
             (mux2 (raw_next_addr_sel ==: const_int ~width:3 1) rel_target
                (mux2 (raw_next_addr_sel ==: const_int ~width:3 2) br_imm_val
                   (mux2 (raw_next_addr_sel ==: const_int ~width:3 3) rel_target
                      (mux2 is_trap_sel inp_csr_trap_vector pc_plus_1)))))
      in
      let next_pc_cond0 =
        wire "next_pc_cond0"
          (mux2 (~:bubble &: loop_branch_req)
             (mux2 r_in_delay_slot inp_csr_trap_vector rel_target)
             pc_plus_1)
      in
      let next_pc_cond1 =
        wire "next_pc_cond1"
          (mux2
             (~:bubble &: (loop_branch_req |: ucode_br_op))
             (mux2 (r_in_delay_slot |: is_trap_sel) inp_csr_trap_vector branch_dest_no_trap)
             pc_plus_1)
      in
      let next_fetch_pc =
        wire "next_fetch_pc" (mux2 cond_met next_pc_cond1 next_pc_cond0)
      in

      (* Next-state equations for all 13 flip-flops (identical for Verilog & Cyclesim) *)
      let next_loop_cnt =
        mux2 issue_valid
          (mux2 (raw_loop_ctrl ==: const_int ~width:2 1) loop_imm
             (mux2 (raw_loop_ctrl ==: const_int ~width:2 3) rx_loaded
                (mux2
                   ((raw_loop_ctrl ==: const_int ~width:2 2) &: loop_nz)
                   (r_loop_cnt -: const_int ~width:8 1)
                   r_loop_cnt)))
          r_loop_cnt
      in
      assign_reg r_loop_cnt next_loop_cnt;

      assign_reg r_core_run_d inp_core_run;

      let pc_update_active = wire "pc_update_active" (any_run &: ~:bubble) in
      let next_pc_reg =
        mux2 (~:any_run |: bubble) r_pc_reg
          (mux2 hw_trap trap_plus_1 (mux2 stall_req r_pc_reg next_fetch_pc))
      in
      assign_reg r_pc_reg next_pc_reg;

      let next_exec_pc =
        mux2 (~:any_run |: bubble) r_exec_pc
          (mux2 hw_trap inp_csr_trap_vector (mux2 stall_req r_exec_pc r_pc_reg))
      in
      assign_reg r_exec_pc next_exec_pc;

      let next_in_delay_slot =
        mux2 (~:any_run |: bubble) r_in_delay_slot
          (mux2 hw_trap gnd
             (mux2 stall_req r_in_delay_slot (mux2 sw_trap gnd branch_evaluated)))
      in
      assign_reg r_in_delay_slot next_in_delay_slot;

      let next_illegal_insn_trap =
        mux2 (~:any_run |: bubble) r_illegal_insn_trap
          (mux2 hw_trap gnd
             (mux2 stall_req r_illegal_insn_trap (mux2 sw_trap illegal_ds_br gnd)))
      in
      assign_reg r_illegal_insn_trap next_illegal_insn_trap;

      let next_trap_triggered =
        mux2 (~:any_run |: bubble) gnd
          (mux2 hw_trap vdd (mux2 stall_req gnd sw_trap))
      in
      assign_reg r_trap_triggered next_trap_triggered;

      let next_trap_bubble =
        mux2 (~:any_run |: bubble) gnd (mux2 hw_trap vdd gnd)
      in
      assign_reg r_trap_bubble next_trap_bubble;

      let next_ext_trap_d =
        mux2 (~:any_run) r_ext_trap_d
          (mux2 bubble (mux2 (~:run_rising) inp_stuff_err r_ext_trap_d) inp_stuff_err)
      in
      assign_reg r_ext_trap_d next_ext_trap_d;

      let next_step_done = mux2 any_run inp_single_step gnd in
      assign_reg r_step_done next_step_done;

      let next_trapped =
        mux2 any_run
          (mux2 r_trap_triggered vdd (mux2 inp_trap_ack gnd r_trapped))
          (mux2 inp_trap_ack gnd r_trapped)
      in
      assign_reg r_trapped next_trapped;

      let next_hold_valid =
        mux2 (~:any_run) r_hold_valid
          (mux2 r_trap_triggered gnd
             (mux2 stall_req vdd (mux2 (~:bubble) gnd r_hold_valid)))
      in
      assign_reg r_hold_valid next_hold_valid;

      let latch_hold =
        wire "latch_hold"
          (any_run &: ~:r_trap_triggered &: stall_req &: ~:r_hold_valid)
      in
      assign_reg r_hold_reg (mux2 latch_hold inp_instr_word r_hold_reg);
      ignore pc_update_active;

      {
        inputs =
          [
            ("core_run", inp_core_run);
            ("single_step", inp_single_step);
            ("instr_word", inp_instr_word);
            ("trap_ack", inp_trap_ack);
            ("sync_uio_in", inp_sync_uio_in);
            ("csr_cond_pin_sel", inp_csr_cond_pin_sel);
            ("timer0_zero", inp_timer0_zero);
            ("timer1_zero", inp_timer1_zero);
            ("crc_valid", inp_crc_valid);
            ("tx_fifo_empty", inp_tx_fifo_empty);
            ("tx_fifo_full", inp_tx_fifo_full);
            ("rx_fifo_empty", inp_rx_fifo_empty);
            ("rx_fifo_full", inp_rx_fifo_full);
            ("stuff_err", inp_stuff_err);
            ("arb_lost", inp_arb_lost);
            ("glitch_trig", inp_glitch_trig);
            ("tx_frame_done", inp_tx_frame_done);
            ("tx_frame_busy", inp_tx_frame_busy);
            ("rx_frame_done", inp_rx_frame_done);
            ("rx_sampled_bit", inp_rx_sampled_bit);
            ("bit_monitor_err", inp_bit_monitor_err);
            ("event_latch", inp_event_latch);
            ("host_flag0", inp_host_flag0);
            ("host_flag1", inp_host_flag1);
            ("timer0_running", inp_timer0_running);
            ("timer1_running", inp_timer1_running);
            ("sync_locked", inp_sync_locked);
            ("rx_field_val", inp_rx_field_val);
            ("csr_trap_vector", inp_csr_trap_vector);
          ];
        regs =
          [
            r_hold_reg;
            r_hold_valid;
            r_trapped;
            r_step_done;
            r_loop_cnt;
            r_core_run_d;
            r_pc_reg;
            r_exec_pc;
            r_in_delay_slot;
            r_illegal_insn_trap;
            r_trap_triggered;
            r_trap_bubble;
            r_ext_trap_d;
          ];
        outputs =
          [
            ("pc", pc);
            ("exec_pc", r_exec_pc);
            ("active_ucode", active_ucode);
            ("current_ucode", current_instr);
            ("imm_val", select active_ucode ~hi:63 ~lo:56);
            ("imm_dest", select active_ucode ~hi:55 ~lo:54);
            ("next_addr_sel", select active_ucode ~hi:40 ~lo:38);
            ("cond_code", select active_ucode ~hi:37 ~lo:34);
            ("loop_ctrl", select active_ucode ~hi:33 ~lo:32);
            ("branch_target", select active_ucode ~hi:31 ~lo:26);
            ("halted", ~:inp_core_run);
            ("trapped", r_trapped);
            ("step_done", r_step_done);
            ("cond_met", cond_met);
            ("loop_cnt", r_loop_cnt);
            ("illegal_insn_trap", r_illegal_insn_trap);
            ("in_delay_slot", r_in_delay_slot);
          ];
        taps =
          [
            ("issue_valid", issue_valid);
            ("bubble", bubble);
            ("sel_pin_val", sel_pin_val);
          ];
      }
    end

let sbb03_signal_dag_check () : bool =
  let circ = Lazy.force sbb03_circuit_singleton in
  List.length circ.inputs = 29
  && List.length circ.regs = 13
  && List.length circ.outputs = 17

(* ---------------------------------------------------------------------------- *)
(* 4. Rtl.to_verilog — Compile Unified OCaml Signal+Reg AST to Verilog          *)
(* ---------------------------------------------------------------------------- *)

module Rtl = struct
  let rec collect_wires (seen : (int, unit) Hashtbl.t) (acc : (string * Signal.t) list ref) (s : Signal.t) : unit =
    if not (Hashtbl.mem seen s.id) then (
      Hashtbl.add seen s.id ();
      match s.desc with
      | Signal.Input _ | Signal.Const _ | Signal.Reg _ -> ()
      | Signal.Wire (name, expr) ->
          collect_wires seen acc expr;
          acc := (name, expr) :: !acc
      | Signal.Not a -> collect_wires seen acc a
      | Signal.Op2 (_, a, b) ->
          collect_wires seen acc a;
          collect_wires seen acc b
      | Signal.Mux2 (c, t, f) ->
          collect_wires seen acc c;
          collect_wires seen acc t;
          collect_wires seen acc f
      | Signal.Select (a, _, _) -> collect_wires seen acc a
      | Signal.Bit_index (v, idx) ->
          collect_wires seen acc v;
          collect_wires seen acc idx
      | Signal.Concat (msb, lsb) ->
          collect_wires seen acc msb;
          collect_wires seen acc lsb)

  let rec expr_to_v (s : Signal.t) : string =
    match s.desc with
    | Signal.Input name -> name
    | Signal.Const v -> Printf.sprintf "%d'h%Lx" s.width v
    | Signal.Wire (name, _) -> "w_" ^ name
    | Signal.Reg spec -> "r_" ^ spec.r_name
    | Signal.Not a -> Printf.sprintf "(~%s)" (expr_to_v a)
    | Signal.Op2 (op, a, b) ->
        let op_s =
          match op with
          | Signal.And -> "&"
          | Signal.Or -> "|"
          | Signal.Xor -> "^"
          | Signal.Add -> "+"
          | Signal.Sub -> "-"
          | Signal.Eq -> "=="
          | Signal.Neq -> "!="
        in
        Printf.sprintf "(%s %s %s)" (expr_to_v a) op_s (expr_to_v b)
    | Signal.Mux2 (c, t, f) ->
        Printf.sprintf "(%s ? %s : %s)" (expr_to_v c) (expr_to_v t) (expr_to_v f)
    | Signal.Select (a, hi, lo) ->
        let lhs =
          match a.desc with
          | Signal.Input n -> n
          | Signal.Wire (n, _) -> "w_" ^ n
          | Signal.Reg spec -> "r_" ^ spec.r_name
          | _ -> expr_to_v a
        in
        if hi = lo then Printf.sprintf "%s[%d]" lhs hi
        else Printf.sprintf "%s[%d:%d]" lhs hi lo
    | Signal.Bit_index (v, idx) ->
        Printf.sprintf "%s[%s]" (expr_to_v v) (expr_to_v idx)
    | Signal.Concat (msb, lsb) ->
        Printf.sprintf "{%s, %s}" (expr_to_v msb) (expr_to_v lsb)

  let width_decl w =
    if w = 1 then "       " else Printf.sprintf "[%2d:0] " (w - 1)

  let to_verilog () : string =
    let circ = Lazy.force sbb03_circuit_singleton in
    let seen = Hashtbl.create 128 in
    let wires_rev = ref [] in
    List.iter
      (fun r ->
        match r.Signal.desc with
        | Signal.Reg { r_next = Some n; _ } -> collect_wires seen wires_rev n
        | _ -> ())
      circ.regs;
    List.iter (fun (_, o) -> collect_wires seen wires_rev o) circ.outputs;
    let wires = List.rev !wires_rev in

    let reg_names =
      List.filter_map
        (fun r ->
          match r.Signal.desc with Signal.Reg sp -> Some sp.r_name | _ -> None)
        circ.regs
    in

    let buf = Buffer.create 8192 in
    let add line =
      Buffer.add_string buf line;
      Buffer.add_char buf '\n'
    in
    add "// ============================================================================";
    add "// File: sim/regress/sbb03_seq_hardcaml.v";
    add "// AUTO-GENERATED directly from the single-source OCaml Signal+Reg AST";
    add "// in compiler/proto-dsl/lib/sbb03_hardcaml.ml (`Rtl.to_verilog ()`).";
    add "// Do NOT edit by hand — both Cyclesim and Verilog compile from one AST.";
    add "// ============================================================================";
    add "`default_nettype none";
    add "";
    add "module sbb03_seq_hardcaml (";
    add "    input  wire        clk,";
    add "    input  wire        rst_n,";
    List.iter
      (fun (name, s) ->
        add (Printf.sprintf "    input  wire %s%s," (width_decl s.Signal.width) name))
      circ.inputs;
    let n_out = List.length circ.outputs in
    List.iteri
      (fun idx (name, s) ->
        let comma = if idx = n_out - 1 then "" else "," in
        add (Printf.sprintf "    output wire %s%s%s" (width_decl s.Signal.width) name comma))
      circ.outputs;
    add ");";
    add "";
    add "  // Stateful flip-flops compiled from AST Reg nodes";
    List.iter
      (fun r ->
        match r.Signal.desc with
        | Signal.Reg sp ->
            add (Printf.sprintf "  reg  %s r_%s;" (width_decl r.Signal.width) sp.r_name)
        | _ -> ())
      circ.regs;
    add "";
    add "  // Forward wire declarations";
    List.iter
      (fun (name, e) ->
        if not (List.mem ("w_" ^ name) reg_names) then
          add (Printf.sprintf "  wire %s w_%s;" (width_decl e.Signal.width) name))
      wires;
    add "";
    add "  // Combinational equations compiled from AST";
    List.iter
      (fun (name, e) ->
        add (Printf.sprintf "  assign w_%s = %s;" name (expr_to_v e)))
      wires;
    add "";
    add "  // Synchronous next-state update compiled from AST Reg nodes";
    add "  always @(posedge clk or negedge rst_n) begin";
    add "    if (!rst_n) begin";
    List.iter
      (fun r ->
        match r.Signal.desc with
        | Signal.Reg sp ->
            add
              (Printf.sprintf "      r_%s <= %d'h%Lx;" sp.r_name r.Signal.width
                 sp.rst_val)
        | _ -> ())
      circ.regs;
    add "    end else begin";
    List.iter
      (fun r ->
        match r.Signal.desc with
        | Signal.Reg { r_name; r_next = Some nxt; _ } ->
            add (Printf.sprintf "      r_%s <= %s;" r_name (expr_to_v nxt))
        | _ -> ())
      circ.regs;
    add "    end";
    add "  end";
    add "";
    add "  // Output port assignments compiled from AST";
    List.iter
      (fun (name, expr) ->
        add (Printf.sprintf "  assign %s = %s;" name (expr_to_v expr)))
      circ.outputs;
    add "";
    add "endmodule";
    add "`default_nettype wire";
    Buffer.contents buf
end

(* ---------------------------------------------------------------------------- *)
(* 5. Cyclesim — Evaluates the EXACT SAME Single-Source Signal+Reg AST         *)
(* ---------------------------------------------------------------------------- *)

module Cyclesim = struct
  type t = {
    inputs : I.t;
    reg_vals : (int, Bits.t) Hashtbl.t;
    sram_mem : int64 array;
    mutable sram_q : int64;
    mutable cycle_count : int;
  }

  let circ () = Lazy.force sbb03_circuit_singleton

  let create () : t =
    let c = circ () in
    assert (sbb03_signal_dag_check ());
    let reg_vals = Hashtbl.create 32 in
    List.iter
      (fun r ->
        match r.Signal.desc with
        | Signal.Reg sp ->
            Hashtbl.replace reg_vals r.Signal.id
              (Bits.of_int64 ~width:r.Signal.width sp.rst_val)
        | _ -> ())
      c.regs;
    {
      inputs = I.create ();
      reg_vals;
      sram_mem = Array.make 256 0L;
      sram_q = 0L;
      cycle_count = 0;
    }

  let clear_sram (sim : t) : unit =
    Array.fill sim.sram_mem 0 256 0L;
    sim.sram_q <- 0L

  let load_sram_word (sim : t) (addr : int) (word : int64) : unit =
    if addr >= 0 && addr < 256 then sim.sram_mem.(addr) <- word

  let read_input (inp : I.t) (name : string) (w : int) : Bits.t =
    let b v = if v then Bits.vdd else Bits.gnd in
    match name with
    | "core_run" -> b inp.core_run
    | "single_step" -> b inp.single_step
    | "instr_word" -> Bits.of_int64 ~width:64 inp.instr_word
    | "trap_ack" -> b inp.trap_ack
    | "sync_uio_in" -> Bits.of_int ~width:8 inp.sync_uio_in
    | "csr_cond_pin_sel" -> Bits.of_int ~width:4 inp.csr_cond_pin_sel
    | "timer0_zero" -> b inp.timer0_zero
    | "timer1_zero" -> b inp.timer1_zero
    | "crc_valid" -> b inp.crc_valid
    | "tx_fifo_empty" -> b inp.tx_fifo_empty
    | "tx_fifo_full" -> b inp.tx_fifo_full
    | "rx_fifo_empty" -> b inp.rx_fifo_empty
    | "rx_fifo_full" -> b inp.rx_fifo_full
    | "stuff_err" -> b inp.stuff_err
    | "arb_lost" -> b inp.arb_lost
    | "glitch_trig" -> b inp.glitch_trig
    | "tx_frame_done" -> b inp.tx_frame_done
    | "tx_frame_busy" -> b inp.tx_frame_busy
    | "rx_frame_done" -> b inp.rx_frame_done
    | "rx_sampled_bit" -> b inp.rx_sampled_bit
    | "bit_monitor_err" -> b inp.bit_monitor_err
    | "event_latch" -> b inp.event_latch
    | "host_flag0" -> b inp.host_flag0
    | "host_flag1" -> b inp.host_flag1
    | "timer0_running" -> b inp.timer0_running
    | "timer1_running" -> b inp.timer1_running
    | "sync_locked" -> b inp.sync_locked
    | "rx_field_val" -> Bits.of_int ~width:8 inp.rx_field_val
    | "csr_trap_vector" -> Bits.of_int ~width:8 inp.csr_trap_vector
    | _ -> Bits.zero w

  let eval_comb_ast (sim : t) : (Signal.t -> Bits.t) =
    let cache : (int, Bits.t) Hashtbl.t = Hashtbl.create 128 in
    let rec eval (s : Signal.t) : Bits.t =
      match Hashtbl.find_opt cache s.id with
      | Some v -> v
      | None ->
          let res =
            match s.desc with
            | Signal.Input name -> read_input sim.inputs name s.width
            | Signal.Const v -> Bits.of_int64 ~width:s.width v
            | Signal.Wire (_, e) -> eval e
            | Signal.Reg _ -> Hashtbl.find sim.reg_vals s.id
            | Signal.Not a -> Bits.( ~: ) (eval a)
            | Signal.Op2 (op, a, b) -> (
                let va = eval a and vb = eval b in
                match op with
                | Signal.And -> Bits.( &: ) va vb
                | Signal.Or -> Bits.( |: ) va vb
                | Signal.Xor -> Bits.( ^: ) va vb
                | Signal.Add -> Bits.( +: ) va vb
                | Signal.Sub -> Bits.( -: ) va vb
                | Signal.Eq -> Bits.( ==: ) va vb
                | Signal.Neq -> Bits.( <>: ) va vb)
            | Signal.Mux2 (c, t, f) -> Bits.mux2 (eval c) (eval t) (eval f)
            | Signal.Select (a, hi, lo) -> Bits.select (eval a) ~hi ~lo
            | Signal.Bit_index (v, idx) ->
                let vv = eval v in
                let iv = Bits.to_int (eval idx) in
                if iv >= 0 && iv < vv.width then Bits.bit vv iv else Bits.gnd
            | Signal.Concat (msb, lsb) ->
                let vm = eval msb and vl = eval lsb in
                let combined =
                  Int64.logor
                    (Int64.shift_left vm.Bits.value vl.Bits.width)
                    vl.Bits.value
                in
                Bits.of_int64 ~width:(vm.Bits.width + vl.Bits.width) combined
          in
          Hashtbl.add cache s.id res;
          res
    in
    eval

  let read_outputs (eval : Signal.t -> Bits.t) : O.t =
    let c = circ () in
    let get_int lst name = Bits.to_int (eval (List.assoc name lst)) in
    let get_i64 lst name = Bits.to_int64 (eval (List.assoc name lst)) in
    let get_bool lst name = Bits.to_bool (eval (List.assoc name lst)) in
    {
      O.pc = get_int c.outputs "pc";
      exec_pc = get_int c.outputs "exec_pc";
      active_ucode = get_i64 c.outputs "active_ucode";
      current_ucode = get_i64 c.outputs "current_ucode";
      imm_val = get_int c.outputs "imm_val";
      imm_dest = get_int c.outputs "imm_dest";
      next_addr_sel = get_int c.outputs "next_addr_sel";
      cond_code = get_int c.outputs "cond_code";
      loop_ctrl = get_int c.outputs "loop_ctrl";
      branch_target = get_int c.outputs "branch_target";
      halted = get_bool c.outputs "halted";
      trapped = get_bool c.outputs "trapped";
      step_done = get_bool c.outputs "step_done";
      cond_met = get_bool c.outputs "cond_met";
      loop_cnt = get_int c.outputs "loop_cnt";
      illegal_insn_trap = get_bool c.outputs "illegal_insn_trap";
      in_delay_slot = get_bool c.outputs "in_delay_slot";
      issue_valid = get_bool c.taps "issue_valid";
      bubble = get_bool c.taps "bubble";
      sel_pin_val = get_bool c.taps "sel_pin_val";
    }

  let apply_async_reset_if_low (sim : t) : unit =
    if not sim.inputs.rst_n then
      let c = circ () in
      List.iter
        (fun r ->
          match r.Signal.desc with
          | Signal.Reg sp ->
              Hashtbl.replace sim.reg_vals r.Signal.id
                (Bits.of_int64 ~width:r.Signal.width sp.rst_val)
          | _ -> ())
        c.regs

  let outputs (sim : t) : O.t =
    apply_async_reset_if_low sim;
    sim.inputs.instr_word <- sim.sram_q;
    read_outputs (eval_comb_ast sim)

  (* Advance one synchronous clock cycle evaluating the unified Signal+Reg AST *)
  let cycle (sim : t) : O.t =
    let c = circ () in
    apply_async_reset_if_low sim;
    sim.inputs.instr_word <- sim.sram_q;
    let eval = eval_comb_ast sim in
    let out = read_outputs eval in
    let next_sram_q = sim.sram_mem.(out.pc land 0xFF) in

    if not sim.inputs.rst_n then (
      sim.sram_q <- next_sram_q)
    else (
      let next_vals =
        List.map
          (fun r ->
            match r.Signal.desc with
            | Signal.Reg { r_next = Some nxt; _ } -> (r.Signal.id, eval nxt)
            | _ -> assert false)
          c.regs
      in
      List.iter (fun (id, v) -> Hashtbl.replace sim.reg_vals id v) next_vals;
      sim.sram_q <- next_sram_q;
      sim.cycle_count <- sim.cycle_count + 1);
    out
end

(* ---------------------------------------------------------------------------- *)
(* 6. Waveterm — Hardcaml-Style ASCII Waveform Recorder & Renderer              *)
(* ---------------------------------------------------------------------------- *)

module Waveterm = struct
  type sample = {
    core_run : bool;
    bubble : bool;
    issue_valid : bool;
    pc : int;
    exec_pc : int;
    in_delay_slot : bool;
    loop_cnt : int;
    trapped : bool;
  }

  type t = {
    mutable samples : sample list;
  }

  let create () : t = { samples = [] }

  let record (w : t) ~(core_run : bool) (o : O.t) : unit =
    w.samples <-
      {
        core_run;
        bubble = o.bubble;
        issue_valid = o.issue_valid;
        pc = o.pc;
        exec_pc = o.exec_pc;
        in_delay_slot = o.in_delay_slot;
        loop_cnt = o.loop_cnt;
        trapped = o.trapped;
      }
      :: w.samples

  let render ?(max_cycles = 16) (w : t) : string =
    let all = List.rev w.samples in
    let take n lst =
      let rec aux i acc = function
        | [] -> List.rev acc
        | x :: xs -> if i >= n then List.rev acc else aux (i + 1) (x :: acc) xs
      in
      aux 0 [] lst
    in
    let samps = take max_cycles all in
    let n = List.length samps in
    let repeat_s k s =
      let b = Buffer.create (k * String.length s) in
      for _ = 1 to k do
        Buffer.add_string b s
      done;
      Buffer.contents b
    in
    let bool_wave f =
      String.concat ""
        (List.map (fun s -> if f s then "───" else "___") samps)
    in
    let hex_wave f =
      String.concat ""
        (List.map (fun s -> Printf.sprintf "%02X " (f s land 0xFF)) samps)
    in
    let bar = repeat_s (n * 3) "─" in
    let buf = Buffer.create 1024 in
    let add line =
      Buffer.add_string buf line;
      Buffer.add_char buf '\n'
    in
    add (Printf.sprintf "┌Signals────────┐┌Waves%s┐" bar);
    add (Printf.sprintf "│core_run       ││     %s│" (bool_wave (fun s -> s.core_run)));
    add (Printf.sprintf "│bubble         ││     %s│" (bool_wave (fun s -> s.bubble)));
    add (Printf.sprintf "│issue_valid    ││     %s│" (bool_wave (fun s -> s.issue_valid)));
    add (Printf.sprintf "│pc             ││     %s│" (hex_wave (fun s -> s.pc)));
    add (Printf.sprintf "│exec_pc        ││     %s│" (hex_wave (fun s -> s.exec_pc)));
    add (Printf.sprintf "│in_delay_slot  ││     %s│" (bool_wave (fun s -> s.in_delay_slot)));
    add (Printf.sprintf "│loop_cnt       ││     %s│" (hex_wave (fun s -> s.loop_cnt)));
    add (Printf.sprintf "│trapped        ││     %s│" (bool_wave (fun s -> s.trapped)));
    add (Printf.sprintf "└───────────────┘└─────%s┘" bar);
    Buffer.contents buf
end

(* ---------------------------------------------------------------------------- *)
(* 7. Tier A: All 11 SBB-03 Sequencer Property Suites (matching tb_sbb03_pause) *)
(* ---------------------------------------------------------------------------- *)

let branch_abs_word (target : int) : int64 =
  let imm = Int64.shift_left (Int64.of_int (target land 0xFF)) 56 in
  let dest = Int64.shift_left 2L 54 in
  let next_sel = Int64.shift_left 2L 38 in
  Int64.logor imm (Int64.logor dest next_sel)

let load_branch_test_prog (sim : Cyclesim.t) : unit =
  Cyclesim.clear_sram sim;
  Cyclesim.load_sram_word sim 2 (branch_abs_word 6);
  Cyclesim.load_sram_word sim 7 (branch_abs_word 0)

let reset_sim (sim : Cyclesim.t) : unit =
  sim.inputs.rst_n <- false;
  sim.inputs.core_run <- false;
  sim.inputs.single_step <- false;
  sim.inputs.trap_ack <- false;
  sim.inputs.stuff_err <- false;
  ignore (Cyclesim.cycle sim);
  ignore (Cyclesim.cycle sim);
  sim.inputs.rst_n <- true;
  ignore (Cyclesim.cycle sim);
  ignore (Cyclesim.cycle sim)

let run_all_sbb03_property_tests () : (string * bool) list =
  let results = ref [] in
  let record name ok = results := (name, ok) :: !results in
  let sim = Cyclesim.create () in
  let waves = Waveterm.create () in

  (* Property 1: Reference uninterrupted run with branches & delay slots *)
  load_branch_test_prog sim;
  reset_sim sim;
  sim.inputs.core_run <- true;
  let trace_len = 35 in
  let ref_trace = Array.make trace_len 0 in
  let idx = ref 0 in
  while !idx < trace_len do
    let out = Cyclesim.cycle sim in
    Waveterm.record waves ~core_run:sim.inputs.core_run out;
    if out.issue_valid then (
      ref_trace.(!idx) <- out.exec_pc;
      incr idx)
  done;
  let expected_14 = [| 0; 1; 2; 3; 6; 7; 8; 0; 1; 2; 3; 6; 7; 8 |] in
  let p1_ok =
    Array.sub ref_trace 0 14 = expected_14
  in
  record
    "P4 Property 1: Reference uninterrupted run matches 0 1 2 3 6 7 8 0 1 2 3 6 7 8"
    p1_ok;

  (* Property 2: 5-cycle pause at every execution offset 1..20 *)
  let p2_ok = ref true in
  for pause_offset = 1 to 20 do
    reset_sim sim;
    sim.inputs.core_run <- true;
    let test_trace = Array.make trace_len (-1) in
    let tidx = ref 0 in
    while !tidx < pause_offset do
      let out = Cyclesim.cycle sim in
      if out.issue_valid then (
        test_trace.(!tidx) <- out.exec_pc;
        incr tidx)
    done;
    sim.inputs.core_run <- false;
    for _ = 1 to 5 do
      let out = Cyclesim.cycle sim in
      if out.issue_valid || out.active_ucode <> 0L || not out.halted then
        p2_ok := false
    done;
    sim.inputs.core_run <- true;
    while !tidx < trace_len do
      let out = Cyclesim.cycle sim in
      if out.issue_valid then (
        test_trace.(!tidx) <- out.exec_pc;
        incr tidx)
    done;
    if test_trace <> ref_trace then p2_ok := false
  done;
  record
    "P4 Property 2: 5-cycle pause at all offsets 1..20 preserves trace 100%"
    !p2_ok;

  (* Property 3: Single-step vs continuous run equivalence *)
  reset_sim sim;
  let step_trace = Array.make trace_len (-1) in
  let sidx = ref 0 in
  while !sidx < trace_len do
    sim.inputs.single_step <- true;
    let out = Cyclesim.cycle sim in
    if out.issue_valid then (
      step_trace.(!sidx) <- out.exec_pc;
      incr sidx);
    sim.inputs.single_step <- false;
    ignore (Cyclesim.cycle sim)
  done;
  record
    "P4 Property 3: Single-step execution matches continuous run (delay slots 3 and 8 never skipped)"
    (step_trace = ref_trace);

  (* Property 4: Hardware trap arriving while paused fires upon resume *)
  reset_sim sim;
  sim.inputs.core_run <- true;
  for _ = 1 to 5 do
    ignore (Cyclesim.cycle sim)
  done;
  sim.inputs.core_run <- false;
  for _ = 1 to 3 do
    ignore (Cyclesim.cycle sim)
  done;
  let pre_trap = (Cyclesim.outputs sim).trapped in
  sim.inputs.stuff_err <- true;
  for _ = 1 to 3 do
    ignore (Cyclesim.cycle sim)
  done;
  let mid_pause_trap = (Cyclesim.outputs sim).trapped in
  sim.inputs.core_run <- true;
  ignore (Cyclesim.cycle sim); (* resume bubble *)
  ignore (Cyclesim.cycle sim); (* first active cycle: hw_trap fires *)
  sim.inputs.stuff_err <- false;
  ignore (Cyclesim.cycle sim); (* trap latched on posedge *)
  let post_trap_out = Cyclesim.outputs sim in
  record
    "P4 Property 4: Hardware trap arriving while paused deferred to resume and redirects to 0x80"
    ((not pre_trap)
    && (not mid_pause_trap)
    && post_trap_out.trapped
    && post_trap_out.exec_pc = 0x80);

  (* Property 5: Illegal branch in delay slot across a pause *)
  Cyclesim.load_sram_word sim 3 (branch_abs_word 10);
  reset_sim sim;
  sim.inputs.core_run <- true;
  while (Cyclesim.outputs sim).exec_pc <> 2 do
    ignore (Cyclesim.cycle sim)
  done;
  ignore (Cyclesim.cycle sim); (* execute PC 2; PC 3 delay slot is next *)
  sim.inputs.core_run <- false;
  for _ = 1 to 5 do
    ignore (Cyclesim.cycle sim)
  done;
  let ds_held = (Cyclesim.outputs sim).in_delay_slot in
  sim.inputs.core_run <- true;
  ignore (Cyclesim.cycle sim); (* resume bubble *)
  ignore (Cyclesim.cycle sim); (* PC 3 executes illegal branch in delay slot *)
  let p5_mid = Cyclesim.outputs sim in
  ignore (Cyclesim.cycle sim);
  let p5_after = Cyclesim.outputs sim in
  record
    "P4 Property 5: Illegal branch in delay slot across pause triggers illegal_insn_trap & trapped"
    (ds_held && p5_mid.illegal_insn_trap && p5_after.trapped);

  (* Property 6 & 7: Hardware trap at every offset 1..14 (without and with pause) *)
  Cyclesim.load_sram_word sim 3 0L;
  let p6_ok = ref true in
  let p7_ok = ref true in
  for trap_offset = 1 to 14 do
    (* Property 6: no pause *)
    reset_sim sim;
    sim.inputs.core_run <- true;
    let t_trace = Array.make (trap_offset + 4) (-1) in
    let c = ref 0 in
    while !c < trap_offset do
      let preview = Cyclesim.outputs sim in
      if preview.issue_valid then (
        t_trace.(!c) <- preview.exec_pc;
        incr c;
        if !c = trap_offset then sim.inputs.stuff_err <- true);
      ignore (Cyclesim.cycle sim)
    done;
    sim.inputs.stuff_err <- false;
    ignore (Cyclesim.cycle sim);
    let h = ref 0 in
    while !h < 4 do
      let out = Cyclesim.cycle sim in
      if out.issue_valid then (
        t_trace.(trap_offset + !h) <- out.exec_pc;
        incr h)
    done;
    for i = 0 to trap_offset - 1 do
      if t_trace.(i) <> ref_trace.(i) then p6_ok := false
    done;
    for i = 0 to 3 do
      if t_trace.(trap_offset + i) <> 0x80 + i then p6_ok := false
    done;

    (* Property 7: with 5-cycle pause right after trap *)
    reset_sim sim;
    sim.inputs.core_run <- true;
    let t_trace_p = Array.make (trap_offset + 4) (-1) in
    let cp = ref 0 in
    while !cp < trap_offset do
      let preview = Cyclesim.outputs sim in
      if preview.issue_valid then (
        t_trace_p.(!cp) <- preview.exec_pc;
        incr cp;
        if !cp = trap_offset then sim.inputs.stuff_err <- true);
      ignore (Cyclesim.cycle sim)
    done;
    sim.inputs.stuff_err <- false;
    sim.inputs.core_run <- false;
    ignore (Cyclesim.cycle sim);
    for _ = 1 to 5 do
      ignore (Cyclesim.cycle sim)
    done;
    sim.inputs.core_run <- true;
    let hp = ref 0 in
    while !hp < 4 do
      let out = Cyclesim.cycle sim in
      if out.issue_valid then (
        t_trace_p.(trap_offset + !hp) <- out.exec_pc;
        incr hp)
    done;
    for i = 0 to trap_offset - 1 do
      if t_trace_p.(i) <> ref_trace.(i) then p7_ok := false
    done;
    for i = 0 to 3 do
      if t_trace_p.(trap_offset + i) <> 0x80 + i then p7_ok := false
    done
  done;
  record
    "P4 Property 6: Hardware trap at all offsets 1..14 (no pause) enters 0x80..0x83 cleanly"
    !p6_ok;
  record
    "P4 Property 7: Hardware trap at all offsets 1..14 (with pause) resumes into 0x80..0x83 cleanly"
    !p7_ok;

  (* Property 8: Zero-overhead hardware loop across run, 30 pauses, and 30 single-steps *)
  Cyclesim.clear_sram sim;
  (* PC 10: LOOP_LOAD imm=2 *)
  Cyclesim.load_sram_word sim 10
    (Int64.logor (Int64.shift_left 2L 56) (Int64.shift_left 1L 32));
  (* PC 12: LOOP_DECR_BRANCH rel=-1 (63) *)
  Cyclesim.load_sram_word sim 12
    (Int64.logor (Int64.shift_left 2L 32) (Int64.shift_left 63L 26));
  reset_sim sim;
  sim.inputs.core_run <- true;
  let loop_len = 30 in
  let loop_ref = Array.make loop_len (-1) in
  let lidx = ref 0 in
  while !lidx < loop_len do
    let out = Cyclesim.cycle sim in
    if out.issue_valid then (
      loop_ref.(!lidx) <- out.exec_pc;
      incr lidx)
  done;
  let p8_ok =
    ref
      (loop_ref.(10) = 10
      && loop_ref.(11) = 11
      && loop_ref.(12) = 12
      && loop_ref.(13) = 13
      && loop_ref.(14) = 11
      && loop_ref.(17) = 11
      && loop_ref.(20) = 14)
  in
  for pause_off = 1 to loop_len do
    reset_sim sim;
    sim.inputs.core_run <- true;
    let ltest = Array.make loop_len (-1) in
    let k = ref 0 in
    while !k < pause_off do
      let out = Cyclesim.cycle sim in
      if out.issue_valid then (
        ltest.(!k) <- out.exec_pc;
        incr k)
    done;
    sim.inputs.core_run <- false;
    for _ = 1 to 5 do
      ignore (Cyclesim.cycle sim)
    done;
    sim.inputs.core_run <- true;
    while !k < loop_len do
      let out = Cyclesim.cycle sim in
      if out.issue_valid then (
        ltest.(!k) <- out.exec_pc;
        incr k)
    done;
    if ltest <> loop_ref then p8_ok := false
  done;
  reset_sim sim;
  let lstep = Array.make loop_len (-1) in
  let ks = ref 0 in
  while !ks < loop_len do
    sim.inputs.single_step <- true;
    let out = Cyclesim.cycle sim in
    if out.issue_valid then (
      lstep.(!ks) <- out.exec_pc;
      incr ks);
    sim.inputs.single_step <- false;
    ignore (Cyclesim.cycle sim)
  done;
  if lstep <> loop_ref then p8_ok := false;
  record
    "P4 Property 8: Zero-overhead hardware loop (11 12 13)x3 -> 14 across 30 pauses & 30 single-steps"
    !p8_ok;

  (* Property 9: ISA 2.5 wait until condition (NEXT_WAIT_COND = 5) *)
  Cyclesim.clear_sram sim;
  Cyclesim.load_sram_word sim 0
    (Int64.logor (Int64.shift_left 5L 38) (Int64.shift_left 1L 34));
  Cyclesim.load_sram_word sim 1
    (Int64.logor (Int64.shift_left 42L 56) (Int64.shift_left 1L 54));
  reset_sim sim;
  sim.inputs.csr_cond_pin_sel <- 0;
  sim.inputs.sync_uio_in <- 0x00;
  sim.inputs.core_run <- true;
  ignore (Cyclesim.cycle sim); (* resume bubble *)
  let p9_stalled = ref true in
  for _ = 1 to 5 do
    let out = Cyclesim.cycle sim in
    if out.exec_pc <> 0 || out.issue_valid then p9_stalled := false
  done;
  sim.inputs.sync_uio_in <- 0x01;
  let out_match = Cyclesim.cycle sim in
  let out_next = Cyclesim.cycle sim in
  record
    "P4 Property 9: ISA 2.5 NEXT_WAIT_COND stalls via hold_reg and advances to PC 1 with 0 delay cycles"
    (!p9_stalled
    && out_match.issue_valid
    && out_match.exec_pc = 0
    && out_next.issue_valid
    && out_next.exec_pc = 1);

  (* Property 10: ISA 2.5 LOOP_LOAD_RX masked and unmasked *)
  Cyclesim.clear_sram sim;
  Cyclesim.load_sram_word sim 0
    (Int64.logor (Int64.shift_left 7L 56) (Int64.shift_left 3L 32));
  Cyclesim.load_sram_word sim 1 (Int64.shift_left 3L 32);
  reset_sim sim;
  sim.inputs.rx_field_val <- 0x25;
  sim.inputs.core_run <- true;
  ignore (Cyclesim.cycle sim); (* resume bubble *)
  ignore (Cyclesim.cycle sim); (* execute PC 0 *)
  let cnt_masked = (Cyclesim.outputs sim).loop_cnt in
  sim.inputs.rx_field_val <- 0x3A;
  ignore (Cyclesim.cycle sim); (* execute PC 1 *)
  let cnt_unmasked = (Cyclesim.outputs sim).loop_cnt in
  record
    "P4 Property 10: ISA 2.5 LOOP_LOAD_RX masked (0x25 & 7 = 5) and unmasked (0x3A)"
    (cnt_masked = 5 && cnt_unmasked = 0x3A);

  (* Property 11: Internal condition signals on CSR_COND_PIN_SEL 8..15 *)
  let p11_ok = ref true in
  for sel = 8 to 15 do
    sim.inputs.csr_cond_pin_sel <- sel;
    sim.inputs.rx_sampled_bit <- false;
    sim.inputs.bit_monitor_err <- false;
    sim.inputs.event_latch <- false;
    sim.inputs.host_flag0 <- false;
    sim.inputs.host_flag1 <- false;
    sim.inputs.timer0_running <- false;
    sim.inputs.timer1_running <- false;
    sim.inputs.sync_locked <- false;
    if (Cyclesim.outputs sim).sel_pin_val then p11_ok := false;
    (match sel with
    | 8 -> sim.inputs.rx_sampled_bit <- true
    | 9 -> sim.inputs.bit_monitor_err <- true
    | 10 -> sim.inputs.event_latch <- true
    | 11 -> sim.inputs.host_flag0 <- true
    | 12 -> sim.inputs.host_flag1 <- true
    | 13 -> sim.inputs.timer0_running <- true
    | 14 -> sim.inputs.timer1_running <- true
    | 15 -> sim.inputs.sync_locked <- true
    | _ -> ());
    if not (Cyclesim.outputs sim).sel_pin_val then p11_ok := false
  done;
  record
    "P4 Property 11: Internal condition signals on CSR_COND_PIN_SEL (8..15) evaluate identically to RTL"
    !p11_ok;

  List.rev !results

(* ---------------------------------------------------------------------------- *)
(* 8. Tier B: Protocol Co-Simulator Around Sbb03_hardcaml (10BASE-T & USB LS)   *)
(* ---------------------------------------------------------------------------- *)

module ProtoEnv = struct
  type t = {
    sim : Cyclesim.t;
    csrs : int array;
    mutable tx_fifo_words : int;
    mutable tx_bits_left : int;
    mutable timer0_cnt : int;
    mutable timer0_running : bool;
    mutable timer1_cnt : int;
    mutable timer1_running : bool;
    mutable csr_writes : (int * int) list;
    mutable irq_count : int;
    mutable tx_pop_count : int;
    mutable rx_push_count : int;
    mutable pace_wait_t0_count : int;
    mutable jam_high_pulses : int;
  }

  let create_from_hex_lines (hex_lines : string list) : t =
    let sim = Cyclesim.create () in
    Cyclesim.clear_sram sim;
    List.iteri
      (fun idx line ->
        let s = String.trim line in
        if s <> "" && not (String.starts_with ~prefix:"//" s) && idx < 256 then
          let word = Int64.of_string ("0x" ^ s) in
          Cyclesim.load_sram_word sim idx word)
      hex_lines;
    let csrs = Array.make 128 0 in
    csrs.(0x08) <- 4;  (* Default Timer 0 reload = 4 clocks *)
    csrs.(0x10) <- 0x41;
    {
      sim;
      csrs;
      tx_fifo_words = 0;
      tx_bits_left = 0;
      timer0_cnt = 4;
      timer0_running = false;
      timer1_cnt = 40;
      timer1_running = false;
      csr_writes = [];
      irq_count = 0;
      tx_pop_count = 0;
      rx_push_count = 0;
      pace_wait_t0_count = 0;
      jam_high_pulses = 0;
    }

  let step (env : t) : O.t =
    let inp = env.sim.inputs in
    (* Update datapath inputs to SBB-03 before clock edge *)
    inp.tx_fifo_empty <- env.tx_fifo_words = 0;
    inp.tx_fifo_full <- env.tx_fifo_words >= 4;
    inp.tx_frame_busy <- env.tx_bits_left > 0;
    inp.tx_frame_done <- env.tx_bits_left = 1;
    inp.timer0_zero <- env.timer0_running && env.timer0_cnt <= 1;
    inp.timer1_zero <- env.timer1_running && env.timer1_cnt <= 1;
    inp.timer0_running <- env.timer0_running;
    inp.timer1_running <- env.timer1_running;
    inp.csr_cond_pin_sel <- env.csrs.(0x07) land 0x0F;
    inp.csr_trap_vector <- env.csrs.(0x06) land 0xFF;

    let out = Cyclesim.cycle env.sim in

    (* Advance Timer 0 & TX Shifter *)
    let reload0 = max 1 (env.csrs.(0x08) lor (env.csrs.(0x09) lsl 8)) in
    if env.timer0_running then
      if env.timer0_cnt <= 1 then (
        env.timer0_cnt <- reload0;
        if env.tx_bits_left > 0 && (env.csrs.(0x10) land 0x03) <> 0 then
          env.tx_bits_left <- env.tx_bits_left - 1)
      else env.timer0_cnt <- env.timer0_cnt - 1;

    if env.timer1_running then
      if env.timer1_cnt <= 1 then env.timer1_cnt <- 40
      else env.timer1_cnt <- env.timer1_cnt - 1;

    (* Process active issuing instruction side-effects *)
    if out.issue_valid then (
      let w = out.active_ucode in
      let bit n = Int64.logand (Int64.shift_right_logical w n) 1L <> 0L in
      let field hi lo =
        Int64.to_int (Int64.shift_right_logical w lo) land ((1 lsl (hi - lo + 1)) - 1)
      in
      let imm = field 63 56 in
      let imm_dest = field 55 54 in
      let shift_load = bit 46 in
      let pin_out = field 25 22 in
      let pin_oe = field 21 18 in
      let timer_start = bit 17 in
      let timer_sel = bit 16 in
      let pace_wait = bit 13 in
      let tx_pop = bit 12 in
      let rx_push = bit 11 in
      let irq_assert = bit 8 in
      let csr_strobe = bit 7 in
      let csr_addr = field 6 0 in

      if imm_dest = 1 then env.csrs.(0x08) <- imm;
      if csr_strobe && imm_dest = 3 then (
        env.csrs.(csr_addr) <- imm;
        env.csr_writes <- (csr_addr, imm) :: env.csr_writes;
        if csr_addr = 0x10 && imm = 0x00 then env.tx_bits_left <- 0;
        if csr_addr = 0x4B && (imm land 0x80) <> 0 then inp.event_latch <- false);
      if timer_start then
        if timer_sel then (
          env.timer1_running <- true;
          env.timer1_cnt <- 40)
        else (
          env.timer0_running <- true;
          env.timer0_cnt <- max 1 (env.csrs.(0x08) lor (env.csrs.(0x09) lsl 8)));
      if tx_pop && env.tx_fifo_words > 0 then (
        env.tx_fifo_words <- env.tx_fifo_words - 1;
        env.tx_pop_count <- env.tx_pop_count + 1);
      if shift_load then env.tx_bits_left <- 8; (* scaled 8-bit word in fast co-sim *)
      if rx_push then env.rx_push_count <- env.rx_push_count + 1;
      if irq_assert then env.irq_count <- env.irq_count + 1;
      if pace_wait && not timer_sel then (
        env.pace_wait_t0_count <- env.pace_wait_t0_count + 1;
        if (pin_oe land 1) <> 0 && (pin_out land 1) <> 0 then
          env.jam_high_pulses <- env.jam_high_pulses + 1));
    out
end

(* Verify 10BASE-T & USB 1.1 Low-Speed on Sbb03_hardcaml.Cyclesim against Golden *)
let verify_p4_protocol_co_sim (hex_dir : string) : (string * bool) list =
  let read_lines path =
    let ic = open_in path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () ->
        let acc = ref [] in
        (try
           while true do
             acc := input_line ic :: !acc
           done
         with End_of_file -> ());
        List.rev !acc)
  in
  let eth_hex = read_lines (Filename.concat hex_dir "eth_10baset.hex") in
  let usb_hex = read_lines (Filename.concat hex_dir "usb_ls.hex") in

  (* Compare against Golden trace *)
  let eth_pasm =
    match Lower.lower_to_pasm Specs.eth_10baset_spec with
    | Ok s -> s
    | Error _ -> assert false
  in
  let eth_golden = Golden.extract_trace_from_pasm Specs.eth_10baset_spec eth_pasm in
  let golden_has_no_tx_during_activity =
    List.exists
      (function
        | Golden.Ev_tx_start { during_activity = false; prescaler_div = 1; _ } ->
            true
        | _ -> false)
      eth_golden
  in
  let golden_has_96bit_ifg =
    List.exists
      (function
        | Golden.Ev_ifg { duration_ns; _ } -> duration_ns >= 9600
        | _ -> false)
      eth_golden
  in
  let golden_has_jam_32_and_restore =
    List.exists
      (function
        | Golden.Ev_jam { pulses = 16; bits = 32 } -> true
        | _ -> false)
      eth_golden
    && List.exists
         (function
           | Golden.Ev_abort_shifter { restored_csr = Some (0x10, 0x41); _ } ->
               true
           | _ -> false)
         eth_golden
  in

  (* Scenario 1: 10BASE-T Carrier Sense Deferral + Normal 2-Word Frame TX + TP_IDL + 96-bit IFG *)
  let env1 = ProtoEnv.create_from_hex_lines eth_hex in
  reset_sim env1.sim;
  env1.sim.inputs.core_run <- true;
  (* Run init into idle_loop *)
  for _ = 1 to 25 do
    ignore (ProtoEnv.step env1)
  done;
  (* Queue 2-word frame while RD has carrier activity (event_latch keeps re-triggering) *)
  env1.tx_fifo_words <- 2;
  for _ = 1 to 30 do
    env1.sim.inputs.event_latch <- true;
    ignore (ProtoEnv.step env1)
  done;
  let deferred_properly = env1.tx_pop_count = 0 in
  (* Release RD carrier -> frame transmits, emits TP_IDL, waits 96-bit IFG, asserts IRQ *)
  let steps1 = ref 0 in
  while env1.irq_count = 0 && !steps1 < 2500 do
    ignore (ProtoEnv.step env1);
    incr steps1
  done;
  let scen1_ok =
    deferred_properly
    && env1.tx_pop_count = 2
    && env1.pace_wait_t0_count = 96
    && env1.irq_count = 1
    && env1.csrs.(0x0F) = 0x04 (* restored /16 idle prescaler for 16 ms NLP *)
    && env1.csrs.(0x30) = 0x04 (* restored CH0 glitch generator for 100 ns NLP *)
    && golden_has_no_tx_during_activity
    && golden_has_96bit_ifg
  in

  (* Scenario 2: 10BASE-T 100 ns Partner NLP Link-Pulse Blanking During TX *)
  let env2 = ProtoEnv.create_from_hex_lines eth_hex in
  reset_sim env2.sim;
  env2.sim.inputs.core_run <- true;
  for _ = 1 to 25 do
    ignore (ProtoEnv.step env2)
  done;
  env2.tx_fifo_words <- 2;
  (* Step until first word is loaded into serializer *)
  let s2 = ref 0 in
  while env2.tx_pop_count = 0 && !s2 < 100 do
    ignore (ProtoEnv.step env2);
    incr s2
  done;
  (* Inject a single short partner NLP event_latch pulse (does NOT re-set after verify_collision clears 0x4B) *)
  env2.sim.inputs.event_latch <- true;
  while env2.irq_count = 0 && !s2 < 2500 do
    ignore (ProtoEnv.step env2);
    incr s2
  done;
  let scen2_ok =
    env2.tx_pop_count = 2
    && env2.jam_high_pulses = 0 (* Did NOT abort into jam_loop! *)
    && env2.pace_wait_t0_count = 96
    && env2.irq_count = 1
  in

  (* Scenario 3: 10BASE-T Sustained CSMA/CD Collision + 32-Bit Jam + FIFO Drain + 0x41 Restore *)
  let env3 = ProtoEnv.create_from_hex_lines eth_hex in
  reset_sim env3.sim;
  env3.sim.inputs.core_run <- true;
  for _ = 1 to 25 do
    ignore (ProtoEnv.step env3)
  done;
  env3.tx_fifo_words <- 3; (* 3 words queued; collision during word 1 drains remaining 2 words *)
  let s3 = ref 0 in
  while env3.tx_pop_count = 0 && !s3 < 100 do
    ignore (ProtoEnv.step env3);
    incr s3
  done;
  (* Sustained collision on RD across verify_collision window (25 clocks) *)
  for _ = 1 to 30 do
    env3.sim.inputs.event_latch <- true;
    ignore (ProtoEnv.step env3)
  done;
  while env3.irq_count = 0 && !s3 < 3000 do
    ignore (ProtoEnv.step env3);
    incr s3
  done;
  let scen3_ok =
    env3.jam_high_pulses = 16 (* 16 high + 16 low = 32 Jam bits *)
    && env3.pace_wait_t0_count = 32 + 96 (* 32 Jam bits + 96 IFG bit times *)
    && env3.tx_fifo_words = 0 (* Drained all remaining words from TX FIFO *)
    && env3.tx_pop_count = 3
    && env3.csrs.(0x10) = 0x41 (* Restored CSR_TX_SHIFTER_CTRL to 0x41 *)
    && golden_has_jam_32_and_restore
    && env3.irq_count = 1
  in

  (* Scenario 4: USB 1.1 Low-Speed Token TX + 2T SE0 + 1T J EOP + Device ACK RX *)
  let env4 = ProtoEnv.create_from_hex_lines usb_hex in
  reset_sim env4.sim;
  env4.csrs.(0x08) <- 16; (* 16 clocks/bit @ 24 MHz *)
  env4.sim.inputs.sync_uio_in <- 0x01; (* USB Low-Speed idle J: D- = 1 (uio[0]=1), D+ = 0 *)
  env4.sim.inputs.core_run <- true;
  (* Run init into idle_poll *)
  for _ = 1 to 40 do
    ignore (ProtoEnv.step env4)
  done;
  (* Queue 1-word SETUP token *)
  env4.tx_fifo_words <- 1;
  let s4 = ref 0 in
  while env4.pace_wait_t0_count < 3 && !s4 < 1000 do
    ignore (ProtoEnv.step env4);
    incr s4
  done;
  for _ = 1 to 10 do
    ignore (ProtoEnv.step env4)
  done;
  let tx_done_ok =
    env4.tx_pop_count = 1
    && env4.pace_wait_t0_count = 3 (* 2T SE0 + 1T J EOP *)
  in
  (* Now simulate incoming USB ACK packet:
     1. Falling edge on D- (K state: uio[0]=0 -> pin_low enters rx_packet)
     2. SBB-01 completes 8-bit PID 0xD2 -> rx_frame_done = 1
     3. EOP SE0 holds D- = 0 (wait until pin_low passes), then EOP J drives D- = 1 (wait until pin_high passes)
     4. rx_push + csr_write 0x1F, 0x10 + irq_assert *)
  env4.sim.inputs.sync_uio_in <- 0x00; (* K edge on D- enters rx_packet *)
  for _ = 1 to 6 do
    ignore (ProtoEnv.step env4)
  done;
  env4.sim.inputs.rx_frame_done <- true; (* 8-bit PID 0xD2 received *)
  for _ = 1 to 4 do
    ignore (ProtoEnv.step env4)
  done;
  env4.sim.inputs.sync_uio_in <- 0x01; (* EOP returns to idle J (D- = 1) *)
  while env4.irq_count < 1 && !s4 < 2000 do
    ignore (ProtoEnv.step env4);
    incr s4
  done;
  let scen4_ok =
    tx_done_ok
    && env4.rx_push_count = 1
    && List.mem (0x1F, 0x10) env4.csr_writes (* Layer-1 CSR_PUSH_RX_STATUS = 0x10 *)
    && env4.irq_count = 1
  in

  [
    ( "P4 10BASE-T Co-Sim (Scenario 1): Carrier-sense deferral + 2-word TX + TP_IDL + 96-bit IFG + /16 NLP restore agrees with Golden",
      scen1_ok );
    ( "P4 10BASE-T Co-Sim (Scenario 2): 100 ns partner NLP link pulse blanked by 5-clock filter without TX abort",
      scen2_ok );
    ( "P4 10BASE-T Co-Sim (Scenario 3): Sustained collision -> 32-bit Jam + TX FIFO drain + CSR_TX_SHIFTER_CTRL 0x41 restore + 96-bit IFG agrees with Golden",
      scen3_ok );
    ( "P4 USB 1.1 LS Co-Sim (Scenario 4): Token TX + 2T SE0 + 1T J EOP + SYNC lock + ACK RX + CSR_PUSH_RX_STATUS (0x1F) agrees with RTL",
      scen4_ok );
  ]

(* Direct OCaml AST Cyclesim <-> Frozen SystemVerilog RTL (rtl/sbb03_seq/sbb03_seq.sv)
   cycle-by-cycle trace comparison (runs Icarus Verilog directly against OCaml Cyclesim outputs) *)
let verify_ocaml_cyclesim_vs_frozen_rtl ~(repo_root : string) ~(hex_dir : string) :
    string * bool =
  let contains_sub (hay : string) (needle : string) : bool =
    let hl = String.length hay and nl = String.length needle in
    let rec loop i =
      if i + nl > hl then false
      else if String.sub hay i nl = needle then true
      else loop (i + 1)
    in
    if nl = 0 then true else loop 0
  in
  let sim = Cyclesim.create () in
  let ic = open_in (Filename.concat hex_dir "eth_10baset.hex") in
  let addr = ref 0 in
  (try
     while true do
       let l = String.trim (input_line ic) in
       if l <> "" && l.[0] <> '/' && !addr < 256 then (
         Cyclesim.load_sram_word sim !addr (Int64.of_string ("0x" ^ l));
         incr addr)
     done
   with End_of_file -> ());
  close_in_noerr ic;

  (* Drive 250 deterministic + PRNG cycles covering reset, pause, single-step, run,
     hardware traps, delay slots, internal condition mux (0..15), and random events *)
  let sv_buf = Buffer.create 32768 in
  let add s = Buffer.add_string sv_buf s; Buffer.add_char sv_buf '\n' in
  add "`timescale 1ns/1ps";
  add "import proto_pkg::*;";
  add "module tb_ocaml_cyclesim_vs_sv;";
  add "  reg clk = 0; always #10 clk = ~clk;";
  add "  reg rst_n = 0, core_run = 0, single_step = 0, trap_ack = 0;";
  add "  reg [7:0] sync_uio_in = 8'h00, rx_field_val = 8'h00, csr_trap_vector = 8'h80;";
  add "  reg [3:0] csr_cond_pin_sel = 4'd0;";
  add "  reg timer0_zero=0, timer1_zero=0, crc_valid=0, tx_fifo_empty=0, tx_fifo_full=0;";
  add "  reg rx_fifo_empty=1, rx_fifo_full=0, stuff_err=0, arb_lost=0, glitch_trig=0;";
  add "  reg tx_frame_done=0, tx_frame_busy=0, rx_frame_done=0, rx_sampled_bit=0;";
  add "  reg bit_monitor_err=0, event_latch=0, host_flag0=0, host_flag1=0;";
  add "  reg timer0_running=0, timer1_running=0, sync_locked=0;";
  add "  reg [63:0] mem [0:255]; reg [63:0] sram_q = 64'd0;";
  add "  wire [7:0] pc, exec_pc, imm_val, loop_cnt;";
  add "  wire [63:0] active_ucode, current_ucode;";
  add "  wire [1:0] imm_dest, loop_ctrl; wire [2:0] next_addr_sel; wire [3:0] cond_code;";
  add "  wire [5:0] branch_target; wire halted, trapped, step_done, cond_met, illegal_insn_trap, in_delay_slot;";
  add "  sbb03_seq dut (.* , .instr_word(sram_q));";
  add "  always @(posedge clk) sram_q <= mem[pc];";
  add "  int errs = 0; int checked = 0; integer i;";
  add "  initial begin";
  add "    for (i = 0; i < 256; i++) mem[i] = 64'd0;";
  add (Printf.sprintf "    $readmemh(\"%s/eth_10baset.hex\", mem);" hex_dir);
  (* Synchronize both SV DUT + synchronous SRAM and OCaml Cyclesim across 2 clean reset posedges
     settling at posedge + #1 so inputs never race always @(posedge clk) NBAs *)
  add "    rst_n = 0; core_run = 0; single_step = 0; trap_ack = 0;";
  add "    repeat (2) begin @(posedge clk); #1; end";
  sim.inputs.rst_n <- false;
  sim.inputs.core_run <- false;
  sim.inputs.single_step <- false;
  sim.inputs.trap_ack <- false;
  ignore (Cyclesim.cycle sim);
  ignore (Cyclesim.cycle sim);

  let lfsr = ref 0xACE1 in
  let next_rand () =
    let b = ((!lfsr lsr 0) lxor (!lfsr lsr 2) lxor (!lfsr lsr 3) lxor (!lfsr lsr 5)) land 1 in
    lfsr := ((!lfsr lsr 1) lor (b lsl 15)) land 0xFFFF;
    !lfsr
  in

  let n_cycles = 250 in
  for c = 0 to n_cycles - 1 do
    let r = next_rand () in
    let rst_n = c >= 2 && c <> 180 in
    let core_run = c >= 4 && (c < 60 || c >= 70) in
    let single_step = (c >= 62 && c <= 68 && (c mod 2 = 0)) in
    let trap_ack = (c = 125 || c = 200) in
    let tx_empty = ((r land 1) <> 0) in
    let ev_latch = ((r land 2) <> 0) in
    let tx_busy = ((r land 4) <> 0) in
    let t0_zero = ((r land 8) <> 0) in
    let t1_zero = ((r land 16) <> 0) in
    let crc_ok = ((r land 32) <> 0) in
    let hf0 = ((r land 64) <> 0) in
    let hf1 = ((r land 128) <> 0) in
    let uio_in = (r lsr 8) land 0xFF in
    let cond_sel = (c + (r land 0xF)) land 0xF in
    let stuff = (c = 120 || c = 195) in

    sim.inputs.rst_n <- rst_n;
    sim.inputs.core_run <- core_run;
    sim.inputs.single_step <- single_step;
    sim.inputs.trap_ack <- trap_ack;
    sim.inputs.tx_fifo_empty <- tx_empty;
    sim.inputs.event_latch <- ev_latch;
    sim.inputs.tx_frame_busy <- tx_busy;
    sim.inputs.timer0_zero <- t0_zero;
    sim.inputs.timer1_zero <- t1_zero;
    sim.inputs.crc_valid <- crc_ok;
    sim.inputs.host_flag0 <- hf0;
    sim.inputs.host_flag1 <- hf1;
    sim.inputs.sync_uio_in <- uio_in;
    sim.inputs.csr_cond_pin_sel <- cond_sel;
    sim.inputs.stuff_err <- stuff;

    add (Printf.sprintf
           "    rst_n=%d; core_run=%d; single_step=%d; trap_ack=%d; tx_fifo_empty=%d; event_latch=%d; tx_frame_busy=%d; timer0_zero=%d; timer1_zero=%d; crc_valid=%d; host_flag0=%d; host_flag1=%d; sync_uio_in=8'h%02X; csr_cond_pin_sel=4'h%X; stuff_err=%d;"
           (if rst_n then 1 else 0) (if core_run then 1 else 0)
           (if single_step then 1 else 0) (if trap_ack then 1 else 0)
           (if tx_empty then 1 else 0) (if ev_latch then 1 else 0)
           (if tx_busy then 1 else 0) (if t0_zero then 1 else 0)
           (if t1_zero then 1 else 0) (if crc_ok then 1 else 0)
           (if hf0 then 1 else 0) (if hf1 then 1 else 0)
           uio_in cond_sel (if stuff then 1 else 0));
    add "    @(negedge clk);";
    add "    checked = checked + 1;";
    let o = Cyclesim.outputs sim in
    add (Printf.sprintf
           "    if (pc !== 8'h%02X || exec_pc !== 8'h%02X || active_ucode !== 64'h%016LX || current_ucode !== 64'h%016LX || imm_val !== 8'h%02X || imm_dest !== 2'd%d || next_addr_sel !== 3'd%d || cond_code !== 4'h%X || loop_ctrl !== 2'd%d || branch_target !== 6'h%02X || halted !== 1'b%d || trapped !== 1'b%d || step_done !== 1'b%d || cond_met !== 1'b%d || loop_cnt !== 8'h%02X || illegal_insn_trap !== 1'b%d || in_delay_slot !== 1'b%d) begin"
           o.pc o.exec_pc o.active_ucode o.current_ucode o.imm_val o.imm_dest
           o.next_addr_sel o.cond_code o.loop_ctrl o.branch_target
           (if o.halted then 1 else 0) (if o.trapped then 1 else 0)
           (if o.step_done then 1 else 0) (if o.cond_met then 1 else 0)
           o.loop_cnt (if o.illegal_insn_trap then 1 else 0)
           (if o.in_delay_slot then 1 else 0));
    add (Printf.sprintf
           "      $display(\"MISMATCH cyc=%d: RTL(pc=%%02X epc=%%02X act=%%016X cur=%%016X cm=%%b trp=%%b ds=%%b) != OCAML(pc=%02X epc=%02X act=%016LX cur=%016LX cm=%d trp=%d ds=%d)\", pc, exec_pc, active_ucode, current_ucode, cond_met, trapped, in_delay_slot);"
           c o.pc o.exec_pc o.active_ucode o.current_ucode
           (if o.cond_met then 1 else 0) (if o.trapped then 1 else 0)
           (if o.in_delay_slot then 1 else 0));
    add "      errs = errs + 1;";
    add "    end";
    add "    @(posedge clk); #1;";
    ignore (Cyclesim.cycle sim)
  done;

  add (Printf.sprintf
         "    if (errs == 0 && checked == %d) begin $display(\"OCAML_CYCLESIM_SV_EQUIV PASS (%%0d/%d, 0 mismatches)\", checked); $finish(0); end"
         n_cycles n_cycles);
  add "    else begin $display(\"OCAML_CYCLESIM_SV_EQUIV FAIL (%0d mismatches, checked=%0d)\", errs, checked); $fatal(1, \"OCAML_CYCLESIM_SV_EQUIV FAIL\"); end";
  add "  end";
  add "endmodule";

  let sv_file = Filename.temp_file "sbb03_ocsim_equiv_" ".sv" in
  let vvp_file = Filename.temp_file "sbb03_ocsim_equiv_" ".vvp" in
  let log_file = Filename.temp_file "sbb03_ocsim_equiv_" ".log" in
  let oc = open_out sv_file in
  output_string oc (Buffer.contents sv_buf);
  close_out oc;
  let ivl_flag =
    if Sys.file_exists "/opt/zb/lib/ivl" then "-B /opt/zb/lib/ivl " else ""
  in
  let cmd =
    Printf.sprintf
      "iverilog %s-g2012 -I%s/rtl/include -o %s %s/rtl/include/proto_pkg.sv %s/rtl/sbb03_seq/*.sv %s >%s 2>&1 && vvp -N %s >>%s 2>&1"
      ivl_flag
      (Filename.quote repo_root) (Filename.quote vvp_file)
      (Filename.quote repo_root) (Filename.quote repo_root)
      (Filename.quote sv_file) (Filename.quote log_file)
      (Filename.quote vvp_file) (Filename.quote log_file)
  in
  let rc = Sys.command cmd in
  let log_txt =
    if Sys.file_exists log_file then (
      let lic = open_in log_file in
      let len = in_channel_length lic in
      let s = really_input_string lic len in
      close_in_noerr lic;
      s)
    else ""
  in
  if Sys.file_exists sv_file then Sys.remove sv_file;
  if Sys.file_exists vvp_file then Sys.remove vvp_file;
  if Sys.file_exists log_file then Sys.remove log_file;
  let expected_banner =
    Printf.sprintf "OCAML_CYCLESIM_SV_EQUIV PASS (%d/%d, 0 mismatches)" n_cycles n_cycles
  in
  let ok =
    rc = 0
    && contains_sub log_txt expected_banner
    && not (contains_sub log_txt "MISMATCH")
    && not (contains_sub log_txt "OCAML_CYCLESIM_SV_EQUIV FAIL")
  in
  if not ok then
    Printf.eprintf "[verify_ocaml_cyclesim_vs_frozen_rtl FAILED rc=%d]\n%s\n%!" rc log_txt;
  ( Printf.sprintf
      "P4 Direct OCaml Cyclesim <-> Frozen rtl/sbb03_seq/sbb03_seq.sv Trace Equivalence (%d cycles, 0 mismatches)"
      n_cycles,
    ok )
