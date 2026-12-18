  integer packet_id=0;
  task automatic host_packet(input integer n, input [127:0] bits, input integer gap);
    integer j;
    begin
      repeat(gap) @(negedge clk);
      for(j=0;j<n;j=j+1) begin
        host_dp=bits[j]; host_dm=~bits[j];
        repeat(5) @(negedge clk);
      end
      host_dp=0;host_dm=0;
      repeat(10) @(negedge clk);
      host_dp=1;
    end
  endtask
  task automatic check_device(input integer n,input [127:0] bits,input integer is_data);
    integer j;
    begin
      packet_id=packet_id+1;
      j=0;
      while(!(uio_oe[1] && !dp) && j<60) begin @(negedge clk); j=j+1; end
      if(j==60) $fatal(1,"device packet %0d timed out at pc %0d",packet_id,exec_pc);
      repeat(2) @(negedge clk);
      for(j=0;j<n;j=j+1) begin
        if(dp!==bits[j] || dm!==~bits[j])
          $fatal(1,"USB packet %0d bit %0d (data=%d) got %b%b expected D+ %b",packet_id,j,is_data,dp,dm,bits[j]);
        repeat(5) @(negedge clk);
      end
      repeat(2) begin
        if({dp,dm}!==0) $fatal(1,"missing SE0 in packet %0d",packet_id);
        repeat(5) @(negedge clk);
      end
      if({dp,dm}!==2'b10) $fatal(1,"missing J in packet %0d",packet_id);
    end
  endtask
  initial if($test$plusargs("usb")) begin
    wait(uio_oe[1] && !dp && !dm);
    wait(dp);
    @(negedge clk);
`include "usb_sequence.svh"
    verified=1;
  end
  initial if($test$plusargs("usb")) begin
    #15000000;
    $fatal(1,"USB watchdog, last packet %0d",packet_id);
  end
