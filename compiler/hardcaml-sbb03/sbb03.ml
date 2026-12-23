(* The SBB-03 sequencer in Hardcaml, written from the frozen RTL in
   rtl/sbb03_seq/. It is a second description to compare with that RTL.
   The chip is built from the SystemVerilog. *)

open Hardcaml
open Signal

module I = struct
  type 'a t =
    { clk : 'a
    ; rst_n : 'a
    ; core_run : 'a
    ; single_step : 'a
    ; instr_word : 'a [@bits 64]
    ; trap_ack : 'a
    ; sync_uio_in : 'a [@bits 8]
    ; csr_cond_pin_sel : 'a [@bits 4]
    ; timer0_zero : 'a
    ; timer1_zero : 'a
    ; crc_valid : 'a
    ; tx_fifo_empty : 'a
    ; tx_fifo_full : 'a
    ; rx_fifo_empty : 'a
    ; rx_fifo_full : 'a
    ; stuff_err : 'a
    ; arb_lost : 'a
    ; glitch_trig : 'a
    ; tx_frame_done : 'a
    ; tx_frame_busy : 'a
    ; rx_frame_done : 'a
    ; rx_sampled_bit : 'a
    ; bit_monitor_err : 'a
    ; event_latch : 'a
    ; host_flag0 : 'a
    ; host_flag1 : 'a
    ; timer0_running : 'a
    ; timer1_running : 'a
    ; sync_locked : 'a
    ; rx_field_val : 'a [@bits 8]
    ; csr_trap_vector : 'a [@bits 8]
    }
  [@@deriving hardcaml]
end

module O = struct
  type 'a t =
    { pc : 'a [@bits 8]
    ; exec_pc : 'a [@bits 8]
    ; active_ucode : 'a [@bits 64]
    ; current_ucode : 'a [@bits 64]
    ; imm_val : 'a [@bits 8]
    ; imm_dest : 'a [@bits 2]
    ; next_addr_sel : 'a [@bits 3]
    ; cond_code : 'a [@bits 4]
    ; loop_ctrl : 'a [@bits 2]
    ; branch_target : 'a [@bits 6]
    ; halted : 'a
    ; trapped : 'a
    ; step_done : 'a
    ; cond_met : 'a
    ; loop_cnt : 'a [@bits 8]
    ; illegal_insn_trap : 'a
    ; in_delay_slot : 'a
    }
  [@@deriving hardcaml]
end

(* Fields of the 64-bit instruction word. *)
module Field = struct
  let imm_val w = select w 63 56
  let imm_dest w = select w 55 54
  let next_addr_sel w = select w 40 38
  let cond_code w = select w 37 34
  let loop_ctrl w = select w 33 32
  let branch_target w = select w 31 26
  let timer_sel w = bit w 16
  let pace_wait w = bit w 13
end

(* sbb03_cond_eval *)
let selected_pin (i : _ I.t) =
  mux
    i.csr_cond_pin_sel
    (bits_lsb i.sync_uio_in
     @ [ i.rx_sampled_bit
       ; i.bit_monitor_err
       ; i.event_latch
       ; i.host_flag0
       ; i.host_flag1
       ; i.timer0_running
       ; i.timer1_running
       ; i.sync_locked
       ])

let condition (i : _ I.t) ~cond_code =
  let pin = selected_pin i in
  mux
    cond_code
    [ vdd
    ; pin
    ; ~:pin
    ; i.timer0_zero
    ; i.timer1_zero
    ; i.crc_valid
    ; i.tx_fifo_empty
    ; i.tx_fifo_full
    ; i.rx_fifo_empty
    ; i.rx_fifo_full
    ; i.stuff_err
    ; i.arb_lost
    ; i.glitch_trig
    ; i.tx_frame_done
    ; i.tx_frame_busy
    ; i.rx_frame_done
    ]

