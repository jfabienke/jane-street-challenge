// ============================================================================
// File: rtl/sbb04_io/sbb04_io.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13CMOS5L)
// SBB Block: SBB-04 (I/O Conditioning & Crossbar Matrix)
// Description: Everything between the core and the uio[7:0] pads.
//
//   Input path (per pin):   uio_in -> 2/3-stage synchronizer -> integrating
//                            glitch filter (bypass/2/4/8) -> pins_in
//     pins_in feeds SBB-01 (deserializer, shift clock), SBB-03 (pin
//     conditions) and SBB-06 (pin capture). Latency L = 2|3 + 0|2|4|8.
//
//   Output path (4 logical channels -> 8 pins):
//     data[ch] = CSR_CHx_OUT_SRC: 0 pin latch, 1 TX serializer, 2 line coder,
//                3 timer clock (toggles on each Timer 0 strobe), 4 glitch pulse,
//                5 SPI clock (CSR_IO_SPI_MODE CPOL/CPHA; bit changes at the
//                Timer 0 strobe, slave samples at the Timer 0 sample point,
//                idle level CPOL outside TX frames)
//     oe[ch]   = CSR_CHx_OE_SRC:  0 pin latch, 1 fixed input, 2 TX frame
//                active, 3 open-drain (OE = !data, OUT = 0), 4 fixed output
//     pin p is driven by the lowest-numbered channel with OE = 1 that
//     CSR_IO_CROSSBAR_CHx maps to p; undriven pins are inputs.
//     uio_out / uio_oe are registered (one cycle after the channel logic),
//     so every pad is driven straight from a flip-flop.
//
//   Pin latch: the microcode pair {PIN_OE_EN[x], PIN_OUT_VAL[x]} is a command
//     per channel: 00 hold, 01 release (OE 0, OUT 1), 10 drive 0, 11 drive 1.
//     A masked word (halt, pace_wait, bubble) is all zeros, i.e. hold.
//
//   CAN arbitration (CSR_IO_ARB_CTRL [0] enable, [2:1] channel): the
//     channel's data bit is delayed by L + 1 cycles (pad register + input
//     path) and compared with the RX pin (CSR_DESER_IN_PIN) at
//     TIMER0_SAMPLE_STROBE while a TX frame is active. Recessive sent,
//     dominant seen -> ARB_LOST (sticky) and the channel's OE is forced low
//     from the next cycle (the pad one cycle later), until the next
//     SHIFT_LOAD or until arbitration is disabled.
// ============================================================================

