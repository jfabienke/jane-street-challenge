// ============================================================================
// File: rtl/sbb07_host/sbb07_framer.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-07 (DPU Bridge, Host Interface & CSR Subsystem)
// Description: Host bus transaction framer and nibble unpacker/packer.
//              - 2-stage input synchronizers on ui_in[7:0]
//              - Divided strobe edge detectors (>= 4 clock cycles/beat)
//              - Tagged 4-bit nibble unpacking/packing over ui_in[5:0] / uo_out[5:0]
//              - Command header decoding (CSR, SRAM bootload, TX/RX FIFO streaming)
//              - Registered read egress path held stable for the whole beat
// ============================================================================

`default_nettype none

import proto_pkg::*;
module sbb07_framer (
    input  wire        clk,
    input  wire        rst_n,

    // Pad frame inputs
    input  wire [7:0]  ui_in,
    // ui_in[7]: HOST_STROBE
    // ui_in[6]: HOST_CMD_DATA_N (1=Addr/Cmd, 0=Data)
    // ui_in[5:0]: HOST_PAYLOAD[5:0]

    // Pad frame data output
    output reg  [5:0]  uo_data_out,

    // CSR bank interface
    output reg         host_csr_we,
    output reg  [6:0]  host_csr_addr,
    output reg  [7:0]  host_csr_wdata,
    output wire [6:0]  host_csr_raddr,
    input  wire [7:0]  host_csr_rdata,

    // SRAM bootloader interface
    output reg         boot_set_addr,
    output wire [7:0]  boot_target_pc,
    output reg         boot_word_valid,
    output wire [63:0] boot_wdata,
    input  wire [63:0] sram_read_word,

    // FIFO streaming interface
    output reg         tx_fifo_push,
    output wire [31:0] tx_fifo_wdata,
    output reg         rx_fifo_pop,
    input  wire [31:0] rx_fifo_rdata
);

  // Command type encodings (SBB-07 §2.2)
  localparam [4:0] CMD_CSR     = 5'b00000;
  localparam [4:0] CMD_SRAM    = 5'b00001;
  localparam [4:0] CMD_TX_FIFO = 5'b00010;
  localparam [4:0] CMD_RX_FIFO = 5'b00011;

  // 2-stage input synchronizers
  reg [7:0] ui_sync0;
  reg [7:0] ui_sync1;
  reg [7:0] ui_sync2;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ui_sync0 <= 8'h00;
      ui_sync1 <= 8'h00;
      ui_sync2 <= 8'h00;
    end else begin
      ui_sync0 <= ui_in;
      ui_sync1 <= ui_sync0;
      ui_sync2 <= ui_sync1;
    end
  end

  // Strobe edge detection
  wire strobe_rise = ui_sync1[7] & ~ui_sync2[7];
  wire strobe_fall = ~ui_sync1[7] & ui_sync2[7];
  wire host_cmd_data_n = ui_sync1[6];
  wire [5:0] host_payload = ui_sync1[5:0];

  // Transaction state machine
  typedef enum logic [2:0] {
    ST_IDLE       = 3'b000,
    ST_ADDR_WAIT  = 3'b001,
    ST_ADDR_HI    = 3'b010,
    ST_DATA_WRITE = 3'b011,
    ST_DATA_READ  = 3'b100
  } framer_state_t;

  framer_state_t state;

  reg        cmd_rnw;
  reg [4:0]  cmd_type;
  reg [7:0]  target_addr;
  reg [3:0]  beat_cnt;

  // Intermediate assembly buffers
  reg [3:0]  csr_wbuf;
  reg [63:0] sram_wbuf;
  reg [31:0] tx_wbuf;

  assign boot_wdata     = sram_wbuf;
  assign tx_fifo_wdata  = tx_wbuf;
  assign host_csr_raddr = target_addr[6:0];
  assign boot_target_pc = target_addr;

  // Combinational next egress nibble calculation
  function automatic [5:0] calc_egress_nibble(
      input logic [4:0]  c_type,
      input logic [3:0]  b_cnt,
      input logic [7:0]  csr_rd,
      input logic [31:0] rx_rd,
      input logic [63:0] sram_rd
  );
    logic [1:0] tag;
    logic [3:0] nib;
    tag = b_cnt[0] ? 2'b01 : 2'b00;
    case (c_type)
      CMD_CSR: begin
        nib = b_cnt[0] ? csr_rd[7:4] : csr_rd[3:0];
      end
      CMD_RX_FIFO: begin
        nib = rx_rd[b_cnt[2:0]*4 +: 4];
      end
      CMD_SRAM: begin
        nib = sram_rd[b_cnt[3:0]*4 +: 4];
      end
      default: begin
        nib = 4'h0;
      end
    endcase
    calc_egress_nibble = {tag, nib};
  endfunction

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state           <= ST_IDLE;
      cmd_rnw         <= 1'b0;
      cmd_type        <= 5'd0;
      target_addr     <= 8'h00;
      beat_cnt        <= 4'd0;
      csr_wbuf        <= 4'd0;
      sram_wbuf       <= 64'd0;
      tx_wbuf         <= 32'd0;
      uo_data_out     <= 6'd0;
      host_csr_we     <= 1'b0;
      host_csr_addr   <= 7'd0;
      host_csr_wdata  <= 8'd0;
      boot_set_addr   <= 1'b0;
      boot_word_valid <= 1'b0;
      tx_fifo_push    <= 1'b0;
      rx_fifo_pop     <= 1'b0;
    end else begin
      // Default single-cycle strobes deassert
      host_csr_we     <= 1'b0;
      boot_set_addr   <= 1'b0;
      boot_word_valid <= 1'b0;
      tx_fifo_push    <= 1'b0;
      rx_fifo_pop     <= 1'b0;

      // ----------------------------------------------------------------------
      // Rising Edge of Host Strobe: Sample Inputs / Execute Writes
      // ----------------------------------------------------------------------
      if (strobe_rise) begin
        if (host_cmd_data_n) begin
          // Command / Address Phase
          if (state == ST_IDLE || state == ST_DATA_WRITE || state == ST_DATA_READ) begin
            cmd_rnw  <= host_payload[5];
            cmd_type <= host_payload[4:0];
            beat_cnt <= 4'd0;

            if (host_payload[4:0] == CMD_TX_FIFO) begin
              state <= ST_DATA_WRITE;
            end else if (host_payload[4:0] == CMD_RX_FIFO) begin
              state <= ST_DATA_READ;
            end else begin
              state <= ST_ADDR_WAIT;
            end
          end else if (state == ST_ADDR_WAIT) begin
            if (host_payload[5:4] == 2'b00) begin
              // Tagged Low Nibble of address
              target_addr[3:0] <= host_payload[3:0];
              target_addr[7:4] <= 4'h0;
              state            <= ST_ADDR_HI;
            end else begin
              // Untagged 1-beat address
              target_addr <= {2'b00, host_payload[5:0]};
              if (cmd_type == CMD_SRAM) begin
                boot_set_addr <= 1'b1;
              end
              beat_cnt <= 4'd0;
              if (cmd_rnw) state <= ST_DATA_READ;
              else         state <= ST_DATA_WRITE;
            end
          end else if (state == ST_ADDR_HI) begin
            target_addr[7:4] <= host_payload[3:0];
            if (cmd_type == CMD_SRAM) begin
              boot_set_addr <= 1'b1;
            end
            beat_cnt <= 4'd0;
            if (cmd_rnw) state <= ST_DATA_READ;
            else         state <= ST_DATA_WRITE;
          end
        end else begin
          // Data Phase (HOST_CMD_DATA_N == 0)
          if (state == ST_ADDR_WAIT || state == ST_ADDR_HI) begin
            if (cmd_type == CMD_SRAM) begin
              boot_set_addr <= 1'b1;
            end
            beat_cnt <= 4'd0;
            if (cmd_rnw) state <= ST_DATA_READ;
            else         state <= ST_DATA_WRITE;
          end

          if (state == ST_DATA_WRITE || (cmd_rnw == 1'b0 && (state == ST_ADDR_WAIT || state == ST_ADDR_HI))) begin
            // Host Write Streaming
            case (cmd_type)
              CMD_CSR: begin
                if (!beat_cnt[0]) begin
                  csr_wbuf <= host_payload[3:0];
                  beat_cnt <= 4'd1;
                end else begin
                  host_csr_we    <= 1'b1;
                  host_csr_addr  <= target_addr[6:0];
                  host_csr_wdata <= {host_payload[3:0], csr_wbuf};
                  target_addr    <= target_addr + 8'd1;
                  beat_cnt       <= 4'd0;
                end
              end

              CMD_SRAM: begin
                sram_wbuf[beat_cnt*4 +: 4] <= host_payload[3:0];
                if (beat_cnt == 4'd15) begin
                  boot_word_valid <= 1'b1;
                  beat_cnt        <= 4'd0;
                end else begin
                  beat_cnt        <= beat_cnt + 4'd1;
                end
              end

              CMD_TX_FIFO: begin
                tx_wbuf[beat_cnt*4 +: 4] <= host_payload[3:0];
                if (beat_cnt == 4'd7) begin
                  tx_fifo_push <= 1'b1;
                  beat_cnt     <= 4'd0;
                end else begin
                  beat_cnt     <= beat_cnt + 4'd1;
                end
              end

              default: ;
            endcase
          end else if (state == ST_DATA_READ) begin
            // On the 8th beat of RX FIFO read, pulse pop
            if (cmd_type == CMD_RX_FIFO && beat_cnt == 4'd7) begin
              rx_fifo_pop <= 1'b1;
            end
          end
        end
      end

      // ----------------------------------------------------------------------
      // Falling Edge of Host Strobe: Advance Read Beats & Update Egress Data
      // (Data on uo_out[5:0] is updated here and held stable for whole next beat)
      // ----------------------------------------------------------------------
      if (strobe_fall) begin
        if (state == ST_DATA_READ) begin
          if (host_cmd_data_n) begin
            // Address phase just finished -> drive Nibble 0 of target address
            beat_cnt    <= 4'd0;
            uo_data_out <= calc_egress_nibble(cmd_type, 4'd0, host_csr_rdata, rx_fifo_rdata, sram_read_word);
          end else begin
            // Read beat completed -> advance beat index and register next nibble
            case (cmd_type)
              CMD_CSR: begin
                if (!beat_cnt[0]) begin
                  beat_cnt    <= 4'd1;
                  uo_data_out <= calc_egress_nibble(CMD_CSR, 4'd1, host_csr_rdata, rx_fifo_rdata, sram_read_word);
                end else begin
                  beat_cnt    <= 4'd0;
                  target_addr <= target_addr + 8'd1;
                  uo_data_out <= calc_egress_nibble(CMD_CSR, 4'd0, host_csr_rdata, rx_fifo_rdata, sram_read_word);
                end
              end

              CMD_RX_FIFO: begin
                if (beat_cnt == 4'd7) begin
                  beat_cnt    <= 4'd0;
                  uo_data_out <= calc_egress_nibble(CMD_RX_FIFO, 4'd0, host_csr_rdata, rx_fifo_rdata, sram_read_word);
                end else begin
                  beat_cnt    <= beat_cnt + 4'd1;
                  uo_data_out <= calc_egress_nibble(CMD_RX_FIFO, beat_cnt + 4'd1, host_csr_rdata, rx_fifo_rdata, sram_read_word);
                end
              end

              CMD_SRAM: begin
                if (beat_cnt == 4'd15) begin
                  beat_cnt    <= 4'd0;
                  target_addr <= target_addr + 8'd1;
                  uo_data_out <= calc_egress_nibble(CMD_SRAM, 4'd0, host_csr_rdata, rx_fifo_rdata, sram_read_word);
                end else begin
                  beat_cnt    <= beat_cnt + 4'd1;
                  uo_data_out <= calc_egress_nibble(CMD_SRAM, beat_cnt + 4'd1, host_csr_rdata, rx_fifo_rdata, sram_read_word);
                end
              end

              default: ;
            endcase
          end
        end else if (state == ST_ADDR_HI && host_cmd_data_n && cmd_rnw) begin
          // Preparing for ST_DATA_READ from high address nibble
          beat_cnt    <= 4'd0;
          uo_data_out <= calc_egress_nibble(cmd_type, 4'd0, host_csr_rdata, rx_fifo_rdata, sram_read_word);
        end
      end
    end
  end

endmodule
