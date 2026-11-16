// ============================================================================
// File: sim/regress/tb_jtag.sv
// Description: Full-core regression testbench for IEEE 1149.1 JTAG Test Access
//              Port (TAP) Controller & 32-Bit IDCODE Readout on proto_core:
//              - Matches tests/golden_vectors/swd_jtag_golden.json:
//                * 43 total TCK cycles:
//                  - 5 clocks TMS=1 (Test-Logic-Reset)
//                  - 1 clock  TMS=0 (Run-Test/Idle)
//                  - 1 clock  TMS=1 (Select-DR-Scan)
//                  - 1 clock  TMS=0 (Capture-DR)
//                  - 1 clock  TMS=0 (Shift-DR entry)
//                  - 31 clocks TMS=0 + 1 clock TMS=1 (32-bit Shift-DR + Exit1-DR)
//                  - 1 clock  TMS=1 (Update-DR)
//                  - 1 clock  TMS=0 (Run-Test/Idle)
//                * Full 16-state IEEE 1149.1 TAP BFM verifies TMS trajectory and
//                  shifts out 32-bit IDCODE on TDO (uio[3])
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_jtag;

  localparam int T = 16; // 16 clocks per TCK period

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_in;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  wire mem_en, mem_we;
  wire [7:0] mem_addr;
  wire [63:0] mem_wdata;
  reg  [63:0] mem_rdata;
  reg  [63:0] sram [0:255];

  wire core_run, trapped, halted;
  wire [7:0] exec_pc;
  wire tx_serial_out, tx_frame_busy, tx_frame_done;

  always @(posedge clk) begin
    if (mem_en && mem_we) sram[mem_addr] <= mem_wdata;
    if (mem_en)           mem_rdata      <= sram[mem_addr];
  end

  proto_core dut (
      .clk           (clk),
      .rst_n         (rst_n),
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

  // JTAG 4-Wire Physical Bus Mapping:
  // uio[0] = TCK (out)
  // uio[1] = TMS (out)
  // uio[2] = TDI (out)
  // uio[3] = TDO (in, driven by IEEE 1149.1 TAP BFM)
  wire tck = uio_oe[0] ? uio_out[0] : 1'b0;
  wire tms = uio_oe[1] ? uio_out[1] : 1'b1;
  wire tdi = uio_oe[2] ? uio_out[2] : 1'b0;
  reg  tdo = 1'b0;

  assign uio_in = {4'hF, tdo, tdi, tms, tck};

  // IEEE 1149.1 16-State TAP Controller State Machine BFM
  localparam logic [3:0]
    TAP_TEST_LOGIC_RESET = 4'd0,
    TAP_RUN_TEST_IDLE    = 4'd1,
    TAP_SELECT_DR_SCAN   = 4'd2,
    TAP_CAPTURE_DR       = 4'd3,
    TAP_SHIFT_DR         = 4'd4,
    TAP_EXIT1_DR         = 4'd5,
    TAP_PAUSE_DR         = 4'd6,
    TAP_EXIT2_DR         = 4'd7,
    TAP_UPDATE_DR        = 4'd8,
    TAP_SELECT_IR_SCAN   = 4'd9,
    TAP_CAPTURE_IR       = 4'd10,
    TAP_SHIFT_IR         = 4'd11,
    TAP_EXIT1_IR         = 4'd12,
    TAP_PAUSE_IR         = 4'd13,
    TAP_EXIT2_IR         = 4'd14,
    TAP_UPDATE_IR        = 4'd15;

  reg [3:0]  tap_state = TAP_TEST_LOGIC_RESET;
  reg [31:0] tap_dr_shift = 32'h0;
  reg [31:0] configured_idcode = 32'h1000_563D;
  int tck_edge_count = 0;
  int shift_dr_count = 0;
  int update_dr_count = 0;

  always @(posedge tck) begin
    tck_edge_count <= tck_edge_count + 1;
    case (tap_state)
      TAP_TEST_LOGIC_RESET: tap_state <= tms ? TAP_TEST_LOGIC_RESET : TAP_RUN_TEST_IDLE;
      TAP_RUN_TEST_IDLE:    tap_state <= tms ? TAP_SELECT_DR_SCAN   : TAP_RUN_TEST_IDLE;
      TAP_SELECT_DR_SCAN:   tap_state <= tms ? TAP_SELECT_IR_SCAN   : TAP_CAPTURE_DR;
      TAP_CAPTURE_DR: begin
        tap_dr_shift <= configured_idcode;
        tdo          <= configured_idcode[0];
        tap_state    <= tms ? TAP_EXIT1_DR : TAP_SHIFT_DR;
      end
      TAP_SHIFT_DR: begin
        shift_dr_count <= shift_dr_count + 1;
        tap_dr_shift   <= {tdi, tap_dr_shift[31:1]};
        tap_state      <= tms ? TAP_EXIT1_DR : TAP_SHIFT_DR;
      end
      TAP_EXIT1_DR:         tap_state <= tms ? TAP_UPDATE_DR        : TAP_PAUSE_DR;
      TAP_PAUSE_DR:         tap_state <= tms ? TAP_EXIT2_DR         : TAP_PAUSE_DR;
      TAP_EXIT2_DR:         tap_state <= tms ? TAP_UPDATE_DR        : TAP_SHIFT_DR;
      TAP_UPDATE_DR: begin
        update_dr_count <= update_dr_count + 1;
        tap_state       <= tms ? TAP_SELECT_DR_SCAN : TAP_RUN_TEST_IDLE;
      end
      default:              tap_state <= TAP_TEST_LOGIC_RESET;
    endcase
  end

  // IEEE 1149.1 §4.5.1: TDO changes on falling edge of TCK during Shift-DR
  always @(negedge tck) begin
    if (tap_state == TAP_SHIFT_DR) begin
      tdo <= tap_dr_shift[0];
    end
  end

  // Host Bus Tasks
  task automatic host_beat(input logic cmd_data_n, input logic [5:0] payload, output logic [5:0] resp);
    begin
      ui_in = {1'b1, cmd_data_n, payload};
      repeat (4) @(posedge clk); #1;
      resp = uo_out[5:0];
      ui_in[7] = 1'b0;
      repeat (4) @(posedge clk); #1;
    end
  endtask

  task automatic host_write_csr(input logic [6:0] addr, input logic [7:0] data);
    logic [5:0] dummy;
    begin
      host_beat(1'b1, 6'b000000, dummy);
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy);
      host_beat(1'b0, {2'b00, data[3:0]}, dummy);
      host_beat(1'b0, {2'b01, data[7:4]}, dummy);
    end
  endtask

  task automatic host_push_tx(input logic [31:0] word);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000010, dummy);
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, word[b*4 +: 4]}, dummy);
      end
    end
  endtask

  task automatic host_pop_rx_tagged(output logic [31:0] word, output logic is_status);
    logic [5:0] dummy, nib;
    int b;
    begin
      word = 32'h0;
      is_status = 1'b0;
      host_beat(1'b1, 6'b100011, dummy);
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, 4'h0}, nib);
        word[b*4 +: 4] = nib[3:0];
        if (b == 0) is_status = nib[5];
      end
    end
  endtask

  int errors = 0;
  task automatic check(input bit cond, input string msg);
    begin
      if (!cond) begin
        errors = errors + 1;
        $display("  [FAIL] %s", msg);
      end else begin
        $display("  [PASS] %s", msg);
      end
    end
  endtask

  int i;
  logic [31:0] rx_word, status_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_jtag: IEEE 1149.1 JTAG TAP Controller & IDCODE Verification");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/jtag.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2));
    host_write_csr(CSR_DMA_CTRL, 8'h01);

    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    // ------------------------------------------------------------------------
    // Step 1: 43-Clock JTAG IDCODE Readout (0x1000_563D: Ver=1, Part=0x0005, Mfg=0x31E)
    // ------------------------------------------------------------------------
    $display("[Step 1] Executing 43-clock JTAG TAP Reset -> Shift-DR(32) -> Update-DR -> Idle (0x1000563D)...");
    configured_idcode = 32'h1000_563D;
    tck_edge_count = 0;
    shift_dr_count = 0;
    update_dr_count = 0;

    host_push_tx(32'h0000_005F); // 9b: 5x TMS=1, Idle(0), Select-DR(1), Capture-DR(0), Shift-DR(0)
    host_push_tx(32'h8000_0000); // 32b: 31x TMS=0 + 32nd bit TMS=1 (Exit1-DR)
    host_push_tx(32'h0000_0001); // 2b: Update-DR (1) -> Run-Test/Idle (0)

    repeat (48 * T) @(posedge clk);

    check(tck_edge_count == 43,
          $sformatf("TAP clocked exact %0d TCK rising edges (golden = 43)", tck_edge_count));
    check(shift_dr_count == 32 && update_dr_count == 1 && tap_state == TAP_RUN_TEST_IDLE,
          $sformatf("TAP traversed 32 Shift-DR states, 1 Update-DR, and parked in Run-Test/Idle (state=%0d)", tap_state));

    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word == 32'h1000_563D,
          $sformatf("RX FIFO Word 0 captured 32-bit JTAG IDCODE = 0x%08X", rx_word));

    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[31:24] == 8'h10,
          $sformatf("RX FIFO Word 1 is Layer-1 tagged status word (0x%08X)", status_word));

    // ------------------------------------------------------------------------
    // Step 2: Golden Vector IDCODE = 0x0000_0001 (from swd_jtag_golden.json)
    // ------------------------------------------------------------------------
    $display("[Step 2] Executing 43-clock JTAG IDCODE Readout for swd_jtag_golden.json vector (0x00000001)...");
    configured_idcode = 32'h0000_0001;
    tck_edge_count = 0;
    shift_dr_count = 0;

    host_push_tx(32'h0000_005F);
    host_push_tx(32'h8000_0000);
    host_push_tx(32'h0000_0001);

    repeat (48 * T) @(posedge clk);

    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word == 32'h0000_0001 && tck_edge_count == 43,
          $sformatf("Golden vector JTAG IDCODE readout matched 0x%08X (is_st=%0b) across %0d TCK clocks", rx_word, is_st, tck_edge_count));
    host_pop_rx_tagged(status_word, is_st);

    if (errors == 0) begin
      $display("REGRESS PASS: tb_jtag");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_jtag (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #2000000;
    $display("REGRESS FAIL: tb_jtag (timeout)");
    $finish(1);
  end

endmodule
`default_nettype wire
