// ============================================================================
// File: fpga/rtl/fpga_spi_shim.sv
// Project: Jane Street Protocol Emulator (Tang Nano 20K Bring-Up Target)
// Description: SPI-to-Host-Bus hardware bridge shim.
//              Converts BL616 SPI slave frames into cycle-exact 16-wire
//              host bus transactions (ui_in/uo_out) with >= 4-cycle beat timing.
//
// SPI commands (byte 0, low nibble); byte 0 of every frame returns the
// status byte {BUSY, OVERRUN, 0000, HOST_DREQ, IRQ_LINE}:
//   0x00  status query; after a read command, the next frame's bytes 1..n
//         return the read data once BUSY is clear ([status][data] for 0x02,
//         [status][w7:0][w15:8][w23:16][w31:24] for 0x05)
//   0x01  CSR write      [0x01, addr, data]
//   0x02  CSR read       [0x02, addr]
//   0x03  SRAM write     [0x03, pc, w7:0 .. w63:56]
//   0x04  TX FIFO write  [0x04, w7:0, w15:8, w23:16, w31:24]
//   0x05  RX FIFO read   [0x05]: one CMD_RX_FIFO word (header + 8 read beats).
//         Send it only while HOST_DREQ is high with CSR_DMA_CTRL = RX
//         (SBB-07 section 2.5 host rule); the word is popped by the read.
// ============================================================================

