# pemctl

Inspect the Protocol Emulator ASIC from a desktop terminal. The console, JSON
output and Ratatui view share one capture decoder and verifier. An included
SPI flash-ID recording works offline from any directory.

Install from the repository root with `cargo install --locked --path tools/pemctl`.
For development, use `cargo run --locked --manifest-path tools/pemctl/Cargo.toml --`
in place of `pemctl`.

## Three modes

| Mode | Example | Result |
| --- | --- | --- |
| Human console (default) | `pemctl verify` | Decoded command, JEDEC ID, pin/FIFO comparison and telemetry |
| Agent JSON | `pemctl --agent-json verify` | One JSON object on stdout, with a schema version, source, named checks, values and exit status via the process |
| Ratatui | `pemctl --tui verify` | Tab cycles through the status snapshot, pin transitions and bus events. Use ↑/↓ or j/k to scroll, Home/End to jump and q to exit. In status and device views, r refreshes the snapshot. |

## Run a transaction

From the checkout, use Python 3 and Icarus Verilog (`iverilog`, `vvp`) to run
the self-checking SPI bench. Saving the capture requires a new output path.

```sh
pemctl run spi-flash-id --capture flash-id.json
pemctl status --input flash-id.json
pemctl --agent-json verify flash-id.json
pemctl --tui verify flash-id.json
```

The bench reads four bytes from the ASIC RX FIFO. A separate tap records CS#,
SCK, MOSI and MISO. The CLI decodes 32 rising SCK edges in a single mode-0
burst, checks the `9F 00 00 00` command, compares the wire reply with all four
FIFO bytes, and checks for hardware faults and missing telemetry. The bundled
RTL flash returns `85 60 17`. Hardware may return a different ID.

`status` and `verify` default to the bundled recording. `run` defaults to a
fresh RTL simulation. The source field identifies replay, simulation or USB.
Status includes clock domain and frequency, snapshot tick, last latched ASIC
timestamp, board/firmware/image identity, both FIFO occupancies, core faults,
IRQ flags, DREQ and dropped records. The latched timestamp and sample tick
have distinct meanings. The capture includes the image SHA-256 when known.

## Compare two flash-ID captures

Two bundled references ship with `pemctl`:
- **`puya-rtl`** ([`examples/spi-flash-id.json`](examples/spi-flash-id.json)): bundled RTL flash model returning JEDEC ID `85 60 17` (Puya P25Q64H).
- **`winbond-w25q32jv`** ([`examples/spi-flash-id-winbond-w25q32jv.json`](examples/spi-flash-id-winbond-w25q32jv.json)): ProtoSeq Wing BOM (`U10` Winbond W25Q32JV) reference returning JEDEC ID `EF 40 16` with identical `9F 00 00 00` Mode-0 command timing.

From the repository root (or any directory using the bundled reference names):

```sh
pemctl run spi-flash-id --capture observed.json
pemctl compare puya-rtl observed.json --clock-drift-ppm 100
pemctl compare winbond-w25q32jv observed.json --clock-drift-ppm 100
pemctl --agent-json compare puya-rtl winbond-w25q32jv    # explainable wrong-reference mismatch
pemctl --tui compare tools/pemctl/examples/spi-flash-id.json observed.json
```

Each capture starts its own elapsed clock at CS# assertion. The CLI pairs successive SCK edges, samples MOSI and MISO on rising edges, and measures elapsed time using each recording’s clock frequency. The report always includes the physical sampling quantization floor (`1 / f_ref + 1 / f_obs`, e.g., `30.0 ns` for `50 MHz` vs `100 MHz` or `40.0 ns` for two `50 MHz` clocks) alongside `max_abs_delta_ns`. Use `--clock-drift-ppm <ppm>` to enforce the physically derived edge limit (`quantization_floor_ns + burst_duration_ns × ppm × 1e-6`), or `--tolerance-ns <ns>` for a fixed override.

When a valid Winbond `W25Q32JV` (`EF 40 16`) hardware capture is compared against `puya-rtl` (`85 60 17`), both captures independently pass all seven verification checks (`9F 00 00 00` command and `wire_matches_rx_fifo`), and `compare` surfaces both identified flash parts alongside the exact first differing wire bit (`MISO byte 1 bit 6: 0 → 1`) and `first_fifo_difference_byte: 1`. Selecting `winbond-w25q32jv` then passes cleanly.

The first difference identifies the edge, sampled bit or FIFO byte. Byte 0 is the command byte and bit 7 is transmitted first. The TUI opens on the first differing row. Tab switches between the aligned rows and summary. In JSON, `first_difference` reports the earliest wire difference, followed by FIFO comparison in byte order. `first_fifo_difference_byte` records the first unequal FIFO byte even when the wire also differs. Both captures must independently pass verification.

## Agent contract

Every `--agent-json` invocation emits one `pemctl.v1` object. Check `ok` and
`error.code` before consuming `data`. Exit 0 means success, 1 means a completed
verification or comparison failed, 2 means invalid usage or data, and 3 means an I/O,
simulation or device failure. Failed verification includes individual check
results and still saves the requested capture. The agent report includes the first 32 bus events and the total count. `--agent-json --help` lists the
available commands. Pin samples live in the capture file so routine responses
stay compact.

## Pico USB service interface

`pemctl devices` lists USB serial candidates. Select a service explicitly with
`pemctl --port /dev/cu.usbmodemXXXX status` or `pemctl --port COM5 run spi-flash-id`.
The desktop client implements the contract below. A board running compatible
Pico instrumentation firmware is required for USB acquisition. The existing
Tang Nano BL616 SPI bridge uses its own transport.

Use newline-delimited UTF-8 JSON over CDC serial (115200 line coding). Each
request carries a unique string ID. Echo the ID and schema in the response.
The client expects a reply within five seconds and accepts up to 2 MiB per record.

```json
{"schema":"pem.usb.v1","id":"example-1","command":"status"}
```

A success reply has `ok: true` and a `data` object. For `status`, return the
`status` object shown in the [example capture](examples/spi-flash-id.json).
For `run.spi-flash-id`, arm the digital capture, run the transaction and return a
complete `pem.capture.v1` object with `origin: "pico"`. Record the real sample
clock and dropped-record count; use null for unknown firmware, image, digest
or ASIC timestamp. Each edge entry is `[tick, pins]` with strictly increasing
ticks and bits 3..0 assigned to CS#, SCK, MOSI and MISO. Include idle levels
before selection and after release. Report independently read RX FIFO bytes.
Include timestamped changes to FIFO occupancy, IRQ flags, IRQ and DREQ in
`bus_events`. Use an empty array when these samples are unavailable.
The service owns FIFO pops and IRQ acknowledgements. A status request should
return a snapshot without consuming protocol data.

A device error reply has the following form.

```json
{"schema":"pem.usb.v1","id":"example-1","ok":false,"error":"capture unavailable"}
```
