// ============================================================================
// File: fpga/rtl/fpga_spi_shim.sv
// Project: Jane Street Protocol Emulator (Tang Nano 20K Bring-Up Target)
// Description: SPI-to-Host-Bus hardware bridge shim.
//              Converts BL616 SPI slave frames into cycle-exact 16-wire
//              host bus transactions (ui_in/uo_out) with >= 4-cycle beat timing.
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
    ST_SRAM_EXEC    = 4'd8
  } spi_state_t;

  spi_state_t state;
  wire beat_busy;

  // Status byte carries: [7]=BUSY, [6:2]=0, [1]=DREQ, [0]=IRQ
  wire busy = (state != ST_SPI_IDLE) || beat_busy;
  wire [7:0] status_byte = {busy, 5'b00000, shim_uo_out[6], shim_uo_out[7]};

  // Parser -> Serializer handshake signals
  reg [7:0] csr_rdata_in;
  reg       csr_rdata_load;

  // --------------------------------------------------------------------------
  // 2. SPI Bit & Byte Deserializer / Serializer (Single Process, No Multi-Driver)
  // --------------------------------------------------------------------------
  reg [2:0] rx_bit_cnt;
  reg [2:0] tx_bit_cnt;
  reg [2:0] byte_idx;
  reg       read_pending;
  reg [7:0] rx_shift;
  reg [7:0] rx_byte;
  reg       rx_byte_valid;
  reg [7:0] tx_shift;
  reg [7:0] csr_rdata_reg;
  reg       csr_rdata_valid;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_bit_cnt      <= 3'd0;
      tx_bit_cnt      <= 3'd0;
      byte_idx        <= 3'd0;
      read_pending    <= 1'b0;
      rx_shift        <= 8'h00;
      rx_byte         <= 8'h00;
      rx_byte_valid   <= 1'b0;
      tx_shift        <= 8'h00;
      csr_rdata_reg   <= 8'h00;
      csr_rdata_valid <= 1'b0;
    end else begin
      rx_byte_valid <= 1'b0;

      // Latch read data when CSR read completes on host bus
      if (csr_rdata_load) begin
        csr_rdata_reg   <= csr_rdata_in;
        csr_rdata_valid <= 1'b1;
      end

      // Invalidate pending read if a new write or new read request begins
      if (rx_byte_valid && state == ST_SPI_IDLE && rx_byte[3:0] != 4'h0) begin
        csr_rdata_valid <= 1'b0;
        read_pending    <= 1'b0;
      end

      if (!cs_active) begin
        rx_bit_cnt   <= 3'd0;
        tx_bit_cnt   <= 3'd0;
        byte_idx     <= 3'd0;
        read_pending <= (csr_rdata_valid && !busy);
        // Byte 0 is always status_byte
        tx_shift     <= status_byte;
      end else begin
        // MOSI Sample on rising edge (SPI Mode 0)
        if (sclk_rise) begin
          rx_shift <= {rx_shift[6:0], mosi_sync[1]};
          if (rx_bit_cnt == 3'd7) begin
            rx_byte       <= {rx_shift[6:0], mosi_sync[1]};
            rx_byte_valid <= 1'b1;
            rx_bit_cnt   <= 3'd0;
          end else begin
            rx_bit_cnt   <= rx_bit_cnt + 3'd1;
          end
        end

        // MISO Shift on falling edge (SPI Mode 0)
        // tx_shift is shifted or reloaded ONLY on sclk_fall at byte boundaries
        if (sclk_fall) begin
          if (tx_bit_cnt == 3'd7) begin
            tx_bit_cnt <= 3'd0;
            byte_idx   <= byte_idx + 3'd1;
            // Byte boundary transition:
            // For Byte 1 (byte_idx == 0): if read data was pending and ready, load data; else status
            if (byte_idx == 3'd0 && read_pending) begin
              tx_shift        <= csr_rdata_reg;
              csr_rdata_valid <= 1'b0;
              read_pending    <= 1'b0;
            end else begin
              tx_shift        <= status_byte;
            end
          end else begin
            tx_shift   <= {tx_shift[6:0], 1'b0};
            tx_bit_cnt <= tx_bit_cnt + 3'd1;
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

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state            <= ST_SPI_IDLE;
      cmd_reg          <= 8'h00;
      addr_reg         <= 8'h00;
      data_reg         <= 8'h00;
      sub_beat         <= 5'd0;
      sram_buf         <= 64'd0;
      sram_byte_cnt    <= 3'd0;
      beat_start       <= 1'b0;
      beat_cmd_n       <= 1'b0;
      beat_payload     <= 6'd0;
      csr_rdata_in     <= 8'h00;
      csr_rdata_load   <= 1'b0;
    end else begin
      beat_start       <= 1'b0;
      csr_rdata_load   <= 1'b0;

      // Abort idle/address gathering if CS drops, but allow active execution to finish
      if (!cs_active && state != ST_CSR_W_EXEC && state != ST_CSR_R_EXEC && state != ST_SRAM_EXEC) begin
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