`default_nettype none

module fpga_spi_shim (
    input  wire        clk,
    input  wire        rst_n,

    // BL616 SPI Slave Interface (Tang Nano 20K internal nets)
    input  wire        spi_sclk,
    input  wire        spi_cs_n,
    input  wire        spi_mosi,
    output wire        spi_miso,

    // Internal SBB-07 Host Bus Interface
    output reg  [7:0]  shim_ui_in,
    // [7]: HOST_STROBE
    // [6]: HOST_CMD_DATA_N
    // [5:0]: HOST_PAYLOAD[5:0]
    input  wire [7:0]  shim_uo_out,
    // [5:0]: uo_data_out[5:0]
    // [6]: HOST_DREQ
    // [7]: IRQ_LINE

    // Interrupt signal routed to BL616 UART RX (Pin 69)
    output wire        irq_to_mcu
);

  // Expose hardware interrupt directly to MCU pin
  assign irq_to_mcu = shim_uo_out[7];

  // --------------------------------------------------------------------------
  // 1. SPI Input Synchronizers & Edge Detectors
  // --------------------------------------------------------------------------
  reg [2:0] sclk_sync;
  reg [2:0] cs_n_sync;
  reg [1:0] mosi_sync;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sclk_sync <= 3'b000;
      cs_n_sync <= 3'b111;
      mosi_sync <= 2'b00;
    end else begin
      sclk_sync <= {sclk_sync[1:0], spi_sclk};
      cs_n_sync <= {cs_n_sync[1:0], spi_cs_n};
      mosi_sync <= {mosi_sync[0], spi_mosi};
    end
  end

  wire sclk_rise = (sclk_sync[2:1] == 2'b01);
  wire sclk_fall = (sclk_sync[2:1] == 2'b10);
  wire cs_active  = ~cs_n_sync[1];

  // --------------------------------------------------------------------------
  // State Machine Definition & Control Signals
  // --------------------------------------------------------------------------
  typedef enum logic [3:0] {
    ST_SPI_IDLE     = 4'd0,
    ST_CSR_W_ADDR   = 4'd1,
    ST_CSR_W_DATA   = 4'd2,
    ST_CSR_W_EXEC   = 4'd3,
    ST_CSR_R_ADDR   = 4'd4,
    ST_CSR_R_EXEC   = 4'd5,
    ST_SRAM_PC      = 4'd6,
    ST_SRAM_DATA    = 4'd7,
    ST_SRAM_EXEC    = 4'd8,
    ST_TX_DATA      = 4'd9,
    ST_TX_EXEC      = 4'd10,
    ST_RX_EXEC      = 4'd11
  } spi_state_t;

  spi_state_t state;
  wire beat_busy;

  // Status byte carries: [7]=BUSY, [6]=OVERRUN, [5:2]=0, [1]=DREQ, [0]=IRQ
  wire busy = (state != ST_SPI_IDLE) || beat_busy;
  reg  status_overrun;
  wire [7:0] status_byte = {busy, status_overrun, 4'b0000, shim_uo_out[6], shim_uo_out[7]};

  // Parser -> Serializer handshake signals
  reg [7:0] csr_rdata_in;
  reg       csr_rdata_load;
  reg        rx_resp_load;    // rx_resp_reg holds a new RX FIFO word (command 0x05)

  // Frame control & atomicity
  reg frame_started_busy;
  reg frame_discard;
  reg clear_overrun_strobe;

  wire cs_assert = (cs_n_sync[2:1] == 2'b10);

  // --------------------------------------------------------------------------
  // 2. SPI Bit & Byte Deserializer / Serializer (Mode 0, Rising-Edge Shift)
  // --------------------------------------------------------------------------
  // In SPI Mode 0 (CPOL=0, CPHA=0):
  // - Bit 7 of Byte 0 is driven combinational on MISO as soon as CS asserts.
  // - On each rising edge of SCLK, the master samples MISO.
  // - The shim detects sclk_rise, samples MOSI into rx_shift, and shifts tx_shift
  //   so that the next bit is ready on MISO.
  // - MISO therefore changes right after sclk_rise and remains stable across the
  //   rest of the high phase and the entire low phase before the next rising edge.
  //   This gives an entire SCLK period of setup margin, enabling operation up to >= 6 MHz.
  // --------------------------------------------------------------------------
  reg [2:0] bit_cnt;
  reg       is_first_byte;
  reg       read_pending;
  reg [7:0] rx_shift;
  reg [7:0] rx_byte;
  reg       rx_byte_valid;
  reg [7:0] tx_shift;
  reg [7:0] csr_rdata_reg;
  reg       csr_rdata_valid;
  reg [31:0] rx_resp_reg;     // RX FIFO word to return in bytes 1..4 (written by the parser)
  reg        rx_resp_valid;
  reg        rx_resp_pending; // return rx_resp_reg in the current frame
  reg        rx_resp_active;  // bytes 2..4 of the current frame come from rx_resp_reg
  reg [1:0]  rx_resp_idx;
  wire [7:0] next_rx_byte = {rx_shift[6:0], mosi_sync[1]};
  wire [7:0] rx_resp_byte = (rx_resp_idx == 2'd1) ? rx_resp_reg[15:8]  :
                            (rx_resp_idx == 2'd2) ? rx_resp_reg[23:16] : rx_resp_reg[31:24];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      bit_cnt            <= 3'd0;
      is_first_byte      <= 1'b1;
      read_pending       <= 1'b0;
      rx_shift           <= 8'h00;
      rx_byte            <= 8'h00;
      rx_byte_valid      <= 1'b0;
      tx_shift           <= 8'h00;
      csr_rdata_reg      <= 8'h00;
      csr_rdata_valid    <= 1'b0;
      rx_resp_valid      <= 1'b0;
      rx_resp_pending    <= 1'b0;
      rx_resp_active     <= 1'b0;
      rx_resp_idx        <= 2'd0;
      frame_started_busy <= 1'b0;
      frame_discard      <= 1'b0;
      status_overrun     <= 1'b0;
    end else begin
      rx_byte_valid <= 1'b0;

      // Latch read data when CSR read completes on host bus
      if (csr_rdata_load) begin
        csr_rdata_reg   <= csr_rdata_in;
        csr_rdata_valid <= 1'b1;
      end
      if (rx_resp_load) begin
        rx_resp_valid <= 1'b1;
      end

      // Invalidate pending read if a new write or new read request begins
      if (rx_byte_valid && !frame_discard && state == ST_SPI_IDLE && rx_byte[3:0] != 4'h0) begin
        csr_rdata_valid <= 1'b0;
        read_pending    <= 1'b0;
        rx_resp_valid   <= 1'b0;
        rx_resp_pending <= 1'b0;
      end

      // Clear overrun on CSR_IRQ_STATUS write acknowledge
      if (clear_overrun_strobe) begin
        status_overrun <= 1'b0;
      end

      // Track frame arrival while busy
      if (cs_assert) begin
        frame_started_busy <= busy;
      end

      if (!cs_active) begin
        bit_cnt            <= 3'd0;
        is_first_byte      <= 1'b1;
        frame_discard      <= 1'b0;
        frame_started_busy <= 1'b0;
        read_pending       <= (csr_rdata_valid && !busy);
        rx_resp_pending    <= (rx_resp_valid && !busy);
        rx_resp_active     <= 1'b0;
        // Byte 0 is always status_byte
        tx_shift           <= status_byte;
      end else begin
        // SPI Mode 0: Sample MOSI and advance MISO on rising edge of SCLK
        if (sclk_rise) begin
          rx_shift <= {rx_shift[6:0], mosi_sync[1]};

          if (bit_cnt == 3'd7) begin
            // Byte finished
            bit_cnt <= 3'd0;

            if (is_first_byte) begin
              is_first_byte <= 1'b0;

              // Check if Byte 0 is a command arriving while busy
              if (next_rx_byte[3:0] != 4'h0 && (busy || frame_started_busy)) begin
                frame_discard  <= 1'b1;
                status_overrun <= 1'b1;
              end else if (next_rx_byte == 8'h40) begin
                // Explicit clear overrun command
                status_overrun <= 1'b0;
              end

              // Reload tx_shift for Byte 1
              if (read_pending) begin
                tx_shift        <= csr_rdata_reg;
                csr_rdata_valid <= 1'b0;
                read_pending    <= 1'b0;
              end else if (rx_resp_pending) begin
                tx_shift        <= rx_resp_reg[7:0];
                rx_resp_valid   <= 1'b0;
                rx_resp_pending <= 1'b0;
                rx_resp_active  <= 1'b1;
                rx_resp_idx     <= 2'd1;
              end else begin
                tx_shift        <= status_byte;
              end
            end else begin
              // Subsequent bytes (Byte 2+): the rest of an RX word, then status
              if (rx_resp_active) begin
                tx_shift    <= rx_resp_byte;
                rx_resp_idx <= rx_resp_idx + 2'd1;
                if (rx_resp_idx == 2'd3) rx_resp_active <= 1'b0;
              end else begin
                tx_shift <= status_byte;
              end
              if (state == ST_CSR_W_EXEC || state == ST_CSR_R_EXEC || state == ST_SRAM_EXEC || state == ST_TX_EXEC || state == ST_RX_EXEC) begin
                frame_discard  <= 1'b1;
                status_overrun <= 1'b1;
              end
            end

            if (!frame_discard && !(is_first_byte && next_rx_byte[3:0] != 4'h0 && (busy || frame_started_busy))) begin
              rx_byte       <= next_rx_byte;
              rx_byte_valid <= 1'b1;
            end
          end else begin
            // Intra-byte shift
            tx_shift <= {tx_shift[6:0], 1'b0};
            bit_cnt  <= bit_cnt + 3'd1;
          end
        end
      end
    end
  end

  // Combinational MISO drive: presents tx_shift[7] immediately on CS assertion
  assign spi_miso = cs_active ? tx_shift[7] : 1'b0;

  // --------------------------------------------------------------------------
  // 3. Host Bus Beat Sequencer (>= 4 Clock Cycles per Beat)
  // --------------------------------------------------------------------------
  reg        beat_start;
  reg        beat_cmd_n;
  reg [5:0]  beat_payload;
  reg [2:0]  beat_phase;
  reg [5:0]  beat_rdata;

  localparam [2:0] PHASE_IDLE   = 3'd0;
  localparam [2:0] PHASE_STROBE = 3'd1; // Strobe high for 4 cycles
  localparam [2:0] PHASE_HOLD   = 3'd2; // Strobe low for 4 cycles
  localparam [2:0] PHASE_DONE   = 3'd3;

  reg [2:0] strobe_timer;
  reg       beat_busy_reg;
  assign beat_busy = beat_busy_reg;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      shim_ui_in    <= 8'h00;
      beat_busy_reg <= 1'b0;
      beat_phase    <= PHASE_IDLE;
      strobe_timer  <= 3'd0;
      beat_rdata    <= 6'd0;
    end else begin
      case (beat_phase)
        PHASE_IDLE: begin
          if (beat_start) begin
            beat_busy_reg <= 1'b1;
            strobe_timer  <= 3'd0;
            // Drive Strobe high, setup payload and cmd/data
            shim_ui_in    <= {1'b1, beat_cmd_n, beat_payload};
            beat_phase    <= PHASE_STROBE;
          end else begin
            beat_busy_reg <= 1'b0;
            shim_ui_in    <= {1'b0, 1'b0, 6'd0};
          end
        end

        PHASE_STROBE: begin
          if (strobe_timer == 3'd3) begin // 4 cycles high
            shim_ui_in[7] <= 1'b0; // Strobe fall
            strobe_timer  <= 3'd0;
            beat_rdata    <= shim_uo_out[5:0]; // Sample registered read egress
            beat_phase    <= PHASE_HOLD;
          end else begin
            strobe_timer <= strobe_timer + 3'd1;
          end
        end

        PHASE_HOLD: begin
          if (strobe_timer == 3'd3) begin // 4 cycles low
            beat_phase <= PHASE_DONE;
          end else begin
            strobe_timer <= strobe_timer + 3'd1;
          end
        end

        PHASE_DONE: begin
          beat_busy_reg <= 1'b0;
          beat_phase    <= PHASE_IDLE;
        end

        default: beat_phase <= PHASE_IDLE;
      endcase
    end
  end

  // --------------------------------------------------------------------------
  // 4. SPI Command Parser & Transaction Orchestrator
  // --------------------------------------------------------------------------
  reg [7:0]   cmd_reg;
  reg [7:0]   addr_reg;
  reg [7:0]   data_reg;
  reg [4:0]   sub_beat;
  reg [63:0]  sram_buf;
  reg [2:0]   sram_byte_cnt;
  reg [31:0]  tx_fifo_buf;
  reg [1:0]   tx_fifo_byte_cnt;
  reg [27:0]  rx_word_buf;      // nibbles 0..6 of the RX word being read, shifted in from the top

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state            <= ST_SPI_IDLE;
      cmd_reg          <= 8'h00;
      addr_reg         <= 8'h00;
      data_reg         <= 8'h00;
      sub_beat         <= 5'd0;
      sram_buf         <= 64'd0;
      sram_byte_cnt    <= 3'd0;
      tx_fifo_buf      <= 32'd0;
      tx_fifo_byte_cnt <= 2'd0;
      rx_word_buf      <= 28'd0;
      rx_resp_reg      <= 32'd0;
      rx_resp_load     <= 1'b0;
      beat_start       <= 1'b0;
      beat_cmd_n           <= 1'b0;
      beat_payload         <= 6'd0;
      csr_rdata_in         <= 8'h00;
      csr_rdata_load       <= 1'b0;
      clear_overrun_strobe <= 1'b0;
    end else begin
      beat_start           <= 1'b0;
      csr_rdata_load       <= 1'b0;
      rx_resp_load         <= 1'b0;
      clear_overrun_strobe <= 1'b0;

      // Abort idle/address gathering if CS drops, but allow active execution to finish
      if (!cs_active && state != ST_CSR_W_EXEC && state != ST_CSR_R_EXEC && state != ST_SRAM_EXEC && state != ST_TX_EXEC &&
          state != ST_RX_EXEC) begin
        state    <= ST_SPI_IDLE;
        sub_beat <= 5'd0;
      end else begin
        case (state)
          ST_SPI_IDLE: begin
            if (rx_byte_valid) begin
              cmd_reg <= rx_byte;
              case (rx_byte[3:0])
                4'h0: ; // Status Query / 2-byte Read Data Response Frame
                4'h1: state <= ST_CSR_W_ADDR;
                4'h2: state <= ST_CSR_R_ADDR;
                4'h3: state <= ST_SRAM_PC;
                4'h4: begin
                  tx_fifo_byte_cnt <= 2'd0;
                  state            <= ST_TX_DATA;
                end
                4'h5: begin
                  sub_beat <= 5'd0;
                  state    <= ST_RX_EXEC;
                end
                default: ;
              endcase
            end
          end

          // CSR Write Flow
          ST_CSR_W_ADDR: begin
            if (rx_byte_valid) begin
              addr_reg <= rx_byte;
              state    <= ST_CSR_W_DATA;
            end
          end

          ST_CSR_W_DATA: begin
            if (rx_byte_valid) begin
              data_reg <= rx_byte;
              sub_beat <= 5'd0;
              state    <= ST_CSR_W_EXEC;
            end
          end

          ST_CSR_W_EXEC: begin
            if (!beat_busy && !beat_start) begin
              case (sub_beat)
                5'd0: begin // Header: RNW=0, TYPE=00000 (CSR)
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b1;
                  beat_payload <= 6'b0_00000;
                  sub_beat     <= 5'd1;
                end
                5'd1: begin // Target Addr Low Nibble
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b1;
                  beat_payload <= {2'b00, addr_reg[3:0]};
                  sub_beat     <= 5'd2;
                end
                5'd2: begin // Target Addr High Nibble
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b1;
                  beat_payload <= {2'b01, addr_reg[7:4]};
                  sub_beat     <= 5'd3;
                end
                5'd3: begin // Data Low Nibble
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b0;
                  beat_payload <= {2'b00, data_reg[3:0]};
                  sub_beat     <= 5'd4;
                end
                5'd4: begin // Data High Nibble
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b0;
                  beat_payload <= {2'b01, data_reg[7:4]};
                  sub_beat     <= 5'd5;
                end
                5'd5: begin
                  if (addr_reg == 8'h05) begin
                    clear_overrun_strobe <= 1'b1;
                  end
                  state <= ST_SPI_IDLE;
                end
                default: state <= ST_SPI_IDLE;
              endcase
            end
          end

          // SRAM Microcode Write Flow (0x03, PC, W0..W7)
          ST_SRAM_PC: begin
            if (rx_byte_valid) begin
              addr_reg      <= rx_byte;
              sram_byte_cnt <= 3'd0;
              state         <= ST_SRAM_DATA;
            end
          end

          ST_SRAM_DATA: begin
            if (rx_byte_valid) begin
              sram_buf[sram_byte_cnt*8 +: 8] <= rx_byte;
              if (sram_byte_cnt == 3'd7) begin
                sub_beat <= 5'd0;
                state    <= ST_SRAM_EXEC;
              end else begin
                sram_byte_cnt <= sram_byte_cnt + 3'd1;
              end
            end
          end

          ST_SRAM_EXEC: begin
            if (!beat_busy && !beat_start) begin
              case (sub_beat)
                5'd0: begin // Header: RNW=0, TYPE=00001 (SRAM)
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b1;
                  beat_payload <= 6'b0_00001;
                  sub_beat     <= 5'd1;
                end
                5'd1: begin // PC Low Nibble
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b1;
                  beat_payload <= {2'b00, addr_reg[3:0]};
                  sub_beat     <= 5'd2;
                end
                5'd2: begin // PC High Nibble
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b1;
                  beat_payload <= {2'b01, addr_reg[7:4]};
                  sub_beat     <= 5'd3;
                end
                default: begin
                  if (sub_beat <= 5'd18) begin
                    reg [3:0] n_idx;
                    n_idx = sub_beat - 5'd3;
                    beat_start   <= 1'b1;
                    beat_cmd_n   <= 1'b0;
                    beat_payload <= {n_idx[0] ? 2'b01 : 2'b00, sram_buf[n_idx*4 +: 4]};
                    sub_beat     <= sub_beat + 5'd1;
                  end else begin
                    state <= ST_SPI_IDLE;
                  end
                end
              endcase
            end
          end

          // TX FIFO Stream Flow (0x04, D0..D3)
          ST_TX_DATA: begin
            if (rx_byte_valid) begin
              tx_fifo_buf[tx_fifo_byte_cnt*8 +: 8] <= rx_byte;
              if (tx_fifo_byte_cnt == 2'd3) begin
                sub_beat <= 5'd0;
                state    <= ST_TX_EXEC;
              end else begin
                tx_fifo_byte_cnt <= tx_fifo_byte_cnt + 2'd1;
              end
            end
          end

          ST_TX_EXEC: begin
            if (!beat_busy && !beat_start) begin
              case (sub_beat)
                5'd0: begin // Header: RNW=0, TYPE=00010 (CMD_TX_FIFO)
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b1;
                  beat_payload <= 6'b0_00010;
                  sub_beat     <= 5'd1;
                end
                default: begin
                  if (sub_beat <= 5'd8) begin
                    reg [2:0] n_idx;
                    n_idx = sub_beat - 5'd1;
                    beat_start   <= 1'b1;
                    beat_cmd_n   <= 1'b0;
                    beat_payload <= {n_idx[0] ? 2'b01 : 2'b00, tx_fifo_buf[n_idx*4 +: 4]};
                    sub_beat     <= sub_beat + 5'd1;
                  end else begin
                    state <= ST_SPI_IDLE;
                  end
                end
              endcase
            end
          end

          // RX FIFO Read Flow (0x05): CMD_RX_FIFO header, then 8 read beats.
          // beat_rdata holds the nibble sampled at the end of the beat just
          // finished (read beat k returns nibble k, LSB first), as for CSR reads.
          ST_RX_EXEC: begin
            if (!beat_busy && !beat_start) begin
              if (sub_beat == 5'd0) begin // Header: TYPE=00011 (CMD_RX_FIFO)
                beat_start   <= 1'b1;
                beat_cmd_n   <= 1'b1;
                beat_payload <= 6'b0_00011;
                sub_beat     <= 5'd1;
              end else if (sub_beat <= 5'd8) begin
                // issue read beat (sub_beat - 1); from sub_beat 2 on, beat_rdata
                // is nibble (sub_beat - 2): after 7 shifts rx_word_buf = n6..n0
                if (sub_beat >= 5'd2) rx_word_buf <= {beat_rdata[3:0], rx_word_buf[27:4]};
                beat_start   <= 1'b1;
                beat_cmd_n   <= 1'b0;
                beat_payload <= {1'b0, ~sub_beat[0], 4'b0000};   // tag = parity of beat (sub_beat - 1)
                sub_beat     <= sub_beat + 5'd1;
              end else begin              // nibble 7 returned: word complete
                rx_resp_reg  <= {beat_rdata[3:0], rx_word_buf};
                rx_resp_load <= 1'b1;
                state        <= ST_SPI_IDLE;
              end
            end
          end

          // CSR Read Flow
          ST_CSR_R_ADDR: begin
            if (rx_byte_valid) begin
              addr_reg <= rx_byte;
              sub_beat <= 4'd0;
              state    <= ST_CSR_R_EXEC;
            end
          end

          ST_CSR_R_EXEC: begin
            if (!beat_busy && !beat_start) begin
              case (sub_beat)
                4'd0: begin // Header: RNW=1, TYPE=00000 (CSR)
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b1;
                  beat_payload <= 6'b1_00000;
                  sub_beat     <= 4'd1;
                end
                4'd1: begin // Target Addr Low Nibble
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b1;
                  beat_payload <= {2'b00, addr_reg[3:0]};
                  sub_beat     <= 4'd2;
                end
                4'd2: begin // Target Addr High Nibble
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b1;
                  beat_payload <= {2'b01, addr_reg[7:4]};
                  sub_beat     <= 4'd3;
                end
                4'd3: begin // Read Beat 0 (low nibble available next beat)
                  beat_start   <= 1'b1;
                  beat_cmd_n   <= 1'b0;
                  beat_payload <= 6'b00_0000;
                  sub_beat     <= 4'd4;
                end
                4'd4: begin // Read Beat 1
                  data_reg[3:0] <= beat_rdata[3:0];
                  beat_start    <= 1'b1;
                  beat_cmd_n    <= 1'b0;
                  beat_payload  <= 6'b01_0000;
                  sub_beat      <= 4'd5;
                end
                4'd5: begin
                  data_reg[7:4]  <= beat_rdata[3:0];
                  csr_rdata_in   <= {beat_rdata[3:0], data_reg[3:0]};
                  csr_rdata_load <= 1'b1;
                  state          <= ST_SPI_IDLE;
                end
                default: state <= ST_SPI_IDLE;
              endcase
            end
          end

          default: state <= ST_SPI_IDLE;
        endcase
      end
    end
  end

endmodule
