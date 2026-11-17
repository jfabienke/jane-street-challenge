// ============================================================================
// File: src/tt_um_proto_emu.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout, IHP SG13CMOS5L)
// Description: Tiny Tapeout top level. Wraps the shared proto_core (the same
//              core the Tang Nano 20K target instantiates) and binds its
//              microcode port to the IHP 256x64 single-port SRAM hard macro.
//
//              Everything protocol-related lives in proto_core. This file only
//              owns what is specific to the TT tile:
//                - a 2-FF reset synchronizer for the (asynchronous) TT rst_n
//                - the SRAM macro instance and its tie-offs (BIST port off)
//                - unused-signal bookkeeping
//
//              The SRAM instance name (u_sram) is referenced by
//              src/config.json (MACROS.*.instances, PDN_MACRO_CONNECTIONS).
//              Rename it in all three places or not at all.
// ============================================================================

`default_nettype none

module tt_um_jfabienke_proto_emu (
    input  wire [7:0] ui_in,    // Host bus: [7] STROBE, [6] CMD/DATA_N, [5:0] payload
    output wire [7:0] uo_out,   // Host bus: [7] IRQ, [6] DREQ, [5:0] egress nibble + tag
    input  wire [7:0] uio_in,   // Protocol channels (inputs)
    output wire [7:0] uio_out,  // Protocol channels (outputs)
    output wire [7:0] uio_oe,   // Protocol channel direction (1 = output)
    input  wire       ena,      // Always 1 while the design is selected
    input  wire       clk,      // 50 MHz
    input  wire       rst_n     // Asynchronous, active low
);

  // --------------------------------------------------------------------------
  // Reset synchronizer: asynchronous assert, synchronous de-assert.
  // proto_core mixes asynchronous (SBB-03, holding regs) and synchronous
  // (SBB-07 boot) resets; both need a release that is aligned to clk.
  // --------------------------------------------------------------------------
  reg [1:0] rst_sync;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) rst_sync <= 2'b00;
    else        rst_sync <= {rst_sync[0], 1'b1};
  end

  wire core_rst_n = rst_sync[1];

  // --------------------------------------------------------------------------
  // Protocol emulator core
  // --------------------------------------------------------------------------
  wire        mem_en;
  wire        mem_we;
  wire [7:0]  mem_addr;
  wire [63:0] mem_wdata;
  wire [63:0] mem_rdata;

  wire        core_run;
  wire        trapped;
  wire        halted;
  wire [7:0]  exec_pc;
  wire        tx_serial_out;
  wire        tx_frame_busy;
  wire        tx_frame_done;

  proto_core u_core (
      .clk           (clk),
      .rst_n         (core_rst_n),
      .ui_in         (ui_in),
      .uo_out        (uo_out),
      .uio_in        (uio_in),
      .uio_out       (uio_out),
      .uio_oe        (uio_oe),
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
  // 256 x 64 microcode store: IHP RM_IHPSG13_1P_256x64_c2_bm_bist
  //
  // Functional port only; the BIST port is disabled and tied off. A_BM is
  // the per-bit write mask (all ones = full-word writes). A_REN is tied
  // high, so a write cycle also drives the written word onto A_DOUT
  // (write-through); proto_core never consumes A_DOUT on a write cycle.
  // A_DLY must be tied high (the PDK model stops the simulation otherwise).
  // --------------------------------------------------------------------------
  RM_IHPSG13_1P_256x64_c2_bm_bist u_sram (
      .A_CLK       (clk),
      .A_MEN       (mem_en),
      .A_WEN       (mem_we),
      .A_REN       (1'b1),
      .A_ADDR      (mem_addr),
      .A_DIN       (mem_wdata),
      .A_DLY       (1'b1),
      .A_DOUT      (mem_rdata),
      .A_BM        ({64{1'b1}}),
      .A_BIST_CLK  (1'b0),
      .A_BIST_EN   (1'b0),
      .A_BIST_MEN  (1'b0),
      .A_BIST_WEN  (1'b0),
      .A_BIST_REN  (1'b0),
      .A_BIST_ADDR (8'd0),
      .A_BIST_DIN  (64'd0),
      .A_BIST_BM   (64'd0)
  );

  // Observability outputs used only by the FPGA target (LEDs); keep them
  // named here so a later debug mux can pick them up.
  wire _unused = &{ena, core_run, trapped, halted, exec_pc, tx_serial_out,
                   tx_frame_busy, tx_frame_done, 1'b0};

endmodule

`default_nettype wire
