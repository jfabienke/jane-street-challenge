// ============================================================================
// File: fpga/rtl/fpga_oracle_bist.sv
// Project: Jane Street Protocol Emulator (Tang Nano 20K Bring-Up Target)
// Description: Autonomous In-Fabric Built-In Self-Test (BIST) Engine.
//              Directly exercises SBB-01 (Galois CRC), SBB-05 (Frac-N Baud),
//              and protocol framing against the authoritative mathematical
//              oracles in tests/oracles/ and tests/golden_vectors/*.json.
// ============================================================================

`default_nettype none

import proto_pkg::*;

module fpga_oracle_bist (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        retest_btn,       // Button S1 (Pin 87): re-trigger BIST on press

    // Individual Oracle Pass Status
    output reg         pass_can15,       // CAN 2.0B CRC-15 Oracle Pass
    output reg         pass_usb,         // USB 1.1/2.0 CRC-5 & CRC-16 Oracle Pass
    output reg         pass_eth32,       // Ethernet IEEE 802.3 CRC-32 Oracle Pass
    output reg         pass_uart,        // UART 8E1/8O1 Framing & Parity Oracle Pass
    output reg         pass_frac_baud,   // SBB-05 Fractional-N Baud Generator Oracle Pass
    output reg         bist_all_pass,    // All Oracle tests verified clean
    output reg         bist_running      // High while BIST sequence is actively evaluating
);

  // --------------------------------------------------------------------------
  // BIST Sequencing State Machine Enum
  // --------------------------------------------------------------------------
  typedef enum logic [4:0] {
    ST_IDLE          = 5'd0,
    // Test 1: CAN CRC-15
    ST_CAN_INIT      = 5'd1,
    ST_CAN_STREAM    = 5'd2,
    ST_CAN_CHECK     = 5'd3,
    // Test 2: USB CRC-5
    ST_USB5_INIT     = 5'd4,
    ST_USB5_STREAM   = 5'd5,
    ST_USB5_CHECK    = 5'd6,
    // Test 3: Ethernet CRC-32 (64-byte frame receive residue check)
    ST_ETH_INIT      = 5'd7,
    ST_ETH_STREAM    = 5'd8,
    ST_ETH_CHECK     = 5'd9,
    // Test 4: UART 8E1 Parity (1-bit CRC LFSR verification: poly 1, width 1)
    ST_UART_INIT1    = 5'd10,
    ST_UART_STREAM1  = 5'd11,
    ST_UART_CHECK1   = 5'd12,
    ST_UART_INIT2    = 5'd13,
    ST_UART_STREAM2  = 5'd14,
    ST_UART_CHECK2   = 5'd15,
    // Test 5: SBB-05 Fractional-N Baud Sequence (N=4, F=128)
    ST_FRAC_INIT     = 5'd16,
    ST_FRAC_EVAL     = 5'd17,
    ST_DONE          = 5'd18
  } bist_state_t;

  bist_state_t state;
  reg [6:0] step_cnt;
  reg [9:0] eth_bit_cnt;
  reg       uart_p1_ok;
  reg [7:0] frac_cycle_cnt;
  reg [7:0] last_strobe_cycle;
  reg [3:0] frac_strobe_cnt;
  reg       frac_mismatch;

  // --------------------------------------------------------------------------
  // Button S1 Synchronizer & Glitch Filter (Tang Nano 20K pin 87, active-high)
  // --------------------------------------------------------------------------
  reg [2:0] s1_sync;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) s1_sync <= 3'b000;
    else        s1_sync <= {s1_sync[1:0], retest_btn};
  end

`ifdef SYNTHESIS
  localparam int DEBOUNCE_LIMIT = 65535; // ~2.4 ms filter at 27 MHz
