#!/usr/bin/env bash
# Wrapper script to execute KLayout inside LibreLane Docker container on macOS.
# Can be placed on PATH or symlinked to .venv/bin/klayout for the Tiny Tapeout precheck.
set -euo pipefail

PDK_ROOT="${PDK_ROOT:-$HOME/.pdk}"

exec docker run --rm \
  -v "${GITHUB_WORKSPACE:-$HOME}:${GITHUB_WORKSPACE:-$HOME}" \
  -v "$PDK_ROOT:$PDK_ROOT" \
  -e PDK_ROOT="$PDK_ROOT" \
  -w "$PWD" \
  "ghcr.io/librelane/librelane:${LIBRELANE_VERSION:-3.1.0.dev3}" \
  klayout "$@"
