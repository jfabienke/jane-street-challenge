`default_nettype none

// Formal Sequential Equivalence Miter:
// Compares frozen Gate G1 RTL (gold) against post-P&R IHP SG13CMOS5L netlist (gate)
// across all Tiny Tapeout pins and all IHP 256x64 SRAM macro interface ports.
// Holds rst_n = 0 for the first 3 clock cycles (2-FF reset synchronizer + 1),
// then drives identical unconstrained inputs (including arbitrary mid-run rst_n)
// and asserts trigger == 0 on every cycle forever.
module equiv_miter (
    input  wire        clk,
    input  wire        ena,
    input  wire        in_rst_n,
    input  wire [7:0]  ui_in,
    input  wire [7:0]  uio_in,
    input  wire [63:0] sram_a_dout,
    output wire        trigger
);
  reg [1:0] por_cnt = 2'd0;
  always @(posedge clk) begin
    if (por_cnt != 2'd3)
      por_cnt <= por_cnt + 2'd1;
  end

  wire rst_n = (por_cnt == 2'd3) ? in_rst_n : 1'b0;
  wire check_en = (por_cnt == 2'd3);

  wire [7:0]  g_uo_out,   n_uo_out;
  wire [7:0]  g_uio_out,  n_uio_out;
  wire [7:0]  g_uio_oe,   n_uio_oe;

  wire [7:0]  g_a_addr,   n_a_addr;
  wire [63:0] g_a_din,    n_a_din;
  wire [63:0] g_a_bm,     n_a_bm;
  wire        g_a_wen,    n_a_wen;
  wire        g_a_ren,    n_a_ren;
  wire        g_a_men,    n_a_men;
  wire        g_a_dly,    n_a_dly;
  wire        g_bist_en,  n_bist_en;
  wire        g_bist_men, n_bist_men;
  wire        g_bist_wen, n_bist_wen;
  wire        g_bist_ren, n_bist_ren;
  wire [7:0]  g_bist_addr, n_bist_addr;
  wire [63:0] g_bist_din, n_bist_din;
  wire [63:0] g_bist_bm,  n_bist_bm;

  gold u_gold (
      .clk               (clk),
      .ena               (ena),
      .rst_n             (rst_n),
      .ui_in             (ui_in),
      .uio_in            (uio_in),
      .uo_out            (g_uo_out),
      .uio_out           (g_uio_out),
      .uio_oe            (g_uio_oe),
      .\u_sram.A_DOUT     (sram_a_dout),
      .\u_sram.A_ADDR     (g_a_addr),
      .\u_sram.A_DIN      (g_a_din),
      .\u_sram.A_BM       (g_a_bm),
      .\u_sram.A_WEN      (g_a_wen),
      .\u_sram.A_REN      (g_a_ren),
      .\u_sram.A_MEN      (g_a_men),
      .\u_sram.A_DLY      (g_a_dly),
      .\u_sram.A_CLK      (),
      .\u_sram.A_BIST_CLK (),
      .\u_sram.A_BIST_EN  (g_bist_en),
      .\u_sram.A_BIST_MEN (g_bist_men),
      .\u_sram.A_BIST_WEN (g_bist_wen),
      .\u_sram.A_BIST_REN (g_bist_ren),
      .\u_sram.A_BIST_ADDR (g_bist_addr),
      .\u_sram.A_BIST_DIN (g_bist_din),
      .\u_sram.A_BIST_BM  (g_bist_bm)
  );

  gate u_gate (
      .clk               (clk),
      .ena               (ena),
      .rst_n             (rst_n),
      .ui_in             (ui_in),
      .uio_in            (uio_in),
      .uo_out            (n_uo_out),
      .uio_out           (n_uio_out),
      .uio_oe            (n_uio_oe),
      .\u_sram.A_DOUT     (sram_a_dout),
      .\u_sram.A_ADDR     (n_a_addr),
      .\u_sram.A_DIN      (n_a_din),
      .\u_sram.A_BM       (n_a_bm),
      .\u_sram.A_WEN      (n_a_wen),
      .\u_sram.A_REN      (n_a_ren),
      .\u_sram.A_MEN      (n_a_men),
      .\u_sram.A_DLY      (n_a_dly),
      .\u_sram.A_CLK      (),
      .\u_sram.A_BIST_CLK (),
      .\u_sram.A_BIST_EN  (n_bist_en),
      .\u_sram.A_BIST_MEN (n_bist_men),
      .\u_sram.A_BIST_WEN (n_bist_wen),
      .\u_sram.A_BIST_REN (n_bist_ren),
      .\u_sram.A_BIST_ADDR (n_bist_addr),
      .\u_sram.A_BIST_DIN (n_bist_din),
      .\u_sram.A_BIST_BM  (n_bist_bm)
  );

  wire pin_diff = (g_uo_out  != n_uo_out)  ||
                  (g_uio_out != n_uio_out) ||
                  (g_uio_oe  != n_uio_oe);

  wire sram_ctrl_diff = (g_a_men    != n_a_men)    ||
                        (g_a_wen    != n_a_wen)    ||
                        (g_a_ren    != n_a_ren)    ||
                        (g_a_bm     != n_a_bm)     ||
                        (g_a_dly    != n_a_dly)    ||
                        (g_bist_en  != n_bist_en)  ||
                        (g_bist_men != n_bist_men) ||
                        (g_bist_wen != n_bist_wen) ||
                        (g_bist_ren != n_bist_ren) ||
                        (g_bist_addr != n_bist_addr) ||
                        (g_bist_din != n_bist_din) ||
                        (g_bist_bm  != n_bist_bm);

  wire sram_addr_diff = g_a_men && (g_a_addr != n_a_addr);
  wire sram_din_diff  = g_a_men && g_a_wen && (g_a_din != n_a_din);

  assign trigger = check_en && (pin_diff || sram_ctrl_diff || sram_addr_diff || sram_din_diff);
endmodule
`default_nettype wire
