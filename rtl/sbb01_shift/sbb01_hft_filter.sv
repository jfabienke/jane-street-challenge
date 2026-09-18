// ============================================================================
// File: rtl/sbb01_shift/sbb01_hft_filter.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-01 16-bit Line-Rate HFT Symbol Hash Comparator.
// ============================================================================

`include "proto_defs.svh"

module sbb01_hft_filter (
    input  wire [31:0] rx_word,          // Deserialized data word
    input  wire [7:0]  csr_hft_hash_lo,  // Hash low byte
    input  wire [7:0]  csr_hft_hash_hi,  // Hash high byte
    input  wire        csr_hft_cfg_upper,// 0 = inspect [15:0], 1 = inspect [31:16]
    output wire        hft_symbol_match  // 1 = word matches programmed symbol hash
);

  wire [15:0] target_hash = {csr_hft_hash_hi, csr_hft_hash_lo};
  wire [15:0] candidate_slice = csr_hft_cfg_upper ? rx_word[31:16] : rx_word[15:0];

  assign hft_symbol_match = (candidate_slice == target_hash);

endmodule
