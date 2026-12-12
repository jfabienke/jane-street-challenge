// ============================================================================
// File: sim/regress/tb_usb_ls_host.sv
// Description: End-to-end USB 1.1 Low-Speed (1.500 Mbit/s @ 24 MHz, T=16)
//              Host Enumeration + Live HID Mouse Polling Regression Bench
//              modeling an Official Raspberry Pi Mouse (VID=0x093A, PID=0x2510,
//              bMaxPacketSize0=8, 4-byte HID boot report) connected through the
//              exact 2-IC (74HC04+74HC125) breadboard / Wing Rev B cable.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_usb_ls_host;
  reg clk = 1'b0;
  always #20.833 clk = ~clk;  // 24.000 MHz -> T=16 = 1.5000 Mbit/s

  localparam int T_BIT = 16;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  // Breadboard 74HC04 + 74HC125 / Wing Rev B differential USB bus model
  reg dev_attached = 1'b0;
  reg dev_drv_en   = 1'b0;
  reg dev_j        = 1'b1; // D- in LS
  reg dev_k        = 1'b0; // D+ in LS

  wire host_diff_en = uio_oe[7] && uio_out[7];
  wire host_j_en    = uio_oe[4];
  wire host_j_val   = uio_out[4];
  wire host_k_en    = host_diff_en || uio_oe[5];
  wire host_k_val   = host_diff_en ? ~host_j_val : uio_out[5];

  wire bus_j = host_j_en ? host_j_val : (dev_drv_en ? dev_j : dev_attached);
  wire bus_k = host_k_en ? host_k_val : (dev_drv_en ? dev_k : 1'b0);

  wire [7:0] uio_in = {2'b00, bus_k, bus_j, 4'b0000};

  wire mem_en, mem_we;
  wire [7:0] mem_addr;
  wire [63:0] mem_wdata;
  reg  [63:0] mem_rdata;
  reg  [63:0] sram [0:255];

  wire core_run, trapped, halted;
  wire [7:0] exec_pc;
  wire tx_serial_out, tx_frame_busy, tx_frame_done;

  int errors = 0;
  int host_auto_acks = 0;
  int diff_errors = 0;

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

  task automatic host_read_csr(input logic [6:0] addr, output logic [7:0] data_v);
    logic [5:0] dummy, lo, hi;
    begin
      host_beat(1'b1, 6'b100000, dummy);
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy);
      host_beat(1'b0, 6'b000000, lo);
      host_beat(1'b0, 6'b010000, hi);
      data_v = {hi[3:0], lo[3:0]};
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

  task automatic wait_irq(input int max_clks);
    int c;
    bit got;
    logic [7:0] irq;
    begin
      c = 0;
      got = 1'b0;
      irq = 8'h00;
      while (!got && c < max_clks) begin
        host_read_csr(CSR_IRQ_STATUS, irq);
        if (irq[4]) begin
          host_write_csr(CSR_IRQ_STATUS, irq);
          got = 1'b1;
        end else begin
          repeat (8) @(posedge clk);
          c = c + 8;
        end
      end
      if (!got) begin
        $display("  [FAIL] Timeout waiting for IRQ");
        errors = errors + 1;
      end
    end
  endtask

  // Packed-vector USB CRC16 (LSB-first bytes in data[i*8 +: 8])
  function automatic logic [15:0] usb_crc16(input logic [127:0] data_vec, input int n_bytes);
    logic [15:0] crc;
    int i, b;
    begin
      crc = 16'hFFFF;
      for (i = 0; i < n_bytes; i = i + 1) begin
        for (b = 0; b < 8; b = b + 1) begin
          if ((crc[0] ^ data_vec[i*8 + b]) == 1'b1)
            crc = (crc >> 1) ^ 16'hA001;
          else
            crc = crc >> 1;
        end
      end
      usb_crc16 = ~crc;
    end
  endfunction

  function automatic logic [4:0] usb_crc5(input logic [10:0] val);
    logic [4:0] crc;
    int b;
    begin
      crc = 5'h1F;
      for (b = 0; b < 11; b = b + 1) begin
        if ((crc[0] ^ val[b]) == 1'b1)
          crc = (crc >> 1) ^ 5'h14;
        else
          crc = crc >> 1;
      end
      usb_crc5 = ~crc;
    end
  endfunction

  function automatic logic [31:0] make_token(input logic [7:0] pid, input logic [6:0] addr, input logic [3:0] ep);
    logic [10:0] body;
    logic [4:0] c5;
    begin
      body = {ep, addr};
      c5 = usb_crc5(body);
      make_token = {c5, body, pid, 8'h80};
    end
  endfunction

  logic [7:0] rx_pkt [0:15];
  int rx_pkt_len;

  task automatic dev_recv_packet(input int timeout_clks);
    int c, bit_i, ones, sync_found;
    logic prev_j, cur_j, bit_val;
    logic [7:0] cur_byte, sync_sr;
    begin
      rx_pkt_len = 0;
      c = 0;
      while (!(bus_j == 1'b0 && bus_k == 1'b1) && c < timeout_clks) begin
        @(posedge clk);
        c = c + 1;
      end
      if (c < timeout_clks) begin
        repeat (T_BIT / 2) @(posedge clk);
        prev_j = 1'b1;
        ones = 0;
        sync_sr = 8'h00;
        sync_found = 0;
        bit_i = 0;
        cur_byte = 8'h00;

        while (!(bus_j == 1'b0 && bus_k == 1'b0)) begin
          if (bus_j == bus_k) diff_errors = diff_errors + 1;
          cur_j = bus_j;
          bit_val = (cur_j == prev_j) ? 1'b1 : 1'b0;
          prev_j = cur_j;

          if (!sync_found) begin
            sync_sr = {bit_val, sync_sr[7:1]};
            if (sync_sr == 8'h80) begin
              sync_found = 1;
              ones = 1;
              bit_i = 0;
              cur_byte = 8'h00;
            end
          end else begin
            if (ones == 6) begin
              ones = 0;
            end else begin
              if (bit_val) ones = ones + 1; else ones = 0;
              cur_byte[bit_i] = bit_val;
              bit_i = bit_i + 1;
              if (bit_i == 8) begin
                if (rx_pkt_len < 16) rx_pkt[rx_pkt_len] = cur_byte;
                rx_pkt_len = rx_pkt_len + 1;
                bit_i = 0;
                cur_byte = 8'h00;
              end
            end
          end
          repeat (T_BIT) @(posedge clk);
        end
        while (!(bus_j == 1'b1 && bus_k == 1'b0)) @(posedge clk);
      end
    end
  endtask

  // The device clock may run independently of the host core.
  integer phase_ps, bit_ps;
  initial begin
    if (!$value$plusargs("phase=%d", phase_ps)) phase_ps = 0;
    if (!$value$plusargs("bitps=%d", bit_ps)) bit_ps = 0;
    #5000000;
    $fatal(1, "USB enumeration watchdog");
  end
  task automatic device_bit;
    if (bit_ps > 0) #(bit_ps / 1000.0);
    else repeat (T_BIT) @(posedge clk);
  endtask

  task automatic dev_send_packet(input logic [127:0] pkt_vec, input int n_bytes);
    int i, b, ones;
    logic cur_j, bit_val;
    logic [7:0] sync_b;
    begin
      repeat (2 * T_BIT) @(posedge clk);
      #(phase_ps / 1000.0);
      dev_drv_en = 1'b1;
      cur_j = 1'b1;
      sync_b = 8'h80;
      for (b = 0; b < 8; b = b + 1) begin
        bit_val = sync_b[b];
        if (!bit_val) cur_j = ~cur_j;
        dev_j = cur_j;
        dev_k = ~cur_j;
        device_bit();
      end
      ones = 1;
      for (i = 0; i < n_bytes; i = i + 1) begin
        for (b = 0; b < 8; b = b + 1) begin
          bit_val = pkt_vec[i*8 + b];
          if (!bit_val) begin
            cur_j = ~cur_j;
            ones = 0;
          end else begin
            ones = ones + 1;
          end
          dev_j = cur_j;
          dev_k = ~cur_j;
          device_bit();
          if (ones == 6) begin
            cur_j = ~cur_j;
            ones = 0;
            dev_j = cur_j;
            dev_k = ~cur_j;
            device_bit();
          end
        end
      end
      dev_j = 1'b0; dev_k = 1'b0;
      if (bit_ps > 0) #(2 * bit_ps / 1000.0);
      else repeat (2 * T_BIT) @(posedge clk);
      dev_j = 1'b1; dev_k = 1'b0;
      device_bit();
      dev_drv_en = 1'b0;
    end
  endtask

  `include "regress/usb_host_checks.svh"

  // Background Official Raspberry Pi Mouse (VID=0x093A, PID=0x2510) responder
  initial begin : mouse_bfm
    logic [127:0] tx_vec, crc_vec;
    logic [15:0] c16;

    wait (dev_attached == 1'b1);
    wait (bus_j == 1'b0 && bus_k == 1'b0);
    wait (bus_j == 1'b1 && bus_k == 1'b0);

    // 1. SETUP + DATA0 (GET_DESCRIPTOR Device, 18B) -> ACK
    expect_setup(0, 64'h0012_0000_0100_0680);
    tx_vec = 128'hD2;
    dev_send_packet(tx_vec, 1);

    // 2. IN #1 -> DATA1 bytes 0..7 (12 01 00 02 00 00 00 08) + CRC16 -> Auto-ACK
    expect_token(8'h69, 0, 0);
    crc_vec = 128'h0800_0000_0200_0112;
    c16 = usb_crc16(crc_vec, 8);
    tx_vec = {40'h0, c16, crc_vec[63:0], 8'h4B};
    // Bad CRC, then a PID with invalid complement. Expect IN retries,
    // never an ACK. Keep DATA1 unchanged until the first good transfer.
    dev_send_packet(tx_vec ^ (128'h1 << 72), 11);
    expect_token(8'h69, 0, 0);
    dev_send_packet(tx_vec ^ 128'h10, 11);
    expect_token(8'h69, 0, 0);
    dev_send_packet(tx_vec, 11);
    dev_recv_packet(2000);
    if (rx_pkt_len == 1 && rx_pkt[0] == 8'hD2) host_auto_acks = host_auto_acks + 1;

    // 3. IN #2 -> DATA0 bytes 8..15 (3A 09 10 25 00 01 01 02 = VID:PID 093A:2510) -> Auto-ACK
    expect_token(8'h69, 0, 0);
    crc_vec = 128'h0201_0100_2510_093A;
    c16 = usb_crc16(crc_vec, 8);
    tx_vec = {40'h0, c16, crc_vec[63:0], 8'hC3};
    dev_send_packet(tx_vec, 11);
    dev_recv_packet(2000);
    if (rx_pkt_len == 1 && rx_pkt[0] == 8'hD2) host_auto_acks = host_auto_acks + 1;

    // 4. IN #3 -> DATA1 short 2-byte final chunk (00 01) -> Auto-ACK
    expect_token(8'h69, 0, 0);
    crc_vec = 128'h0100;
    c16 = usb_crc16(crc_vec, 2);
    tx_vec = {88'h0, c16, 16'h0100, 8'h4B};
    dev_send_packet(tx_vec, 5);
    dev_recv_packet(2000);
    if (rx_pkt_len == 1 && rx_pkt[0] == 8'hD2) host_auto_acks = host_auto_acks + 1;

    // 5. OUT + DATA1 ZLP Status Stage -> ACK
    expect_status_out(0);
    tx_vec = 128'hD2;
    dev_send_packet(tx_vec, 1);

    // 6. SET_ADDRESS(5): SETUP+DATA0 -> ACK, IN -> ZLP DATA1 -> Auto-ACK
    expect_setup(0, 64'h0000_0000_0005_0500);
    tx_vec = 128'hD2;
    dev_send_packet(tx_vec, 1);
    expect_token(8'h69, 0, 0);
    tx_vec = {104'h0, 16'h0000, 8'h4B};
    dev_send_packet(tx_vec, 3);
    dev_recv_packet(2000);
    if (rx_pkt_len == 1 && rx_pkt[0] == 8'hD2) host_auto_acks = host_auto_acks + 1;

    device_configure(5);

    // 7. HID EP1 IN #1 -> Mouse NAK (0x5A)
    expect_token(8'h69, 5, 1);
    tx_vec = 128'h5A;
    dev_send_packet(tx_vec, 1);

    // 8. HID EP1 IN #2 -> 4-byte RPi Mouse Report [LeftClick=0x01, dX=+12, dY=-5, Wheel=+1]
    expect_token(8'h69, 5, 1);
    crc_vec = 128'h01FB_0C01;
    c16 = usb_crc16(crc_vec, 4);
    tx_vec = {72'h0, c16, 32'h01FB_0C01, 8'hC3};
    dev_send_packet(tx_vec, 7);
    dev_recv_packet(2000);
    if (rx_pkt_len == 1 && rx_pkt[0] == 8'hD2) host_auto_acks = host_auto_acks + 1;
  end

  int i;
  logic [31:0] w0, w1, w2, w3, st;
  logic is_st;
  logic [127:0] req_vec;
  logic [15:0] sc16;

  initial begin
    $display("==================================================================");
    $display("  tb_usb_ls_host: RPi Mouse LS Host Enumeration + HID Poll Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/usb_ls_host.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (5) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd16);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd16);
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT,  8'd8);
    host_write_csr(CSR_COND_PIN_SEL,     8'hA0); // host_flag1=1 -> fast sim reset
    host_write_csr(CSR_CORE_CTRL,        8'h01);
    repeat (40) @(posedge clk);

    // Plug in Raspberry Pi Mouse (pulls D- HIGH)
    dev_attached = 1'b1;
    wait_irq(2000);
    host_pop_rx_tagged(st, is_st);
    check(is_st && st[31:24] == 8'h20, $sformatf("Attach + SE0 Reset completed (status=0x%02x)", st[31:24]));

    // 1. SETUP + DATA0: GET_DESCRIPTOR (Device, wLength=18)
    req_vec = 128'h0012_0000_0100_0680;
    sc16 = usb_crc16(req_vec, 8);
    host_write_csr(CSR_COND_PIN_SEL, 8'h20);
    host_push_tx(make_token(8'h2D, 7'd0, 4'd0));
    host_push_tx({req_vec[15:0], 8'hC3, 8'h80});
    host_push_tx(req_vec[47:16]);
    host_push_tx({sc16, req_vec[63:48]});
    wait_irq(10000);
    host_pop_rx_tagged(w0, is_st);
    host_pop_rx_tagged(st, is_st);
    check(w0[7:0] == 8'hD2 && is_st && st[31:24] == 8'h10,
          $sformatf("GET_DESCRIPTOR SETUP+DATA0 -> Mouse ACK (pid=0x%02x, st=0x%02x)", w0[7:0], st[31:24]));

    // 2. IN #1 (bytes 0..7)
    host_write_csr(CSR_COND_PIN_SEL, 8'h60);
    expect_rejected_in(8'h4B, 8'h13);
    expect_rejected_in(8'h5B, 8'h13);
    host_push_tx(make_token(8'h69, 7'd0, 4'd0));
    wait_irq(10000);
    host_pop_rx_tagged(w0, is_st);
    host_pop_rx_tagged(w1, is_st);
    host_pop_rx_tagged(w2, is_st);
    host_pop_rx_tagged(w3, is_st);
    host_pop_rx_tagged(st, is_st);
    check(w0[7:0] == 8'h4B && w1 == 32'h02000112 && w2 == 32'h08000000 && is_st && st[31:24] == 8'h11,
          $sformatf("Descriptor[0..7]: PID=0x%02x W1=0x%08x W2=0x%08x CRC=0x%04x st=0x%02x",
                    w0[7:0], w1, w2, w3[15:0], st[31:24]));

    // 3. IN #2 (bytes 8..15: VID=0x093A, PID=0x2510!)
    host_push_tx(make_token(8'h69, 7'd0, 4'd0));
    wait_irq(10000);
    host_pop_rx_tagged(w0, is_st);
    host_pop_rx_tagged(w1, is_st);
    host_pop_rx_tagged(w2, is_st);
    host_pop_rx_tagged(w3, is_st);
    host_pop_rx_tagged(st, is_st);
    check(w0[7:0] == 8'hC3 && w1 == 32'h2510093A && w2 == 32'h02010100 && is_st && st[31:24] == 8'h11,
          $sformatf("Descriptor[8..15] RPi Mouse VID:PID=0x%04x:0x%04x (W1=0x%08x, W2=0x%08x)",
                    w1[15:0], w1[31:16], w1, w2));

    // 4. IN #3 (2-byte short final chunk!)
    host_push_tx(make_token(8'h69, 7'd0, 4'd0));
    wait_irq(10000);
    host_pop_rx_tagged(w0, is_st);
    host_pop_rx_tagged(w1, is_st);
    host_pop_rx_tagged(st, is_st);
    check(w0[7:0] == 8'h4B && w1[15:0] == 16'h0100 && is_st && st[31:24] == 8'h11,
          $sformatf("Descriptor[16..17] short 2B chunk: PID=0x%02x D16..17=0x%04x st=0x%02x",
                    w0[7:0], w1[15:0], st[31:24]));

    // 5. OUT + DATA1 ZLP Status Stage
    host_write_csr(CSR_COND_PIN_SEL, 8'hE0);
    host_push_tx(make_token(8'hE1, 7'd0, 4'd0));
    host_push_tx(32'h0000_4B80);
    wait_irq(10000);
    host_pop_rx_tagged(w0, is_st);
    host_pop_rx_tagged(st, is_st);
    check(w0[7:0] == 8'hD2 && is_st && st[31:24] == 8'h10,
          $sformatf("Status Stage OUT+ZLP -> Mouse ACK (pid=0x%02x)", w0[7:0]));

    // 6. SET_ADDRESS(5): SETUP+DATA0 -> ACK, IN -> ZLP DATA1 -> Auto-ACK
    req_vec = 128'h0000_0000_0005_0500;
    sc16 = usb_crc16(req_vec, 8);
    host_write_csr(CSR_COND_PIN_SEL, 8'h20);
    host_push_tx(make_token(8'h2D, 7'd0, 4'd0));
    host_push_tx({req_vec[15:0], 8'hC3, 8'h80});
    host_push_tx(req_vec[47:16]);
    host_push_tx({sc16, req_vec[63:48]});
    wait_irq(10000);
    host_pop_rx_tagged(w0, is_st);
    host_pop_rx_tagged(st, is_st);
    check(w0[7:0] == 8'hD2, $sformatf("SET_ADDRESS(5) SETUP+DATA0 -> ACK (0x%02x)", w0[7:0]));

    host_write_csr(CSR_COND_PIN_SEL, 8'hA0);
    host_push_tx(make_token(8'h69, 7'd0, 4'd0));
    wait_irq(10000);
    host_pop_rx_tagged(w0, is_st);
    host_pop_rx_tagged(w1, is_st);
    host_pop_rx_tagged(st, is_st);
    check(w0[7:0] == 8'h4B && w1[15:0] == 16'h0000 && is_st && st[31:24] == 8'h11,
          $sformatf("SET_ADDRESS(5) IN ZLP -> DATA1 + Auto-ACK (pid=0x%02x, crc=0x%04x)", w0[7:0], w1[15:0]));

    host_configure(5);

    // 7. HID EP1 IN #1 -> Mouse NAK (0x5A)
    host_push_tx(make_token(8'h69, 7'd5, 4'd1));
    wait_irq(10000);
    host_pop_rx_tagged(w0, is_st);
    host_pop_rx_tagged(st, is_st);
    check(w0[7:0] == 8'h5A && is_st && st[31:24] == 8'h10,
          $sformatf("HID EP1 IN #1 -> Mouse NAK cleanly handled without ACK (pid=0x%02x, st=0x%02x)", w0[7:0], st[31:24]));

    // 8. HID EP1 IN #2 -> 4-byte RPi Mouse Report [LeftClick=0x01, dX=+12, dY=-5, Wheel=+1] + Auto-ACK
    host_push_tx(make_token(8'h69, 7'd5, 4'd1));
    wait_irq(10000);
    host_pop_rx_tagged(w0, is_st);
    host_pop_rx_tagged(w1, is_st);
    host_pop_rx_tagged(w2, is_st);
    host_pop_rx_tagged(w3, is_st);
    host_pop_rx_tagged(st, is_st);
    check(w0[7:0] == 8'hC3 && w1[15:0] == 16'h0C01 && w2[15:0] == 16'h01FB && is_st && st[31:24] == 8'h11,
          $sformatf("HID EP1 IN #2 -> Mouse Report [btn=0x%02x, dX=%0d, dY=%0d, wheel=%0d] + Auto-ACK!",
                    w1[7:0], $signed(w1[15:8]), $signed(w2[7:0]), $signed(w2[15:8])));

    repeat (200) @(posedge clk);
    check(host_auto_acks == 6, $sformatf("Mouse BFM received 6/6 autonomous hardware ACKs (got %0d)", host_auto_acks));
    check(diff_errors == 0, $sformatf("Zero differential D-/D+ bus violations (got %0d)", diff_errors));
    check(!trapped, "Core did not trap");

    if (errors == 0) begin
      $display("\nREGRESS PASS: tb_usb_ls_host");
      $finish;
    end else begin
      $display("\nFAILED (%0d errors)", errors);
      $fatal(1);
    end
  end
endmodule
`default_nettype wire
