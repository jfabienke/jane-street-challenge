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

    // BL616 Inter-Chip Link (Tang Nano 20K internal nets) or RP2040 Parallel Host Bus
`ifdef PICO_HOST_BUS
    input  wire [7:0]  pico_ui_in,
    output wire [5:0]  pico_uo_out,
`elsif SYNTHESIS
    input  wire        spi_sclk,   // Pin 13
    input  wire        spi_cs_n,   // Pin 86
    input  wire        spi_mosi,   // Pin 76
    output wire        spi_miso,   // Pin 75
    output wire        uart_txd,   // Pin 69: Routed to BL616 UART RX for IRQ
`else
    input  wire        spi_sclk,   // Pin 13
    input  wire        spi_cs_n,   // Pin 86
    input  wire        spi_mosi,   // Pin 76
    output wire        spi_miso,   // Pin 75
    output wire        uart_txd,   // Pin 69: Routed to BL616 UART RX for IRQ
    input  wire [7:0]  pico_ui_in,
    output wire [5:0]  pico_uo_out,
`endif

    // External 2.54mm Header Pins (Protocol Channels Under Test)
    inout  wire [7:0]  ext_uio     // Mapped to free header pins
);

  // --------------------------------------------------------------------------
  // 0. System Clock Generation via Gowin rPLL (CLKIN = 27.0 MHz crystal, Pin 4)
  //    Default (50mhz):  IDIV=7  (6), FBDIV=13 (12), ODIV=16 -> 50.143 MHz (+0.29%)
  //    CLK_PROFILE_48MHZ: IDIV=9 (8), FBDIV=16 (15), ODIV=16 -> 48.000 MHz (0.000 ppm, USB FS/LS)
  //    CLK_PROFILE_24MHZ: IDIV=9 (8), FBDIV=8   (7), ODIV=32 -> 24.000 MHz (0.000 ppm, USB LS Wing)
  //    All profiles satisfy Gowin DS226 C8/I7: f_PFD in [3, 500] MHz, f_VCO in [500, 1250] MHz.
  // --------------------------------------------------------------------------
  wire sys_clk;
  wire pll_lock;

`ifdef CLK_PROFILE_60MHZ
  localparam int PLL_IDIV_SEL  = 8;   // /9  -> PFD = 3.000 MHz
  localparam int PLL_FBDIV_SEL = 19;  // *20 -> CLKOUT = 60.000 MHz (exact 0.000 ppm, ASIC clock!)
  localparam int PLL_ODIV_SEL  = 16;  // *16 -> VCO = 960.00 MHz
`elsif CLK_PROFILE_48MHZ
  localparam int PLL_IDIV_SEL  = 8;   // /9  -> PFD = 3.000 MHz
  localparam int PLL_FBDIV_SEL = 15;  // *16 -> CLKOUT = 48.000 MHz (exact)
  localparam int PLL_ODIV_SEL  = 16;  // *16 -> VCO = 768.00 MHz
`elsif CLK_PROFILE_24MHZ
  localparam int PLL_IDIV_SEL  = 8;   // /9  -> PFD = 3.000 MHz
  localparam int PLL_FBDIV_SEL = 7;   // *8  -> CLKOUT = 24.000 MHz (exact)
  localparam int PLL_ODIV_SEL  = 32;  // *32 -> VCO = 768.00 MHz
`else
  localparam int PLL_IDIV_SEL  = 6;   // /7  -> PFD = 3.857 MHz
  localparam int PLL_FBDIV_SEL = 12;  // *13 -> CLKOUT = 50.143 MHz
  localparam int PLL_ODIV_SEL  = 16;  // *16 -> VCO = 802.29 MHz
