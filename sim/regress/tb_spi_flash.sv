// ============================================================================
// File: sim/regress/tb_spi_flash.sv
// Description: Self-checking regression testbench for 4-wire SPI Flash transactions
//              (JEDEC ID 0x9F and Read Data 0x03) using SBB-04 SPI clock generator
//              and proto-asm microcode engine.
// Target: PUYA P25Q64H / Winbond W25Qxx SPI Flash on Tang Nano 20K
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_spi_flash;

  reg clk;
  reg rst_n;
  reg [7:0] ui_in;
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

  // --------------------------------------------------------------------------
  // Clock & Reset Generation (50 MHz simulation clock)
  // --------------------------------------------------------------------------
  initial clk = 1'b0;
  always #10 clk = ~clk;

  // --------------------------------------------------------------------------
  // Asynchronous Microcode SRAM Model
  // --------------------------------------------------------------------------
  always @(posedge clk) begin
    if (mem_en && mem_we) sram[mem_addr] <= mem_wdata;
    if (mem_en)           mem_rdata      <= sram[mem_addr];
  end

  // --------------------------------------------------------------------------
  // DUT: proto_core
  // --------------------------------------------------------------------------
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

  // --------------------------------------------------------------------------
  // Host Interface Driver Tasks
  // --------------------------------------------------------------------------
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

  task automatic host_write_sram(input logic [7:0] addr, input logic [63:0] data);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000001, dummy);             // CMD_SRAM, RNW=0
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, addr[7:4]}, dummy);
      for (b = 0; b < 16; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, data[b*4 +: 4]}, dummy);
      end
    end
  endtask

  task automatic host_stream_tx_word(input logic [31:0] data);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000010, dummy);             // CMD_TX_FIFO
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, data[b*4 +: 4]}, dummy);
      end
    end
  endtask

  reg [2:0] dreq_sync = 3'b000;
  always @(posedge clk) dreq_sync <= {dreq_sync[1:0], uo_out[6]};

  logic [31:0] rx_words [0:15];
  task automatic rx_read_words(input int max_words, output int got);
    int w, b, waitc;
    logic [5:0] nib;
    begin
      got = 0;
      @(posedge clk); #1;
      host_beat(1'b1, 6'b000011, nib);               // CMD_RX_FIFO header
      for (w = 0; w < max_words; w = w + 1) begin
        waitc = 0;
        while (!dreq_sync[2] && waitc < 500) begin @(posedge clk); #1; waitc = waitc + 1; end
        if (!dreq_sync[2]) begin
          w = max_words;
        end else begin
          for (b = 0; b < 8; b = b + 1) begin
            ui_in = {1'b1, 1'b0, 6'b000000};
            repeat (4) @(posedge clk); #1;
            nib = uo_out[5:0];
            rx_words[w][b*4 +: 4] = nib[3:0];
            ui_in[7] = 1'b0;
            repeat (4) @(posedge clk); #1;
          end
          got = got + 1;
        end
      end
    end
  endtask

  // --------------------------------------------------------------------------
  // Behavioral SPI Flash Model (PUYA P25Q64H / Winbond W25Qxx)
  // Pinout: CS# = uio[6], SCK = uio[4], MOSI = uio[0], MISO = uio[5]
  // --------------------------------------------------------------------------
  wire cs_n = uio_oe[6] ? uio_out[6] : 1'b1;
  wire sck  = uio_out[4];
  wire mosi = uio_out[0];

  reg [7:0] flash_mem [0:65535];
  reg [7:0] sh_in;
  reg [7:0] sh_out;
  reg [2:0] bit_cnt;
  reg [7:0] flash_cmd;
  reg [23:0] flash_addr;
  int byte_idx;

  wire miso_val = cs_n ? 1'b0 : sh_out[7];

  logic event_pin = 0;
  assign uio_in[7:6] = {event_pin, 1'b1};
  assign uio_in[5]   = miso_val;
  assign uio_in[4]   = sck;
  assign uio_in[3:1] = 3'b111;
  assign uio_in[0]   = mosi;

  initial begin
    int m;
    for (m = 0; m < 65536; m = m + 1) flash_mem[m] = 8'h00;
    flash_mem[16'h1000] = 8'hDE;
    flash_mem[16'h1001] = 8'hAD;
    flash_mem[16'h1002] = 8'hBE;
    flash_mem[16'h1003] = 8'hEF;
  end

  // SPI Flash input shift on rising edge of SCK
  always @(posedge sck or posedge cs_n) begin
    if (cs_n) begin
      bit_cnt    <= 3'd0;
      byte_idx   <= 0;
      sh_in      <= 8'h00;
      flash_cmd  <= 8'h00;
      flash_addr <= 24'h0;
    end else begin
      sh_in <= {sh_in[6:0], mosi};
      if (bit_cnt == 3'd7) begin
        bit_cnt <= 3'd0;
        if (byte_idx == 0) begin
          flash_cmd <= {sh_in[6:0], mosi};
        end else if (byte_idx == 1) begin
          flash_addr[23:16] <= {sh_in[6:0], mosi};
        end else if (byte_idx == 2) begin
          flash_addr[15:8] <= {sh_in[6:0], mosi};
        end else if (byte_idx == 3) begin
          flash_addr[7:0] <= {sh_in[6:0], mosi};
        end
        byte_idx <= byte_idx + 1;
      end else begin
        bit_cnt <= bit_cnt + 3'd1;
      end
    end
  end

  // SPI Flash output shift on falling edge of SCK
  always @(negedge sck or posedge cs_n) begin
    if (cs_n) begin
      sh_out <= 8'h00;
    end else begin
      if (bit_cnt == 3'd0) begin
        // Byte transition on falling edge following 8th rising edge
        if (flash_cmd == 8'h9F) begin
          case (byte_idx)
            1: sh_out <= 8'h85; // PUYA Manufacturer ID
            2: sh_out <= 8'h60; // Memory Type (SPI NOR)
            3: sh_out <= 8'h17; // Capacity 64Mbit
            default: sh_out <= 8'h00;
          endcase
        end else if (flash_cmd == 8'h03) begin
          if (byte_idx >= 4) begin
            sh_out <= flash_mem[(flash_addr + (byte_idx - 4)) & 16'hFFFF];
          end else begin
            sh_out <= 8'h00;
          end
        end else begin
          sh_out <= 8'h00;
        end
      end else begin
        sh_out <= {sh_out[6:0], 1'b0};
      end
    end
  end

  // --------------------------------------------------------------------------
  // Main Verification Sequence
  // --------------------------------------------------------------------------
  int got_words;
  string uart_image;

  // Independent of the SPI sequencer. Mirror the free-running counter
  // from reset and read the captured timestamp over the public CSR bus.
  logic [31:0] ticks, event_tick, captured;
  always @(posedge clk) ticks <= rst_n ? ticks + 1 : 0;

  task automatic read_timestamp(output logic [31:0] stamp);
    logic [5:0] dummy, lo, hi;
    logic [7:0] addr;
    begin
      for (int k = 0; k < 4; k++) begin
        addr = CSR_TIMESTAMP_B0 + k;
        host_beat(1, 6'b100000, dummy);
        host_beat(1, {2'b00,addr[3:0]}, dummy);
        host_beat(1, {2'b01,addr[7:4]}, dummy);
        host_beat(0, 6'b000000, lo);
        host_beat(0, 6'b010000, hi);
        stamp[k*8 +: 8] = {hi[3:0], lo[3:0]};
      end
    end
  endtask

  // Optional scope scenario: use the same DUT, host bus and SRAM for both images.
  task automatic uart_before_spi(input string filename);
    reg [63:0] program_words [0:6];
    int i;
    begin
      $readmemh(filename, program_words);
      for (i = 0; i < 7; i++) host_write_sram(8'(i), program_words[i]);
      host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd16);
      host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h01);
      host_write_csr(CSR_TX_FRAME_LEN, 8'd10);
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      $display("[Scope UART] Sending A on pad 0");
      host_stream_tx_word(32'h282); // start, 0x41 LSB first, stop
      repeat (200) @(posedge clk);
      if (tx_frame_busy !== 1'b0 || uio_out[0] !== 1'b1)
        $fatal(1, "UART did not finish at idle");
      $display("[Scope reload] Pause at the UART polling loop with RUN clear");
      host_write_csr(CSR_CORE_CTRL, 8'h00);
      if (halted !== 1'b1 || core_run !== 1'b0)
        $fatal(1, "Core must be halted before replacing the UART image");
    end
  endtask

  initial begin
    $display("==================================================================");
    $display("  tb_spi_flash: 4-Wire SPI Flash Hardware Protocol Verification");
    $display("==================================================================");

    // Initial reset
    rst_n = 1'b0;
    ui_in = 8'h00;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk); #1;

    if ($value$plusargs("UART_IMAGE=%s", uart_image)) uart_before_spi(uart_image);

    // 1. Configure SBB-04 Crossbar and Timers for SPI Mode 0 Master
    $display("[Step 1] Configuring SBB-04 Crossbar, Timers, and Shifters for SPI Mode 0...");
    host_write_csr(CSR_IO_SPI_MODE, 8'd0);        // Mode 0 (CPOL=0, CPHA=0)
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd16);  // 16 clocks per bit
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER0_FRAC, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'd8);    // Mid-bit sample point (50% duty SCK)

    host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h05);   // Timer 0 clock, MSB first
    host_write_csr(CSR_TX_FRAME_LEN, 8'd8);       // 8 bits per frame
    host_write_csr(CSR_RX_FRAME_LEN, 8'd8);
    host_write_csr(CSR_DESER_IN_PIN, 8'd5);       // MISO on uio[5]
    host_write_csr(CSR_DMA_CTRL, 8'h03);          // DMA enable, dir = RX

    // SBB-04 Channel routing:
    // CH0 -> uio[0] MOSI (TX serializer)
    // CH1 -> uio[4] SCK  (SPI clock)
    // CH2 -> uio[6] CS#  (Pin latch)
    host_write_csr(CSR_CH1_OUT_SRC, 8'd5);        // SPI clock
    host_write_csr(CSR_CH1_OE_SRC, 8'd4);         // Fixed output
    host_write_csr(CSR_IO_CROSSBAR_CH1, 8'd4);

    host_write_csr(CSR_CH2_OUT_SRC, 8'd0);        // Pin latch
    host_write_csr(CSR_CH2_OE_SRC, 8'd0);
    host_write_csr(CSR_IO_CROSSBAR_CH2, 8'd6);

    // 2. Load spi_flash.pasm microcode into SRAM
    $display("[Step 2] Loading spi_flash.pasm microcode into SRAM...");
    begin : load_ucode
      reg [63:0] ucode_rom [0:255];
      int u;
      for (u = 0; u < 256; u = u + 1) ucode_rom[u] = 64'd0;
      $readmemh("../compiler/proto-asm/examples/spi_flash.hex", ucode_rom);
      for (u = 0; u < 13; u = u + 1) begin
        host_write_sram(8'(u), ucode_rom[u]);
      end
    end

    // Settle SCK pad at CPOL before arming RX shifter
    repeat (20) @(posedge clk); #1;
    host_write_csr(CSR_SHIFT_CLK_PIN, 8'h04);     // SCK on uio[4], rising edge sampling
    host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h17);   // External clock, MSB first, auto-push

    host_write_csr(CSR_COND_PIN_SEL, 7);
    host_write_csr(CSR_TIMESTAMP_CFG, 8'h04); // rising edge on independent pad 7
    read_timestamp(captured);
    if (captured !== 0) $fatal(1, "Stale timestamp before SPI transfer");

    // Clear IRQ status and start core
    host_write_csr(CSR_IRQ_STATUS, 8'hFF);
    host_write_csr(CSR_CORE_CTRL, 8'h01);         // RUN
    repeat (20) @(posedge clk); #1;

    // Verify initial idle line states
    if (uio_out[4] !== 1'b0) begin
      $display("FAIL: SCK idle state is not low (CPOL=0)!"); $finish(1);
    end
    if (uio_oe[6] !== 1'b0) begin
      $display("FAIL: CS# idle state is not high-Z / unasserted!"); $finish(1);
    end

    // 3. Test JEDEC ID Transaction (Command 0x9F + 3 dummy bytes)
    $display("[Step 3] Executing JEDEC ID Query (0x9F)...");
    fork
      begin : async_event
        @(negedge cs_n);
        repeat (5) @(posedge sck);
        @(negedge clk); #2;
        if (cs_n !== 0 || uio_oe[7] !== 0) $fatal(1, "Expected spare input during SPI");
        event_tick = ticks;
        event_pin = 1;
        repeat (4) @(negedge clk);
        event_pin = 0;
        if (cs_n !== 0) $fatal(1, "Event missed JEDEC transfer");
      end
      begin : spi_burst
        host_stream_tx_word({8'h9F, 24'h0});
        host_stream_tx_word({8'h00, 24'h0});
        host_stream_tx_word({8'h00, 24'h0});
        host_stream_tx_word({8'h00, 24'h0});
        repeat (800) @(posedge clk); #1;
      end
    join
    read_timestamp(captured);
    if (captured !== event_tick + 2)
      $fatal(1, "Timestamp %0d, expected synchronized rising edge %0d", captured, event_tick+2);
    $display("Concurrent SPI + pad 7 timestamp %0d (edge at %0d)", captured, event_tick);

    rx_read_words(4, got_words);
    if (got_words != 4) begin
      $display("FAIL: Expected 4 RX words for JEDEC ID, got %0d", got_words);
      $finish(1);
    end

    $display("      JEDEC ID Response: Cmd Echo=0x%02X, Mfr=0x%02X, Type=0x%02X, Capacity=0x%02X",
             rx_words[0][7:0], rx_words[1][7:0], rx_words[2][7:0], rx_words[3][7:0]);

    if (rx_words[1][7:0] !== 8'h85 || rx_words[2][7:0] !== 8'h60 || rx_words[3][7:0] !== 8'h17) begin
      $display("FAIL: JEDEC ID mismatch! Expected 85 60 17, got %02X %02X %02X",
               rx_words[1][7:0], rx_words[2][7:0], rx_words[3][7:0]);
      $finish(1);
    end

    // Verify CS# released high after burst
    repeat (20) @(posedge clk); #1;
    if (uio_oe[6] !== 1'b0) begin
      $display("FAIL: CS# was not released high after JEDEC burst!");
      $finish(1);
    end

    // 4. Test Flash Read Data Transaction (Command 0x03, Address 0x001000, 4 data bytes)
    $display("[Step 4] Executing Flash Read Data from Address 0x001000 (0x03)...");
    host_stream_tx_word({8'h03, 24'h0});         // Word 0: Command 0x03
    host_stream_tx_word({8'h00, 24'h0});         // Word 1: Addr[23:16]
    host_stream_tx_word({8'h10, 24'h0});         // Word 2: Addr[15:8]
    host_stream_tx_word({8'h00, 24'h0});         // Word 3: Addr[7:0]

    // While byte 0 is being serialized (128 clocks), wait ~80 clocks
    repeat (80) @(posedge clk);

    // Read echo 0 (~72 clocks) and queue Dummy 0 (~64 clocks) in lockstep
    rx_read_words(1, got_words);                 // Drain echo 0 (0x03)
    host_stream_tx_word({8'h00, 24'h0});         // Word 4: Dummy 0 -> Data 0 (0xDE)

    rx_read_words(1, got_words);                 // Drain echo 1 (0x00)
    host_stream_tx_word({8'h00, 24'h0});         // Word 5: Dummy 1 -> Data 1 (0xAD)

    rx_read_words(1, got_words);                 // Drain echo 2 (0x10)
    host_stream_tx_word({8'h00, 24'h0});         // Word 6: Dummy 2 -> Data 2 (0xBE)

    rx_read_words(1, got_words);                 // Drain echo 3 (0x00)
    host_stream_tx_word({8'h00, 24'h0});         // Word 7: Dummy 3 -> Data 3 (0xEF)

    // Wait for all 4 dummy words to complete on wire
    repeat (600) @(posedge clk); #1;

    rx_read_words(4, got_words);
    if (got_words != 4) begin
      $display("FAIL: Expected 4 payload RX words for Read Data, got %0d", got_words);
      $finish(1);
    end

    $display("      Flash Read Payload: 0x%02X 0x%02X 0x%02X 0x%02X (Expected: 0xDE 0xAD 0xBE 0xEF)",
             rx_words[0][7:0], rx_words[1][7:0], rx_words[2][7:0], rx_words[3][7:0]);

    if (rx_words[0][7:0] !== 8'hDE || rx_words[1][7:0] !== 8'hAD ||
        rx_words[2][7:0] !== 8'hBE || rx_words[3][7:0] !== 8'hEF) begin
      $display("FAIL: Read data payload mismatch!");
      $finish(1);
    end

    // Verify CS# released high after burst
    repeat (20) @(posedge clk); #1;
    if (uio_oe[6] !== 1'b0) begin
      $display("FAIL: CS# was not released high after transaction burst!");
      $finish(1);
    end

    $display("\n==================================================================");
    $display("  REGRESS PASS: tb_spi_flash");
    $display("==================================================================");
    $finish(0);
  end

endmodule
