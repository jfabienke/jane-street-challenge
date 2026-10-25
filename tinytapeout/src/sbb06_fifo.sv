// ============================================================================
// File: rtl/sbb06_fifo/sbb06_fifo.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13CMOS5L)
// SBB Block: SBB-06 (Split TX/RX Staging FIFO Subsystem)
// Description: Synchronous register FIFO, first-word-fall-through.
//   - rdata is the head entry, valid whenever !empty (combinational read of
//     the storage at rd_ptr), so a consumer samples it in the same cycle it
//     asserts pop ("load-then-pop", SBB-01 section 2 / SBB-08 TX_FIFO_POP).
//   - push and pop in the same cycle: a pop is honoured only when !empty; a
//     push is honoured when !full or when an honoured pop frees the slot.
//   - A push that is not honoured is dropped (the stored words are never
//     overwritten) and reported by a one-cycle overflow pulse; a pop on an
//     empty FIFO is ignored and reported by a one-cycle underflow pulse.
//   - Occupancy is exact: occ = number of stored words (0..DEPTH).
//   - Optional second write port (push2/wdata2): wdata2 is stored directly
//     behind wdata in the same cycle. push2 is honoured only together with an
//     honoured push and only when a second slot is free (counting a same-cycle
//     pop). Tie push2 low for a single-port FIFO.
// ============================================================================

`default_nettype none

module sbb06_fifo #(
    parameter int DEPTH = 4,              // power of two, >= 2
    parameter int WIDTH = 32
) (
    input  wire              clk,
    input  wire              rst_n,       // synchronous, active low

    input  wire              push,
    input  wire [WIDTH-1:0]  wdata,
    input  wire              push2,       // second entry, stored after wdata
    input  wire [WIDTH-1:0]  wdata2,
    input  wire              pop,
    output wire [WIDTH-1:0]  rdata,       // head word, valid when !empty

    output wire              empty,
    output wire              full,
    output wire [2:0]        occ,         // stored words, 0..DEPTH
    output reg               overflow,    // pulse: push or push2 dropped (no room)
    output reg               underflow    // pulse: pop ignored (empty)
);

  localparam int AW = $clog2(DEPTH);

  reg [WIDTH-1:0] mem [0:DEPTH-1];
  reg [AW-1:0]    rd_ptr;
  reg [AW-1:0]    wr_ptr;
  reg [AW:0]      count;

  assign empty = (count == '0);
  assign full  = (count == (AW+1)'(DEPTH));
  assign occ   = 3'(count);
  assign rdata = mem[rd_ptr];

  wire          do_pop   = pop && !empty;
  wire          room1    = !full || do_pop;
  wire          room2    = (count < (AW+1)'(DEPTH - 1)) || (do_pop && (count == (AW+1)'(DEPTH - 1)));
  wire          do_push  = push && room1;
  wire          do_push2 = push2 && do_push && room2;
  wire [AW:0]   n_push   = (AW+1)'(do_push) + (AW+1)'(do_push2);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      rd_ptr    <= '0;
      wr_ptr    <= '0;
      count     <= '0;
      overflow  <= 1'b0;
      underflow <= 1'b0;
    end else begin
      overflow  <= (push && !do_push) || (push2 && !do_push2);
      underflow <= pop  && empty;
      wr_ptr    <= wr_ptr + AW'(n_push);
      if (do_pop)  rd_ptr <= rd_ptr + 1'b1;
      case ({do_push2, do_push, do_pop})
        3'b110:          count <= count + (AW+1)'(2);
        3'b111, 3'b010:  count <= count + (AW+1)'(1);
        3'b001:          count <= count - (AW+1)'(1);
        default:         ;
      endcase
    end
  end

  // Storage has no reset (saves area); an entry is only read after it is written.
  genvar gi;
  generate
    for (gi = 0; gi < DEPTH; gi = gi + 1) begin : gen_mem
      wire we_k = (do_push && (wr_ptr == AW'(gi))) || (do_push2 && (AW'(wr_ptr + 1'b1) == AW'(gi)));
      wire [WIDTH-1:0] wd_k = (wr_ptr == AW'(gi)) ? wdata : wdata2;
      always_ff @(posedge clk) begin
        if (we_k) mem[gi] <= wd_k;
      end
    end
  endgenerate

`ifdef FORMAL_SBB06
  // Occupancy bounds and pointer consistency (SBB-06 section 4, depth 4 per ARS REQ-INT-DMA-03)
  always @(posedge clk) if (rst_n) begin
    assert (count <= (AW+1)'(DEPTH));
    assert (AW'(wr_ptr - rd_ptr) == AW'(count));
  end
`endif

endmodule

`default_nettype wire
