// Pin-only USB LS SETUP transfer using the Rev A Wing profile.
// UIO7 selects the external inverter during data. At EOP the pad latches take over.
`timescale 1ns/1ps
module stimulus;
  reg clk=0, rst_n=0;
  always #20.833 clk = ~clk;
  reg [7:0] ui=0;
  wire [7:0] uo, data, oe;
  wire active = oe[7] && data[7];
  wire dm = oe[0] ? data[0] : 1'b1;
  wire dp = active ? ~dm : oe[1] ? data[1] : 1'b0;
  wire [7:0] pads = {active, 5'h1f, dp, dm};
  tt_um_jfabienke_proto_emu dut(.clk(clk), .rst_n(rst_n), .ena(1'b1),
    .ui_in(ui), .uo_out(uo), .uio_in(pads), .uio_out(data), .uio_oe(oe));

  task automatic beat(input bit cmd, input [5:0] val);
    @(negedge clk); ui={1'b1, cmd, val};
    repeat (4) @(posedge clk);
    @(negedge clk); ui[7]=0;
    repeat (4) @(posedge clk);
  endtask
  task automatic send(input [63:0] v, input integer count);
    for(integer i=0; i<count; i++) beat(0, {1'b0,i[0],v[4*i+:4]});
  endtask
  task automatic write_reg(input [7:0] a, input [7:0] v);
    beat(1,0); beat(1,a[3:0]); beat(1,16+a[7:4]); send(v,2);
  endtask

  // SYNC 80, SETUP 2D, address 63, endpoint 0, CRC5 0E. LSB first.
  localparam logic [31:0] TOKEN = 32'h703f_2d80;
  reg [63:0] prog [0:50];
  logic level;
  integer symbols, ones;
  task automatic symbol_check(input logic b);
    if (!b) level = ~level;
    if ({active,dm,dp} !== {1'b1,level,~level})
      $fatal(1,"USB symbol %0d, line state %b%b active %b",symbols,dm,dp,active);
    symbols = symbols + 1;
    repeat (16) @(negedge clk);
  endtask

  initial begin
    $sdf_annotate(`SDF_FILE,dut);
    $readmemh("hardware/tt-proto-wing/profiles/usb_ls.hex",prog);
    repeat(10) @(negedge clk); rst_n=1;
    repeat(10) @(posedge clk);
    for(integer i=0;i<51;i++) begin
      beat(1,1); beat(1,i[3:0]); beat(1,16+i[7:4]); send(prog[i],16);
    end
    write_reg(8,16); write_reg(9,0); write_reg(10,16); write_reg(11,0);
    write_reg(2,1); write_reg(0,1);
    repeat(60) @(posedge clk);
    beat(1,2);
    $dumpfile(`TRACE_FILE);
    $dumpvars(1,dut);
    send(TOKEN,8);
    repeat (690) @(negedge clk);
    $fatal(1,"USB timeout");
  end
  initial begin
    wait(rst_n);
    wait(active===1);
    repeat(9) @(negedge clk);
    level=1; symbols=0; ones=0;
    for(integer i=0;i<32;i++) begin
      symbol_check(TOKEN[i]);
      ones=TOKEN[i] ? ones+1 : 0;
      if(ones==6) begin
        symbol_check(0);
        ones=0;
      end
    end
    if(symbols!=33 || active || {dm,dp}!==2'b00) $fatal(1,"missing SE0");
    repeat(16) @(negedge clk);
    if({dm,dp}!==2'b00) $fatal(1,"short SE0");
    repeat(16) @(negedge clk);
    if({dm,dp}!==2'b10 || !oe[0]) $fatal(1,"missing driven J");
    repeat(16) @(negedge clk);
    if({dm,dp}!==2'b10 || oe[0] || oe[1]) $fatal(1,"bus not released");
    $display("PASS USB SETUP 33 symbols SE0 J");
    $finish;
  end
endmodule
