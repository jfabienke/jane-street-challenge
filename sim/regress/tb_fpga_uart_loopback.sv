// ============================================================================
// File: sim/regress/tb_fpga_uart_loopback.sv
// Project: Jane Street Protocol Emulator ASIC / Gowin FPGA Target
// Description: End-to-end check of scripts/demo_uart_rx_hardware.py on
//              fpga_top (SPI shim + proto_core + BSRAM), with the loopback
//              jumper Pin 25 (ext_uio[0], TX) -> Pin 26 (ext_uio[1], RX).
//              An SPI master (the BL616) runs the script's sequence at
//              2 MHz: 115200 8N1 on both timers (N = 234, F = 96), the TX
//              loop microcode, bytes out through DREQ-paced CMD_TX_FIFO
//              words, back through the deserializer and the SBB-06 RX FIFO,
//              read with shim command 0x05 after checking HOST_DREQ (RX).
//              Then 6 frames into the 4-word RX FIFO: oldest 4 kept, RX
//              overrun flagged, cleared by the error acknowledge.
// ============================================================================

`timescale 1ns/1ps

module tb_fpga_uart_loopback;

  reg clk = 1'b0;
  always #18.518 clk = ~clk;                 // 27 MHz

  reg  spi_sclk = 1'b0, spi_cs_n = 1'b1, spi_mosi = 1'b0;
  wire spi_miso, uart_txd;
  wire [5:0] led;
  wire [7:0] ext_uio;

  // Loopback jumper and idle-high inputs on the other channels
  assign ext_uio[1]   = ext_uio[0];
  assign ext_uio[7:2] = 6'b111111;

  fpga_top dut (
      .clk        (clk),
      .rst_n_btn  (1'b0),
      .retest_btn (1'b0),
      .led        (led),
      .spi_sclk   (spi_sclk),
      .spi_cs_n   (spi_cs_n),
      .spi_mosi   (spi_mosi),
      .spi_miso   (spi_miso),
      .uart_txd   (uart_txd),
      .pico_ui_in (8'hzz),
      .pico_uo_out(),
      .ext_uio    (ext_uio)
  );

  // ---------------------------------------------------------------- SPI master (Mode 0, 2 MHz)
  task spi_byte(input [7:0] mo, output [7:0] mi);
    integer b;
    begin
      mi = 8'h00;
      for (b = 7; b >= 0; b = b - 1) begin
        spi_mosi = mo[b];
        #250 spi_sclk = 1'b1;
        mi[b] = spi_miso;
        #250 spi_sclk = 1'b0;
      end
    end
  endtask

  reg [7:0] fr_in [0:15];
  reg [7:0] fr_out [0:15];
  task frame(input integer n);   // one chip-select frame of n bytes from fr_in
    integer i;
    begin
      spi_cs_n = 1'b0; #150;
      for (i = 0; i < n; i = i + 1) spi_byte(fr_in[i], fr_out[i]);
      #100 spi_cs_n = 1'b1; #200;
    end
  endtask

  task status(output [7:0] st);
    begin fr_in[0] = 8'h00; frame(1); st = fr_out[0]; end
  endtask

  task wait_ready;
    reg [7:0] st;
    begin do status(st); while (st[7]); end
  endtask

  task wait_dreq(output ok);
    reg [7:0] st;
    integer n;
    begin
      n = 0;
      do begin status(st); n = n + 1; end while ((st[7] || !st[1]) && n < 400);
      ok = !st[7] && st[1];
    end
  endtask

  task csr_write(input [7:0] a, input [7:0] v);
    begin
      wait_ready;
      fr_in[0] = 8'h01; fr_in[1] = a; fr_in[2] = v; frame(3);
      wait_ready;
    end
  endtask

  task csr_read(input [7:0] a, output [7:0] v);
    begin
      wait_ready;
      fr_in[0] = 8'h02; fr_in[1] = a; frame(2);
      fr_in[0] = 8'h00; fr_in[1] = 8'h00;
      do frame(2); while (fr_out[0][7]);
      v = fr_out[1];
    end
  endtask

  task sram_write(input [7:0] pc, input [63:0] w);
    integer i;
    begin
      wait_ready;
      fr_in[0] = 8'h03; fr_in[1] = pc;
      for (i = 0; i < 8; i = i + 1) fr_in[2 + i] = w[i*8 +: 8];
      frame(10);
      wait_ready;
    end
  endtask

  task tx_char(input [7:0] c);   // demo_uart_hardware.py send_uart_char: DREQ-paced
    reg ok;
    reg [31:0] w;
    begin
      wait_dreq(ok);
      if (!ok) begin $display("FAIL tb_fpga_uart_loopback: no TX DREQ"); $finish(1); end
      w = ({24'h0, c} << 1) | (32'h1 << 9);
      fr_in[0] = 8'h04; fr_in[1] = w[7:0]; fr_in[2] = w[15:8]; fr_in[3] = w[23:16]; fr_in[4] = w[31:24];
      frame(5);
    end
  endtask

  task try_rx(output got, output [31:0] w);   // try_read_rx_word: status, then 0x05 if DREQ
    reg [7:0] st;
    begin
      status(st);
      got = !st[7] && st[1];
      w = 32'h0;
      if (got) begin
        fr_in[0] = 8'h05; frame(1);
        fr_in[0] = 8'h00; fr_in[1] = 8'h00; fr_in[2] = 8'h00; fr_in[3] = 8'h00; fr_in[4] = 8'h00;
        do frame(5); while (fr_out[0][7]);
        w = {fr_out[4], fr_out[3], fr_out[2], fr_out[1]};
      end
    end
  endtask

  // ---------------------------------------------------------------- sequence
  localparam [63:0] W0 = (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34);
  localparam [63:0] W2 = (64'd1 << 46) | (64'd1 << 17) | (64'd1 << 14) | (64'd1 << 12);
  localparam [63:0] W3 = (64'd3 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34);
  localparam [63:0] W5 = (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34);

  reg [7:0] msg [0:7];
  reg [7:0] v, st;
  reg       got;
  reg [31:0] w;
  integer   i, k, n, polls, nread;

  initial begin
    msg[0] = "J"; msg[1] = "S"; msg[2] = 8'h00; msg[3] = 8'hFF;
    msg[4] = 8'h55; msg[5] = 8'hA3; msg[6] = 8'h0D; msg[7] = 8'h0A;
    repeat (40) @(posedge clk);

    csr_read(8'h7F, v);
    if (v !== 8'h53) begin $display("FAIL tb_fpga_uart_loopback: chip ID 0x%02X", v); $finish(1); end

    // setup(): reset/halt, timers, shifters, TX loop microcode, IRQ ack, RUN
    csr_write(8'h00, 8'h04); csr_write(8'h00, 8'h00);
    for (k = 0; k < 2; k = k + 1) begin
      csr_write(8'h08 + 8'(3*k), 8'd234); csr_write(8'h09 + 8'(3*k), 8'd0); csr_write(8'h0A + 8'(3*k), 8'd96);
    end
    csr_write(8'h10, 8'h01); csr_write(8'h11, 8'd10);
    csr_write(8'h12, 8'h3A); csr_write(8'h13, 8'd10); csr_write(8'h15, 8'd1);
    sram_write(8'd0, W0); sram_write(8'd1, 64'd0); sram_write(8'd2, W2); sram_write(8'd3, W3);
    sram_write(8'd4, 64'd0); sram_write(8'd5, W5); sram_write(8'd6, 64'd0);
    csr_read(8'h05, v); csr_write(8'h05, 8'hFF);
    csr_write(8'h00, 8'h01);                   // RUN
    csr_write(8'h02, 8'h03);                   // RX flow control
    do try_rx(got, w); while (got);            // drain

    // Loopback: two batches of 4 bytes
    nread = 0;
    for (i = 0; i < 8; i = i + 4) begin
      csr_write(8'h02, 8'h01);                 // DREQ = TX FIFO room
      for (k = 0; k < 4; k = k + 1) tx_char(msg[i + k]);
      csr_write(8'h02, 8'h03);                 // DREQ = RX word waiting
      n = 0; polls = 0;
      while (n < 4 && polls < 2000) begin
        try_rx(got, w);
        if (got) begin
          if (w !== {24'h0, msg[i + n]}) begin
            $display("FAIL tb_fpga_uart_loopback: byte %0d read 0x%08X, sent 0x%02X", i + n, w, msg[i + n]);
            $finish(1);
          end
          n = n + 1; nread = nread + 1;
        end
        polls = polls + 1;
      end
      if (n != 4) begin $display("FAIL tb_fpga_uart_loopback: batch at %0d read %0d of 4", i, n); $finish(1); end
    end
    csr_read(8'h03, v);
    if (v[6:3] !== 4'd0) begin $display("FAIL tb_fpga_uart_loopback: DMA_STATUS 0x%02X after loopback", v); $finish(1); end
    $display("  loopback: 8 bytes out on Pin 25, back on Pin 26, read in order via 0x05 + DREQ");

    // Overflow: 6 frames, host not reading
    csr_write(8'h02, 8'h01);
    for (k = 0; k < 6; k = k + 1) tx_char(8'h41 + 8'(k));
    csr_write(8'h02, 8'h03);
    #800000;                                   // up to 5 queued frames still on the wire (87 us each)
    csr_read(8'h03, v);
    if (v[5:3] !== 3'd4 || v[6] !== 1'b1) begin
      $display("FAIL tb_fpga_uart_loopback: DMA_STATUS 0x%02X after 6 unread frames (want occ 4, overrun)", v);
      $finish(1);
    end
    for (k = 0; k < 4; k = k + 1) begin
      try_rx(got, w);
      if (!got || w !== 32'h41 + k) begin
        $display("FAIL tb_fpga_uart_loopback: overflow word %0d got=%0d 0x%08X", k, got, w); $finish(1);
      end
    end
    try_rx(got, w);
    if (got) begin $display("FAIL tb_fpga_uart_loopback: fifth word after overflow"); $finish(1); end
    csr_read(8'h05, v); csr_write(8'h05, 8'h08);   // read, then error acknowledge
    csr_read(8'h01, v);
    csr_read(8'h03, st);
    if (v !== 8'h00 || st[7:6] !== 2'b00) begin
      $display("FAIL tb_fpga_uart_loopback: final CORE_STATUS 0x%02X DMA_STATUS 0x%02X", v, st); $finish(1);
    end
    $display("  overflow: oldest 4 of 6 kept, RX overrun flagged and cleared; core status 0x00");
    $display("REGRESS PASS: tb_fpga_uart_loopback");
    $finish(0);
  end

  initial begin
    #40_000_000;
    $display("FAIL tb_fpga_uart_loopback: timeout");
    $finish(1);
  end

endmodule
