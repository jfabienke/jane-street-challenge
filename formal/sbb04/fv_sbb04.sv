// ============================================================================
// File: formal/sbb04/fv_sbb04.sv
// Project: ProtoSeq (Jane Street Protocol Emulator ASIC, Gate G1 Frozen RTL)
// Description: Black-box Yosys SAT formal harnesses for rtl/sbb04_io/sbb04_io.sv
//              (zero RTL modifications, zero hierarchical probes):
//   1. fv_sbb04_open_drain_induct (PROVED UNBOUNDED via k-induction):
//        - P1: Pad-level open-drain safety invariant across all 8 pads uio[7:0]:
//              whenever every channel routed to pad p is open-drain (oe_src=3)
//              or disabled/fixed-input (oe_src in {1,5,6,7}), the registered pad
//              NEVER drives logic-1: !(uio_oe[p] && uio_out[p]).
//        - P3: Arbitration-loss pad release: when arb_en & arb_lost on the sole
//              channel routed to pad p, uio_oe[p] == 0 on the next clock edge.
//   2. fv_sbb04_open_drain_func (BMC depth 24 from reset):
//        - P2: Exact open-drain functional equivalence across all 6 data sources
//              (pin_latch, tx_serial, line_coder, timer_clk, glitch, spi_sck):
//              uio_oe[p] == ~ch0_data_prev and uio_oe[p] -> (uio_out[p] == 0).
//   3. fv_sbb04_cover (non-vacuous witness traces):
//        - C1: Reachable open-drain drive-low (uio_oe[0]=1, uio_out[0]=0).
//        - C2: Reachable drive-low -> release-to-Hi-Z transition on pad 0.
//        - C3: Reachable CAN arbitration-loss forced pad release (uio_oe[0]: 1->0).
// ============================================================================

