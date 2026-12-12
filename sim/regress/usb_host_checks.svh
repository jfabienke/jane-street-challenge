// Common checks for both host PHY rates. Decode the actual bus transaction
// before responding. An unexpected ACK in place of a retry fails here too.
task automatic expect_token(input logic [7:0] pid, input int addr, input int ep);
  logic [15:0] body;
  begin
    dev_recv_packet(10000);
    body = {rx_pkt[2], rx_pkt[1]};
    if (rx_pkt_len != 3 || rx_pkt[0] !== pid || body[6:0] !== addr[6:0] ||
        body[10:7] !== ep[3:0] || body[15:11] !== usb_crc5(body[10:0]))
      $fatal(1, "Expected PID %02x addr %d EP %d with CRC5, got %02x %04x (%0d bytes)",
             pid, addr, ep, rx_pkt[0], body, rx_pkt_len);
  end
endtask

task automatic expect_setup(input int addr, input logic [63:0] request);
  logic [63:0] decoded;
  begin
    expect_token(8'h2d, addr, 0);
    dev_recv_packet(10000);
    for (int j = 0; j < 8; j++) decoded[j*8 +: 8] = rx_pkt[j+1];
    if (rx_pkt_len != 11 || rx_pkt[0] !== 8'hc3 || decoded !== request ||
        {rx_pkt[10], rx_pkt[9]} !== usb_crc16({64'b0, decoded}, 8))
      $fatal(1, "SETUP DATA0 or CRC16 mismatch (got %016x expected %016x)", decoded, request);
  end
endtask

task automatic expect_status_out(input int addr);
  begin
    expect_token(8'he1, addr, 0);
    dev_recv_packet(10000);
    if (rx_pkt_len != 3 || {rx_pkt[2],rx_pkt[1],rx_pkt[0]} !== 24'h00004b)
      $fatal(1, "Expected OUT DATA1 ZLP and zero CRC");
  end
endtask

task automatic device_configure(input int addr);
  begin
    expect_setup(addr, 64'h0000_0000_0001_0900);
    dev_send_packet(128'hd2, 1);
    expect_token(8'h69, addr, 0);
    dev_send_packet(128'h4b, 3);
    dev_recv_packet(2000);
    if (rx_pkt_len != 1 || rx_pkt[0] !== 8'hd2)
      $fatal(1, "EP1 cannot be polled before SET_CONFIGURATION status ACK");
    host_auto_acks++;
  end
endtask

task automatic host_configure(input logic [6:0] addr);
  logic [31:0] pid, crc, status;
  logic tag;
  begin
    host_write_csr(CSR_COND_PIN_SEL, 8'h20);
    host_push_tx(make_token(8'h2d, addr, 0));
    host_push_tx(32'h0900_c380);
    host_push_tx(32'h0000_0001);
    host_push_tx({usb_crc16(128'h0000_0000_0001_0900, 8), 16'h0000});
    wait_irq(10000);
    host_pop_rx_tagged(pid, tag);
    host_pop_rx_tagged(status, tag);
    check(tag && status[31:24] == 8'h10 && pid == 8'hd2, "SET_CONFIGURATION SETUP ACK");
    host_write_csr(CSR_COND_PIN_SEL, 8'ha0);
    host_push_tx(make_token(8'h69, addr, 0));
    wait_irq(10000);
    host_pop_rx_tagged(pid, tag);
    host_pop_rx_tagged(crc, tag);
    host_pop_rx_tagged(status, tag);
    check(tag && status[31:24] == 8'h11 && pid == 8'h4b && crc == 0,
          "SET_CONFIGURATION status DATA1 ZLP");
  end
endtask

task automatic expect_rejected_in(input logic [7:0] expected_pid, expected_status);
  logic [31:0] word_v;
  logic tag;
  begin
    host_push_tx(make_token(8'h69, 0, 0));
    wait_irq(10000);
    // A missed SYNC can also produce status 13. Check the actual PID so
    // that an unrelated framing failure cannot pass a corruption test.
    host_pop_rx_tagged(word_v, tag);
    check(!tag && word_v[7:0] == expected_pid,
          $sformatf("Rejected IN PID expected %02x, got %02x", expected_pid, word_v[7:0]));
    for (int j = 1; j < 5 && !tag; j++) host_pop_rx_tagged(word_v, tag);
    check(tag && word_v[31:24] == expected_status, "Corrupt response withheld ACK");
    // Match the host driver's retry gap, allowing a malformed packet to finish.
    repeat (130 * T_BIT) @(posedge clk);
  end
endtask
