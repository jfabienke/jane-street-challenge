# RTL Simulation, Constrained-Random Coverage & Waveform Tooling (`sim/`)

Self-checking SystemVerilog regression suite, constrained-random functional coverage bench, Hardcaml lockstep co-simulation, dual-clock RP2040/RP2350 PIO benches, and waveform/oscilloscope verification scripts.

Run `bash sim/sessions/run.sh` from the repository root for the [Verilator session tests](sessions/README.md). These include two USB cores on one simulated cable and a Rust HTTPS client using the Ethernet RTL. The session tests are counted separately from the benches below.

## Suite Summary (`85/85` Benches PASS)

- **Runner:** [`run_regress.sh`](run_regress.sh) runs all **85 self-checking benches** in [`regress/`](regress/) under Icarus Verilog (`iverilog`/`vvp`) or Verilator and fails on any non-zero exit or `FAIL` line.
- The [62 protocol profiles](../README.md#2-verified-protocols-and-line-coding-modes) run on frozen Gate `G1` RTL.
  - 16 baseline & early post-freeze protocols (`tb_proto_core.sv`, `tb_spi_flash.sv`, `tb_i2c_eeprom.sv`, `tb_smbus.sv`, `tb_onewire.sv`, `tb_sent.sv`, `tb_dmx512.sv`, `tb_lin.sv`, `tb_eth_10baset.sv`, `tb_eth_10baset_16ms.sv`, `tb_usb_ls.sv`, `tb_usb_fs.sv`, `tb_swd.sv`, `tb_jtag.sv`, `tb_ps2.sv`, plus `tb_sbb01_*`..`tb_sbb07_*` unit/property benches).
  - All **20/20 post-freeze census protocols** (`tb_mdio.sv`, `tb_hdlc.sv`, `tb_ws2812b.sv`, `tb_dshot600.sv`, `tb_mdio_c45.sv`, `tb_mil1553.sv`, `tb_i2s_audio.sv`, `tb_nec_ir.sv`, `tb_rc5_ir.sv`, `tb_iso7816.sv`, `tb_modbus_rtu.sv`, `tb_midi.sv`, `tb_spi_target.sv`, `tb_i2c_target.sv`, `tb_swd_rw.sv`, `tb_hdmi_cec.sv`, `tb_wiegand26.sv`, `tb_apa102.sv`, `tb_dht22.sv`, `tb_spdif_bmc.sv`).
  - Eight [drawn profiles](../docs/project/HELD_OUT_ROUND.md), all independently decoded by `sigrok-cli`.
  - Twelve [Wave 4 and 5 profiles](../README.md#waves-4-and-5-4556) exercise features including mid-frame rate switching, CRC reconfiguration and USB low-speed DATA1 transmission.
  - Six [blind ISA trial profiles](../docs/project/BLIND_ISA_TRIAL.md) cover RC-6, EM4100, AVR PDI, NES, BiSS-C and SpaceWire.
- Separate benches cover the symbol trigger and LS/FS USB hosts. Run `python3 scripts/check_usb_clocks.py` at the repository root for 40 low-speed and 80 full-speed response cases. The full-speed model repeats the 40 phase/rate combinations with `+early_capture` to exercise the [one-clock capture difference](../docs/reviews/SDF_TIMING_FEASIBILITY.md#full-speed-usb-turnaround-fix) observed on the routed netlist.
  - [Ethernet](regress/tb_eth_10baset.sv) sends three broadcast ARP requests into RD. A host model drains 16 words per frame, checks good/bad/good FCS flags and constructs a reply to the last request. The transmit monitor uses its own 50 ns half-bit interval across all 18 FIFO words.
- **Constrained-Random & Functional Coverage:** [`regress/tb_proto_core_crv.sv`](regress/tb_proto_core_crv.sv) (`+SEED=<n>`) closes **36/36 functional coverage bins (100%)**.
- **Single-Source OCaml/Hardcaml `SBB-03` Equivalence:** [`regress/tb_sbb03_hardcaml_equiv.sv`](regress/tb_sbb03_hardcaml_equiv.sv) compares generated [`regress/sbb03_seq_hardcaml.v`](regress/sbb03_seq_hardcaml.v) lockstep against frozen `rtl/sbb03_seq/sbb03_seq.sv` (`1,657/1,657` cycles, `0` mismatches).
- **Dual-Clock Host-Bus PIO Benchmarks:** [`regress/tb_pico_host_bus_latency.sv`](regress/tb_pico_host_bus_latency.sv) (RP2040 `125 MHz`) and [`regress/tb_rp2350_pio_can.sv`](regress/tb_rp2350_pio_can.sv) (RP2350 `150 MHz` streaming full-rate `501.4 kbit/s` and `1.003 Mbit/s` CAN 2.0B frames).
- **Waveform & Live Oscilloscope Verification ([`sim/scope/`](scope/README.md)):** Generates README SVG/GIF replays and runs [`scope/compare.py`](scope/compare.py) to verify all **44/44** live Tang Nano 20K + Rigol MHO954 oscilloscope captures ([`docs/hardware/SCOPE-VERIFICATION.md`](../docs/hardware/SCOPE-VERIFICATION.md)).

## Run Regressions

```sh
./sim/run_regress.sh
```