let create (i : _ I.t) : _ O.t =
  let spec =
    Reg_spec.override
      (Reg_spec.create () ~clock:i.clk ~reset:i.rst_n)
      ~reset_edge:Edge.Falling
  in
  let reg ?(reset_to = 0) name width =
    let spec = Reg_spec.override spec ~reset_to:(of_int ~width reset_to) in
    let v = Always.Variable.reg spec ~width in
    ignore (v.value -- name : Signal.t);
    v
  in
  let hold_reg = reg "hold_reg" 64 in
  let hold_valid = reg "hold_valid" 1 in
  let trapped = reg "trapped_q" 1 in
  let step_done = reg "step_done_q" 1 in
  let loop_cnt = reg "loop_cnt_q" 8 in
  let core_run_d = reg "core_run_d" 1 in
  let pc_reg = reg "pc_reg" 8 ~reset_to:1 in
  let exec_pc = reg "exec_pc_q" 8 in
  let in_delay_slot = reg "in_delay_slot_q" 1 in
  let illegal_insn_trap = reg "illegal_insn_trap_q" 1 in
  let trap_triggered = reg "trap_triggered" 1 in
  let trap_bubble = reg "trap_bubble" 1 in
  let ext_trap_d = reg "ext_trap_d" 1 in

  (* Issue, stall and hold. A stalled word waits in [hold_reg], because the SRAM
     output moves on to the next one. *)
  let current = mux2 hold_valid.value hold_reg.value i.instr_word in
  let next_addr_sel = Field.next_addr_sel current in
  let cond_met = condition i ~cond_code:(Field.cond_code current) in
  let running = i.core_run |: i.single_step in
  let run_rising = i.core_run &: ~:(core_run_d.value) in
  let bubble = run_rising |: trap_bubble.value in
  let timer_zero = mux2 (Field.timer_sel current) i.timer1_zero i.timer0_zero in
  let is_wait_cond = next_addr_sel ==:. 5 in
  let issue =
    running
    &: ~:bubble
    &: (~:(Field.pace_wait current) |: timer_zero)
    &: (~:is_wait_cond |: cond_met)
  in
  let stall = running &: ~:bubble &: ~:issue in
  let active = mux2 issue current (zero 64) in

  (* sbb03_loop_engine *)
  let imm_for dest =
    mux2 (Field.imm_dest current ==:. dest) (Field.imm_val current) (zero 8)
  in
  let loop_imm = imm_for 0 in
  let loop_ctrl = Field.loop_ctrl current in
  let loop_branch = loop_ctrl ==:. 2 &: (loop_cnt.value <>:. 0) in

  (* sbb03_pc_gen *)
  let rel_target = exec_pc.value +: sresize (Field.branch_target current) 8 in
  let pc_plus_1 = pc_reg.value +:. 1 in
  let is_trap = next_addr_sel ==:. 4 in
  let ucode_branch = next_addr_sel <>:. 0 &: ~:is_wait_cond &: cond_met in
  let branch = ~:bubble &: (loop_branch |: ucode_branch) in
  let illegal_branch = in_delay_slot.value &: branch in
  let sw_trap = ~:bubble &: (illegal_branch |: (is_trap &: cond_met)) in
  let hw_trap = i.stuff_err &: ~:(ext_trap_d.value) &: ~:(trapped.value) in
  let branch_dest =
    mux2
      loop_branch
      rel_target
      (mux
         next_addr_sel
         [ pc_plus_1
         ; rel_target
         ; imm_for 2
         ; rel_target
         ; i.csr_trap_vector
         ; pc_plus_1
         ; pc_plus_1
         ; pc_plus_1
         ])
  in
  let next_pc =
    mux2 sw_trap i.csr_trap_vector (mux2 branch branch_dest pc_plus_1)
  in
  let pc = mux2 (~:running |: bubble) exec_pc.value pc_reg.value in

  let open Always in
  compile
    [ core_run_d <-- i.core_run
    ; when_
        issue
        [ switch
            loop_ctrl
            [ of_int ~width:2 1, [ loop_cnt <-- loop_imm ]
            ; ( of_int ~width:2 2
              , [ when_ loop_branch [ loop_cnt <-- loop_cnt.value -:. 1 ] ] )
            ; ( of_int ~width:2 3
              , [ loop_cnt
                  <-- mux2
                        (loop_imm <>:. 0)
                        (i.rx_field_val &: loop_imm)
                        i.rx_field_val
                ] )
            ]
        ]
    ; (* Fetch, delay slots and traps *)
      trap_triggered <--. 0
    ; trap_bubble <--. 0
    ; when_
        running
        [ if_
            bubble
            [ when_ ~:run_rising [ ext_trap_d <-- i.stuff_err ] ]
            [ ext_trap_d <-- i.stuff_err
            ; if_
                hw_trap
                [ exec_pc <-- i.csr_trap_vector
                ; pc_reg <-- i.csr_trap_vector +:. 1
                ; in_delay_slot <--. 0
                ; illegal_insn_trap <--. 0
                ; trap_triggered <--. 1
                ; trap_bubble <--. 1
                ]
                [ when_
                    ~:stall
                    [ exec_pc <-- pc_reg.value
                    ; pc_reg <-- next_pc
                    ; trap_triggered <-- sw_trap
                    ; illegal_insn_trap <-- illegal_branch
                    ; in_delay_slot <-- (branch &: ~:sw_trap)
                    ]
                ]
            ]
        ]
    ; (* Status and the stall register *)
      step_done <-- i.single_step
    ; when_ i.trap_ack [ trapped <--. 0 ]
    ; when_
        running
        [ when_ trap_triggered.value [ trapped <--. 1 ]
        ; if_
            trap_triggered.value
            [ hold_valid <--. 0 ]
            [ if_
                stall
                [ when_ ~:(hold_valid.value) [ hold_reg <-- i.instr_word ]
                ; hold_valid <--. 1
                ]
                [ when_ ~:bubble [ hold_valid <--. 0 ] ]
            ]
        ]
    ];
  { pc
  ; exec_pc = exec_pc.value
  ; active_ucode = active
  ; current_ucode = current
  ; imm_val = Field.imm_val active
  ; imm_dest = Field.imm_dest active
  ; next_addr_sel = Field.next_addr_sel active
  ; cond_code = Field.cond_code active
  ; loop_ctrl = Field.loop_ctrl active
  ; branch_target = Field.branch_target active
  ; halted = ~:(i.core_run)
  ; trapped = trapped.value
  ; step_done = step_done.value
  ; cond_met
  ; loop_cnt = loop_cnt.value
  ; illegal_insn_trap = illegal_insn_trap.value
  ; in_delay_slot = in_delay_slot.value
  }

module Circuit_of = Circuit.With_interface (I) (O)

let circuit () = Circuit_of.create_exn ~name:"sbb03_seq_hardcaml" create
