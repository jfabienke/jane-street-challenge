// ============================================================================
// File: fpga/rtl/fpga_top.sv
// Project: Jane Street Protocol Emulator (Tang Nano 20K Bring-Up Target)
// Description: Top-level FPGA wrapper for Tang Nano 20K (Gowin GW2AR-LV18).
//              Integrates core ASIC RTL with Gowin BSRAM macro, internal
//              BL616 SPI shim, and 24 TT pad lines routed to headers.
// ============================================================================

`default_nettype none

import proto_pkg::*;

module fpga_top (
    // Tang Nano 20K Dedicated Hardware Pins
    input  wire        clk,        // Pin 4: 27 MHz crystal oscillator
    input  wire        rst_n_btn,  // Pin 88: Active-low user button S2 (high when pressed)
    input  wire        retest_btn, // Pin 87: Active-high user button S1 (re-triggers BIST)

    // Onboard LEDs (active low on Tang Nano 20K)
    output wire [5:0]  led,        // Pins 20..15

    // BL616 Inter-Chip Link (Tang Nano 20K internal nets)
    input  wire        spi_sclk,   // Pin 13
    input  wire        spi_cs_n,   // Pin 86
    input  wire        spi_mosi,   // Pin 76
    output wire        spi_miso,   // Pin 75
    output wire        uart_txd,   // Pin 69: Routed to BL616 UART RX for IRQ

    // External 2.54mm Header Pins (Protocol Channels Under Test)
    inout  wire [7:0]  ext_uio     // Mapped to free header pins
);

  // --------------------------------------------------------------------------
  // Internal Power-On Reset (POR) + Active-High Button Reset
  // On the Tang Nano 20K (PCB rev 3923), button S2 (pin 88) has an external 1k
  // pull-down to GND (doc/sch.txt). When unpressed, pin 88 is 0; when pressed,
  // it pulls up to +3.3V (1).
  // --------------------------------------------------------------------------
  reg [7:0] por_shift = 8'h00;
  reg [1:0] s2_sync   = 2'b00;
  always_ff @(posedge clk) begin
    por_shift <= {por_shift[6:0], 1'b1};
    s2_sync   <= {s2_sync[0], rst_n_btn};
  end

  // System active-low reset: released 8 clocks after power-on, asserted if S2 is pressed
  wire rst_n = por_shift[7] & ~s2_sync[1];

  // --------------------------------------------------------------------------
  // 1. Host Bus Signals (Between SPI Shim and SBB-07)
  // --------------------------------------------------------------------------
  wire [7:0] ui_in;
  wire [7:0] uo_out;

  fpga_spi_shim u_spi_shim (
      .clk         (clk),
      .rst_n       (rst_n),
      .spi_sclk    (spi_sclk),
      .spi_cs_n    (spi_cs_n),
      .spi_mosi    (spi_mosi),
      .spi_miso    (spi_miso),
      .shim_ui_in  (ui_in),
      .shim_uo_out (uo_out),
      .irq_to_mcu  (uart_txd)
  );

  // --------------------------------------------------------------------------
  // 2. Inferred 256x64 Gowin BSRAM Microcode Memory
  // --------------------------------------------------------------------------
  wire        mem_en;
  wire        mem_we;
  wire [7:0]  mem_addr;
  wire [63:0] mem_wdata;
  wire [63:0] mem_rdata;

  fpga_sram_macro u_bsram (
      .clk   (clk),
      .en    (mem_en),
      .we    (mem_we),
      .addr  (mem_addr),
      .wdata (mem_wdata),
      .rdata (mem_rdata)
  );

  // --------------------------------------------------------------------------
  // 3. Unified ASIC/FPGA Protocol Emulator Core
  // --------------------------------------------------------------------------
  wire        core_run;
  wire        trapped;
  wire        halted;
  wire [7:0]  exec_pc;
  wire        tx_serial_out;
  wire        tx_frame_busy;
  wire        tx_frame_done;

  wire [7:0]  core_uio_in;
  wire [7:0]  core_uio_out;
  wire [7:0]  core_uio_oe;

  genvar gi;
  generate
    for (gi = 0; gi < 8; gi = gi + 1) begin : gen_uio_pads
      assign ext_uio[gi]     = core_uio_oe[gi] ? core_uio_out[gi] : 1'bz;
      assign core_uio_in[gi] = ext_uio[gi];
    end
  endgenerate

  proto_core u_core (
      .clk           (clk),
      .rst_n         (rst_n),
      .ui_in         (ui_in),
      .uo_out        (uo_out),
      .uio_in        (core_uio_in),
      .uio_out       (core_uio_out),
      .uio_oe        (core_uio_oe),
      .mem_en        (mem_en),
      .mem_we        (mem_we),
      .mem_addr      (mem_addr),
      .mem_wdata     (mem_wdata),
      .mem_rdata     (mem_rdata),
      .core_run      (core_run),
      .trapped       (trapped),
      .halted        (halted),
      .exec_pc       (exec_pc),
      .tx_serial_out (tx_serial_out),
      .tx_frame_busy (tx_frame_busy),
      .tx_frame_done (tx_frame_done)
  );

  // --------------------------------------------------------------------------
  // 4. In-Fabric Built-In Self-Test (BIST) Engine (Autonomous Oracle Verification)
  // --------------------------------------------------------------------------
  wire pass_can15;
  wire pass_usb;
  wire pass_eth32;
  wire pass_uart;
  wire pass_frac_baud;
  wire bist_all_pass;
  wire bist_running;

  fpga_oracle_bist u_oracle_bist (
      .clk            (clk),
      .rst_n          (rst_n),
      .retest_btn     (retest_btn),
      .pass_can15     (pass_can15),
      .pass_usb       (pass_usb),
      .pass_eth32     (pass_eth32),
      .pass_uart      (pass_uart),
      .pass_frac_baud (pass_frac_baud),
      .bist_all_pass  (bist_all_pass),
      .bist_running   (bist_running)
  );

  // --------------------------------------------------------------------------
  // 5. Dual-Mode Diagnostic LEDs (Active-Low on Tang Nano 20K)
  // - Retest pressed or BIST running: Granular per-oracle verification breakdown
  // - Normal operation: Integrated design status (core_run, trapped, DREQ, IRQ,
  //   1 Hz Heartbeat, and BIST All-Pass confirmation)
  // --------------------------------------------------------------------------
  reg [24:0] hb_cnt;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) hb_cnt <= 25'd0;
    else        hb_cnt <= hb_cnt + 25'd1;
  end

  // Synchronized S1 button to detect if user is holding S1 for BIST inspection
  reg [1:0] s1_btn_sync = 2'b00;
  always_ff @(posedge clk) begin
    s1_btn_sync <= {s1_btn_sync[0], retest_btn};
  end
  wire show_bist_details = s1_btn_sync[1] | bist_running;

  assign led[0] = show_bist_details ? ~pass_can15   : ~core_run;        // LED0: CAN-15 / Core Running
  assign led[1] = show_bist_details ? ~pass_usb     : ~trapped;         // LED1: USB CRC-5 / Core Trapped
  assign led[2] = show_bist_details ? ~pass_eth32   : ~uo_out[6];       // LED2: Eth ARP CRC-32 / HOST_DREQ
  assign led[3] = show_bist_details ? ~pass_uart    : ~uo_out[7];       // LED3: UART 1-bit Parity / IRQ_LINE
  assign led[4] = show_bist_details ? ~bist_running : ~hb_cnt[24];      // LED4: BIST Active / 1 Hz Heartbeat
  assign led[5] = ~bist_all_pass;                                       // LED5: Solid ON when All Oracles Pass

endmodule
