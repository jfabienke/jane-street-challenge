  // External peers see only the resolved pins and output enables.
  wire sck=uio_oe[4] && uio_out[4];
  wire swclk=uio_oe[1] && uio_out[1];
  initial if($test$plusargs("spi_flash")) begin : flash
    static reg [31:0] miso=32'hff856017, cmd=32'h9f000000;
    integer j;
    wait(core_run);
    @(negedge pins[6]);
    for(j=31;j>=0;j=j-1) begin
      peer[5]=miso[j];
      @(posedge sck);
      if (pins[6]!==0 || pins[0]!==cmd[j]) $fatal(1,"SPI command bit %d",j);
      @(negedge sck);
    end
    @(posedge pins[6]); verified=1;
  end

  initial if($test$plusargs("swd") || $test$plusargs("ap_") || $test$plusargs("dp_write")) begin : target_dp
    static reg [7:0] request=8'ha5;
    static reg [31:0] id=32'h0bc12477;
    integer j;
    if($test$plusargs("ap_")) begin request=8'h9f;id=32'h11223344;end
    if($test$plusargs("dp_write")) begin request=8'hb1;id=32'h010000f0;end
    if($test$plusargs("swd_rp2350")) id=32'h4c013477;
    for(j=0;j<8;j=j+1) begin
      @(posedge swclk);
      if (!uio_oe[0] || pins[0]!==request[j]) $fatal(1,"SWD request bit %d",j);
    end
    for(j=0;j<3;j=j+1) begin
      @(posedge swclk);
      if(uio_oe[0]) $fatal(1,"SWD contention");
      peer[0]=$test$plusargs("ap_wait") ? j==1 : j==0;
    end
    if($test$plusargs("ap_wait")) begin
      @(posedge swclk);peer[0]=1;@(posedge swclk);
    end else if($test$plusargs("dp_write")) begin
      @(posedge swclk);peer[0]=1;@(posedge swclk);
      for(j=0;j<32;j=j+1) begin
        @(posedge swclk);
        if(!uio_oe[0] || pins[0]!==id[j]) $fatal(1,"SWD write bit %d",j);
      end
      @(posedge swclk);if(pins[0]!==^id) $fatal(1,"SWD write parity");
      repeat(8) @(posedge swclk);
    end else begin
      for(j=0;j<32;j=j+1) begin @(posedge swclk);peer[0]=id[j];end
      @(posedge swclk);peer[0]=(^id)^$test$plusargs("swd_bad_parity");
      @(posedge swclk);peer[0]=1;
    end
    verified=1;
  end

  initial if($test$plusargs("i2c_write_scratch")) begin : eeprom
    static reg [55:0] packet=56'ha00010deadbeef;
    integer j,k;
    wait(core_run);
    @(negedge pins[3]);
    if(pins[2]!==1) $fatal(1,"missing START");
    for(j=6;j>=0;j=j-1) begin
      for(k=7;k>=0;k=k-1) begin
        @(posedge pins[2]);
        if(pins[3]!==packet[j*8+k]) $fatal(1,"SDA byte %d bit %d",j,k);
      end
      @(negedge pins[2]);peer[3]=($test$plusargs("i2c_write_scratch_nack") && j==4);
      @(posedge pins[2]);if(uio_oe[3]) $fatal(1,"SDA not released");
      @(negedge pins[2]);peer[3]=1;
    end
    @(posedge pins[2]); @(posedge pins[3]);if(pins[2]!==1) $fatal(1,"missing STOP");
    verified=1;
  end

  // Keep the receiver connected to the bus, including our own transmission.
  reg ack=1;
  always @* if($test$plusargs("can_")) peer[5]=pins[0] & ack;
  initial if($test$plusargs("can_")) begin : can_peer
    reg [54:0] fields;
    reg [28:0] id;
    reg [14:0] crc;
    reg [69:0] frame;
    reg feedback,last;
    integer j,run,top;
    crc=0;
    id=29'h1234567;
    if($test$plusargs("can_extended")) begin
      fields={1'b0,id[28:18],2'b11,id[17:0],3'b0,4'd2,16'ha55a};
      top=54;
    end else begin
      fields={1'b0,11'h123,3'b000,4'd2,16'ha55a};
      top=34;
    end
    for(j=top;j>=0;j=j-1) begin
      feedback=fields[j]^crc[14];
      crc={crc[13:0],1'b0}^(feedback ? 15'h4599:15'h0);
    end
    frame={fields,crc};
    wait(core_run);
    wait(pins[0]); @(negedge pins[0]); #500;
    last=1;run=0;
    for(j=top+15;j>=0;j=j-1) begin
      if(pins[0]!==frame[j]) $fatal(1,"CAN bit %d expected %b saw %b",j,frame[j],pins[0]);
      run=(last==frame[j]) ? run+1 : 1;
      last=frame[j];
      #1000;
      if(run==5) begin
        if(pins[0]!==~last) $fatal(1,"CAN missing stuff bit");
        last=~last; run=1;
        #1000;
      end
    end
    if(pins[0]!==1) $fatal(1,"CAN missing CRC delimiter");
    #500;ack=0;#1000;ack=1;
    repeat(8) begin #500; if(pins[0]!==1) $fatal(1,"CAN EOF"); #500; end
    verified=1;
  end
  initial if($test$plusargs("onewire_master")) begin : rom
    static reg [63:0] serial=64'h3000000123456728;
    static reg [7:0] cmd=8'h33;
    integer j;
    time t;
    wait(core_run);
    @(negedge pins[0]); t=$time;
    @(posedge pins[0]);
    if($time-t<480000 || $time-t>510000) $fatal(1,"bad reset %t",$time-t);
    #30000; peer[0]=0; #120000;peer[0]=1;
    for(j=0;j<8;j=j+1) begin
      @(negedge pins[0]);t=$time; @(posedge pins[0]);
      if(cmd[j] ? ($time-t<9000 || $time-t>11000) : ($time-t<59000 || $time-t>61000))
        $fatal(1,"bad 1-Wire command slot %d",j);
    end
    for(j=0;j<64;j=j+1) begin
      @(negedge pins[0]); t=$time;
      #2000;peer[0]=serial[j];
      @(negedge uio_oe[0]);
      if($time-t<9000 || $time-t>11000) $fatal(1,"bad read release");
      #35000;peer[0]=1;
    end
    verified=1;
  end

  integer host_packets=0;
  task automatic check_host(input integer n,input [159:0] bits,input integer unused);
    integer j;
    begin
      host_packets=host_packets+1;
      wait(uio_oe[4] && !hub_j && hub_k);
      repeat(2) @(negedge clk);
      for(j=0;j<n;j=j+1) begin
        if(hub_j!==bits[j] || hub_k!==~bits[j])
          $fatal(1,"host packet %d bit %d",host_packets,j);
        repeat(4) @(negedge clk);
      end
      repeat(2) begin
        if({hub_j,hub_k}!==0) $fatal(1,"missing SE0 %d",host_packets);
        repeat(4) @(negedge clk);
      end
      if({hub_j,hub_k}!==2'b10) $fatal(1,"missing J %d",host_packets);
    end
  endtask
  task automatic hub_packet(input integer n,input [159:0] bits,input integer gap);
    integer j;
    begin
      repeat(4*gap) @(negedge clk);
      for(j=0;j<n;j=j+1) begin
        if(uio_oe[4] || uio_oe[5]) $fatal(1,"hub contention");
        peer[4]=bits[j];peer[5]=~bits[j];
        repeat(4) @(negedge clk);
      end
      peer[5:4]=0;repeat(8) @(negedge clk);peer[4]=1;
    end
  endtask
  initial if($test$plusargs("fs_host")) begin
    peer[5:4]=1;
    wait(core_run);wait(!hub_j && !hub_k);wait(hub_j && !hub_k);
`include "hub_sequence.svh"
    verified=1;
  end
  initial if($test$plusargs("fs_host")) begin
    #3000000;$fatal(1,"hub timeout after packet %d pc %d",host_packets,exec_pc);
  end
