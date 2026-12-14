// Pin stimulus for the cutaway. Trace the flat GL nets; check the byte at the pads.
`timescale 1ns/1ps
module stimulus;
  reg clk=0, rst_n=0;
  always #10 clk = ~clk;
  reg [7:0] ui=0;
  wire [7:0] uo, data, oe;
  wire [7:0] pads = (data & oe) | (8'h40 & ~oe);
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
  reg [63:0] prog [0:12];
  reg [7:0] sample=0;
  integer n=0;
  always @(posedge pads[4]) if (rst_n && !pads[6]) begin
    sample={sample[6:0],pads[0]};
    n=n+1;
    $display("SCK %0d %0t MOSI %b",n,$time,pads[0]);
  end
  initial begin
    $sdf_annotate(`SDF_FILE,dut);
    $readmemh("compiler/proto-asm/examples/spi_flash.hex",prog);
    repeat(10) @(negedge clk); rst_n=1;
    repeat(10) @(posedge clk);
    write_reg('h3f,0); write_reg(8,4); write_reg(9,0); write_reg(10,0);
    write_reg(14,2); write_reg('h10,5); write_reg('h11,8);
    write_reg('h13,8); write_reg('h15,5); write_reg(2,3);
    write_reg('h32,5); write_reg('h33,4); write_reg('h39,4);
    write_reg('h34,0); write_reg('h35,0); write_reg('h3a,6);
    for(integer i=0;i<13;i++) begin
      beat(1,1); beat(1,i); beat(1,16); send(prog[i],16);
    end
    write_reg('h14,4); write_reg('h12,'h17); write_reg(0,1);
    repeat (16) @(posedge clk);
    beat(1,2);
    $dumpfile(`TRACE_FILE);
    $dumpvars(1,dut);
    send(32'h9F000000,8);
    repeat(68) @(posedge clk);
    if(n!=8 || sample!==8'h9F || pads[6]!==1) $fatal(1,"SPI output %h, %d bits",sample,n);
    $display("PASS 8 bits 9F");
    $finish;
  end
endmodule
