# Reproducing the results

Inspect a recorded flash-ID transaction with the desktop telemetry CLI. Install it with `cargo install --locked --path tools/pemctl`, then run `pemctl verify` for a console report, `pemctl --agent-json verify` for machine-readable checks, or `pemctl --tui verify` to explore the pin transitions in Ratatui. Use `pemctl compare reference.json observed.json` to locate the first differing SPI bit or RX FIFO byte. All three modes work with the bundled RTL capture. [Run a fresh capture or connect a Pico service](../tools/pemctl/)

Run the commands below from the repository root. Start with Icarus Verilog for the RTL suite and Cargo for offline HTTPS and frame padding. The signed draw check requires the full Git history and `uv`. See the [build and signoff record](../tinytapeout/README.md) for PDK requirements.

```sh
# Run all 85 self-checking RTL benches, including the sealed draw and blind ISA trial
./sim/run_regress.sh

# Verify the sealed drand draw and run 39 independent decoder checks
uv run --with py-ecc==8.0.0 scripts/held_out_draw.py --verify
python3 scripts/verify_sigrok.py

# Offline HTTPS over emulated 10BASE-T and Ethernet frame padding
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset

# Stateful pin-level sessions including the RTL-backed localhost HTTPS test
bash sim/sessions/run.sh

# Cross-compile the Rust profiles and replay assembled standalone PIO programs
rustup target add thumbv6m-none-eabi
python3 scripts/check_protocol_backends.py

# Pico 2 driver against RTL, including USB host, mass storage, CAN and UDP
bash firmware/pico-bridge/sim/check.sh

# Run 537 OCaml checks covering 65 specs, SBB-03 co-simulation and 62 timing certificates
(cd compiler/proto-dsl && dune test)

# Host-bus Rust unit tests + deterministic offline TLS 1.3 + smoltcp + 10BASE-T e2e test
cargo test --manifest-path firmware/host-bus/Cargo.toml

# Bare-metal RP2040/RP2350 #![no_std] build verification
cargo check --manifest-path firmware/host-bus/Cargo.toml --no-default-features --target thumbv6m-none-eabi

# Kani Bounded Model Checking formal proofs (requires kani-verifier 0.68+)
cargo kani --manifest-path firmware/host-bus/Cargo.toml

# Optional live internet TLS 1.3 test over emulated 10BASE-T PHY to blog.janestreet.com:443
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset -- --ignored --nocapture

# Tiny Tapeout RTL sync check & black-box cocotb tests (61/61 RTL and 61/61 post-PnR gate-level)
make -C tinytapeout check-sync
uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test
uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test GATES=yes PDK_ROOT="${PDK_ROOT:-$HOME/.pdk}"

# Formal unbounded RTL <-> post-P&R gate-level sequential equivalence (Yosys + ABC dprove)
./formal/equiv/check_equiv.sh

# Lean 4.36.0, Python 3 and Yosys. Check RTL translation and all 62 .hex images.
./formal/lean/run_formal.sh

# Regenerate and prove the routed model. See formal/lean-gl/README.md for the Liberty file.
PDK_ROOT="${PDK_ROOT:-$HOME/.pdk}" ./formal/lean-gl/run_formal_gl.sh

# USB host driver, response clock sweep, engine-let induction and slow-corner SDF
python3 scripts/demo_usb_host_rpi.py --self-test
python3 scripts/check_usb_clocks.py
./formal/enginelets/run_formal.sh
python3 tinytapeout/test/sdf/run_sdf_feasibility.py --usb-host

# Curated campaign (12 RTL and 41 firmware), then the release campaign (132 and 41)
python3 scripts/run_mutations.py --fw-mutants
python3 scripts/run_mutations.py --release

# Release preflight covers RTL sync, software, RTL and gate-level tests, equivalence and mutations
./scripts/preflight.sh --full
```

## Change a program

This example changes a protocol without touching the RTL. It needs Cargo, `uv` and Icarus Verilog. Run everything from the repository root.

1. Run the pin-level test for the APA102 LED program. It loads the program through the chip's host pins, starts it, and reads four words from the data pin. It should pass.

   ```sh
   uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test COCOTB_TEST_FILTER=test_apa102_gl
   ```

2. In [`apa102.pasm`](../compiler/proto-asm/examples/apa102.pasm), change `csr_write 0x10, 0xC5` to `csr_write 0x10, 0xC1`. The chip will now send the least significant bit first.

3. Assemble the program.

   ```sh
   cargo run -q --locked --manifest-path compiler/proto-asm/Cargo.toml -- compiler/proto-asm/examples/apa102.pasm -o compiler/proto-asm/examples/apa102.hex
   ```

4. Run the test from step 1 again. It should now **fail**, because it still expects the original bit order. The message shows the bits of each word reversed on the pin. For example, `0xff3c5aa5` becomes `0xa55a3cff`.

5. Restore the original program.

   ```sh
   git checkout compiler/proto-asm/examples/apa102.pasm compiler/proto-asm/examples/apa102.hex
   ```

To write a new protocol, start from the [example programs](../compiler/proto-asm/examples/), the [instruction set and registers](../spec/isa_csr.toml) and the [assembler guide](../compiler/proto-asm/README.md). The [test file](../tinytapeout/test/test.py) shows how to load a program and observe its pins.

## Keeping a release reproducible

Run `make check-generated` from a full clone with Python 3.11 or newer. It checks the submitted chip files, ISA bindings, Lean inputs, evidence manifest, protocol table and viewer data offline. To check each outgoing branch tip automatically, run `make install-hooks` once per clone. Existing hooks are preserved.

After changing a protocol, run `make regenerate` with Node.js, Cargo and Icarus installed. Review the diff before committing it. This also replays the pin handoff. Frozen RTL, scope measurements and physical signoff files stay untouched.

For a release candidate, push the commit to `main` and use an authenticated GitHub CLI from the same checkout.

1. Run `make start-release` to start missing or failed checks. It reuses active and successful runs.
2. Run `make check-release` to inspect the run links. It writes `build/release-<commit>.json` only when tests, formal proofs, the full mutation campaign, the GDS rebuild with prechecks and the routed Lean proof all pass on that commit. The commands leave tags and deployments unchanged.
