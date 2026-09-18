// ============================================================================
// File: rtl/include/proto_defs.svh
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: Global preprocessor defines, default net types, and assertions.
// ============================================================================

`ifndef PROTO_DEFS_SVH
`define PROTO_DEFS_SVH

`default_nettype none

`define ASSERT_PROP(name, prop) \
  name: assert property (@(posedge clk) disable iff (!rst_n) (prop)) \
  else $error("Assertion %s failed", `"name`");

`endif // PROTO_DEFS_SVH