`default_nettype none

module fv_sbb04_open_drain_induct (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        core_rst_n,
    input  wire [7:0]  uio_in,
    input  wire        csr_io_sync_stages,
    input  wire [1:0]  csr_io_glitch_cfg,
    input  wire [11:0] csr_out_src,
    input  wire [11:0] csr_oe_src,
    input  wire [11:0] csr_xbar,
    input  wire [3:0]  csr_io_arb_ctrl,
    input  wire [1:0]  csr_io_spi_mode,
    input  wire [2:0]  csr_deser_in_pin,
    input  wire [3:0]  ucode_pin_out,
    input  wire [3:0]  ucode_pin_oe,
    input  wire        ucode_shift_load,
    input  wire        ucode_timer0_start,
    input  wire        tx_serial_out,
    input  wire        line_coder_out,
    input  wire        tx_frame_busy,
    input  wire        tx_last_bit,
    input  wire        timer0_strobe,
    input  wire        glitch_pulse,
    input  wire        timer0_sample_strobe,
    output wire [7:0]  uio_out,
    output wire [7:0]  uio_oe,
    output wire [7:0]  pins_in,
    output wire        arb_lost,
    output wire        bit_monitor_err,
    output wire        tx_mon
);

  sbb04_io dut (
      .clk                  (clk),
      .rst_n                (rst_n),
      .core_rst_n           (core_rst_n),
      .uio_in               (uio_in),
      .uio_out              (uio_out),
      .uio_oe               (uio_oe),
      .pins_in              (pins_in),
      .csr_io_sync_stages   (csr_io_sync_stages),
      .csr_io_glitch_cfg    (csr_io_glitch_cfg),
      .csr_out_src          (csr_out_src),
      .csr_oe_src           (csr_oe_src),
      .csr_xbar             (csr_xbar),
      .csr_io_arb_ctrl      (csr_io_arb_ctrl),
      .csr_io_spi_mode      (csr_io_spi_mode),
      .csr_deser_in_pin     (csr_deser_in_pin),
      .ucode_pin_out        (ucode_pin_out),
      .ucode_pin_oe         (ucode_pin_oe),
      .ucode_shift_load     (ucode_shift_load),
      .ucode_timer0_start   (ucode_timer0_start),
      .tx_serial_out        (tx_serial_out),
      .line_coder_out       (line_coder_out),
      .tx_frame_busy        (tx_frame_busy),
      .tx_last_bit          (tx_last_bit),
      .timer0_strobe        (timer0_strobe),
      .glitch_pulse         (glitch_pulse),
      .timer0_sample_strobe (timer0_sample_strobe),
      .arb_lost             (arb_lost),
      .bit_monitor_err      (bit_monitor_err),
      .tx_mon               (tx_mon)
  );

  function automatic logic is_od_or_off(input logic [2:0] oe_src);
    begin
      is_od_or_off = (oe_src == 3'd3) || (oe_src == 3'd1) || (oe_src >= 3'd5);
    end
  endfunction

  reg [7:0] pad_od_safe_now;
  reg [7:0] pad_sole_arb_now;
  integer p_idx, ch_idx;
  always @(*) begin
    for (p_idx = 0; p_idx < 8; p_idx = p_idx + 1) begin
      pad_od_safe_now[p_idx]  = 1'b1;
      pad_sole_arb_now[p_idx] = 1'b0;
      for (ch_idx = 0; ch_idx < 4; ch_idx = ch_idx + 1) begin
        if (csr_xbar[3*ch_idx +: 3] == p_idx[2:0]) begin
          if (!is_od_or_off(csr_oe_src[3*ch_idx +: 3]))
            pad_od_safe_now[p_idx] = 1'b0;
          if (csr_io_arb_ctrl[0] && arb_lost && (csr_io_arb_ctrl[2:1] == ch_idx[1:0]))
            pad_sole_arb_now[p_idx] = 1'b1;
        end
      end
      // Clear pad_sole_arb_now if any non-arbitration channel also maps to pad p_idx
      for (ch_idx = 0; ch_idx < 4; ch_idx = ch_idx + 1) begin
        if ((csr_xbar[3*ch_idx +: 3] == p_idx[2:0]) && (csr_io_arb_ctrl[2:1] != ch_idx[1:0]))
          pad_sole_arb_now[p_idx] = 1'b0;
      end
    end
  end

  reg       past_valid;
  reg [7:0] prev_pad_od_safe;
  reg [7:0] prev_pad_sole_arb;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      past_valid        <= 1'b0;
      prev_pad_od_safe  <= 8'h00;
      prev_pad_sole_arb <= 8'h00;
    end else begin
      past_valid        <= 1'b1;
      prev_pad_od_safe  <= pad_od_safe_now;
      prev_pad_sole_arb <= pad_sole_arb_now;
    end
  end

  genvar g;
  generate
    for (g = 0; g < 8; g = g + 1) begin : gen_pad_induct
      always @(posedge clk) begin
        if (rst_n && past_valid) begin
          // P1: Open-drain pad NEVER drives logic-1 (uio_oe & uio_out == 0)
          if (prev_pad_od_safe[g]) begin
            assert (!(uio_oe[g] && uio_out[g]));
          end
          // P3: Arbitration loss forces sole driving channel's pad OE low
          if (prev_pad_sole_arb[g]) begin
            assert (uio_oe[g] == 1'b0);
          end
        end
      end
    end
  endgenerate
endmodule

module fv_sbb04_open_drain_func (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        core_rst_n,
    input  wire [7:0]  uio_in,
    input  wire        csr_io_sync_stages,
    input  wire [1:0]  csr_io_glitch_cfg,
    input  wire [11:0] csr_out_src,
    input  wire [11:0] csr_oe_src,
    input  wire [11:0] csr_xbar,
    input  wire [3:0]  csr_io_arb_ctrl,
    input  wire [1:0]  csr_io_spi_mode,
    input  wire [2:0]  csr_deser_in_pin,
    input  wire [3:0]  ucode_pin_out,
    input  wire [3:0]  ucode_pin_oe,
    input  wire        ucode_shift_load,
    input  wire        ucode_timer0_start,
    input  wire        tx_serial_out,
    input  wire        line_coder_out,
    input  wire        tx_frame_busy,
    input  wire        tx_last_bit,
    input  wire        timer0_strobe,
    input  wire        glitch_pulse,
    input  wire        timer0_sample_strobe,
    output wire [7:0]  uio_out,
    output wire [7:0]  uio_oe,
    output wire [7:0]  pins_in,
    output wire        arb_lost,
    output wire        bit_monitor_err,
    output wire        tx_mon
);

  sbb04_io dut (
      .clk                  (clk),
      .rst_n                (rst_n),
      .core_rst_n           (core_rst_n),
      .uio_in               (uio_in),
      .uio_out              (uio_out),
      .uio_oe               (uio_oe),
      .pins_in              (pins_in),
      .csr_io_sync_stages   (csr_io_sync_stages),
      .csr_io_glitch_cfg    (csr_io_glitch_cfg),
      .csr_out_src          (csr_out_src),
      .csr_oe_src           (csr_oe_src),
      .csr_xbar             (csr_xbar),
      .csr_io_arb_ctrl      (csr_io_arb_ctrl),
      .csr_io_spi_mode      (csr_io_spi_mode),
      .csr_deser_in_pin     (csr_deser_in_pin),
      .ucode_pin_out        (ucode_pin_out),
      .ucode_pin_oe         (ucode_pin_oe),
      .ucode_shift_load     (ucode_shift_load),
      .ucode_timer0_start   (ucode_timer0_start),
      .tx_serial_out        (tx_serial_out),
      .line_coder_out       (line_coder_out),
      .tx_frame_busy        (tx_frame_busy),
      .tx_last_bit          (tx_last_bit),
      .timer0_strobe        (timer0_strobe),
      .glitch_pulse         (glitch_pulse),
      .timer0_sample_strobe (timer0_sample_strobe),
      .arb_lost             (arb_lost),
      .bit_monitor_err      (bit_monitor_err),
      .tx_mon               (tx_mon)
  );

  // Independent black-box reference model for Channel 0 logical data across all 6 sources
  reg ch0_lat_out_ref, timer_clk_ref, spi_clk0_ref, spi_clk1_ref;
  always @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      ch0_lat_out_ref <= 1'b1;
      timer_clk_ref   <= 1'b0;
      spi_clk0_ref    <= 1'b0;
      spi_clk1_ref    <= 1'b0;
    end else begin
      case ({ucode_pin_oe[0], ucode_pin_out[0]})
        2'b01:   ch0_lat_out_ref <= 1'b1;
        2'b10:   ch0_lat_out_ref <= 1'b0;
        2'b11:   ch0_lat_out_ref <= 1'b1;
        default: ;
      endcase
      if (ucode_timer0_start) timer_clk_ref <= 1'b0;
      else if (timer0_strobe) timer_clk_ref <= ~timer_clk_ref;

      if (!tx_frame_busy || timer0_strobe || ucode_timer0_start) spi_clk0_ref <= 1'b0;
      else if (timer0_sample_strobe)                            spi_clk0_ref <= 1'b1;

      if (ucode_shift_load)          spi_clk1_ref <= 1'b1;
      else if (!tx_frame_busy)       spi_clk1_ref <= 1'b0;
      else if (timer0_strobe)        spi_clk1_ref <= !tx_last_bit;
      else if (timer0_sample_strobe) spi_clk1_ref <= 1'b0;
    end
  end

  wire spi_sck_ref = csr_io_spi_mode[1] ^ (csr_io_spi_mode[0] ? spi_clk1_ref : spi_clk0_ref);
  reg  ch0_data_ref;
  always @(*) begin
    case (csr_out_src[2:0])
      3'd0:    ch0_data_ref = ch0_lat_out_ref;
      3'd1:    ch0_data_ref = tx_serial_out;
      3'd2:    ch0_data_ref = line_coder_out;
      3'd3:    ch0_data_ref = timer_clk_ref;
      3'd4:    ch0_data_ref = glitch_pulse;
      3'd5:    ch0_data_ref = spi_sck_ref;
      default: ch0_data_ref = 1'b0;
    endcase
  end

  reg [7:0] pad_sole_ch0_now;
  integer p_idx, ch_idx;
  always @(*) begin
    for (p_idx = 0; p_idx < 8; p_idx = p_idx + 1) begin
      pad_sole_ch0_now[p_idx] = (csr_xbar[2:0] == p_idx[2:0]);
      for (ch_idx = 1; ch_idx < 4; ch_idx = ch_idx + 1) begin
        if (csr_xbar[3*ch_idx +: 3] == p_idx[2:0])
          pad_sole_ch0_now[p_idx] = 1'b0;
      end
    end
  end

  wire ch0_od_unforced = (csr_oe_src[2:0] == 3'd3) &&
                         !(arb_lost && csr_io_arb_ctrl[0] && (csr_io_arb_ctrl[2:1] == 2'd0));

  reg       past_valid;
  reg [7:0] prev_pad_sole_ch0;
  reg       prev_ch0_od_unforced;
  reg       prev_ch0_data;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      past_valid           <= 1'b0;
      prev_pad_sole_ch0    <= 8'h00;
      prev_ch0_od_unforced <= 1'b0;
      prev_ch0_data        <= 1'b0;
    end else begin
      past_valid           <= 1'b1;
      prev_pad_sole_ch0    <= pad_sole_ch0_now;
      prev_ch0_od_unforced <= ch0_od_unforced;
      prev_ch0_data        <= ch0_data_ref;
    end
  end

  genvar g;
  generate
    for (g = 0; g < 8; g = g + 1) begin : gen_pad_func
      always @(posedge clk) begin
        if (rst_n && past_valid && prev_pad_sole_ch0[g] && prev_ch0_od_unforced) begin
          // P2: Sole open-drain channel drives low iff logical data==0, releases iff data==1
          assert (uio_oe[g] == ~prev_ch0_data);
          if (uio_oe[g]) assert (uio_out[g] == 1'b0);
        end
      end
    end
  endgenerate
endmodule

module fv_sbb04_cover (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        core_rst_n,
    input  wire [7:0]  uio_in,
    input  wire [2:0]  ch0_out_src,
    input  wire [3:0]  ucode_pin_out,
    input  wire [3:0]  ucode_pin_oe,
    input  wire        ucode_shift_load,
    input  wire        ucode_timer0_start,
    input  wire        tx_serial_out,
    input  wire        line_coder_out,
    input  wire        tx_frame_busy,
    input  wire        tx_last_bit,
    input  wire        timer0_strobe,
    input  wire        glitch_pulse,
    input  wire        timer0_sample_strobe,
    input  wire        arb_en,
    output wire [7:0]  uio_out,
    output wire [7:0]  uio_oe,
    output wire        arb_lost,
    output wire        cov_od_drive_low,
    output wire        cov_od_release_after_low,
    output wire        cov_arb_loss_release
);

  // Ch0 on uio[0] in Open-Drain mode (oe_src=3); Ch1..3 fixed-input (oe_src=1)
  wire [11:0] csr_out_src = {9'd0, ch0_out_src};
  wire [11:0] csr_oe_src  = {3'd1, 3'd1, 3'd1, 3'd3};
  wire [11:0] csr_xbar    = {3'd3, 3'd2, 3'd1, 3'd0};
  wire [3:0]  csr_arb     = {1'b0, 2'd0, arb_en};

  wire [7:0] pins_in;
  wire       bit_monitor_err, tx_mon;

  sbb04_io dut (
      .clk                  (clk),
      .rst_n                (rst_n),
      .core_rst_n           (core_rst_n),
      .uio_in               (uio_in),
      .uio_out              (uio_out),
      .uio_oe               (uio_oe),
      .pins_in              (pins_in),
      .csr_io_sync_stages   (1'b0),
      .csr_io_glitch_cfg    (2'b00),
      .csr_out_src          (csr_out_src),
      .csr_oe_src           (csr_oe_src),
      .csr_xbar             (csr_xbar),
      .csr_io_arb_ctrl      (csr_arb),
      .csr_io_spi_mode      (2'b00),
      .csr_deser_in_pin     (3'd0),
      .ucode_pin_out        (ucode_pin_out),
      .ucode_pin_oe         (ucode_pin_oe),
      .ucode_shift_load     (ucode_shift_load),
      .ucode_timer0_start   (ucode_timer0_start),
      .tx_serial_out        (tx_serial_out),
      .line_coder_out       (line_coder_out),
      .tx_frame_busy        (tx_frame_busy),
      .tx_last_bit          (tx_last_bit),
      .timer0_strobe        (timer0_strobe),
      .glitch_pulse         (glitch_pulse),
      .timer0_sample_strobe (timer0_sample_strobe),
      .arb_lost             (arb_lost),
      .bit_monitor_err      (bit_monitor_err),
      .tx_mon               (tx_mon)
  );

  reg past_valid, prev_oe0, prev_out0;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      past_valid <= 1'b0;
      prev_oe0   <= 1'b0;
      prev_out0  <= 1'b0;
    end else begin
      past_valid <= 1'b1;
      prev_oe0   <= uio_oe[0];
      prev_out0  <= uio_out[0];
    end
  end

  // C1: Pad 0 actively drives logic-0 in open-drain mode
  assign cov_od_drive_low         = rst_n && core_rst_n && past_valid && (uio_oe[0] == 1'b1) && (uio_out[0] == 1'b0);
  // C2: Pad 0 transitions from actively driving low to released Hi-Z (oe=0)
  assign cov_od_release_after_low = rst_n && core_rst_n && past_valid && (prev_oe0 == 1'b1) && (prev_out0 == 1'b0) && (uio_oe[0] == 1'b0);
  // C3: Arbitration loss trips and forces an active pad into Hi-Z (oe=0)
  assign cov_arb_loss_release     = rst_n && core_rst_n && past_valid && arb_en && arb_lost && (uio_oe[0] == 1'b0) && (prev_oe0 == 1'b1);
endmodule
`default_nettype wire
