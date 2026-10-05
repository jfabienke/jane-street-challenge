// ============================================================================
// File: sim/regress/tb_sbb01_crc_widths.sv
// Regression: SBB-01 programmable CRC engine, every width 1..32.
// Vectors come from tests/oracles/gen_crc_width_vectors.py, an independent
// Python model validated against CRC-catalogue check values ("123456789" for
// CRC-5/USB, 7/MMC, 8/SMBUS, 12/UMTS, 15/CAN, 16/ARC, 16/USB, 24/OPENPGP,
// 24/FLEXRAY-A, 32/ISO-HDLC, 32/MPEG-2, 32/BZIP2) plus random polynomial, seed,
// length, output reflection and final-XOR cases at each width.
// Also checks the TX-append outputs: on every step the next-state first bits
// (crc_app0 / crc_app_rev0) equal crc_out[0] / crc_out_rev[0] after the step,
// and crc_out_rev is crc_out reflected within the width.
// Prints "REGRESS PASS: tb_sbb01_crc_widths" or "REGRESS FAIL".
// ============================================================================
`timescale 1ns/1ps
module tb_sbb01_crc_widths;
  reg clk = 0; always #5 clk = ~clk;
  reg rst_n = 0, crc_en = 0, crc_reset = 0, data_in = 0;
  reg [31:0] poly = 0, seed = 0;
  reg [7:0]  cfg = 0;
  wire [31:0] crc_reg, crc_out, crc_out_rev; wire crc_valid, crc_app0, crc_app_rev0;

  sbb01_galois_crc dut (.clk(clk), .rst_n(rst_n), .crc_en(crc_en), .crc_reset(crc_reset), .app_en(crc_en),
    .data_in(data_in), .csr_crc_poly(poly), .csr_crc_seed(seed), .csr_crc_expect(32'h0),
    .csr_crc_config(cfg), .crc_reg(crc_reg), .crc_out(crc_out), .crc_valid(crc_valid),
    .crc_out_rev(crc_out_rev), .crc_app0(crc_app0), .crc_app_rev0(crc_app_rev0));

  localparam NCASE = 268;
  reg [31:0] mem [0:NCASE*8-1];
  integer c, i, errors = 0;
  reg [95:0] d;
  reg [31:0] exp;
  reg        app0_q, apprev0_q;
  reg        app_chk = 0;
  integer    app_err = 0, k;
  reg [31:0] refl;
  always @(posedge clk) begin
    if (rst_n && crc_en && !crc_reset) begin
      app0_q <= crc_app0; apprev0_q <= crc_app_rev0; app_chk <= 1'b1;
    end else app_chk <= 1'b0;
    if (app_chk && (crc_out[0] !== app0_q || crc_out_rev[0] !== apprev0_q)) app_err = app_err + 1;
  end
  initial begin
    $readmemh("regress/crc_width_vectors.mem", mem);
    repeat (3) @(posedge clk); rst_n = 1; @(posedge clk);
    for (c = 0; c < NCASE; c = c + 1) begin
      poly = mem[c*8]; seed = mem[c*8+1]; cfg = mem[c*8+2][7:0];
      d = {mem[c*8+6], mem[c*8+5], mem[c*8+4]}; exp = mem[c*8+7];
      @(negedge clk); crc_reset = 1; @(negedge clk); crc_reset = 0;
      for (i = 0; i < mem[c*8+3]; i = i + 1) begin
        data_in = d[i]; crc_en = 1; @(negedge clk);
      end
      crc_en = 0; @(negedge clk);
      refl = 0;
      for (k = 0; k <= cfg[4:0]; k = k + 1) refl[k] = crc_out[cfg[4:0] - k];
      if (crc_out_rev !== refl) app_err = app_err + 1;
      if (crc_out !== exp) begin
        errors = errors + 1;
        if (errors < 12) $display("FAIL case %0d width %0d cfg %02x: got %08x expected %08x",
                                  c, cfg[4:0] + 1, cfg, crc_out, exp);
      end
    end
    if (app_err != 0) begin
      $display("FAIL: %0d CRC-append output mismatches", app_err); errors = errors + app_err;
    end
    if (errors == 0) $display("REGRESS PASS: tb_sbb01_crc_widths (%0d cases)", NCASE);
    else $display("REGRESS FAIL: tb_sbb01_crc_widths (%0d errors)", errors);
    $finish;
  end
endmodule
