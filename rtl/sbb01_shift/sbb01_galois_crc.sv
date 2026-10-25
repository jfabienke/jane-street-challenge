// ============================================================================
// File: rtl/sbb01_shift/sbb01_galois_crc.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-01 32-bit Programmable Galois LFSR CRC Engine with seed,
//              residue comparator, reflection, and final XOR support.
// ============================================================================

`include "proto_defs.svh"

import proto_pkg::*;

module sbb01_galois_crc (
    input  wire        clk,
    input  wire        rst_n,

    // Step & Reset Controls
    input  wire        crc_en,           // Step LFSR by 1 bit (from microcode or auto-strobe)
    input  wire        crc_reset,        // Reset LFSR to programmed seed
    input  wire        app_en,           // Auto-step (TX/RX strobe) folded into crc_app; excludes the microcode step
    input  wire        data_in,          // Incoming serial bit (TX or RX)

    // CSR Configuration (from SBB-07)
    input  wire [31:0] csr_crc_poly,     // Generator polynomial
    input  wire [31:0] csr_crc_seed,     // Initial LFSR seed
    input  wire [31:0] csr_crc_expect,   // Expected residue constant
    input  wire [7:0]  csr_crc_config,   // [4:0]=width-1 (0=1 bit .. 31=32 bits), [5]=refin, [6]=refout, [7]=xorout

    // Status Outputs
    output reg  [31:0] crc_reg,          // Current LFSR accumulator value
    output wire [31:0] crc_out,          // Effective CRC value after reflection & XOR
    output wire        crc_valid,        // Combinational match against csr_crc_expect
    output wire [31:0] crc_out_rev,      // crc_out with the output reflection inverted (MSB-first append)
    output wire        crc_app0,         // crc_out[0] after a step taken this cycle (first appended bit)
    output wire        crc_app_rev0      // crc_out_rev[0] after a step taken this cycle
);

  // Exact CRC width minus 1: 0 encodes 1 bit, 31 encodes 32 bits (SBB-07 §4)
  wire [4:0] crc_wm1 = csr_crc_config[4:0];

  // Configuration flags
  // Note on ref_in (csr_crc_config[5]): In bit-serial streaming engines, serial data
  // is presented bit-by-bit in transmission order. ref_in is preserved for software compatibility.
  wire ref_out = csr_crc_config[6];
  wire xor_out = csr_crc_config[7];

  // --------------------------------------------------------------------------
  // Galois LFSR Next-State Logic
  // --------------------------------------------------------------------------
  // Feedback bit: top bit of active width XOR input bit
  wire fb_bit = crc_reg[crc_wm1] ^ data_in;

  // Per-bit thermometer mask without adder/subtractor carry chain
  wire [31:0] width_mask;
  genvar gi;
  generate
    for (gi = 0; gi < 32; gi = gi + 1) begin : g_wmask
      assign width_mask[gi] = (crc_wm1 >= 5'(gi));
    end
  endgenerate

  wire [31:0] shifted_crc = (crc_reg << 1) & width_mask;
`ifdef FPGA_SYNTH
  (* keep *) wire [31:0] next_crc = fb_bit ? (shifted_crc ^ (csr_crc_poly & width_mask)) : shifted_crc;
`else
  wire [31:0] next_crc    = fb_bit ? (shifted_crc ^ (csr_crc_poly & width_mask)) : shifted_crc;
`endif

  // --------------------------------------------------------------------------
  // Output Reflection & Final Inversion
  // --------------------------------------------------------------------------
  // Reflection inside the configured width is kept in a second register that
  // mirrors crc_reg bit-reversed: reflect(next) = (reflect(crc) >> 1) ^ (fb ? reflect(poly) : 0).
  // The bit-reversal barrels therefore only see static CSR values (poly, seed),
  // and crc_out (which also feeds the TX shifter load path) has no reflection
  // logic in front of it. The mirror is loaded by CRC_RESET along with the seed,
  // so the width/poly/seed CSRs must not change between CRC_RESET and use.
  function automatic [31:0] reflect32(input [31:0] val, input [4:0] wm1);
    reg [31:0] full;
    int j;
    begin
      for (j = 0; j < 32; j = j + 1) full[j] = val[31 - j];
      reflect32 = full >> (~wm1);
    end
  endfunction

  wire [31:0] ref_poly = reflect32(csr_crc_poly & width_mask, crc_wm1);
