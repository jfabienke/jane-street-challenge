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
    output reg         boot_read_next,
    output wire        sram_boot_active,
    output wire [63:0] boot_wdata,
    input  wire [63:0] sram_read_word,

    // FIFO streaming interface
    output reg         tx_fifo_push,
    output wire [31:0] tx_fifo_wdata,
    output reg         rx_fifo_pop,
    input  wire [31:0] rx_fifo_rdata,
    input  wire        rx_fifo_is_status,

    // Flow-control / IRQ bookkeeping (formal/tla findings F1, F2)
    output wire        host_csr_rd_take,  // this edge loads csr_read_snapshot from host_csr_raddr
    output wire        tx_word_open,      // a CMD_TX_FIFO word is being assembled or pushed
    output wire        rx_word_open       // a CMD_RX_FIFO word is being read and is not yet popped
);

  // Command type encodings (SBB-07 §2.2)
  localparam [4:0] CMD_CSR     = 5'b00000;
  localparam [4:0] CMD_SRAM    = 5'b00001;
  localparam [4:0] CMD_TX_FIFO = 5'b00010;
  localparam [4:0] CMD_RX_FIFO = 5'b00011;

  // 2-stage input synchronizers + 1-cycle skew protection delay
  reg [7:0] ui_sync0;
  reg [7:0] ui_sync1;
  reg [7:0] ui_sync2;
  reg       strobe_rise_d;
  reg       strobe_fall_d;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ui_sync0      <= 8'h00;
      ui_sync1      <= 8'h00;
      ui_sync2      <= 8'h00;
      strobe_rise_d <= 1'b0;
      strobe_fall_d <= 1'b0;
    end else begin
      ui_sync0      <= ui_in;
      ui_sync1      <= ui_sync0;
      ui_sync2      <= ui_sync1;
      strobe_rise_d <= (ui_sync1[7] & ~ui_sync2[7]);
      strobe_fall_d <= (~ui_sync1[7] & ui_sync2[7]);
    end
  end

  // Strobe edge detection (strobe_rise and strobe_fall both delayed 1 cycle for symmetric pulse matching)
  wire strobe_rise = strobe_rise_d;
  wire strobe_fall = strobe_fall_d;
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

  // Intermediate assembly buffers and atomic read snapshot
  reg [3:0]  csr_wbuf;
  reg [63:0] sram_wbuf;
  reg [31:0] tx_wbuf;
  reg [7:0]  csr_read_snapshot;

  assign boot_wdata       = sram_wbuf;
  assign tx_fifo_wdata    = tx_wbuf;
  assign host_csr_raddr   = target_addr[6:0];
  assign boot_target_pc   = target_addr;
  assign sram_boot_active = (state != ST_IDLE) && (cmd_type == CMD_SRAM);

  // F1: the edge at which a CSR read latches its byte (strobe_fall branch below,
  // address phase or after the odd beat of an auto-incrementing read)
  assign host_csr_rd_take = strobe_fall && (state == ST_DATA_READ) && (cmd_type == CMD_CSR) &&
                            (host_cmd_data_n || beat_cnt[0]);
  // F2: a TX word occupies FIFO space from its first nibble until the push lands
  assign tx_word_open     = ((state == ST_DATA_WRITE) && (cmd_type == CMD_TX_FIFO) && (beat_cnt != 4'd0)) ||
                            tx_fifo_push;
  // RX reservation (mirror of F2): from the fall of beat 0 until the pop at
  // beat 7 takes effect, the word under read no longer counts as available.
  reg rx_popped;   // the word under read has been popped; cleared when beat_cnt returns to 0
  assign rx_word_open     = (state == ST_DATA_READ) && (cmd_type == CMD_RX_FIFO) &&
                            (beat_cnt != 4'd0) && !rx_popped;
  wire   rx_between_words = (state == ST_DATA_READ) && (cmd_type == CMD_RX_FIFO) &&
                            (beat_cnt == 4'd0) && !ui_sync0[7] && !ui_sync1[7] && !ui_sync2[7];

  // Combinational next egress nibble calculation
  function automatic [5:0] calc_egress_nibble(
      input logic [4:0]  c_type,
      input logic [3:0]  b_cnt,
      input logic [7:0]  csr_rd,
      input logic [31:0] rx_rd,
      input logic        rx_is_status,
      input logic [63:0] sram_rd
  );
    logic [1:0] tag;
    logic [3:0] nib;
    if (c_type == CMD_RX_FIFO) begin
      tag = {rx_is_status, b_cnt[0]};
    end else begin
      tag = {1'b0, b_cnt[0]};
    end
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

  // Synchronous framer state machine
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state             <= ST_IDLE;
      cmd_rnw           <= 1'b0;
      cmd_type          <= 5'd0;
      target_addr       <= 8'h00;
      beat_cnt          <= 4'd0;
      csr_wbuf          <= 4'd0;
      sram_wbuf         <= 64'd0;
      tx_wbuf           <= 32'd0;
      csr_read_snapshot <= 8'h00;
      uo_data_out       <= 6'd0;
      host_csr_we       <= 1'b0;
      host_csr_addr     <= 7'd0;
      host_csr_wdata    <= 8'd0;
      boot_set_addr     <= 1'b0;
      boot_word_valid   <= 1'b0;
      boot_read_next    <= 1'b0;
      tx_fifo_push      <= 1'b0;
      rx_fifo_pop       <= 1'b0;
      rx_popped         <= 1'b0;
    end else begin
      // Default single-cycle strobes deassert
      host_csr_we     <= 1'b0;
      boot_set_addr   <= 1'b0;
      boot_word_valid <= 1'b0;
      boot_read_next  <= 1'b0;
      tx_fifo_push    <= 1'b0;
      rx_fifo_pop     <= 1'b0;

      if (rx_fifo_pop)            rx_popped <= 1'b1;
      else if (beat_cnt == 4'd0)  rx_popped <= 1'b0;

      // Nibble 0 of the next RX word is registered at the fall of the previous
      // word's beat 7 (or of the CMD_RX_FIFO header). If the RX FIFO was empty
      // then, a word pushed later would be served with a stale nibble 0, so
      // keep refreshing it while the host is between words (strobe low, no
      // beat in progress). The fall branch below still takes precedence.
      if (rx_between_words) begin
        uo_data_out <= calc_egress_nibble(CMD_RX_FIFO, 4'd0, csr_read_snapshot, rx_fifo_rdata, rx_fifo_is_status, sram_read_word);
      end

      // ----------------------------------------------------------------------
      // Rising Edge of Host Strobe: Sample Inputs / Execute Writes
      // (Occurs 1 cycle after physical edge detection to protect against pad skew)
      // ----------------------------------------------------------------------
      if (strobe_rise) begin
        case (state)
          ST_IDLE: begin
            if (host_cmd_data_n && (host_payload[4:0] <= 5'b00011)) begin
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
            end
          end

          ST_ADDR_WAIT: begin
            if (host_cmd_data_n) begin
              if (host_payload[5:4] == 2'b00) begin
                // Mandatory Tag 00 for address low nibble
                target_addr[3:0] <= host_payload[3:0];
                target_addr[7:4] <= 4'h0;
                state            <= ST_ADDR_HI;
              end else if (host_payload[4:0] <= 5'b00011) begin
                // Abort and resynchronize to new command header
                cmd_rnw  <= host_payload[5];
                cmd_type <= host_payload[4:0];
                beat_cnt <= 4'd0;
                if (host_payload[4:0] == CMD_TX_FIFO) state <= ST_DATA_WRITE;
                else if (host_payload[4:0] == CMD_RX_FIFO) state <= ST_DATA_READ;
                else state <= ST_ADDR_WAIT;
              end else begin
                state <= ST_IDLE; // Tag mismatch aborts
              end
            end else begin
              state <= ST_IDLE;
            end
          end

          ST_ADDR_HI: begin
            if (host_cmd_data_n) begin
              if (host_payload[5:4] == 2'b01) begin
                // Mandatory Tag 01 for address high nibble
                target_addr[7:4] <= host_payload[3:0];
                if (cmd_type == CMD_SRAM) begin
                  boot_set_addr <= 1'b1;
                end
                beat_cnt <= 4'd0;
                if (cmd_rnw) begin
                  state <= ST_DATA_READ;
                end else begin
                  state <= ST_DATA_WRITE;
                end
              end else if (host_payload[4:0] <= 5'b00011) begin
                // Abort and resynchronize to new command header
                cmd_rnw  <= host_payload[5];
                cmd_type <= host_payload[4:0];
                beat_cnt <= 4'd0;
                if (host_payload[4:0] == CMD_TX_FIFO) state <= ST_DATA_WRITE;
                else if (host_payload[4:0] == CMD_RX_FIFO) state <= ST_DATA_READ;
                else state <= ST_ADDR_WAIT;
              end else begin
                state <= ST_IDLE; // Tag mismatch aborts
              end
            end else begin
              state <= ST_IDLE;
            end
          end

          ST_DATA_WRITE: begin
            if (host_cmd_data_n) begin
              // Command Re-synchronization: Abort write and start new command
              if (host_payload[4:0] <= 5'b00011) begin
                cmd_rnw  <= host_payload[5];
                cmd_type <= host_payload[4:0];
                beat_cnt <= 4'd0;
                if (host_payload[4:0] == CMD_TX_FIFO) state <= ST_DATA_WRITE;
                else if (host_payload[4:0] == CMD_RX_FIFO) state <= ST_DATA_READ;
                else state <= ST_ADDR_WAIT;
              end else begin
                state <= ST_IDLE;
              end
            end else begin
              // Check expected tag sequence: 00 for even beat, 01 for odd beat
              if (host_payload[5:4] == (beat_cnt[0] ? 2'b01 : 2'b00)) begin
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

                  default: state <= ST_IDLE;
                endcase
              end else begin
                state <= ST_IDLE; // Tag mismatch aborts
              end
            end
          end

          ST_DATA_READ: begin
            if (host_cmd_data_n) begin
              // Command Re-synchronization: next command or abort
              if (host_payload[4:0] <= 5'b00011) begin
                cmd_rnw  <= host_payload[5];
                cmd_type <= host_payload[4:0];
                beat_cnt <= 4'd0;
                if (host_payload[4:0] == CMD_TX_FIFO) state <= ST_DATA_WRITE;
                else if (host_payload[4:0] == CMD_RX_FIFO) state <= ST_DATA_READ;
                else state <= ST_ADDR_WAIT;
              end else begin
                state <= ST_IDLE;
              end
            end else begin
              // On the 8th beat of RX FIFO read, pulse pop
              if (cmd_type == CMD_RX_FIFO && beat_cnt == 4'd7) begin
                rx_fifo_pop <= 1'b1;
              end
              // On 2nd beat (beat_cnt == 1) of CSR read, advance target_addr so host_csr_rdata settles for next byte
              if (cmd_type == CMD_CSR && beat_cnt == 4'd1) begin
                target_addr <= target_addr + 8'd1;
              end
              // On 16th beat (beat_cnt == 15) of SRAM read, pre-increment target_addr and pulse boot_read_next
              // so synchronous SRAM macro addresses and reads word N+1 before strobe_fall
              if (cmd_type == CMD_SRAM && beat_cnt == 4'd15) begin
                target_addr    <= target_addr + 8'd1;
                boot_read_next <= 1'b1;
              end
            end
          end

          default: state <= ST_IDLE;
        endcase
      end

      // ----------------------------------------------------------------------
      // Falling Edge of Host Strobe: Advance Read Beats & Update Egress Data
      // (Data on uo_out[5:0] updates here and holds stable for whole next beat)
      // ----------------------------------------------------------------------
      if (strobe_fall) begin
        if (state == ST_DATA_READ) begin
          if (host_cmd_data_n) begin
            // Address phase just finished -> snapshot byte and drive Nibble 0
            beat_cnt          <= 4'd0;
            csr_read_snapshot <= host_csr_rdata;
            uo_data_out       <= calc_egress_nibble(cmd_type, 4'd0, host_csr_rdata, rx_fifo_rdata, rx_fifo_is_status, sram_read_word);
          end else begin
            // Read beat completed -> advance beat index and register next nibble
            case (cmd_type)
              CMD_CSR: begin
                if (!beat_cnt[0]) begin
                  beat_cnt    <= 4'd1;
                  uo_data_out <= calc_egress_nibble(CMD_CSR, 4'd1, csr_read_snapshot, rx_fifo_rdata, rx_fifo_is_status, sram_read_word);
                end else begin
                  beat_cnt          <= 4'd0;
                  csr_read_snapshot <= host_csr_rdata;
                  uo_data_out       <= calc_egress_nibble(CMD_CSR, 4'd0, host_csr_rdata, rx_fifo_rdata, rx_fifo_is_status, sram_read_word);
                end
              end

              CMD_RX_FIFO: begin
                if (beat_cnt == 4'd7) begin
                  beat_cnt    <= 4'd0;
                  uo_data_out <= calc_egress_nibble(CMD_RX_FIFO, 4'd0, csr_read_snapshot, rx_fifo_rdata, rx_fifo_is_status, sram_read_word);
                end else begin
                  beat_cnt    <= beat_cnt + 4'd1;
                  uo_data_out <= calc_egress_nibble(CMD_RX_FIFO, beat_cnt + 4'd1, csr_read_snapshot, rx_fifo_rdata, rx_fifo_is_status, sram_read_word);
                end
              end

              CMD_SRAM: begin
                if (beat_cnt == 4'd15) begin
                  beat_cnt    <= 4'd0;
                  uo_data_out <= calc_egress_nibble(CMD_SRAM, 4'd0, csr_read_snapshot, rx_fifo_rdata, rx_fifo_is_status, sram_read_word);
                end else begin
                  beat_cnt    <= beat_cnt + 4'd1;
                  uo_data_out <= calc_egress_nibble(CMD_SRAM, beat_cnt + 4'd1, csr_read_snapshot, rx_fifo_rdata, rx_fifo_is_status, sram_read_word);
                end
              end

              default: ;
            endcase
          end
        end else if (state == ST_ADDR_HI && host_cmd_data_n && cmd_rnw) begin
          // Preparing for ST_DATA_READ from high address nibble
          beat_cnt    <= 4'd0;
          uo_data_out <= calc_egress_nibble(cmd_type, 4'd0, host_csr_rdata, rx_fifo_rdata, rx_fifo_is_status, sram_read_word);
        end
      end
    end
  end

endmodule
