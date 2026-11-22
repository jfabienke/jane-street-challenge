// ============================================================================
// File: sim/regress/tb_i2c_target.sv
// Description: Full-core regression bench for 7-Bit I2C Target (Responder)
//              with Hardware Address Comparator (sbb01_hft_filter) — Wave 3A (#30):
//              - Target 7-bit address = 0x50 (CSR_HFT_HASH_LO = 0x50)
//              - Step 1: Master sends non-matching address 0x33(W) -> Target NACKs
//                (SDA stays HIGH) and reports Layer-1 status 0x02!
//              - Step 2: Master sends matching address 0x50(W) + data 0xA7 ->
//                Target open-drain ACKs both, captures 0xA7 + status 0x10!
//              - Step 3: Master sends matching address 0x50(R) -> Target open-drain
//                ACKs and drives preloaded response byte 0xD7 + status 0x11!
//              - Verifies 0 open-drain violations across entire test.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_i2c_target;
  localparam int T_Q = 16; // Quarter-SCL period = 16 clocks (64 clks/SCL)

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  // Open-drain I2C bus (external pull-ups on SDA=uio[0], SCL=uio[1])
  reg mst_sda_low = 1'b0;
  reg mst_scl_low = 1'b0;
  wire tgt_sda_low = uio_oe[0] && !uio_out[0];
  wire sda_bus = (mst_sda_low || tgt_sda_low) ? 1'b0 : 1'b1;
  wire scl_bus = mst_scl_low ? 1'b0 : 1'b1;
  wire [7:0] uio_in = {6'h3F, scl_bus, sda_bus};

  wire mem_en, mem_we;
  wire [7:0] mem_addr;
  wire [63:0] mem_wdata;
  reg  [63:0] mem_rdata;
  reg  [63:0] sram [0:255];

  wire core_run, trapped, halted;
  wire [7:0] exec_pc;
  wire tx_serial_out, tx_frame_busy, tx_frame_done;

  int od_violations = 0;
  always @(posedge clk) begin
    if (rst_n && core_run && uio_oe[0] && uio_out[0]) od_violations <= od_violations + 1;
  end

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
        errors = errors + 1;
        $display("  [FAIL] %s", msg);
      end else begin
        $display("  [PASS] %s", msg);
      end
    end
  endtask

  task automatic i2c_start;
    begin
      mst_sda_low = 1'b0; mst_scl_low = 1'b0; repeat (T_Q) @(posedge clk);
      mst_sda_low = 1'b1; repeat (T_Q) @(posedge clk); // SDA falls while SCL=1
      mst_scl_low = 1'b1; repeat (T_Q) @(posedge clk);
    end
  endtask

  task automatic i2c_stop;
    begin
      mst_sda_low = 1'b1; mst_scl_low = 1'b1; repeat (T_Q) @(posedge clk);
      mst_scl_low = 1'b0; repeat (T_Q) @(posedge clk);
      mst_sda_low = 1'b0; repeat (2 * T_Q) @(posedge clk); // SDA rises while SCL=1
    end
  endtask

  task automatic i2c_write_byte(input logic [7:0] data, output bit acked);
    int b;
    begin
      for (b = 7; b >= 0; b = b - 1) begin
        mst_sda_low = ~data[b];
        repeat (T_Q) @(posedge clk);
        mst_scl_low = 1'b0; repeat (2 * T_Q) @(posedge clk);
        mst_scl_low = 1'b1; repeat (T_Q) @(posedge clk);
      end
      // 9th clock: release SDA and sample Target ACK
      mst_sda_low = 1'b0;
      repeat (T_Q) @(posedge clk);
      mst_scl_low = 1'b0; repeat (T_Q) @(posedge clk);
      acked = (sda_bus === 1'b0);
      repeat (T_Q) @(posedge clk);
      mst_scl_low = 1'b1; repeat (T_Q) @(posedge clk);
    end
  endtask

  task automatic i2c_read_byte(output logic [7:0] data);
    int b;
    begin
      data = 8'h00;
      mst_sda_low = 1'b0;
      for (b = 7; b >= 0; b = b - 1) begin
        repeat (T_Q) @(posedge clk);
        mst_scl_low = 1'b0; repeat (T_Q) @(posedge clk);
        data[b] = sda_bus;
        repeat (T_Q) @(posedge clk);
        mst_scl_low = 1'b1; repeat (T_Q) @(posedge clk);
      end
      // 9th clock: Master sends NACK (SDA=1)
      mst_sda_low = 1'b0;
      repeat (T_Q) @(posedge clk);
      mst_scl_low = 1'b0; repeat (2 * T_Q) @(posedge clk);
      mst_scl_low = 1'b1; repeat (T_Q) @(posedge clk);
    end
  endtask

  int i;
  bit ack_miss, ack_wr_addr, ack_wr_data, ack_rd_addr;
  logic [7:0] rd_byte;
  logic [31:0] r_addr, r_rw, r_data, st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_i2c_target: 7-Bit I2C Target with HW Address Match Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/i2c_target.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_CH0_OE_SRC, 8'h01);   // Open-drain safe before boot
    host_write_csr(CSR_HFT_HASH_LO, 8'h50);  // 7-bit I2C Target Address = 0x50
    host_write_csr(CSR_HFT_HASH_HI, 8'h00);
    host_write_csr(CSR_HFT_CFG, 8'h00);
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_push_tx({8'hD7, 24'h0});            // Preload Read response byte = 0xD7
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    // Step 1: Non-matching 7-bit address 0x33(W) -> Target must NACK & push status 0x02
    i2c_start();
    i2c_write_byte({7'h33, 1'b0}, ack_miss);
    i2c_stop();
    repeat (30) @(posedge clk);
    host_pop_rx_tagged(r_addr, is_st);
    host_pop_rx_tagged(st_word, is_st);
    check(!ack_miss && r_addr[6:0] == 7'h33 && is_st && st_word[31:24] == 8'h02,
          $sformatf("Non-matching addr 0x33 NACKed (ack=%0b, cap=0x%02X, st=0x%02X)", ack_miss, r_addr[6:0], st_word[31:24]));

    // Step 2: Matching 7-bit address 0x50(W) + Write data 0xA7 -> Target ACKs both!
    i2c_start();
    i2c_write_byte({7'h50, 1'b0}, ack_wr_addr);
    i2c_write_byte(8'hA7, ack_wr_data);
    i2c_stop();
    repeat (30) @(posedge clk);
    host_pop_rx_tagged(r_addr, is_st);
    host_pop_rx_tagged(r_rw, is_st);
    host_pop_rx_tagged(r_data, is_st);
    host_pop_rx_tagged(st_word, is_st);
    check(ack_wr_addr && ack_wr_data && r_addr[6:0] == 7'h50 && r_data[7:0] == 8'hA7 &&
          is_st && st_word[31:24] == 8'h10,
          $sformatf("Matching Write 0x50(W) -> 0x%02X ACKed (ack_a=%0b, ack_d=%0b, st=0x%02X)",
                    r_data[7:0], ack_wr_addr, ack_wr_data, st_word[31:24]));

    // Step 3: Matching 7-bit address 0x50(R) -> Target ACKs & drives 0xD7 open-drain!
    i2c_start();
    i2c_write_byte({7'h50, 1'b1}, ack_rd_addr);
    i2c_read_byte(rd_byte);
    i2c_stop();
    repeat (30) @(posedge clk);
    host_pop_rx_tagged(r_addr, is_st);
    host_pop_rx_tagged(r_rw, is_st);
    host_pop_rx_tagged(st_word, is_st);
    check(ack_rd_addr && rd_byte == 8'hD7 && is_st && st_word[31:24] == 8'h11,
          $sformatf("Matching Read 0x50(R) -> 0x%02X (ack=%0b, st=0x%02X)", rd_byte, ack_rd_addr, st_word[31:24]));
    check(od_violations == 0, $sformatf("Strict open-drain compliance on SDA (violations=%0d)", od_violations));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_i2c_target");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_i2c_target (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_i2c_target (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