`ifdef FPGA_SYNTH
  (* keep *) wire [31:0] seed_masked = csr_crc_seed & width_mask;
  (* keep *) wire [31:0] ref_seed    = reflect32(seed_masked, crc_wm1);
  reg  [31:0] crc_ref;
  (* keep *) wire [31:0] next_ref    = (crc_ref >> 1) ^ (fb_bit ? ref_poly : 32'h0);
`else
  wire [31:0] ref_seed = reflect32(csr_crc_seed & width_mask, crc_wm1);
  reg  [31:0] crc_ref;
`endif

  wire [31:0] post_reflect = ref_out ? crc_ref : crc_reg;

  // Output with the reflection inverted: the CRC sent MSB first by a
  // left-aligned MSB-first shift (TX CRC append, SBB-01 word chaining).
  wire [31:0] rev_reflect = ref_out ? crc_reg : crc_ref;
  assign crc_out_rev = (xor_out ? (rev_reflect ^ width_mask) : rev_reflect) & width_mask;
  assign crc_out = (xor_out ? (post_reflect ^ width_mask) : post_reflect) & width_mask;

  // TX CRC append: the first CRC bit goes out on the strobe that also steps the
  // last data bit into the LFSR, so it is bit 0 of the output of the next
  // state. Only the strobe-driven auto-steps (app_en) are folded in; a
  // microcode step (bit 45) in that cycle is not. The bit feeds the next TX bit
  // and the SBB-02 stuffer look-ahead, so it avoids the width-indexed logic:
  // the mirror gives the top bit (crc_ref[0] == crc_reg[width-1]) and the
  // polynomial's top bit (poly[width-1], bit 0 of the reflected polynomial) is
  // registered from the CSRs.
  // Equal to crc_out[0] / crc_out_rev[0] after the step once the CRC CSRs have
  // been stable for a cycle and the CRC was reset with the current width.
  reg  ref_poly0_q;
  wire fb_fast   = crc_ref[0] ^ data_in;
  wire fin_reg0  = app_en ? (fb_fast & csr_crc_poly[0]) : crc_reg[0];
  wire fin_ref0  = app_en ? (crc_ref[1] ^ (fb_fast & ref_poly0_q)) : crc_ref[0];
  assign crc_app0     = (ref_out ? fin_ref0 : fin_reg0) ^ xor_out;
  assign crc_app_rev0 = (ref_out ? fin_reg0 : fin_ref0) ^ xor_out;

  // Continuous residue comparison
  // Register width_mask_q on posedge clk so the 5-bit csr_crc_config[4:0]
  // thermometer decode does not sit in series with the 32-bit comparator and
  // SBB-03 condition evaluation cone.
  reg [31:0] width_mask_q;
  (* keep *) wire crc_eq_lo = (((crc_reg[15:0]  ^ csr_crc_expect[15:0])  & width_mask_q[15:0])  == 16'h0);
  (* keep *) wire crc_eq_hi = (((crc_reg[31:16] ^ csr_crc_expect[31:16]) & width_mask_q[31:16]) == 16'h0);
  assign crc_valid = crc_eq_lo && crc_eq_hi;

  // --------------------------------------------------------------------------
  // Sequential Register Update
  // --------------------------------------------------------------------------
  always @(posedge clk) begin
    ref_poly0_q  <= rst_n ? csr_crc_poly[crc_wm1] : 1'b0;
    width_mask_q <= rst_n ? width_mask : 32'hFFFF_FFFF;
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      crc_reg <= 32'h0;
      crc_ref <= 32'h0;
    end else begin
      if (crc_reset) begin
`ifdef FPGA_SYNTH
        crc_reg <= seed_masked;
`else
        crc_reg <= csr_crc_seed & width_mask;
`endif
        crc_ref <= ref_seed;
      end else if (crc_en) begin
        crc_reg <= next_crc;
`ifdef FPGA_SYNTH
        crc_ref <= next_ref;
`else
        crc_ref <= (crc_ref >> 1) ^ (fb_bit ? ref_poly : 32'h0);
`endif
      end
    end
  end

endmodule