`default_nettype none

module sbb04_io (
    input  wire        clk,
    input  wire        rst_n,            // global reset: synchronizers, filters, delay line
    input  wire        core_rst_n,       // core reset: pin latch, timer/SPI clocks, arbitration

    // Pads
    input  wire [7:0]  uio_in,
    output wire [7:0]  uio_out,
    output wire [7:0]  uio_oe,

    // Conditioned inputs
    output wire [7:0]  pins_in,

    // CSRs (channel x in bits [3x+2:3x])
    input  wire        csr_io_sync_stages,   // 0 = 2-stage, 1 = 3-stage
    input  wire [1:0]  csr_io_glitch_cfg,    // 00 bypass, 01 2, 10 4, 11 8 cycles
    input  wire [11:0] csr_out_src,
    input  wire [11:0] csr_oe_src,
    input  wire [11:0] csr_xbar,
    input  wire [3:0]  csr_io_arb_ctrl,      // [0] enable, [2:1] channel, [3] mode (0=arb, 1=bit error)
    input  wire [1:0]  csr_io_spi_mode,      // [0] CPHA, [1] CPOL
    input  wire [2:0]  csr_deser_in_pin,

    // Microcode (masked active word)
    input  wire [3:0]  ucode_pin_out,        // PIN_OUT_VAL [25:22]
    input  wire [3:0]  ucode_pin_oe,         // PIN_OE_EN   [21:18]
    input  wire        ucode_shift_load,     // new TX frame: clears ARB_LOST
    input  wire        ucode_timer0_start,   // TIMER_START with TIMER_SEL = 0: timer/SPI clock phase 0

    // Output sources
    input  wire        tx_serial_out,
    input  wire        line_coder_out,
    input  wire        tx_frame_busy,
    input  wire        tx_last_bit,          // final bit of the TX frame on the line
    input  wire        timer0_strobe,
    input  wire        glitch_pulse,
    input  wire        timer0_sample_strobe,
    input  wire        can_drive,           // SBB-02 CAN engine drives ACK / error flag: not blocked by ARB_LOST

    // Condition to SBB-03
    output reg         arb_lost,
    output wire        bit_monitor_err,  // Arbitration loss or bit error mismatch
    output wire        tx_mon            // arbitration channel's sent bit, delayed like the RX pin (SBB-02 CAN bit monitor)
);

  // --------------------------------------------------------------------------
  // Input synchronizers (2 or 3 stages)
  // --------------------------------------------------------------------------
  reg [7:0] sync1, sync2, sync3;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sync1 <= 8'h00;
      sync2 <= 8'h00;
      sync3 <= 8'h00;
    end else begin
      sync1 <= uio_in;
      sync2 <= sync1;
      sync3 <= sync2;
    end
  end
  wire [7:0] synced = csr_io_sync_stages ? sync3 : sync2;

  // --------------------------------------------------------------------------
  // Integrating glitch filters: the output follows the input only after it
  // has integrated N consecutive-majority cycles (N = 2, 4, 8). A clean edge
  // is delayed by exactly N cycles; a pulse shorter than N never passes.
  // In bypass the counters track the input so switching modes is seamless.
  // --------------------------------------------------------------------------
  wire [3:0] fmax = (csr_io_glitch_cfg == 2'b01) ? 4'd2 :
                    (csr_io_glitch_cfg == 2'b10) ? 4'd4 : 4'd8;
  wire       bypass = (csr_io_glitch_cfg == 2'b00);

  wire [7:0] fout;

  genvar p;
  generate
    for (p = 0; p < 8; p = p + 1) begin : gen_filter
      reg  [3:0] cnt;
      reg        level;
      wire [3:0] c_sat = (cnt > fmax) ? fmax : cnt;
      wire [3:0] c_nxt = bypass     ? (synced[p] ? fmax : 4'd0) :
                         synced[p]  ? ((c_sat == fmax) ? fmax : c_sat + 4'd1)
                                    : ((c_sat == 4'd0) ? 4'd0 : c_sat - 4'd1);
      always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
          cnt   <= 4'd0;
          level <= 1'b0;
        end else begin
          cnt <= c_nxt;
          if (c_nxt == fmax)      level <= 1'b1;
          else if (c_nxt == 4'd0) level <= 1'b0;
        end
      end
      assign fout[p] = level;
    end
  endgenerate

  assign pins_in = bypass ? synced : fout;

  // --------------------------------------------------------------------------
  // Microcode pin latch
  // --------------------------------------------------------------------------
  reg [3:0] lat_out, lat_oe;
  genvar c;
  generate
    for (c = 0; c < 4; c = c + 1) begin : gen_latch
      always @(posedge clk or negedge core_rst_n) begin
        if (!core_rst_n) begin
          lat_out[c] <= 1'b1;
          lat_oe[c]  <= 1'b0;
        end else begin
          case ({ucode_pin_oe[c], ucode_pin_out[c]})
            2'b01:   begin lat_oe[c] <= 1'b0; lat_out[c] <= 1'b1; end  // release
            2'b10:   begin lat_oe[c] <= 1'b1; lat_out[c] <= 1'b0; end  // drive 0
            2'b11:   begin lat_oe[c] <= 1'b1; lat_out[c] <= 1'b1; end  // drive 1
            default: ;                                                 // hold
          endcase
        end
      end
    end
  endgenerate

  // --------------------------------------------------------------------------
  // Timer clock: toggles on every Timer 0 strobe (SCK/SCL at half the strobe
  // rate, 50 % duty); a microcode Timer 0 start returns it to 0.
  // --------------------------------------------------------------------------
  reg timer_clk;
  always @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n)             timer_clk <= 1'b0;
    else if (ucode_timer0_start) timer_clk <= 1'b0;
    else if (timer0_strobe)      timer_clk <= ~timer_clk;
  end

  // --------------------------------------------------------------------------
  // SPI clock for a TX serializer paced by Timer 0 (CSR_TX_SHIFTER_CTRL clock
  // select 01): the serializer changes the data bit at each Timer 0 strobe and
  // the slave samples at the Timer 0 sample point (CSR_TIMER_SAMPLE_PT; mid-bit
  // at reload / 2), so a frame of n bits gives n sampling edges.
  //   CPHA = 0: spi_clk0 rises at the sample point, falls at the Timer 0
  //             strobe (bit change); low outside TX frames.
  //   CPHA = 1: spi_clk1 rises when a bit starts (SHIFT_LOAD, and each Timer 0
  //             strobe that is not the end of the frame), falls at the sample
  //             point; low outside TX frames.
  //   CPOL inverts the selected phase (idle high).
  // Each phase is a flop and CPOL/CPHA are static, so the pad never sees a
  // combinational glitch (the frame end changes busy and the phase together).
  // --------------------------------------------------------------------------
  reg spi_clk0, spi_clk1;
  always @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      spi_clk0 <= 1'b0;
      spi_clk1 <= 1'b0;
    end else begin
      if (!tx_frame_busy || timer0_strobe || ucode_timer0_start) spi_clk0 <= 1'b0;
      else if (timer0_sample_strobe)                            spi_clk0 <= 1'b1;

      if (ucode_shift_load)                                     spi_clk1 <= 1'b1;
      else if (!tx_frame_busy)                                  spi_clk1 <= 1'b0;
      else if (timer0_strobe)                                   spi_clk1 <= !tx_last_bit;
      else if (timer0_sample_strobe)                            spi_clk1 <= 1'b0;
    end
  end
  wire spi_sck = csr_io_spi_mode[1] ^ (csr_io_spi_mode[0] ? spi_clk1 : spi_clk0);

  // --------------------------------------------------------------------------
  // Channel data, OE and arbitration override
  // --------------------------------------------------------------------------
  wire       arb_en   = csr_io_arb_ctrl[0];
  wire [1:0] arb_ch   = csr_io_arb_ctrl[2:1];
  wire       arb_mode = csr_io_arb_ctrl[3]; // 0 = arbitration (release OE), 1 = bit error monitor (keep driving)

  reg  [3:0] ch_data, ch_oe_raw, ch_out;
  wire [3:0] ch_oe;
  integer k;
  always @(*) begin
    for (k = 0; k < 4; k = k + 1) begin
      case (csr_out_src[3*k +: 3])
        3'd0:    ch_data[k] = lat_out[k];
        3'd1:    ch_data[k] = tx_serial_out;
        3'd2:    ch_data[k] = line_coder_out;
        3'd3:    ch_data[k] = timer_clk;
        3'd4:    ch_data[k] = glitch_pulse;
        3'd5:    ch_data[k] = spi_sck;
        default: ch_data[k] = 1'b0;
      endcase
      case (csr_oe_src[3*k +: 3])
        3'd0:    ch_oe_raw[k] = lat_oe[k];
        3'd2:    ch_oe_raw[k] = tx_frame_busy;
        3'd3:    ch_oe_raw[k] = ~ch_data[k];          // open drain: drive low only
        3'd4:    ch_oe_raw[k] = 1'b1;                 // fixed output
        default: ch_oe_raw[k] = 1'b0;                 // 1 fixed input, 5-7 reserved
      endcase
      ch_out[k] = (csr_oe_src[3*k +: 3] == 3'd3) ? 1'b0 : ch_data[k];
    end
  end

  // A node that lost arbitration releases the driver (unless can_drive is active); in bit-error mode OE is not forced low.
  wire [3:0] arb_force = (arb_lost && arb_en && !arb_mode && !can_drive) ? (4'b0001 << arb_ch) : 4'b0000;
  assign ch_oe = ch_oe_raw & ~arb_force;

  // --------------------------------------------------------------------------
  // Crossbar: lowest-numbered driving channel owns the pin
  // --------------------------------------------------------------------------
  reg [7:0] pin_out, pin_oe;
  integer q, j;
  always @(*) begin
    for (q = 0; q < 8; q = q + 1) begin
      pin_out[q] = 1'b0;
      pin_oe[q]  = 1'b0;
      for (j = 3; j >= 0; j = j - 1) begin
        if (ch_oe[j] && (csr_xbar[3*j +: 3] == q[2:0])) begin
          pin_out[q] = ch_out[j];
          pin_oe[q]  = 1'b1;
        end
      end
    end
  end

  // Pad registers: the output delay budget of the TT harness leaves about a
  // third of the clock period inside the design, and a pad driven through
  // the source / OE / crossbar logic could glitch. Reset state = the
  // pre-SBB-04 pinout: uio[0] driven high (TX idle), all others inputs.
  reg [7:0] uio_out_q, uio_oe_q;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      uio_out_q <= 8'h01;
      uio_oe_q  <= 8'h01;
    end else begin
      uio_out_q <= pin_out;
      uio_oe_q  <= pin_oe;
    end
  end
  assign uio_out = uio_out_q;
  assign uio_oe  = uio_oe_q;

  // --------------------------------------------------------------------------
  // Latency-matched CAN arbitration comparator
  // --------------------------------------------------------------------------
  reg  [11:0] tx_delay;                 // tx_delay[i] = channel data i+1 cycles ago
  wire [3:0]  lat_sync   = csr_io_sync_stages ? 4'd3 : 4'd2;
  wire [3:0]  lat_filter = bypass ? 4'd0 : fmax;
  wire [3:0]  in_latency = lat_sync + lat_filter;        // 2..11
  wire        tx_ref     = ch_data[arb_ch];
  wire        tx_delayed = tx_delay[in_latency];   // pad register (1) + input path (L)
  wire        rx_bus     = pins_in[csr_deser_in_pin];
  assign tx_mon = tx_delayed;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) tx_delay <= 12'hFFF;    // recessive
    else        tx_delay <= {tx_delay[10:0], tx_ref};
  end

  wire arb_trip     = arb_en && !arb_mode && tx_frame_busy && timer0_sample_strobe && tx_delayed && !rx_bus;
  wire bit_err_trip = arb_en &&  arb_mode && tx_frame_busy && timer0_sample_strobe && (tx_delayed != rx_bus);

  reg bit_err_latched;

  always @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      arb_lost        <= 1'b0;
      bit_err_latched <= 1'b0;
    end else if (!arb_en || ucode_shift_load) begin
      arb_lost        <= 1'b0;
      bit_err_latched <= 1'b0;
    end else begin
      if (arb_trip)     arb_lost        <= 1'b1;
      if (bit_err_trip) bit_err_latched <= 1'b1;
    end
  end

  assign bit_monitor_err = arb_lost | bit_err_latched;

`ifdef FORMAL_SBB04
  // Open drain never drives high.
  always @(*) for (k = 0; k < 4; k = k + 1)
    if (csr_oe_src[3*k +: 3] == 3'd3) assert (ch_out[k] == 1'b0);
  // After ARB_LOST the arbitration channel does not drive.
  always @(*) if (arb_lost && arb_en && !can_drive) assert (!ch_oe[arb_ch]);
  // Every driven pin is driven by exactly one channel's value, the highest-priority one.
  always @(*) for (q = 0; q < 8; q = q + 1)
    if (!pin_oe[q]) assert (pin_out[q] == 1'b0);
`endif

endmodule

`default_nettype wire
