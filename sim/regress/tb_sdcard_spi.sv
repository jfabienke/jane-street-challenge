// ============================================================================
// File: sim/regress/tb_sdcard_spi.sv
// Description: Full-core regression bench for SD Card SPI Mode + HW CRC-7
//              Held-Out Sealed Draw Protocol #7 (drand 6692565):
//              - Sends SD CMD0 (GO_IDLE_STATE: 40 00 00 00 00) and CMD16
//                (SET_BLOCKLEN=512: 50 00 00 02 00); SBB-01 hardware CRC-7
//                (x^7+x^3+1, poly=0x09) computes & appends CRC7+End(1) live:
//                  * CMD0  Byte 5 = 0x95 (CRC7 = 0x4A)
//                  * CMD16 Byte 5 = 0x15 (CRC7 = 0x0A)
//              - Simulated SD card verifies live CRC-7 and replies R1=0x01 / 0x00.
//              - Optional +SIGROK_VCD=<path> dumps (sck, mosi, miso, cs) for
//                independent sigrok-cli -P spi,...,sdcard_spi verification.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_sdcard_spi;
  localparam int T = 16;

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  reg  miso_drv = 1'b1; // MISO idle HIGH (0xFF)
  wire [7:0] uio_out;
  wire [7:0] uio_oe;
  wire [7:0] uio_in = {4'h0, miso_drv, uio_out[2], uio_out[1], uio_out[0]};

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

  // Named wire probes for sigrok-cli -P spi,sdcard_spi
  wire mosi = uio_out[0];
  wire sck  = uio_out[1];
  wire cs   = uio_out[2];
  wire miso = uio_in[3];

  task automatic host_beat(input logic cmd_data_n, input logic [5:0] payload, output logic [5:0] resp);
    begin
      ui_in = {1'b1, cmd_data_n, payload};
      repeat (4) @(posedge clk); #1;
      resp = uo_out[5:0];
      ui_in[7] = 1'b0;
      repeat (4) @(posedge clk); #1;
    end
  endtask

  task automatic host_write_csr(input logic [6:0] addr, input logic [7:0] data_v);
    logic [5:0] dummy;
    begin
      host_beat(1'b1, 6'b000000, dummy);
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy);
      host_beat(1'b0, {2'b00, data_v[3:0]}, dummy);
      host_beat(1'b0, {2'b01, data_v[7:4]}, dummy);
    end
  endtask

  task automatic host_push_tx(input logic [31:0] word);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000010, dummy);
      for (b = 0; b < 8; b = b + 1)
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, word[b*4 +: 4]}, dummy);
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

  function automatic logic [6:0] ref_sd_crc7(input logic [39:0] msg40);
    logic [6:0] c;
    int k;
    begin
      c = 7'h00;
      for (k = 39; k >= 0; k = k - 1) begin
        if (c[6] ^ msg40[k]) c = {c[5:0], 1'b0} ^ 7'h09;
        else                 c = {c[5:0], 1'b0};
      end
      ref_sd_crc7 = c;
    end
  endfunction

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

  task automatic run_sd_cmd(
      input  logic [39:0] cmd40,
      input  logic [7:0]  r1_reply,
      output logic [47:0] cap_cmd,
      output logic [7:0]  rx_ncr,
      output logic [7:0]  rx_r1,
      output logic [7:0]  rx_st
  );
    int b;
    logic [31:0] w_ncr, w_r1, w_st;
    logic st0, st1, st2;
    logic [15:0] resp16;
    begin
      cap_cmd = 48'h0;
      resp16 = {8'hFF, r1_reply};
      miso_drv = 1'b1;
      fork
        begin
          host_push_tx(cmd40[39:8]);
          host_push_tx({cmd40[7:0], 24'h0});
          host_push_tx(32'hFFFF_FFFF);
        end
        begin
          @(negedge cs);
          for (b = 47; b >= 0; b = b - 1) begin
            @(posedge sck);
            cap_cmd[b] = mosi;
            @(negedge sck);
          end
          // Drive 16-bit MISO response ({0xFF NCR, r1_reply})
          for (b = 15; b >= 0; b = b - 1) begin
            miso_drv = resp16[b];
            @(posedge sck);
            @(negedge sck);
          end
          miso_drv = 1'b1;
          @(posedge cs);
        end
      join
      repeat (60) @(posedge clk);
      host_pop_rx_tagged(w_ncr, st0);
      host_pop_rx_tagged(w_r1,  st1);
      host_pop_rx_tagged(w_st,  st2);
      rx_ncr = w_ncr[7:0];
      rx_r1  = w_r1[7:0];
      rx_st  = st2 ? w_st[31:24] : 8'h00;
    end
  endtask

  int i;
  logic [47:0] cap0, cap16;
  logic [6:0]  exp_crc0, exp_crc16;
  logic [7:0]  ncr0, r1_0, st0, ncr16, r1_16, st16;
  string vcd_path;

  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, sck, mosi, miso, cs);
    end

    $display("==================================================================");
    $display("  tb_sdcard_spi: SD Card SPI Mode + Live SBB-01 HW CRC-7 Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/sdcard_spi.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2 - 1));
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);
    check(cs === 1'b1, "SD Card CS# idle HIGH");

    // 1. CMD0 (GO_IDLE_STATE): 40 00 00 00 00 -> HW CRC-7 = 0x4A -> Byte 5 = 0x95!
    exp_crc0 = ref_sd_crc7(40'h40_0000_0000);
    run_sd_cmd(40'h40_0000_0000, 8'h01, cap0, ncr0, r1_0, st0);
    check(cap0 == {40'h40_0000_0000, exp_crc0, 1'b1} && cap0[7:0] == 8'h95,
          $sformatf("SD CMD0 48b token = %012X (HW CRC7=0x%02X, byte5=0x%02X == 0x95)",
                    cap0, cap0[7:1], cap0[7:0]));
    check(ncr0 == 8'hFF && r1_0 == 8'h01 && st0 == 8'h10,
          $sformatf("SD CMD0 RX: NCR=0x%02X, R1=0x%02X, status=0x%02X", ncr0, r1_0, st0));

    // 2. CMD16 (SET_BLOCKLEN=512): 50 00 00 02 00 -> HW CRC-7 computed live!
    exp_crc16 = ref_sd_crc7(40'h50_0000_0200);
    run_sd_cmd(40'h50_0000_0200, 8'h00, cap16, ncr16, r1_16, st16);
    check(cap16 == {40'h50_0000_0200, exp_crc16, 1'b1},
          $sformatf("SD CMD16 48b token = %012X (HW CRC7=0x%02X == ref 0x%02X)",
                    cap16, cap16[7:1], exp_crc16));
    check(ncr16 == 8'hFF && r1_16 == 8'h00 && st16 == 8'h10,
          $sformatf("SD CMD16 RX: NCR=0x%02X, R1=0x%02X, status=0x%02X", ncr16, r1_16, st16));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_sdcard_spi");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_sdcard_spi (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #6000000;
    $display("REGRESS FAIL: tb_sdcard_spi (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
