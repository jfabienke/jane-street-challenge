// Replay the Rust / Pico co-simulation pins at 40 MHz, up to the end of the TCP SYN.
// Capture the flat gates during the successful retry. Compare every driven pad.
`timescale 1ns/1ps
module stimulus;
  reg clk=0, rst_n=0;
  always #12.5 clk = ~clk;
  reg [7:0] ui=0, pins=0;
  wire [7:0] uo, data, oe;
  tt_um_jfabienke_proto_emu dut(.clk(clk), .rst_n(rst_n), .ena(1'b1),
    .ui_in(ui), .uo_out(uo), .uio_in(pins), .uio_out(data), .uio_oe(oe));

  reg [39:0] row;
  integer file, count, pc, first, last;
  reg [7:0] prev_uo, prev_data, prev_oe, expected_uo, expected_data, expected_oe;
  initial begin
    $sdf_annotate(`SDF_FILE,dut);
    file = $fopen(`PINS_FILE, "r");
    if (!file || $fscanf(file, "%d %d", first, last) != 2 || last <= first)
      $fatal(1,"Invalid pin trace");
    repeat(10) @(negedge clk);
    rst_n = 1;
    for (count=0; count<=last; count=count+1) begin
      if (count==first) begin
        $dumpfile(`TRACE_FILE);
        $dumpvars(1,dut);
      end
      if (count<last && $fscanf(file, "%h %d", row, pc) != 2)
        $fatal(1,"Short pin trace");
      {ui,pins,expected_uo,expected_data,expected_oe} = row;
      // Sample 22.5 ns after the preceding rising edge. Ignore undriven pad data.
      #10;
      if (count>first && (uo !== prev_uo || oe !== prev_oe || (data & oe) !== (prev_data & prev_oe)))
        $fatal(1,"Ethernet cycle %d: uo=%h data=%h oe=%h expected %h %h %h",
               count-1,uo,data,oe,prev_uo,prev_data,prev_oe);
      {prev_uo,prev_data,prev_oe} = {expected_uo,expected_data,expected_oe};
      if(count<last) @(negedge clk);
    end
    $display("PASS Ethernet SYN %0d cycles",last-first);
    $finish;
  end
endmodule
