// ============================================================================
// File: rtl/sbb01_shift/sbb01_rx_deserializer.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-01 32-bit RX Deserializer with start-edge phase detector,
//              mid-bit sampling, holding register, sticky completion flag,
//              hardware auto-push, and framing error detection.
// ============================================================================

`include "proto_defs.svh"

module sbb01_rx_deserializer (
    input  wire        clk,
    input  wire        rst_n,

    // Serial Data & Clock Inputs
    input  wire        rx_serial_in,     // Synchronized RX pin input
    input  wire        timer1_strobe,    // Mid-bit sampling strobe from SBB-05
    input  wire        ext_clk_pulse,    // Synchronized pulse from external clock pin

    // Microcode Control
    input  wire        rx_fifo_push,     // Microcode manual push to RX FIFO (clears sticky flag)

    // CSR Configuration
    input  wire [5:0]  csr_rx_frame_len, // Frame bit count (1 to 32)
    input  wire [1:0]  csr_rx_clk_sel,   // 00=Microcode/Direct, 01=Timer1, 10=ExtPin, 11=Reserved
    input  wire        csr_rx_auto_arm,  // Enable start-edge detection & auto re-arm
    input  wire        csr_rx_auto_push, // Push holding reg to RX FIFO automatically on completion
    input  wire        csr_rx_framing_check,// Validate final stop bit is high
    input  wire        csr_rx_shifter_dir,// 0 = Shift Right (LSB first), 1 = Shift Left (MSB first)

    // Timer 1 Control Strobes (to SBB-05)
    output reg         timer1_arm_half_bit,// Trigger Timer 1 initial half-bit delay
    output reg         timer1_arm_full_bit,// Trigger Timer 1 full-bit reload
    output reg         timer1_abort_halt,  // Abort Timer 1 on false-start glitch

    // Holding Register & Status Flags
    output reg  [31:0] rx_holding_reg,   // Decoupled holding register for FIFO ingress
    output reg  [31:0] rx_shift_reg,     // Active deserializer shift register
    output reg         rx_frame_done,    // Sticky frame completion flag (cleared on push)
    output reg         rx_auto_push_req, // Strobe to push holding reg into RX FIFO
    output reg         rx_overrun,       // Latch: new completion while holding reg unread
    output reg         rx_framing_err    // Latch: stop bit was low
);

  // --------------------------------------------------------------------------
  // RX FSM State Encoding
  // --------------------------------------------------------------------------
  typedef enum logic [1:0] {
    RX_IDLE        = 2'b00,
    RX_START_CHECK = 2'b01,
    RX_RECEIVING   = 2'b10
  } rx_state_t;

  rx_state_t state;
  reg [5:0]  rx_bit_cnt;
  reg        rx_in_d;

  // Edge detection on rx_serial_in
  wire rx_falling_edge = (rx_in_d == 1'b1) && (rx_serial_in == 1'b0);

  // Clock strobe selection
  wire rx_sample_strobe = (csr_rx_clk_sel == 2'b01) ? timer1_strobe :
                          (csr_rx_clk_sel == 2'b10) ? ext_clk_pulse : 1'b0;

  // --------------------------------------------------------------------------
  // Sequential RX Engine State Machine
  // --------------------------------------------------------------------------
  always @(posedge clk) begin
    if (!rst_n) begin
      state               <= RX_IDLE;
      rx_shift_reg        <= 32'h0;
      rx_holding_reg      <= 32'h0;
      rx_bit_cnt          <= 6'd0;
      rx_in_d             <= 1'b1;
      rx_frame_done       <= 1'b0;
      rx_auto_push_req    <= 1'b0;
      rx_overrun          <= 1'b0;
      rx_framing_err      <= 1'b0;
      timer1_arm_half_bit <= 1'b0;
      timer1_arm_full_bit <= 1'b0;
      timer1_abort_halt   <= 1'b0;
    end else begin
      rx_in_d             <= rx_serial_in;
      rx_auto_push_req    <= 1'b0; // Default single-cycle strobe
      timer1_arm_half_bit <= 1'b0;
      timer1_arm_full_bit <= 1'b0;
      timer1_abort_halt   <= 1'b0;

      // Clear sticky rx_frame_done upon FIFO push
      if (rx_fifo_push || rx_auto_push_req) begin
        rx_frame_done <= 1'b0;
      end

      case (state)
        // --------------------------------------------------------------------
        // IDLE: Wait for start edge or external clock
        // --------------------------------------------------------------------
        RX_IDLE: begin
          if (csr_rx_clk_sel == 2'b01) begin
            // Asynchronous UART mode with start-edge detector
            if (csr_rx_auto_arm && rx_falling_edge) begin
              timer1_arm_half_bit <= 1'b1;
              state               <= RX_START_CHECK;
            end
          end else if (csr_rx_clk_sel == 2'b10) begin
            // Synchronous SPI-slave mode: sample on external clock pulse
            if (rx_sample_strobe) begin
              if (csr_rx_shifter_dir) begin
                rx_shift_reg <= {rx_shift_reg[30:0], rx_serial_in};
              end else begin
                rx_shift_reg <= {rx_serial_in, rx_shift_reg[31:1]};
              end
              rx_bit_cnt <= csr_rx_frame_len - 6'd1;
              state      <= RX_RECEIVING;
            end
          end
        end

        // --------------------------------------------------------------------
        // START CHECK: Mid-bit verification of start bit
        // --------------------------------------------------------------------
        RX_START_CHECK: begin
          if (timer1_strobe) begin
            if (rx_serial_in == 1'b0) begin
              // Start bit confirmed! Arm Timer 1 with full-bit period
              timer1_arm_full_bit <= 1'b1;
              rx_bit_cnt          <= csr_rx_frame_len;
              state               <= RX_RECEIVING;
            end else begin
              // False start / glitch abort: halt Timer 1 and return to IDLE
              timer1_abort_halt <= 1'b1;
              state             <= RX_IDLE;
            end
          end
        end

        // --------------------------------------------------------------------
        // RECEIVING: Shift data bits at mid-bit sample points
        // --------------------------------------------------------------------
        RX_RECEIVING: begin
          if (rx_sample_strobe) begin
            // Sample bit into shift register
            if (csr_rx_shifter_dir) begin
              // MSB-first: shift left, insert at LSB
              rx_shift_reg <= {rx_shift_reg[30:0], rx_serial_in};
            end else begin
              // LSB-first: shift right, insert at MSB
              rx_shift_reg <= {rx_serial_in, rx_shift_reg[31:1]};
            end

            if (rx_bit_cnt <= 6'd1) begin
              // Final bit of frame!
              // Optional framing check: stop bit must be high (1'b1)
              if (csr_rx_framing_check && (rx_serial_in == 1'b0)) begin
                rx_framing_err <= 1'b1;
              end

              // Overrun check: if unread frame still pending in holding reg
              if (rx_frame_done) begin
                rx_overrun <= 1'b1;
              end else begin
                // Transfer incoming word to holding register
                rx_holding_reg <= csr_rx_shifter_dir ?
                                  {rx_shift_reg[30:0], rx_serial_in} :
                                  {rx_serial_in, rx_shift_reg[31:1]};
                rx_frame_done  <= 1'b1;
              end

              // Hardware auto-push if configured
              if (csr_rx_auto_push) begin
                rx_auto_push_req <= 1'b1;
              end

              // Return to IDLE (auto-arms if csr_rx_auto_arm is set)
              state <= RX_IDLE;
            end else begin
              rx_bit_cnt <= rx_bit_cnt - 6'd1;
            end
          end
        end

        default: state <= RX_IDLE;
      endcase
    end
  end

endmodule