`else
  localparam int DEBOUNCE_LIMIT = 2;     // fast in simulation
`endif

  reg [16:0] s1_debounce_cnt;
  reg        s1_debounced;
  reg        s1_debounced_d;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s1_debounce_cnt <= 17'd0;
      s1_debounced    <= 1'b0;
      s1_debounced_d  <= 1'b0;
    end else begin
      s1_debounced_d <= s1_debounced;
      if (s1_sync[1] != s1_debounced) begin
        s1_debounce_cnt <= s1_debounce_cnt + 17'd1;
        if (s1_debounce_cnt >= DEBOUNCE_LIMIT) begin
          s1_debounced    <= s1_sync[1];
          s1_debounce_cnt <= 17'd0;
        end
      end else begin
        s1_debounce_cnt <= 17'd0;
      end
    end
  end

  wire retest_trigger = (s1_debounced && !s1_debounced_d);

  // --------------------------------------------------------------------------
  // SBB-01 Galois CRC LFSR Hardware Under Test
  // --------------------------------------------------------------------------
  reg         crc_en;
  reg         crc_reset;
  reg         crc_din;
  reg  [31:0] crc_poly;
  reg  [31:0] crc_seed;
  reg  [31:0] crc_expect;
  reg  [7:0]  crc_config;
  wire [31:0] crc_reg;
  wire [31:0] crc_out;
  wire        crc_valid;

  sbb01_galois_crc u_crc_engine (
      .clk             (clk),
      .rst_n           (rst_n),
      .crc_en          (crc_en),
      .crc_reset       (crc_reset),
      .app_en          (1'b0),
      .data_in         (crc_din),
      .csr_crc_poly    (crc_poly),
      .csr_crc_seed    (crc_seed),
      .csr_crc_expect  (crc_expect),
      .csr_crc_config  (crc_config),
      .crc_reg         (crc_reg),
      .crc_out         (crc_out),
      .crc_valid       (crc_valid)
  );

  // --------------------------------------------------------------------------
  // SBB-05 Fractional-N Baud Generator Hardware Under Test
  // --------------------------------------------------------------------------
  reg         timer_start;
  reg  [15:0] timer_reload;
  reg  [7:0]  timer_frac;
  wire        timer_zero;
  wire        carry_stretch;
  wire [7:0]  phase_acc;

  // Halt timer outside of Test 5 to prevent background periodic rollover races
  wire timer_abort = (state != ST_FRAC_INIT && state != ST_FRAC_EVAL);

  sbb05_down_counter u_down_counter (
      .clk            (clk),
      .rst_n          (rst_n),
      .core_paused    (1'b0),
      .start_strobe   (timer_start),
      .timer_mode     (2'b01), // Periodic mode
      .prescaler_tick (1'b1),  // /1 divide
      .carry_stretch  (carry_stretch),
      .reload_val     (timer_reload),
      .half_bit_arm   (1'b0),
      .half_bit_val   (16'd0),
      .abort_halt     (timer_abort),
      .counter_val    (),
      .timer_zero     (timer_zero),
      .active         ()
  );

  sbb05_frac_baud u_frac_baud (
      .clk            (clk),
      .rst_n          (rst_n),
      .core_paused    (1'b0),
      .clear_acc      (timer_start),
      .timer_zero     (timer_zero),
      .frac_step      (timer_frac),
      .carry_stretch  (carry_stretch),
      .phase_acc      (phase_acc)
  );

  // --------------------------------------------------------------------------
  // Golden Oracle Test Vectors
  // --------------------------------------------------------------------------
  // Test 1: CAN 2.0B Standard Frame (can_golden.json: ID=0x123, DLC=2, Data=0x55, 0xAA)
  // Poly: 0x4599, Seed: 0x0000, 35 unstuffed bits. Expected CRC-15: 0x1095.
  localparam int CAN_BITS = 35;
  localparam [CAN_BITS-1:0] CAN_STREAM = 35'b00010010001100000100101010110101010; // Bit sequence in transmission order
  localparam [14:0] CAN_EXPECT_CRC = 15'h1095;

  // Test 2: USB 1.1 SETUP Token CRC-5 (usb_golden.json: Addr=0, Endp=0)
  // Poly: 0x05, Seed: 0x1F, 11 bits (all zeros). Expected CRC-5: 0x08.
  localparam int USB_TOK_BITS = 11;
  localparam [USB_TOK_BITS-1:0] USB_TOK_STREAM = 11'b00000000000;
  localparam [4:0] USB_EXPECT_CRC5 = 5'h08;

  // Test 3: Ethernet IEEE 802.3 ARP Request Broadcast Frame (ethernet_golden.json)
  // Full 64-byte frame (60 bytes payload/padding + 4 bytes FCS).
  // Seed: 0xFFFFFFFF, Poly: 0x04C11DB7, Expected receiver residue: 0xC704DD7B.
  localparam int ETH_FRAME_BITS  = 512;
  localparam [511:0] ETH_ARP_PAYLOAD = 512'hffffffffffff_525400123456_0806_0001_0800_0604_0001_525400123456_c0a80164_000000000000_c0a80101_000000000000000000000000000000000000_e79ff867;
  localparam [31:0] ETH_EXPECT_RESIDUE = 32'hC704_DD7B;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state             <= ST_IDLE;
      step_cnt          <= 7'd0;
      eth_bit_cnt       <= 10'd0;
      uart_p1_ok        <= 1'b0;
      frac_cycle_cnt    <= 8'd0;
      last_strobe_cycle <= 8'd0;
      frac_strobe_cnt   <= 4'd0;
      frac_mismatch     <= 1'b0;

      crc_en         <= 1'b0;
      crc_reset      <= 1'b0;
      crc_din        <= 1'b0;
      crc_poly       <= 32'd0;
      crc_seed       <= 32'd0;
      crc_expect     <= 32'd0;
      crc_config     <= 8'd0;

      timer_start    <= 1'b0;
      timer_reload   <= 16'd0;
      timer_frac     <= 8'd0;

      pass_can15     <= 1'b0;
      pass_usb       <= 1'b0;
      pass_eth32     <= 1'b0;
      pass_uart      <= 1'b0;
      pass_frac_baud <= 1'b0;
      bist_all_pass  <= 1'b0;
      bist_running   <= 1'b1;
    end else begin
      // Default strobes
      crc_en      <= 1'b0;
      crc_reset   <= 1'b0;
      timer_start <= 1'b0;

      // Re-trigger request from S1 button
      if (retest_trigger && state == ST_DONE) begin
        state             <= ST_IDLE;
        step_cnt          <= 7'd0;
        eth_bit_cnt       <= 10'd0;
        uart_p1_ok        <= 1'b0;
        frac_cycle_cnt    <= 8'd0;
        last_strobe_cycle <= 8'd0;
        frac_strobe_cnt   <= 4'd0;
        frac_mismatch     <= 1'b0;
        pass_can15        <= 1'b0;
        pass_usb          <= 1'b0;
        pass_eth32        <= 1'b0;
        pass_uart         <= 1'b0;
        pass_frac_baud    <= 1'b0;
        bist_all_pass     <= 1'b0;
        bist_running      <= 1'b1;
      end

      case (state)
        // --------------------------------------------------------------------
        // Initial Startup Delay (let logic settle after POR)
        // --------------------------------------------------------------------
        ST_IDLE: begin
          bist_running <= 1'b1;
          step_cnt     <= step_cnt + 7'd1;
          if (step_cnt == 7'd16) begin
            state <= ST_CAN_INIT;
          end
        end

        // --------------------------------------------------------------------
        // Test 1: CAN-15 Oracle Verification
        // --------------------------------------------------------------------
        ST_CAN_INIT: begin
          crc_poly    <= 32'h0000_4599;
          crc_seed    <= 32'h0000_0000;
          crc_expect  <= {17'd0, CAN_EXPECT_CRC};
          crc_config  <= 8'd14; // Width 15, no reflection
          crc_reset   <= 1'b1;
          step_cnt    <= 7'd0;
          state       <= ST_CAN_STREAM;
        end

        ST_CAN_STREAM: begin
          if (step_cnt < CAN_BITS) begin
            crc_en   <= 1'b1;
            crc_din  <= CAN_STREAM[CAN_BITS - 1 - step_cnt];
            step_cnt <= step_cnt + 7'd1;
          end else begin
            state <= ST_CAN_CHECK;
          end
        end

        ST_CAN_CHECK: begin
`ifndef SYNTHESIS
          $display("[BIST DEBUG] CAN CRC-15 computed: 0x%04X, expected: 0x%04X", crc_reg[14:0], CAN_EXPECT_CRC);
`endif
          pass_can15 <= (crc_reg[14:0] == CAN_EXPECT_CRC);
          state      <= ST_USB5_INIT;
        end

        // --------------------------------------------------------------------
        // Test 2: USB CRC-5 Oracle Verification
        // --------------------------------------------------------------------
        ST_USB5_INIT: begin
          crc_poly   <= 32'h0000_0005;
          crc_seed   <= 32'h0000_001F;
          crc_expect <= {27'd0, USB_EXPECT_CRC5};
          crc_config <= 8'h84; // Width 5, xor_out=1
          crc_reset  <= 1'b1;
          step_cnt   <= 7'd0;
          state      <= ST_USB5_STREAM;
        end

        ST_USB5_STREAM: begin
          if (step_cnt < USB_TOK_BITS) begin
            crc_en   <= 1'b1;
            crc_din  <= USB_TOK_STREAM[USB_TOK_BITS - 1 - step_cnt];
            step_cnt <= step_cnt + 7'd1;
          end else begin
            state <= ST_USB5_CHECK;
          end
        end

        ST_USB5_CHECK: begin
`ifndef SYNTHESIS
          $display("[BIST DEBUG] USB CRC-5 computed: 0x%02X, expected: 0x%02X", crc_out[4:0], USB_EXPECT_CRC5);
`endif
          pass_usb <= (crc_out[4:0] == USB_EXPECT_CRC5);
          state    <= ST_ETH_INIT;
        end

        // --------------------------------------------------------------------
        // Test 3: Ethernet IEEE 802.3 CRC-32 Oracle Verification (64-byte ARP Frame)
        // --------------------------------------------------------------------
        ST_ETH_INIT: begin
          crc_poly    <= 32'h04C1_1DB7;
          crc_seed    <= 32'hFFFF_FFFF;
          crc_expect  <= ETH_EXPECT_RESIDUE;
          crc_config  <= 8'd31; // Width 32
          crc_reset   <= 1'b1;
          eth_bit_cnt <= 10'd0;
          state       <= ST_ETH_STREAM;
        end

        ST_ETH_STREAM: begin
          if (eth_bit_cnt < ETH_FRAME_BITS) begin
            crc_en      <= 1'b1;
            // Transmit each byte LSB-first onto wire as required by IEEE 802.3
            crc_din     <= ETH_ARP_PAYLOAD[9'd504 - {eth_bit_cnt[9:3], 3'b000} + {6'd0, eth_bit_cnt[2:0]}];
            eth_bit_cnt <= eth_bit_cnt + 10'd1;
          end else begin
            state <= ST_ETH_CHECK;
          end
        end

        ST_ETH_CHECK: begin
`ifndef SYNTHESIS
          $display("[BIST DEBUG] Ethernet ARP CRC-32 residue: 0x%08X (expected: 0x%08X), valid: %b",
                   crc_reg, ETH_EXPECT_RESIDUE, crc_valid);
`endif
          pass_eth32 <= crc_valid;
          state      <= ST_UART_INIT1;
        end

        // --------------------------------------------------------------------
        // Test 4: UART 8E1 Parity Verification via 1-Bit LFSR CRC Engine
        // --------------------------------------------------------------------
        // Byte 1: 0x55 (4 ones) -> Even parity bit must be 0
        ST_UART_INIT1: begin
          crc_poly    <= 32'h0000_0001;
          crc_seed    <= 32'h0000_0000;
          crc_expect  <= 32'h0000_0000;
          crc_config  <= 8'd0; // Width 1 bit (csr_crc_config[4:0] == 0)
          crc_reset   <= 1'b1;
          step_cnt    <= 7'd0;
          state       <= ST_UART_STREAM1;
        end

        ST_UART_STREAM1: begin
          if (step_cnt < 7'd8) begin
            crc_en   <= 1'b1;
            crc_din  <= (8'h55 >> step_cnt) & 1'b1;
            step_cnt <= step_cnt + 7'd1;
          end else begin
            state <= ST_UART_CHECK1;
          end
        end

        ST_UART_CHECK1: begin
`ifndef SYNTHESIS
          $display("[BIST DEBUG] UART 1-bit Parity for 0x55: computed %b, expected 0", crc_reg[0]);
`endif
          uart_p1_ok <= (crc_reg[0] == 1'b0);
          state      <= ST_UART_INIT2;
        end

        // Byte 2: 0x6B (5 ones) -> Even parity bit must be 1
        ST_UART_INIT2: begin
          crc_poly    <= 32'h0000_0001;
          crc_seed    <= 32'h0000_0000;
          crc_expect  <= 32'h0000_0001;
          crc_config  <= 8'd0; // Width 1 bit
          crc_reset   <= 1'b1;
          step_cnt    <= 7'd0;
          state       <= ST_UART_STREAM2;
        end

        ST_UART_STREAM2: begin
          if (step_cnt < 7'd8) begin
            crc_en   <= 1'b1;
            crc_din  <= (8'h6B >> step_cnt) & 1'b1;
            step_cnt <= step_cnt + 7'd1;
          end else begin
            state <= ST_UART_CHECK2;
          end
        end

        ST_UART_CHECK2: begin
`ifndef SYNTHESIS
          $display("[BIST DEBUG] UART 1-bit Parity for 0x6B: computed %b, expected 1", crc_reg[0]);
`endif
          pass_uart <= uart_p1_ok & (crc_reg[0] == 1'b1);
          state     <= ST_FRAC_INIT;
        end

        // --------------------------------------------------------------------
        // Test 5: SBB-05 Fractional-N Baud Generator Oracle Verification
        // --------------------------------------------------------------------
        ST_FRAC_INIT: begin
          // Target: N=4, F=128 (half-cycle fraction, period 4.5)
          // Mathematical oracle behavior:
          // Strobe 0: initial countdown from start = 5 cycles (4-cycle reload + 1 start latency)
          // Strobe 1: reload N = 4 cycles
          // Strobe 2: reload N+1 = 5 cycles (phase accumulator carry_stretch)
          // Strobe 3: reload N = 4 cycles
          timer_reload      <= 16'd4;
          timer_frac        <= 8'd128;
          timer_start       <= 1'b1;
          frac_cycle_cnt    <= 8'd0;
          frac_strobe_cnt   <= 4'd0;
          last_strobe_cycle <= 8'd0;
          frac_mismatch     <= 1'b0;
          state             <= ST_FRAC_EVAL;
        end

        ST_FRAC_EVAL: begin
          frac_cycle_cnt <= frac_cycle_cnt + 8'd1;

          if (timer_zero) begin
`ifndef SYNTHESIS
            $display("[BIST DEBUG] Frac-N strobe %0d at cycle %0d (interval %0d)",
                     frac_strobe_cnt, frac_cycle_cnt, frac_cycle_cnt - last_strobe_cycle);
`endif
            last_strobe_cycle <= frac_cycle_cnt;
            frac_strobe_cnt   <= frac_strobe_cnt + 4'd1;
            case (frac_strobe_cnt)
              4'd0: if ((frac_cycle_cnt - last_strobe_cycle) != 8'd5) frac_mismatch <= 1'b1;
              4'd1: if ((frac_cycle_cnt - last_strobe_cycle) != 8'd4) frac_mismatch <= 1'b1;
              4'd2: if ((frac_cycle_cnt - last_strobe_cycle) != 8'd5) frac_mismatch <= 1'b1;
              4'd3: if ((frac_cycle_cnt - last_strobe_cycle) != 8'd4) frac_mismatch <= 1'b1;
              default: ;
            endcase
          end

          if (frac_cycle_cnt >= 8'd22) begin
            pass_frac_baud <= (!frac_mismatch && (frac_strobe_cnt >= 4'd4));
            state          <= ST_DONE;
          end
        end

        // --------------------------------------------------------------------
        // Test Suite Complete: Latch Overall Result
        // --------------------------------------------------------------------
        ST_DONE: begin
          bist_running  <= 1'b0;
          bist_all_pass <= pass_can15 & pass_usb & pass_eth32 & pass_uart & pass_frac_baud;
        end

        default: state <= ST_IDLE;
      endcase
    end
  end

endmodule
