// ============================================================================
// File: rtl/sbb01_shift/sbb01_galois_crc.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-01 32-bit Programmable Galois LFSR CRC Engine with seed,
//              residue comparator, reflection, and final XOR support.
// ============================================================================

`include "proto_defs.svh"

module sbb01_galois_crc (
    input  wire        clk,
    input  wire        rst_n,

    // Microcode Control
    input  wire        crc_en,           // Step LFSR by 1 bit
    input  wire        crc_reset,        // Reset LFSR to programmed seed
    input  wire        data_in,          // Incoming serial bit (TX or RX)

    // CSR Configuration
    input  wire [31:0] csr_crc_poly,     // Generator polynomial
    input  wire [31:0] csr_crc_seed,     // Initial LFSR seed
    input  wire [31:0] csr_crc_expect,   // Expected residue constant
    input  wire [7:0]  csr_crc_config,   // [4:0]=width(1-32), [5]=refin, [6]=refout, [7]=xorout

    // Status Outputs
    output reg  [31:0] crc_reg,          // Current LFSR accumulator value
    output wire [31:0] crc_out,          // Effective CRC value after reflection & XOR
    output wire        crc_valid         // 1-cycle combinational match against csr_crc_expect
);

  wire [4:0] crc_width_raw = csr_crc_config[4:0];
  // Width: 0 encodes 32 bits, 1..31 encode 1..31 bits
  wire [5:0] crc_width = (crc_width_raw == 5'd0) ? 6'd32 : {1'b0, crc_width_raw};

  wire ref_in  = csr_crc_config[5];
  wire ref_out = csr_crc_config[6];
  wire xor_out = csr_crc_config[7];

  // Effective input data bit
  wire eff_data_in = data_in; // Refin applies when processing byte boundaries

  // --------------------------------------------------------------------------
  // Galois LFSR Next-State Logic
  // --------------------------------------------------------------------------
  // Feedback bit: top bit of active width XOR input bit
  wire fb_bit = crc_reg[crc_width - 1] ^ eff_data_in;

  wire [31:0] width_mask = (crc_width == 6'd32) ? 32'hFFFF_FFFF : ((32'h1 << crc_width) - 32'h1);

  wire [31:0] shifted_crc = (crc_reg << 1) & width_mask;
  wire [31:0] next_crc    = fb_bit ? (shifted_crc ^ csr_crc_poly) : shifted_crc;

  // --------------------------------------------------------------------------
  // Reflection & Output Inversion
  // --------------------------------------------------------------------------
  function automatic [31:0] reflect32(input [31:0] val, input [5:0] w);
    reg [31:0] r;
    int i;
    begin
      r = 32'h0;
      for (i = 0; i < 32; i = i + 1) begin
        if (i < int'(w)) begin
          r[int'(w) - 1 - i] = val[i];
        end else begin
          r[i] = 1'b0;
        end
      end
      reflect32 = r;
    end
  endfunction

  wire [31:0] post_reflect = ref_out ? reflect32(crc_reg, crc_width) : crc_reg;
  assign crc_out = (xor_out ? (post_reflect ^ width_mask) : post_reflect) & width_mask;

  // Continuous residue comparison
  assign crc_valid = (crc_reg == csr_crc_expect);

  // --------------------------------------------------------------------------
  // Sequential Register Update
  // --------------------------------------------------------------------------
  always @(posedge clk) begin
    if (!rst_n) begin
      crc_reg <= 32'h0;
    end else begin
      if (crc_reset) begin
        crc_reg <= csr_crc_seed;
      end else if (crc_en) begin
        crc_reg <= next_crc;
      end
    end
  end

endmodule