`endif

`ifdef SYNTHESIS
  rPLL #(
      .FCLKIN         ("27.0"),
      .IDIV_SEL       (PLL_IDIV_SEL),
      .FBDIV_SEL      (PLL_FBDIV_SEL),
      .ODIV_SEL       (PLL_ODIV_SEL),
      .DYN_SDIV_SEL   (2),
      .PSDA_SEL       ("0000"),
      .CLKOUT_BYPASS  ("false"),
      .CLKOUTP_BYPASS ("false"),
      .CLKOUTD_BYPASS ("false"),
      .DEVICE         ("GW2AR-18C")
  ) u_rpll (
      .CLKIN          (clk),
      .CLKFB          (1'b0),
      .RESET          (1'b0),
      .RESET_P        (1'b0),
      .FBDSEL         (6'b0),
      .IDSEL          (6'b0),
      .ODSEL          (6'b0),
      .DUTYDA         (4'b0),
      .PSDA           (4'b0),
      .FDLY           (4'b0),
      .CLKOUT         (sys_clk),
      .CLKOUTP        (),
      .CLKOUTD        (),
      .CLKOUTD3       (),
      .LOCK           (pll_lock)
  );
`else
  assign sys_clk  = clk;
  assign pll_lock = 1'b1;
`endif

  // --------------------------------------------------------------------------
  // Internal Power-On Reset (POR) + Active-High Button Reset
  // On the Tang Nano 20K (PCB rev 3923), button S2 (pin 88) has an external 1k
  // pull-down to GND (doc/sch.txt). When unpressed, pin 88 is 0; when pressed,
  // it pulls up to +3.3V (1).
  // --------------------------------------------------------------------------
  reg [7:0] por_shift = 8'h00;
  reg [1:0] s2_sync   = 2'b00;
  always_ff @(posedge sys_clk) begin
    if (!pll_lock) por_shift <= 8'h00;
    else           por_shift <= {por_shift[6:0], 1'b1};
    s2_sync <= {s2_sync[0], rst_n_btn};
  end

  // System active-low reset: released 8 clocks after PLL lock, asserted if S2 is pressed
  wire rst_n = por_shift[7] & ~s2_sync[1];

  // --------------------------------------------------------------------------
  // 1. Host Bus Signals (Between SPI Shim / RP2040 Parallel Bus and SBB-07)
  // --------------------------------------------------------------------------
  wire [7:0] ui_in;
  wire [7:0] uo_out;

`ifdef PICO_HOST_BUS
  assign ui_in       = pico_ui_in;
  assign pico_uo_out = uo_out[5:0];
`elsif SYNTHESIS
  fpga_spi_shim u_spi_shim (
      .clk         (sys_clk),
      .rst_n       (rst_n),
      .spi_sclk    (spi_sclk),
      .spi_cs_n    (spi_cs_n),
      .spi_mosi    (spi_mosi),
      .spi_miso    (spi_miso),
      .shim_ui_in  (ui_in),
      .shim_uo_out (uo_out),
      .irq_to_mcu  (uart_txd)
  );
`else
  wire [7:0] shim_ui_in;
  fpga_spi_shim u_spi_shim (
      .clk         (sys_clk),
      .rst_n       (rst_n),
      .spi_sclk    (spi_sclk),
      .spi_cs_n    (spi_cs_n),
      .spi_mosi    (spi_mosi),
      .spi_miso    (spi_miso),
      .shim_ui_in  (shim_ui_in),
      .shim_uo_out (uo_out),
      .irq_to_mcu  (uart_txd)
  );
  assign ui_in       = (pico_ui_in === 8'hzz || pico_ui_in === 8'hxx) ? shim_ui_in : pico_ui_in;
  assign pico_uo_out = uo_out[5:0];
`endif

  // --------------------------------------------------------------------------
  // 2 & 3. Unified ASIC/FPGA Protocol Emulator Core (or Hardened 4x4 GL Netlist)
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
`ifdef USB_HOST_DIFF_PHY
      // Carrier-board stand-in for the external 2-gate differential USB driver
      // (ProtoSeq Wing Rev B U12 / 74HC04 + 74HC125): while uio[7]=TX_FRAME_BUSY
      // is high, uio[5] (K-leg) is driven with ~uio[4] (J-leg). Core RTL untouched.
      if (gi == 5) begin : gen_k_leg
        wire diff_en = core_uio_oe[7] & core_uio_out[7];
        wire k_oe    = diff_en | core_uio_oe[5];
        wire k_out   = diff_en ? ~core_uio_out[4] : core_uio_out[5];
        assign ext_uio[5]     = k_oe ? k_out : 1'bz;
        assign core_uio_in[5] = ext_uio[5];
      end else begin : gen_plain
        assign ext_uio[gi]     = core_uio_oe[gi] ? core_uio_out[gi] : 1'bz;
        assign core_uio_in[gi] = ext_uio[gi];
      end
`elsif USB_DEV_DIFF_PHY
      // Carrier-board stand-in for differential USB LS device TX on uio[0]/uio[1]
      // (Pin 25 D- = J-leg, Pin 26 D+ = K-leg): while uio[7] OE (= TX_FRAME_BUSY
      // in usb_ls_device.pasm, CSR_CH3_OE_SRC=2) is high, drive uio[1] = ~uio[0].
      // Single-level ternary ensures Yosys synth_gowin maps IOBUF OEN = ~k_oe (not GND!).
      if (gi == 1) begin : gen_dev_k_leg
        wire diff_en = core_uio_oe[7];
        wire k_oe    = diff_en | core_uio_oe[1];
        wire k_out   = diff_en ? ~core_uio_out[0] : core_uio_out[1];
        assign ext_uio[1]     = k_oe ? k_out : 1'bz;
        assign core_uio_in[1] = ext_uio[1];
      end else begin : gen_plain
        assign ext_uio[gi]     = core_uio_oe[gi] ? core_uio_out[gi] : 1'bz;
        assign core_uio_in[gi] = ext_uio[gi];
      end
`elsif USB_FS_DEV_DIFF_PHY
      // Carrier-board stand-in for differential USB FS device TX on uio[1]/uio[0]
      // (Pin 26 D+ = J-leg, Pin 25 D- = K-leg): while uio[7] OE (= TX_FRAME_BUSY,
      // CSR_CH3_OE_SRC=2) is high, drive uio[0] = ~uio[1]. Core RTL untouched.
      // Single-level ternary ensures Yosys synth_gowin maps IOBUF OEN = ~k_oe (not GND!).
      if (gi == 0) begin : gen_fs_dev_k_leg
        wire diff_en = core_uio_oe[7];
        wire k_oe    = diff_en | core_uio_oe[0];
        wire k_out   = diff_en ? ~core_uio_out[1] : core_uio_out[0];
        assign ext_uio[0]     = k_oe ? k_out : 1'bz;
        assign core_uio_in[0] = ext_uio[0];
      end else begin : gen_plain
        assign ext_uio[gi]     = core_uio_oe[gi] ? core_uio_out[gi] : 1'bz;
        assign core_uio_in[gi] = ext_uio[gi];
      end
`else
      assign ext_uio[gi]     = core_uio_oe[gi] ? core_uio_out[gi] : 1'bz;
      assign core_uio_in[gi] = ext_uio[gi];
`endif
    end
  endgenerate

`ifdef USE_GL_NETLIST
  // Hardened Tiny Tapeout post-P&R gate-level netlist (uses fpga_ihp_sram_shim
  // to map u_sram RM_IHPSG13_1P_256x64_c2_bm_bist onto Gowin BSRAM).
  tt_um_jfabienke_proto_emu u_tt_gl (
      .ui_in   (ui_in),
      .uo_out  (uo_out),
      .uio_in  (core_uio_in),
      .uio_out (core_uio_out),
      .uio_oe  (core_uio_oe),
      .ena     (1'b1),
      .clk     (sys_clk),
      .rst_n   (rst_n)
  );
  assign core_run      = 1'b1;
  assign trapped       = 1'b0;
  assign halted        = 1'b0;
  assign exec_pc       = 8'h00;
  assign tx_serial_out = core_uio_out[0];
  assign tx_frame_busy = 1'b0;
  assign tx_frame_done = 1'b0;
`else
  wire        mem_en;
  wire        mem_we;
  wire [7:0]  mem_addr;
  wire [63:0] mem_wdata;
  wire [63:0] mem_rdata;

  fpga_sram_macro u_bsram (
      .clk   (sys_clk),
      .en    (mem_en),
      .we    (mem_we),
      .addr  (mem_addr),
      .wdata (mem_wdata),
      .rdata (mem_rdata)
  );

  proto_core u_core (
      .clk           (sys_clk),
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
`endif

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
      .clk            (sys_clk),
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
  always_ff @(posedge sys_clk or negedge rst_n) begin
    if (!rst_n) hb_cnt <= 25'd0;
    else        hb_cnt <= hb_cnt + 25'd1;
  end

  // Synchronized S1 button to detect if user is holding S1 for BIST inspection
  reg [1:0] s1_btn_sync = 2'b00;
  always_ff @(posedge sys_clk) begin
    s1_btn_sync <= {s1_btn_sync[0], retest_btn};
  end
  wire show_bist_details = s1_btn_sync[1] | bist_running;

  assign led[0] = show_bist_details ? ~pass_can15   : ~core_run;        // LED0: CAN-15 / Core Running
  assign led[1] = show_bist_details ? ~pass_usb     : ~trapped;         // LED1: USB CRC-5 / Core Trapped
  assign led[2] = show_bist_details ? ~pass_eth32   : ~uo_out[6];       // LED2: Eth ARP CRC-32 / HOST_DREQ
  assign led[3] = show_bist_details ? ~pass_uart    : ~uo_out[7];       // LED3: UART 1-bit Parity / IRQ_LINE
`ifdef PICO_HOST_BUS
  assign led[4] = uo_out[6];                                            // Pin 19: Direct active-high HOST_DREQ to Pico GP22
  assign led[5] = uo_out[7];                                            // Pin 20: Direct active-high IRQ_LINE to Pico GP26
`elsif SYNTHESIS
  assign led[4] = show_bist_details ? ~bist_running : ~hb_cnt[24];      // LED4: BIST Active / 1 Hz Heartbeat
  assign led[5] = ~bist_all_pass;                                       // LED5: Solid ON when All Oracles Pass
`else
  assign led[4] = (pico_ui_in === 8'hzz || pico_ui_in === 8'hxx) ? (show_bist_details ? ~bist_running : ~hb_cnt[24]) : uo_out[6];
  assign led[5] = (pico_ui_in === 8'hzz || pico_ui_in === 8'hxx) ? ~bist_all_pass : uo_out[7];
`endif

endmodule
