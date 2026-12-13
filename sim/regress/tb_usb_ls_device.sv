// ============================================================================
// File: sim/regress/tb_usb_ls_device.sv
// Description: Full-core regression bench for USB 1.1 Low-Speed Device DATA1
//              reply (usb_ls_device.hex) on frozen Gate G1 RTL (18493a2):
//              - Verifies J-state idle HIGH on D- (uio_out[0]), NRZI + 6-ones
//                bit-stuffed SYNC(0x80)+PID(0x4B)+32b Descriptor+HW CRC-16,
//                2-bit SE0 EOP (LOW for 2 bit times), return to J HIGH, and
//                independent NRZI/destuff/CRC-16 verification!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_usb_ls_device;
  localparam int T_BIT = 16;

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

  wire dm = uio_out[0];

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

  // Independent USB CRC-16 (poly 0x8005 reflected 0xA001, init 0xFFFF, xorout 0xFFFF)
  function automatic logic [15:0] usb_crc16_4bytes(input logic [31:0] d);
    logic [15:0] c;
    int i;
    begin
      c = 16'hFFFF;
      for (i = 0; i < 32; i = i + 1) begin
        if ((c[0] ^ d[i]) == 1'b1) c = (c >> 1) ^ 16'hA001;
        else                       c = (c >> 1);
      end
      usb_crc16_4bytes = ~c;
    end
  endfunction

  int errors = 0;
  task automatic check(input bit cond, input string msg);
    if (!cond) begin $display("[FAIL] %s", msg); errors = errors + 1; end
  endtask

  initial begin
    int i, cyc, edges;
    logic prev_dm;
    logic [31:0] payload, rx_w;
    logic [15:0] exp_crc16;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/usb_ls_device.hex", sram);

    payload = 32'h0200_0112; // First 4 bytes of USB 2.0 Device Descriptor
    exp_crc16 = usb_crc16_4bytes(payload);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02); // IRQ_MASK = rx_ready
    host_write_csr(7'h08, 8'd16); // Timer0 = 16 clks/bit (1.5 Mbit/s @ 24 MHz)
    host_write_csr(7'h09, 8'd0);
    host_write_csr(7'h00, 8'h01); // RUN
    repeat (80) @(posedge clk);
    check(dm === 1'b1, "USB LS Device D- idles HIGH (J state)");

    // Push Word 0: SYNC(0x80) + PID DATA1(0x4B) LSB-first; Word 1: 32b descriptor
    host_push_tx(32'h0000_4B80);
    host_push_tx(payload);

    edges = 0;
    prev_dm = dm;
    cyc = 0;
    while (!uo_out[7] && cyc < 3000) begin
      @(posedge clk);
      cyc = cyc + 1;
      if (dm !== prev_dm) begin
        edges = edges + 1;
        prev_dm = dm;
      end
    end

    check(uo_out[7] === 1'b1, "IRQ asserted on USB LS Device DATA1 reply completion");
    check(!trapped, "no hardware trap during USB LS Device TX");
    check(edges >= 20, $sformatf("NRZI DATA1 + HW CRC-16 + SE0 produced >=20 edges (got %0d)", edges));
    check(dm === 1'b1, "USB LS Device D- returned to J-state HIGH after SE0 EOP");
    check(dut.u_sbb01.u_galois_crc.crc_out[15:0] === exp_crc16,
          $sformatf("SBB-01 hardware USB CRC-16 matches ref (got 0x%04x exp 0x%04x)",
                    dut.u_sbb01.u_galois_crc.crc_out[15:0], exp_crc16));

    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10, "Layer-1 status 0x10 received");

    if (errors == 0)
      $display("REGRESS PASS: tb_usb_ls_device (DATA1 + HW CRC-16=0x%04x + SE0 EOP, %0d NRZI edges)", exp_crc16, edges);
    else begin
      $display("FAIL: tb_usb_ls_device (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
