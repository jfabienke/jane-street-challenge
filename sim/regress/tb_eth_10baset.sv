// ============================================================================
// File: sim/regress/tb_eth_10baset.sv
// Description: Self-checking regression testbench for 10BASE-T Ethernet MAC
//              features without a PHY chip:
//              1. Normal Link Pulse (NLP) beacon on TD+ (100 ns pulses; 40-clock
//                 interval in this bench, 16 ms is not exercised)
//              2. Carrier Sense Deferral on RD
//              3. Clean frame transmission with Manchester line coding & TP_IDL
//              4. In-flight Collision Detection on RD and 32-bit Jam generation
//              5. Host IRQ signaling for collision backoff & frame completion
// Operating Frequency: 40.0 MHz (25.0 ns period, 2 clocks per 50 ns half-bit)
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_eth_10baset;

  bit wing_mode;
  bit wing_v3;
  reg clk;
  reg rst_n;
  reg [7:0] ui_in;
  wire [7:0] uo_out;
  reg  [7:0] uio_in;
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

  // 40.0 MHz simulation clock (25.0 ns period, exactly 2 clocks per 50 ns half-bit)
  initial clk = 1'b0;
  always #12.5 clk = ~clk;

  // Microcode SRAM Model
  always @(posedge clk) begin
    if (mem_en && mem_we) sram[mem_addr] <= mem_wdata;
    if (mem_en)           mem_rdata      <= sram[mem_addr];
  end

  // DUT: proto_core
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

  // Host Interface Driver Tasks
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
      host_beat(1'b1, 6'b000000, dummy);             // CMD_CSR, RNW=0
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);   // Addr low
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy); // Addr high
      host_beat(1'b0, {2'b00, data[3:0]}, dummy);   // Data low
      host_beat(1'b0, {2'b01, data[7:4]}, dummy);   // Data high
    end
  endtask

  task automatic host_read_csr(input logic [6:0] addr, output logic [7:0] data);
    logic [5:0] resp_lo, resp_hi;
    begin
      host_beat(1'b1, 6'b100000, resp_lo);           // CMD_CSR, RNW=1
      host_beat(1'b1, {2'b00, addr[3:0]}, resp_lo);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, resp_lo);
      host_beat(1'b0, 6'b000000, resp_lo);          // Read response low
      host_beat(1'b0, 6'b010000, resp_hi);          // Read response high
      data = {resp_hi[3:0], resp_lo[3:0]};
    end
  endtask

  task automatic host_write_sram(input logic [7:0] addr, input logic [63:0] data);
    logic [5:0] dummy;
    int n;
    begin
      host_beat(1'b1, 6'b000001, dummy);             // CMD_SRAM, RNW=0
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);   // Addr low
      host_beat(1'b1, {2'b01, addr[7:4]}, dummy);   // Addr high
      for (n = 0; n < 16; n = n + 1) begin
        host_beat(1'b0, {n[0] ? 2'b01 : 2'b00, data[n*4 +: 4]}, dummy);
      end
    end
  endtask

  task automatic host_push_tx(input logic [31:0] word);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000010, dummy);             // CMD_TX_FIFO
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, word[b*4 +: 4]}, dummy);
      end
    end
  endtask

  // Wire definitions
  wire wing_active = uio_oe[7] && uio_out[7];
  // V3 with SW1.1 closed. R6 pulls both /OEs high when UIO6 is released.
  wire eth_enabled = uio_oe[6] && !uio_out[6];
  wire td_minus = eth_enabled && wing_active && !uio_out[0];
  bit armed;
  always @(negedge clk) begin
    if (wing_v3) begin
      if (uio_oe[6] && uio_out[6]) $fatal(1, "V3 UIO6 must be open drain");
      if (!rst_n || !core_run) begin
        // The pad register trails a host soft-reset write by one clock.
        if ((!rst_n || !armed) && uio_oe[6]) $fatal(1, "V3 UIO6 driven during reset or programming");
        armed = 0;
      end else if (!armed && eth_enabled) begin
        if (!uio_oe[0] || uio_out[0] || wing_active)
          $fatal(1, "V3 enabled before both TX legs reached idle low");
        armed = 1;
      end else if (armed && !eth_enabled) $fatal(1, "V3 released ETH_OFF while running");
    end
  end
  wire td_plus = uio_out[0]; // Channel 0 -> uio[0] (TD+)
  // uio[2] = RD input (conditioned comparator input)

  reg [63:0] ucode_rom [0:255];
  int u;
  logic [7:0] irq_status;
  logic [7:0] core_status;
  time pulse_start, pulse_end;
  real pulse_width_ns;

  // Read only via the host bus. At 40 MHz a word arrives every 128 clocks.
  // A command and eight tagged nibbles take 72 clocks in this host model.
  task automatic read_rx(input bit status, output logic [31:0] word_v);
    logic [5:0] nib;
    int wait_clks;
    begin
      for (wait_clks = 0; wait_clks < 600 && uo_out[6] !== 1; wait_clks++)
        @(posedge clk);
      if (uo_out[6] !== 1) $fatal(1, "FAIL: ARP RX timed out waiting for DREQ");
      host_beat(1, 6'b100011, nib);
      for (int j = 0; j < 8; j++) begin
        host_beat(0, {1'b0,j[0],4'd0}, nib);
        if (nib[5:4] !== {status,j[0]}) $fatal(1, "FAIL: ARP RX tag %b", nib[5:4]);
        word_v[j*4 +: 4] = nib[3:0];
      end
    end
  endtask

  task automatic arp_request(input bit corrupt, output logic [511:0] received);
    // Broadcast request for 192.0.2.2 from 02:00:00:00:00:01, 192.0.2.1.
    // 18 pad octets. Python zlib.crc32 over the 60 bytes gives 0x1c8da751.
    logic [575:0] bits;
    logic [31:0] word_v;
    begin
      bits = '0;
      bits[0 +: 64] = 64'hd555_5555_5555_5555;
      bits[64 +: 112] = 112'h0608_010000000002_ffffffffffff;
      bits[176 +: 64] = 64'h0100_0406_0008_0100;
      bits[240 +: 80] = 80'h010200c0_010000000002;
      bits[320 +: 80] = 80'h020200c0_000000000000;
      bits[544 +: 32] = 32'h1c8da751 ^ {31'd0,corrupt};
      fork
        begin
          // V3 biases RD high at idle so the first preamble edge is falling.
          if (wing_v3 && uio_in[2] !== 1) $fatal(1, "V3 RD was not idle before ARP");
          uio_in[2] = 1;
          repeat (24) @(posedge clk);
          // Independent 10 Mbit/s Manchester source, LSB first on RD.
          #7;
          for (int i = 0; i < 576; i++) begin
            uio_in[2] = ~bits[i]; #50;
            uio_in[2] =  bits[i]; #50;
          end
          uio_in[2] = 1;
        end
        begin
          for (int w = 0; w < 16; w++) begin
            read_rx(0, word_v);
            received[w*32 +: 32] = word_v;
            if (word_v !== bits[64+w*32 +: 32])
              $fatal(1, "FAIL: ARP RX word %0d got %08x expected %08x", w, word_v, bits[64+w*32 +: 32]);
          end
        end
      join
      // Snapshot the CRC and overrun flags after the last word. A stale
      // payload or extra word after the FCS would fail the status tag check.
      host_write_csr(CSR_PUSH_RX_STATUS, 8'ha5);
      read_rx(1, word_v);
      if (word_v[31:24] !== 8'ha5 || word_v[14] !== !corrupt || word_v[12] !== 0 || uo_out[6] !== 0)
        $fatal(1, "FAIL: ARP status %08x (corrupt=%b)", word_v, corrupt);
      $display("  [PASS] 10BASE-T ARP request, 16 words drained, CRC valid=%b", word_v[14]);
    end
  endtask

  // The host model constructs one reply from the words read through CMD_RX_FIFO.
  // Compute its FCS independently of the serial hardware and check against zlib.
  task automatic arp_reply(input logic [511:0] request);
    logic [575:0] reply;
    logic [31:0] fcs;
    logic feedback;
    begin
      if (request[96 +: 16] !== 16'h0608 || request[160 +: 16] !== 16'h0100 ||
          request[304 +: 32] !== 32'h020200c0)
        $fatal(1, "FAIL: expected ARP who-has 192.0.2.2");
      reply = '0;
      reply[0 +: 64] = 64'hd555_5555_5555_5555;
      reply[64 +: 48] = request[48 +: 48];   // destination MAC
      reply[112 +: 48] = 48'h020000000002;    // local MAC
      reply[160 +: 64] = request[96 +: 64];  // EtherType and ARP header
      reply[224 +: 16] = 16'h0200;           // reply opcode
      reply[240 +: 48] = reply[112 +: 48];
      reply[288 +: 32] = request[304 +: 32]; // local IP
      reply[320 +: 80] = request[176 +: 80]; // requester MAC and IP
      fcs = '1;
      for (int i = 64; i < 544; i++) begin
        feedback = fcs[0] ^ reply[i];
        fcs = (fcs >> 1) ^ (feedback ? 32'hedb88320 : 32'd0);
      end
      reply[544 +: 32] = ~fcs;
      if (~fcs !== 32'h6ad935b8) $fatal(1, "FAIL: ARP reply FCS %08x", ~fcs);

      // V3 keeps the same comparator idle level across RX and TX.
      if (!wing_v3) uio_in[2] = 0;
      host_write_csr(CSR_RX_SHIFTER_CTRL, 0);
      host_write_csr(CSR_SYNC_CTRL, 0);
      host_write_csr(CSR_DMA_CTRL, 1);
      host_write_csr(CSR_IRQ_STATUS, 8'hff);
      fork
        begin
          for (int w = 0; w < 18; w++) begin
            wait (uo_out[6] === 1'b1);
            host_push_tx(reply[w*32 +: 32]);
          end
        end
        begin
          wait (dut.tx_frame_busy);
          @(posedge clk); #1;
          // Free-running monitor. Do not realign at word boundaries.
          for (int i = 0; i < 576; i++) begin
            if (td_plus !== ~reply[i]) $fatal(1, "FAIL: ARP TX bit %0d first half", i);
            if (wing_v3 && (!wing_active || td_minus !== reply[i]))
              $fatal(1, "V3 ARP TD- bit %0d first half", i);
            #50;
            if (td_plus !== reply[i]) $fatal(1, "FAIL: ARP TX bit %0d second half", i);
            if (wing_v3 && (!wing_active || td_minus !== ~reply[i]))
              $fatal(1, "V3 ARP TD- bit %0d second half", i);
            #50;
          end
        end
      join
      for (int poll = 0; poll < 32; poll++) begin
        host_read_csr(CSR_IRQ_STATUS, irq_status);
        if (irq_status[4] === 1) poll = 32;
      end
      if (irq_status[4] !== 1) $fatal(1, "FAIL: missing ARP TX completion IRQ");
      $display("  [PASS] ARP reply, 18 TX words, 1152 Manchester half-bits, FCS %08x", ~fcs);
    end
  endtask

  // TX Busy edge counter for stale packet retransmission detection
  reg check_tx_busy;
  integer tx_busy_rising_edges;
  initial begin
    check_tx_busy = 1'b0;
    tx_busy_rising_edges = 0;
  end
  always @(posedge dut.tx_frame_busy) begin
    if (check_tx_busy) tx_busy_rising_edges = tx_busy_rising_edges + 1;
  end

  time ifg_start;
  real ifg_duration_ns;
  time t_rd_release;
  real tx_latency_ns;
  time jam_ifg_start;
  real jam_ifg_dur_ns;

  // Global watchdog: no step may hang the regression
  initial begin
    #20_000_000; // 20 ms
    $display("FAIL: tb_eth_10baset watchdog expired");
    $finish(1);
  end

  initial begin
    $display("==================================================================");
    $display("  tb_eth_10baset: 10BASE-T MAC Collision / Jam / Link Regress");
    $display("==================================================================");

    wing_v3 = $test$plusargs("TT_PROTO_WING_V3");
    // Initialize signals
    rst_n   = 1'b0;
    ui_in   = 8'h00;
    // V3's negative threshold gives idle high and active-low static carrier.
    uio_in  = wing_v3 ? 8'h04 : 8'h00;
    for (u = 0; u < 256; u = u + 1) sram[u] = 64'd0;

    // Reset sequence
    repeat (20) @(posedge clk);
    rst_n = 1'b1;
    repeat (20) @(posedge clk);

    // ------------------------------------------------------------------------
    // Step 1: Hardware Configuration
    // ------------------------------------------------------------------------
    $display("[Step 1] Configuring SBB-04, SBB-02 Manchester & SBB-05 Timing...");

    // Channel 0 -> uio[0] TD+: Pin Latch (OUT_SRC = 0) for idle state, Fixed Output (OE_SRC = 4)
    host_write_csr(CSR_CH0_OUT_SRC, 8'd0);
    host_write_csr(CSR_CH0_OE_SRC, 8'd4);
    host_write_csr(CSR_IO_CROSSBAR_CH0, 8'd0);

    // Condition Pin Selection: uio[2] (RD input) -> select pin 2 for COND_PIN_HIGH
    host_write_csr(CSR_COND_PIN_SEL, 8'd2);

    // SBB-02 Line Coder: Manchester biphase, IEEE 802.3 Clause 14 polarity
    host_write_csr(CSR_LINE_MOD_CONFIG, 8'h02);

    // SBB-05 Timing:
    // Timer 0: 40 MHz clock -> 100 ns bit time = 4 clocks (Bit clock for 10 Mbps)
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd4);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'd1); // 50 ns half-bit
    host_write_csr(CSR_PRESCALER_DIV, 8'h00);

    // Timer 1: Normal Link Pulse (NLP) Beacon Interval
    // Simulation shortcut: 40 clocks (1.0 us). 16 ms is not exercised and is not
    // reachable while Timer 0 runs at /1 (shared CSR_PRESCALER_DIV).
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd40);
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);

    // SBB-01 TX Serializer:
    // clk_sel = 01 (Timer 0), tx_chain = 1
    host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h41);
    host_write_csr(CSR_TX_FRAME_LEN, 8'd0); // 32-bit words

    // Load compiled eth_10baset.hex microcode into SRAM
    $display("[Step 2] Loading eth_10baset.hex microcode into SRAM...");
    for (u = 0; u < 256; u = u + 1) ucode_rom[u] = 64'd0;
    wing_mode = wing_v3 || $test$plusargs("TT_PROTO_WING");
    if (wing_v3)
      $readmemh("../hardware/tt-proto-wing/profiles/eth_10baset_v3.hex", ucode_rom);
    else if (wing_mode)
      $readmemh("../hardware/tt-proto-wing/profiles/eth_10baset.hex", ucode_rom);
    else
      $readmemh("../compiler/proto-asm/examples/eth_10baset.hex", ucode_rom);
    for (u = 0; u < 128; u = u + 1) begin
      host_write_sram(8'(u), ucode_rom[u]);
    end

    // ------------------------------------------------------------------------
    // Step 2: Normal Link Pulse (NLP) Verification
    // ------------------------------------------------------------------------
    $display("[Step 3] Testing Normal Link Pulse (NLP) 100 ns beaconing on TD+...");

    // Start core
    host_write_csr(CSR_CORE_CTRL, 8'h01); // RUN
    $display("  Core started. Initial td_plus = %b, exec_pc = 0x%02X", td_plus, dut.exec_pc);

    fork
      begin
        #500000; // 500 us timeout (20,000 clock cycles)
        $display("FAIL: Timeout waiting for NLP! td_plus=%b, exec_pc=0x%02X, trapped=%b, core_status=0x%02X, timer0_cnt=%0d, timer0_zero=%b, stall=%b",
                 td_plus, dut.exec_pc, dut.trapped, dut.u_sbb07.u_csr_bank.core_status_wire, dut.u_sbb05.timer0_cnt, dut.timer0_zero, dut.u_sbb03.stall_req);
        $finish(1);
      end
      begin
        // Wait until TD+ is driven low by microcode init
        wait (td_plus === 1'b0);
        $display("  TD+ reached idle low at %0t ps. Waiting for NLP posedge...", $time);

        // Wait for rising edge of first NLP on TD+
        @(posedge td_plus);
        pulse_start = $time;
        @(negedge td_plus);
        pulse_end = $time;
      end
    join_any
    disable fork;

    pulse_width_ns = (pulse_end - pulse_start);
    $display("  [NLP] Detected Link Pulse on TD+: duration = %0.1f ns (%0d clocks)",
             pulse_width_ns, (pulse_end - pulse_start) / 25);

    if ((pulse_end - pulse_start) != 100) begin
      $display("FAIL: NLP pulse width is %0d ns, expected exactly 100 ns (4 clocks @ 40 MHz)!", (pulse_end - pulse_start));
      $finish(1);
    end
    $display("  [PASS] NLP pulse width is exactly 100.0 ns (4 clocks @ 40 MHz).");

    // Wait for second NLP pulse to confirm periodic beaconing
    @(posedge td_plus);
    $display("  [PASS] Periodic NLP beacon verified.");

    // ------------------------------------------------------------------------
    // Step 3: Carrier Sense Deferral on RD (Toggling Manchester & Static High)
    // ------------------------------------------------------------------------
    $display("[Step 4] Testing Carrier Sense Deferral (100 ns toggling Manchester RD & static RD -> defer TX)...");

    // Assert realistic 10 Mbps Manchester carrier on RD (toggling every 100 ns = 4 clocks)
    uio_in[2] = !wing_v3;
    repeat (4) @(posedge clk);
    uio_in[2] = wing_v3;
    repeat (4) @(posedge clk);

    // Queue 32-bit frame in TX FIFO while RD is actively toggling
    fork
      begin
        host_push_tx(32'h5555_5555);
      end
      begin : toggle_rd_during_push
        integer tc;
        for (tc = 0; tc < 45; tc = tc + 1) begin
          uio_in[2] = ~uio_in[2];
          repeat (4) @(posedge clk);
        end
      end
    join

    // Continue toggling RD every 100 ns (4 clocks) for 200 clocks (50 half-periods):
    // verify DUT defers and does NOT transmit on TD+ even when RD is low half the time
    begin : toggle_rd_defer
      integer td_cnt;
      for (td_cnt = 0; td_cnt < 50; td_cnt = td_cnt + 1) begin
        uio_in[2] = ~uio_in[2];
        repeat (4) @(posedge clk);
        if (dut.tx_frame_busy) begin
          $display("FAIL: DUT transmitted while toggling RD carrier was active! Deferral failed.");
          $finish(1);
        end
      end
    end
    $display("  [PASS] Toggling RD (100 ns square wave) carrier sense deferral verified.");

    // Also verify static RD deferral for 100 clocks
    uio_in[2] = !wing_v3;
    repeat (100) @(posedge clk);
    if (dut.tx_frame_busy) begin
      $display("FAIL: DUT transmitted while RD carrier was active! Deferral failed.");
      $finish(1);
    end
    $display("  [PASS] Carrier sense deferral verified: DUT deferred while RD was active.");

    // ------------------------------------------------------------------------
    // Step 5: Clean Transmission, TP_IDL & 9.6 us IFG Measurement
    // ------------------------------------------------------------------------
    $display("[Step 5] Releasing RD -> executing clean frame transmission & TP_IDL...");

    // Release RD (line goes idle)
    t_rd_release = $time;
    uio_in[2] = wing_v3;

    // Measure non-blocking transmission start latency (includes ~2-bit-time = 200 ns carrier-sense window)
    wait (dut.tx_frame_busy);
    tx_latency_ns = ($time - t_rd_release);
    $display("  [TX] Frame transmission started on TD+ (latency = %0.1f ns / %0d clocks).",
             tx_latency_ns, tx_latency_ns / 25);
    if (tx_latency_ns > 750) begin
      $display("FAIL: Transmit start latency %0.1f ns is too high (core blocked on link pulse)!", tx_latency_ns);
      $finish(1);
    end
    $display("  [PASS] Non-blocking transmit start verified (< 750 ns including 2-bit-time deferral check).");

    // Wait until transmission completes
    if (wing_mode) begin
      repeat (4) @(negedge clk);
      if (wing_active !== 1'b1) $fatal(1, "Wing TX_ACTIVE missing during Manchester data");
    end
    wait (!dut.tx_frame_busy);

    // Wait for the TP_IDL high level on TD+
    @(posedge td_plus);
    pulse_start = $time;
    @(negedge td_plus);
    pulse_end = $time;
    if (wing_mode && wing_active !== 1'b0) $fatal(1, "Wing driver active after TP_IDL");
    pulse_width_ns = (pulse_end - pulse_start);
    $display("  [TP_IDL] Measured TP_IDL delimiter duration = %0.1f ns (%0d clocks)",
             pulse_width_ns, (pulse_end - pulse_start) / 25);
    if ((pulse_end - pulse_start) < 250) begin
      $display("FAIL: TP_IDL delimiter duration %0.1f ns below the 250 ns minimum!", pulse_width_ns);
      $finish(1);
    end
    // Upper bound: 550 ns has no cited source in the repo yet (IEEE 802.3
    // Clause 14 to be checked), so it is reported, not enforced.
    if ((pulse_end - pulse_start) > 550)
      $display("  WARN: TP_IDL delimiter duration %0.1f ns above 550 ns (unsourced bound, not enforced)", pulse_width_ns);
    $display("  [PASS] TP_IDL delimiter duration >= 250 ns (%0.1f ns / %0d clocks).",
             pulse_width_ns, (pulse_end - pulse_start) / 25);

    // Measure Inter-Frame Gap (IFG): exactly 9.6 us from TP_IDL end to Host IRQ assertion
    ifg_start = pulse_end;
    wait (dut.u_sbb07.u_csr_bank.csr_irq_status[4] == 1'b1);
    ifg_duration_ns = ($time - ifg_start);
    $display("  [IFG] Measured clean frame Inter-Frame Gap duration = %0.1f ns (%0d clocks)",
             ifg_duration_ns, ifg_duration_ns / 25);
    if (ifg_duration_ns < 9500) begin
      $display("FAIL: Clean frame IFG duration %0.1f ns is less than 9.6 us (9600 ns)!", ifg_duration_ns);
      $finish(1);
    end
    $display("  [PASS] Clean frame IFG verified: >= 9.6 us (%0.1f ns / %0d clocks).",
             ifg_duration_ns, ifg_duration_ns / 25);

    host_read_csr(CSR_IRQ_STATUS, irq_status);
    $display("  [IRQ] CSR_IRQ_STATUS = 0x%02X (bit 4 ucode_irq = %b)", irq_status, irq_status[4]);
    if (irq_status[4] !== 1'b1) begin
      $display("FAIL: Host IRQ was not asserted upon frame completion!");
      $finish(1);
    end
    $display("  [PASS] Clean frame transmission, TP_IDL and 9.6 us IFG completed with Host IRQ assertion.");

    // Link pulses must resume on their own after a clean frame (CH0 back on the glitch generator)
    begin : nlp_after_frame
      integer kk;
      reg seen_nlp;
      seen_nlp = 1'b0;
      for (kk = 0; kk < 2000 && !seen_nlp; kk = kk + 1) begin
        @(posedge clk);
        if (td_plus === 1'b1) seen_nlp = 1'b1;
      end
      if (!seen_nlp) begin
        $display("FAIL: no NLP pulse after a clean frame (CH0 not returned to the glitch generator)");
        $finish(1);
      end
      $display("  [PASS] Link pulses resumed after clean frame.");
    end

    // Clear IRQ status (W1C)
    host_write_csr(CSR_IRQ_STATUS, 8'h10);

    // ------------------------------------------------------------------------
    // Step 5b: Partner Normal Link Pulse (NLP) Arriving Mid-Transmit
    //          (Single 100 ns pulse on RD must NOT trigger false collision!)
    // ------------------------------------------------------------------------
    $display("[Step 5b] Testing Partner 100 ns NLP Link Pulse on RD Mid-Transmit (no false collision)...");

    host_push_tx(32'h5555_5555);
    wait (dut.tx_frame_busy);
    repeat (20) @(posedge clk);

    // Inject a single 100 ns (4-clock) Normal Link Pulse on RD mid-frame
    uio_in[2] = !wing_v3;
    repeat (4) @(posedge clk);
    uio_in[2] = wing_v3;

    // Verify TX serializer is NOT aborted (CSR_TX_SHIFTER_CTRL stays nonzero) while frame finishes
    while (dut.tx_frame_busy) begin
      @(posedge clk);
      if (dut.u_sbb07.u_csr_bank.csr_tx_shifter_ctrl == 8'h00) begin
        $display("FAIL: Single 100 ns partner NLP link pulse on RD triggered a false collision abort!");
        $finish(1);
      end
    end

    // Wait for clean frame completion IRQ after TP_IDL + 9.6 us IFG
    wait (dut.u_sbb07.u_csr_bank.csr_irq_status[4] == 1'b1);
    host_read_csr(CSR_IRQ_STATUS, irq_status);
    host_write_csr(CSR_IRQ_STATUS, 8'h10);
    $display("  [PASS] Partner 100 ns NLP link pulse mid-transmit ignored; frame completed cleanly.");

    // ------------------------------------------------------------------------
    // Step 6: In-flight Collision Detection, 32-bit Jam & Jam IFG Measurement
    // ------------------------------------------------------------------------
    $display("[Step 6] Testing In-flight Collision Detection on RD (toggling carrier), 32-bit Jam & IFG...");

    // Arm TX frame busy edge tracker (verifies no spurious retransmission of stale FIFO words)
    check_tx_busy = 1'b1;
    tx_busy_rising_edges = 0;

    // Queue a 2-word frame
    host_push_tx(32'h5555_5555);
    host_push_tx(32'hD555_5555);

    // Wait until transmission is actively running on the wire
    wait (dut.tx_frame_busy);
    repeat (20) @(posedge clk);
    $display("  [TX] Active transmission on TD+ detected. Injecting toggling Manchester collision on RD...");

    // INJECT COLLISION: remote partner transmits 100 ns toggling Manchester carrier on RD
    // Fast check: DUT must enter collision handler and abort shifter within 100 clocks of RD carrier
    fork
      begin : drive_rd_collision
        integer col_k;
        integer col_w;
        for (col_k = 0; col_k < 30; col_k = col_k + 1) begin
          uio_in[2] = ~uio_in[2];
          for (col_w = 0; col_w < 4; col_w = col_w + 1) @(posedge clk);
        end
      end
      begin
        wait (dut.u_sbb07.u_csr_bank.csr_tx_shifter_ctrl == 8'h00);
      end
      begin : wait_col_timeout
        integer to_k;
        for (to_k = 0; to_k < 100; to_k = to_k + 1) @(posedge clk);
        $display("FAIL: DUT did not enter collision trap within 100 clocks of RD carrier (exec_pc=0x%02X)!", dut.exec_pc);
        $finish(1);
      end
    join_any
    disable fork;
    $display("  [Collision] Collision injected on RD. DUT entered collision trap and aborted shifter (exec_pc=0x%02X).", dut.exec_pc);

    // Release RD
    uio_in[2] = wing_v3;

    // Count Jam pulses on TD+: exactly 16 high pulses of 100 ns = 32 bits alternating pattern
    begin : count_jam_pulses
      integer jam_pulse_count;
      time jam_start_time, jam_end_time;
      real jam_dur_ns;
      jam_start_time = $time;
      for (jam_pulse_count = 0; jam_pulse_count < 16; jam_pulse_count = jam_pulse_count + 1) begin
        fork
          begin
            @(posedge td_plus);
            @(negedge td_plus);
            if (wing_mode && wing_active !== 1'b1) $fatal(1, "Wing jam negative leg disabled");
            jam_end_time = $time;
          end
          begin
            #600; // Each pulse is 200 ns total; 600 ns timeout per pulse
            $display("FAIL: Jam pulse %0d timed out (jam shortened or aborted prematurely)!", jam_pulse_count);
            $finish(1);
          end
        join_any
        disable fork;
      end
      // Verify no extra 17th pulse is emitted before shifter restore
      repeat (10) @(posedge clk);
      if (td_plus !== 1'b0) begin
        $display("FAIL: TD+ remained high or emitted spurious pulse after 16th Jam bit!");
        $finish(1);
      end
      jam_dur_ns = jam_end_time - jam_start_time;
      $display("  [Jam] Verified 16 Jam pulses (32 bits), duration = %0.1f ns (%0d clocks)",
               jam_dur_ns, jam_dur_ns / 25);
      $display("  [PASS] 32-bit Jam sequence verified (16 pulses = 32 bits @ 100 ns/bit = 3.2 us).");
    end

    // Measure Jam IFG: exactly 9.6 us from Jam completion to Host IRQ assertion
    jam_ifg_start = $time;
    wait (dut.u_sbb07.u_csr_bank.csr_irq_status[4] == 1'b1);
    jam_ifg_dur_ns = ($time - jam_ifg_start);
    $display("  [Jam IFG] Measured Jam Inter-Frame Gap duration = %0.1f ns (%0d clocks)",
             jam_ifg_dur_ns, jam_ifg_dur_ns / 25);
    if (jam_ifg_dur_ns < 9500) begin
      $display("FAIL: Jam IFG duration %0.1f ns is less than 9.6 us (9600 ns)!", jam_ifg_dur_ns);
      $finish(1);
    end
    $display("  [PASS] Jam IFG verified: >= 9.6 us (%0.1f ns / %0d clocks).",
             jam_ifg_dur_ns, jam_ifg_dur_ns / 25);

    // Check IRQ status: bit 4 must be asserted (ucode_irq from collision trap!)
    host_read_csr(CSR_IRQ_STATUS, irq_status);
    $display("  [IRQ] CSR_IRQ_STATUS after collision = 0x%02X (bit 4 ucode_irq = %b)", irq_status, irq_status[4]);
    if (irq_status[4] !== 1'b1) begin
      $display("FAIL: Host IRQ was not asserted upon collision detection!");
      $finish(1);
    end
    $display("  [PASS] In-flight collision detected, 32-bit Jam transmitted, and Host IRQ signaled for backoff.");

    // Clear IRQ status (W1C)
    host_write_csr(CSR_IRQ_STATUS, 8'h10);

    // ------------------------------------------------------------------------
    // Step 7: Recovery after collision (core returns to idle, TX path usable)
    // ------------------------------------------------------------------------
    $display("[Step 7] Checking recovery after collision (TX idle, FIFO drained, NLP resumes)...");
    repeat (600) @(posedge clk);
    if (dut.tx_frame_busy || !dut.tx_fifo_empty) begin
      $display("FAIL: after collision tx_frame_busy=%b tx_fifo_empty=%b (stale word retransmitted or TX wedged), exec_pc=0x%02X",
               dut.tx_frame_busy, dut.tx_fifo_empty, dut.exec_pc);
      $finish(1);
    end

    // Verify that NO second frame was transmitted after collision (TX FIFO was drained)
    if (tx_busy_rising_edges != 1) begin
      $display("FAIL: Expected exactly 1 tx_frame_busy rising edge across collision and recovery, but saw %0d (stale packet retransmitted!)",
               tx_busy_rising_edges);
      $finish(1);
    end
    $display("  [PASS] Stale packet drop verified: exactly 1 transmission attempt seen (no retransmission of unpopped FIFO words).");

    begin : wait_nlp
      integer k;
      reg seen;
      seen = 1'b0;
      for (k = 0; k < 2000 && !seen; k = k + 1) begin
        @(posedge clk);
        if (td_plus === 1'b1) seen = 1'b1;
      end
      if (!seen) begin
        $display("FAIL: no NLP pulse after collision recovery");
        $finish(1);
      end
    end
    $display("  [PASS] Core back in idle after collision (FIFO drained, NLP resumed).");

    // ------------------------------------------------------------------------
    // Step 8: Bit-Exact IEEE 802.3 Manchester Waveform Check on 0xCAFE_BABE
    //         (Catches missing line_mod_en; 0x5555_5555 aliases NRZ & Manchester)
    // ------------------------------------------------------------------------
    $display("[Step 8] Verifying IEEE 802.3 Manchester encoding on non-0x55555555 payload (0xCAFEBABE)...");
    check_tx_busy = 1'b0;
    host_write_csr(CSR_IRQ_STATUS, 8'h10);
    begin : check_manchester_cafebabe
      logic [31:0] payload;
      integer bit_idx, half_mism;
      reg h0, h1, exp_h0, exp_h1;
      payload = 32'hCAFE_BABE;
      half_mism = 0;

      fork
        host_push_tx(payload);
        begin
          wait (dut.tx_frame_busy);
          // Check both 25 ns clocks of every half-bit without resynchronizing
          // to the DUT timer. The first pad sample follows the load by one clock.
          for (bit_idx = 0; bit_idx < 32; bit_idx++) begin
            exp_h0 = ~payload[bit_idx];
            exp_h1 = payload[bit_idx];
            repeat (2) begin
              @(posedge clk); #1;
              h0 = td_plus;
              if (h0 !== exp_h0) begin
                $display("  [FAIL] Manchester bit %0d first half got %b expected %b", bit_idx, h0, exp_h0);
                half_mism = half_mism + 1;
              end
            end
            repeat (2) begin
              @(posedge clk); #1;
              h1 = td_plus;
              if (h1 !== exp_h1) begin
                $display("  [FAIL] Manchester bit %0d second half got %b expected %b", bit_idx, h1, exp_h1);
                half_mism = half_mism + 1;
              end
            end
          end
        end
      join

      if (half_mism != 0) begin
        $display("FAIL: 0xCAFEBABE Manchester waveform had %0d bit mismatches (line_mod_en missing?)", half_mism);
        $finish(1);
      end
      wait (dut.u_sbb07.u_csr_bank.csr_irq_status[4] == 1'b1);
      host_write_csr(CSR_IRQ_STATUS, 8'h10);
      $display("  [PASS] 0xCAFEBABE verified bit-exact across IEEE 802.3 Manchester half-bits (0 mismatches).");
    end

    // Exercise the receive engine while the Ethernet program polls for TX.
    // CRC-32 serial polynomial and unreflected residue (bit-reversed DEBB20E3).
    host_write_csr(CSR_TIMER1_RELOAD_LO, 4);
    host_write_csr(CSR_TIMER1_RELOAD_HI, 0);
    host_write_csr(CSR_DESER_IN_PIN, 2);
    host_write_csr(CSR_RX_FRAME_LEN, 0);
    host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h52);
    host_write_csr(CSR_CRC_CONFIG, 8'h1f);
    host_write_csr(CSR_CRC_POLY_B0, 8'hb7);
    host_write_csr(CSR_CRC_POLY_B1, 8'h1d);
    host_write_csr(CSR_CRC_POLY_B2, 8'hc1);
    host_write_csr(CSR_CRC_POLY_B3, 8'h04);
    for (int b = 0; b < 4; b++) host_write_csr(CSR_CRC_SEED_B0 + 7'(b), 8'hff);
    host_write_csr(CSR_CRC_EXPECT_B0, 8'h7b);
    host_write_csr(CSR_CRC_EXPECT_B1, 8'hdd);
    host_write_csr(CSR_CRC_EXPECT_B2, 8'h04);
    host_write_csr(CSR_CRC_EXPECT_B3, 8'hc7);
    host_write_csr(CSR_SYNC_PAT_LO, 8'hab);
    host_write_csr(CSR_SYNC_PAT_HI, 8'haa);
    host_write_csr(CSR_SYNC_CTRL, 8'h3f);
    host_write_csr(CSR_DMA_CTRL, 8'h03);
    begin : verify_arp
      logic [511:0] request;
      arp_request(0, request);
      arp_request(1, request);
      arp_request(0, request);
      arp_reply(request);
    end
    if (wing_v3) begin
      if (!armed) $fatal(1, "V3 Ethernet never armed");
      host_write_csr(CSR_CORE_CTRL, 8'h04);
      if (uio_oe[6]) $fatal(1, "V3 soft reset did not release PHY enable");
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      repeat (40) @(negedge clk);
      if (!armed) $fatal(1, "V3 did not re-arm after soft reset");
      @(negedge clk); #1;
      rst_n = 0;
      #1;
      if (uio_oe[6] || !uio_out[0]) $fatal(1, "V3 reset did not release PHY enable");
      repeat (3) @(negedge clk);
      $display("  [PASS] V3 host load, idle-low enable, differential ARP TX, soft and hard reset");
    end

    $display("\n==================================================================");
    $display("  REGRESS PASS: tb_eth_10baset");
    $display("==================================================================");
    $finish(0);
  end

endmodule
