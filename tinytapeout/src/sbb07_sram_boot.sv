// ============================================================================
// File: rtl/sbb07_host/sbb07_sram_boot.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-07 (DPU Bridge, Host Interface & CSR Subsystem)
// Description: On-chip SRAM bootloader controller (Halt Mode).
//              Manages target PC tracking, auto-increment, and synchronous
//              write enable generation to the 256x64 SRAM macro while
//              the core sequencer is halted (CSR_CORE_CTRL.run == 0).
// ============================================================================

`default_nettype none

module sbb07_sram_boot (
    input  wire        clk,
    input  wire        rst_n,

    // Core execution state
    input  wire        core_run,

    // Framer boot interface
    input  wire        boot_set_addr,      // Strobe to latch initial PC
    input  wire [7:0]  boot_target_pc,     // Address from command header
    input  wire        boot_word_valid,    // 1-cycle strobe when 64-bit word assembled
    input  wire        boot_read_next,     // 1-cycle strobe when 16-beat read completes
    input  wire        sram_boot_active,   // 1 during active CMD_SRAM transaction
    input  wire [63:0] boot_wdata_in,      // 64-bit assembled microcode word

    // SRAM macro interface
    output wire        sram_boot_en,
    output wire        sram_boot_we,
    output wire [7:0]  sram_boot_addr,
    output wire [63:0] sram_boot_wdata,
    input  wire [63:0] sram_boot_rdata,

    // Readback buffer for read verify
    output wire [63:0] sram_read_word
);

  reg [7:0] current_pc;

  // Synchronous reset
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      current_pc <= 8'h00;
    end else begin
      if (boot_set_addr) begin
        current_pc <= boot_target_pc;
      end else if (!core_run && (boot_word_valid || boot_read_next)) begin
        current_pc <= current_pc + 8'd1; // Auto-increment after write or read
      end
    end
  end

  assign sram_read_word = sram_boot_rdata;

  // Bootloader only claims SRAM port while core is halted AND CMD_SRAM is active
  assign sram_boot_en    = ~core_run & sram_boot_active;
  assign sram_boot_we    = ~core_run & boot_word_valid;
  assign sram_boot_addr  = current_pc;
  assign sram_boot_wdata = boot_wdata_in;

endmodule
