#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cargo run --quiet --locked --example disk -- "$tmp/fat.img"
if command -v mtype >/dev/null; then
    mtype -i "$tmp/fat.img" ::README.TXT | grep 'read-only FAT12 volume'
fi
rtl=../../rtl
profiles=../../hardware/tt-proto-wing/profiles
patch -s -o "$tmp/v3.pasm" ../../compiler/proto-asm/examples/eth_10baset.pasm "$profiles/eth_10baset_v3.patch"
patch -s -o "$tmp/wing60.pasm" "$tmp/v3.pasm" wing60.patch
cargo run --quiet --locked --manifest-path ../../compiler/proto-asm/Cargo.toml -- "$tmp/wing60.pasm" -o "$tmp/wing60.hex"
cmp wing60.hex "$tmp/wing60.hex"
patch -s -o "$tmp/msc.pasm" ../../fpga/demos/usb_fs_msc_enum.pasm msc.patch
cargo run --quiet --locked --manifest-path ../../compiler/proto-asm/Cargo.toml -- "$tmp/msc.pasm" -o "$tmp/msc.hex"
cmp msc.hex "$tmp/msc.hex"
python3 -B sim/usb_peer.py > "$tmp/usb_sequence.svh"
args=()
if [[ -f /opt/zb/lib/ivl/ivl ]]; then args=(-B /opt/zb/lib/ivl); fi
iverilog "${args[@]}" -g2012 -I"$tmp" -I"$rtl/include" -s wire_test -o "$tmp/core" \
    "$rtl/include/proto_pkg.sv" "$rtl"/sbb*/*.sv "$rtl/proto_core.sv" sim/wire.sv 2>"$tmp/log" || { tail -20 "$tmp/log"; exit 1; }
cargo run --quiet --locked --example rtl -- "$tmp/core"
