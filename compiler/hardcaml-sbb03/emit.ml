(* Print the sequencer as Verilog. The module name and ports match the ones that
   sim/regress/tb_sbb03_hardcaml_equiv.sv compares with the frozen RTL. *)
let () = Hardcaml.Rtl.print Verilog (Sbb03.circuit ())
