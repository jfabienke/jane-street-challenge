#!/usr/bin/env bash
# Build the pin-level co-simulation adapter without installing anything.
set -euo pipefail
cd "$(dirname "$0")/../.."
out="$PWD/sim/obj_dir/sessions"
mkdir -p "$out"
link=-shared
if [[ $(uname -s) == Darwin ]]; then
    export PATH="/usr/bin:$PATH"
    link=-dynamiclib
fi
verilator --cc --exe --build -j 4 -Wno-fatal --top-module proto_core \
    -CFLAGS "-fPIC" -LDFLAGS "$link" -o core.so --Mdir "$out" \
    -Irtl/include rtl/include/proto_pkg.sv rtl/sbb*/*.sv rtl/proto_core.sv \
    "$PWD/sim/sessions/core.cpp"
