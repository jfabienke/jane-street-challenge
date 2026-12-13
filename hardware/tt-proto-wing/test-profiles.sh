#!/usr/bin/env bash
# Assemble the Wing profiles and exercise the physical pin mappings in proto_core.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
profiles="$root/hardware/tt-proto-wing/profiles"
out=$(mktemp -d "${TMPDIR:-/tmp}/tt-wing-test.XXXXXXXX")
trap 'rm -rf "$out"' EXIT

assemble() {
    cargo run -q --manifest-path compiler/proto-asm/Cargo.toml -- "$1" -o "$out/image.hex"
    cmp "$out/image.hex" "$2"
}
assemble "$profiles/usb_ls_revb.pasm" "$profiles/usb_ls_revb.hex"
for name in eth_10baset usb_ls; do
    patch -s -o "$out/$name.pasm" "compiler/proto-asm/examples/$name.pasm" "$profiles/$name.patch"
    assemble "$out/$name.pasm" "$profiles/$name.hex"
done

patch -s -o "$out/eth_10baset_v3.pasm" compiler/proto-asm/examples/eth_10baset.pasm "$profiles/eth_10baset_v3.patch"
assemble "$out/eth_10baset_v3.pasm" "$profiles/eth_10baset_v3.hex"

cd sim
if [[ $(uname -s) == Darwin ]]; then
    export PATH="/usr/bin:$PATH" # Apple's ar creates Mach-O archives.
fi
for bench in tb_usb_ls tb_eth_10baset tb_eth_10baset_16ms; do
    verilator --binary --timing -Wno-fatal --top-module "$bench" --Mdir "$out/$bench" \
        -I../rtl/include ../rtl/include/proto_pkg.sv ../rtl/sbb*/*.sv ../rtl/proto_core.sv "regress/$bench.sv"
    case "$bench" in
      tb_usb_ls) variants=(+TT_PROTO_WING +TT_PROTO_WING_A +TT_PROTO_WING_V3) ;;
      tb_eth_10baset) variants=(+TT_PROTO_WING +TT_PROTO_WING_V3) ;;
      tb_eth_10baset_16ms) variants=(+TT_PROTO_WING_V3) ;;
    esac
    for variant in "${variants[@]}"; do
        echo "Running $bench $variant"
        "$out/$bench/V$bench" "$variant" | tee "$out/run.log"
        grep -Eq "^[[:space:]]*REGRESS PASS: $bench[[:space:]]*$" "$out/run.log"
        if grep -q 'FAIL' "$out/run.log"; then exit 1; fi
    done
done
