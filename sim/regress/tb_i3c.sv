// ============================================================================
// File: sim/regress/tb_i3c.sv
// Description: Full-core regression bench for MIPI I3C Controller on frozen
//              Gate G1 RTL (18493a2) using compiled i3c.hex:
//              - Verifies MIPI I3C's signature mid-frame Open-Drain ->
//                Push-Pull physical switch on SBB-04:
//                  * Phase 1 (Open-Drain, OE_SRC=3): START + 0x7E/W (0xFC) +
//                    ACK slot (asserts uio_oe[0] == 0 on every '1' bit and
//                    during the 9th-bit ACK slot, while external target pulls
//                    SDA low to ACK!).
//                  * Phase 2 (Push-Pull, OE_SRC=4): CCC 0x06 (RSTDAA) + odd
//                    parity T-bit '1' (asserts uio_oe[0] == 1 on BOTH '0' and
//                    '1' bits!).
//                  * STOP condition (SDA rising while SCL is HIGH).
//              - Dumps +SIGROK_VCD=<path> (scl, sda) for sigrok-cli -P i2c.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_i3c;
  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  // Open-drain pull-up on SDA + simulated I3C target pulling ACK low on bit 8
  reg target_ack_low = 1'b0;
  wire sda_drv = uio_oe[0] ? uio_out[0] : 1'b1;
  wire sda = target_ack_low ? 1'b0 : sda_drv;
  wire scl = uio_oe[1] ? uio_out[1] : 1'b1;
  wire [7:0] uio_in = {6'd0, scl, sda};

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

  int errors = 0;
  task automatic check(input bit cond, input string msg);
    begin
      if (!cond) begin
        $display("[FAIL] %s", msg);
        errors = errors + 1;
      end
    end
  endtask

  // Independent I3C bus monitor: captures 18 SCL rising edges + tracks uio_oe[0]
  int bit_idx = 0;
  logic [8:0] od_bits, pp_bits;
  logic [8:0] od_oes,  pp_oes;
  bit monitor_en = 1'b0;
  always @(posedge scl) begin
    if (monitor_en) begin
      if (bit_idx < 9) begin
        od_bits[8 - bit_idx] = sda;
        od_oes[8 - bit_idx]  = uio_oe[0];
      end else if (bit_idx < 18) begin
        pp_bits[17 - bit_idx] = sda;
        pp_oes[17 - bit_idx]  = uio_oe[0];
      end
      bit_idx = bit_idx + 1;
    end
  end

  // External I3C target pulls SDA low on 9th clock (ACK to 0x7E/W)
  always @(negedge scl) begin
    if (monitor_en && bit_idx == 8) target_ack_low <= 1'b1;
    else                            target_ack_low <= 1'b0;
  end

  string vcd_path;
  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, scl, sda);
    end
  end

  initial begin
    int i, cyc;
    logic [31:0] rx_w;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/i3c.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02); // CSR_IRQ_MASK = rx_ready (fires on final Layer-1 status push)
    host_write_csr(7'h08, 8'd20); // Timer0 = 20 clks/bit (2.5 MHz SCL)
    host_write_csr(7'h09, 8'd0);
    host_write_csr(7'h0E, 8'd10);
    host_write_csr(7'h00, 8'h01); // RUN
    repeat (80) @(posedge clk);

    check(scl === 1'b1 && sda === 1'b1, "I3C bus idles HIGH (SCL=1, SDA=1)");

    // Word 0 (Open-Drain): 0x7E/W (8'b1111_1100) + ACK release ('1') = 9'b1_1111_1001
    // Word 1 (Push-Pull):  CCC RSTDAA (8'h06 = 8'b0000_0110) + odd-parity T-bit ('1') = 9'b0_0000_1101
    monitor_en = 1'b1;
    host_push_tx({9'b1_1111_1001, 23'd0});
    host_push_tx({9'b0_0000_1101, 23'd0});

    cyc = 0;
    while (!uo_out[7] && cyc < 4000) begin @(posedge clk); cyc = cyc + 1; end
    monitor_en = 1'b0;

    check(uo_out[7] === 1'b1, "IRQ asserted on I3C transaction done");
    check(!trapped, "no hardware trap during I3C transaction");
    // STOP raises SCL from LOW -> HIGH at end of frame; expect 18 data/ACK clocks + 1 STOP rise = 19 edges
    check(bit_idx == 19, $sformatf("captured 18 SCL data/ACK edges + 1 STOP rise (got %0d)", bit_idx));

    // Phase 1 checks: 0x7E/W (0xFC) + target ACK (0)
    check(od_bits[8:1] === 8'hFC, $sformatf("I3C broadcast 0x7E/W (got 0x%02x exp 0xFC)", od_bits[8:1]));
    check(od_bits[0]   === 1'b0,  "I3C target ACK observed low on 9th bit");
    // Open-Drain invariant: uio_oe[0] MUST be 0 on every '1' bit and on ACK slot (bits 8..3 and 0),
    // and 1 on the two '0' bits (bits 2 and 1)! => od_oes == 9'b0_0000_0110
    check(od_oes === 9'b0_0000_0110,
          $sformatf("Phase 1 Open-Drain uio_oe invariant (got %09b exp 000000110)", od_oes));

    // Phase 2 checks: CCC 0x06 (RSTDAA) + T-bit=1, ALL 9 bits actively driven Push-Pull (uio_oe == 9'b1_1111_1111)!
    check(pp_bits === 9'b0_0000_1101,
          $sformatf("Phase 2 CCC RSTDAA 0x06 + T=1 (got %09b exp 000001101)", pp_bits));
    check(pp_oes === 9'b1_1111_1111,
          $sformatf("Phase 2 Push-Pull uio_oe invariant (got %09b exp 111111111)", pp_oes));

    // Bus returned to STOP idle HIGH
    check(scl === 1'b1 && sda === 1'b1, "I3C bus returns to STOP idle HIGH");

    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10, "Layer-1 status 0x10 received");

    repeat (100) @(posedge clk);

    if (errors == 0)
      $display("REGRESS PASS: tb_i3c (0x7E/W OD -> CCC 0x06 PP mid-frame switch verified)");
    else begin
      $display("FAIL: tb_i3c (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
