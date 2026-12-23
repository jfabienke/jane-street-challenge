# The sequencer in Hardcaml

[`sbb03.ml`](sbb03.ml) describes the SBB-03 sequencer with Jane Street's [Hardcaml](https://github.com/janestreet/hardcaml) library. We wrote it from the [frozen RTL](../../rtl/sbb03_seq/) as a second description to check against. The chip itself is built from the SystemVerilog.

[`check.sh`](check.sh) uses Yosys and ABC to prove that both give the same value on all 17 outputs, on every clock, for every input sequence after reset. It then breaks a copy of the design and confirms that the proof rejects it.

```sh
./compiler/hardcaml-sbb03/check.sh
```

That uses the committed [Verilog](sbb03_seq_hardcaml.v). To also check that it matches `sbb03.ml`, install OCaml 5.3 and the library, then add `--regenerate`:

```sh
opam install hardcaml.v0.17.1 ppx_hardcaml.v0.17.1
opam exec -- ./compiler/hardcaml-sbb03/check.sh --regenerate
```

The proof covers the sequencer, not the rest of the chip. The [routed-netlist proof](../../formal/README.md) covers the step from RTL to layout.

The older [self-contained model](../proto-dsl/lib/sbb03_hardcaml.ml) borrows Hardcaml's style without the library. It also simulates whole protocol programs and has [its own bench](../../sim/regress/tb_sbb03_hardcaml_equiv.sv). This version passes that bench's 1,657 cycles in Verilator. Icarus reports 42 mismatches at start-up, where the generated multiplexers have not yet been evaluated.
