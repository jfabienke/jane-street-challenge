#!/usr/bin/env bash
# All simulated peers use local assets. Cargo may need its dependency cache.
set -euo pipefail
cd "$(dirname "$0")/../.."
bash sim/sessions/build.sh
for test in storage usb ethernet can_fd usb_pd; do
    python3 "sim/sessions/$test.py"
done
PROTOSEQ_ETH_RTL=1 cargo test --manifest-path firmware/host-bus/Cargo.toml \
    --test e2e_tls13_10baset -- --nocapture
PROTOSEQ_ETH_RTL=pio cargo test --manifest-path firmware/host-bus/Cargo.toml \
    --test e2e_tls13_10baset local_loopback -- --nocapture
