// ============================================================================
// File: sim/regress/tb_em4100.sv
// Description: Full-core regression bench for Blind-ISA Trial #2: EM4100 125 kHz
//              RFID 64-bit Manchester Transponder (em4100.hex) on frozen RTL:
//              - Builds a valid 64-bit EM4100 tag frame:
//                9 header '1's + 10 nibbles (Version=0x12, TagID=0x3456789A)
//                with even row parity + 4 even column parity bits + stop '0'.
//              - Streams through SBB-02 hardware Manchester (2 x 32-bit words),
//                independently decodes all 64 Manchester bits + 2D parity, and
//                dumps +SIGROK_VCD=<path> for sigrok-cli -P em4100!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_em4100;
  localparam int T_BIT  = 40;
  localparam int T_HALF = 20;

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_in = 8'h00;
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
      .clk(clk), .rst_n(rst_n), .ui_in(ui_in), .uo_out(uo_out),
      .uio_in(uio_in), .uio_out(uio_out), .uio_oe(uio_oe),
      .mem_en(mem_en), .mem_we(mem_we), .mem_addr(mem_addr),
      .mem_wdata(mem_wdata), .mem_rdata(mem_rdata),
      .core_run(core_run), .trapped(trapped), .halted(halted),
      .exec_pc(exec_pc), .tx_serial_out(tx_serial_out),
      .tx_frame_busy(tx_frame_busy), .tx_frame_done(tx_frame_done)
  );

  // Named wire probe for sigrok-cli -P em4100:data=rfid
  wire rfid = uio_out[0];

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
    if (!cond) begin $display("[FAIL] %s", msg); errors = errors + 1; end
  endtask

  string vcd_path;
  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, rfid);
    end
  end

  initial begin
    int i, r, cyc;
    logic [3:0] nibs [0:9];
    logic [3:0] col_p;
    logic [63:0] frame64, dec64;
    logic h1, h2;
    logic [31:0] rx_w;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/em4100.hex", sram);

    // Tag: Version=0x12, TagID=0x3456789A
    nibs[0]=4'h1; nibs[1]=4'h2; nibs[2]=4'h3; nibs[3]=4'h4; nibs[4]=4'h5;
    nibs[5]=4'h6; nibs[6]=4'h7; nibs[7]=4'h8; nibs[8]=4'h9; nibs[9]=4'hA;
    col_p = 4'h0;
    frame64 = 64'd0;
    // 9 header '1' bits [63:55]
    frame64[63:55] = 9'b1_1111_1111;
    for (r = 0; r < 10; r = r + 1) begin
      frame64[54 - r*5 -: 4] = nibs[r];
      frame64[50 - r*5]      = ^nibs[r]; // even row parity
      col_p = col_p ^ nibs[r];
    end
    frame64[4:1] = col_p; // even column parity
    frame64[0]   = 1'b0;  // stop bit 0

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02);
    host_write_csr(7'h08, 8'd40); // T_BIT = 40
    host_write_csr(7'h09, 8'd0);
    host_write_csr(7'h0E, 8'd20); // mid-bit Manchester
    host_write_csr(7'h0F, 8'd0);
    host_write_csr(7'h00, 8'h01); // RUN
    repeat (60) @(posedge clk);   // Let state_init park rfid LOW
    check(rfid === 1'b0, "EM4100 line parked LOW before frame");

    // Push 2 identical 64-bit frames back-to-back while capturing bit 0..63 in parallel
    fork
      begin
        host_push_tx(frame64[63:32]);
        host_push_tx(frame64[31:0]);
        host_push_tx(frame64[63:32]);
        host_push_tx(frame64[31:0]);
      end
      begin
        cyc = 0;
        while (!tx_frame_busy && cyc < 500) begin @(posedge clk); cyc = cyc + 1; end
        check(tx_frame_busy === 1'b1, "EM4100 TX frame started");
        dec64 = 64'd0;
        repeat (T_HALF / 2 + 2) @(posedge clk);
        for (i = 0; i < 64; i = i + 1) begin
          h1 = rfid;
          repeat (T_HALF) @(posedge clk);
          h2 = rfid;
          check(h1 !== h2, $sformatf("EM4100 bit %0d Manchester edge valid", i));
          dec64[63 - i] = (~h1 & h2);
          if (i < 63) repeat (T_HALF) @(posedge clk);
        end
      end
    join

    check(dec64 === frame64, $sformatf("EM4100 64-bit tag frame (got 0x%016x exp 0x%016x)", dec64, frame64));

    cyc = 0;
    while (!uo_out[7] && cyc < 4000) begin @(posedge clk); cyc = cyc + 1; end
    check(uo_out[7] === 1'b1, "IRQ asserted on EM4100 frame done");
    check(!trapped, "no hardware trap during EM4100 TX");
    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10, "Layer-1 status 0x10 received");

    repeat (200) @(posedge clk);
    if (errors == 0)
      $display("REGRESS PASS: tb_em4100 (Tag 0x12_3456789A, 64/64 Manchester bits + 2D parity)");
    else begin
      $display("FAIL: tb_em4100 (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
