// Dual-clock model of the board PIO program. No internal probes or direct SRAM loads.
`timescale 1ns/1ps
module wire_test;
  reg clk=0, rst_n=0;
  initial forever begin
    if($test$plusargs("fs_host")) #10.417; else #8.333;
    clk=!clk;
  end
  reg [7:0] ui_in=0;
  wire [7:0] uo_out, uio_oe, uio_out;
  reg rd=1;
  reg host_dp=1, host_dm=0;
  wire dp=uio_oe[1] ? uio_out[1] : host_dp;
  wire dm=uio_oe[7] ? ~uio_out[1] : uio_oe[0] ? uio_out[0] : host_dm;
  reg [7:0] peer=255;
  wire [7:0] pins=(uio_out & uio_oe) | (peer & ~uio_oe);
  wire hub_j=uio_oe[4] ? uio_out[4] : peer[4];
  wire hub_k=uio_oe[7] && uio_out[7] ? ~uio_out[4] : uio_oe[5] ? uio_out[5] : peer[5];
  wire [7:0] uio_in=$test$plusargs("fs_host") ? {2'b0,hub_k,hub_j,4'b0} : $test$plusargs("fixture") ? pins : $test$plusargs("usb") ? {6'b0,dp,dm} : {5'b0,rd,1'b0,uio_oe[0] ? uio_out[0] : 1'b1};
  wire mem_en,mem_we;
  wire [7:0] mem_addr;
  wire [63:0] mem_wdata;
  reg [63:0] mem_rdata,sram[0:255];
  wire core_run,trapped,halted,tx_serial_out,tx_frame_busy,tx_frame_done;
  wire [7:0] exec_pc;
  proto_core dut(.*);
  always @(posedge clk) begin
    if (mem_en && mem_we) sram[mem_addr] <= mem_wdata;
    if (mem_en) mem_rdata <= sram[mem_addr];
  end
  reg [7:0] ret[0:255];
  integer count,i,rc,waits;
  reg [7:0] desc;

  reg verified=0,prev_cmd=0,read_op=0;
  integer requests=0, served=0;
  reg pio=0;
  always #13.333 pio=!pio;
  reg [7:0] sync1,sync2;
  always @(posedge pio) begin sync1<=uo_out; sync2<=sync1; end
  initial begin
    repeat(10) @(negedge clk);
    rst_n=1;
    repeat(10) @(posedge pio);
    forever begin
      rc=$fscanf(32'h80000000,"%d",count);
      if (rc!=1) $finish;
      if (count==0) begin
        if ($test$plusargs("fixture") && !verified) $fatal(1,"incomplete fixture");
        if ($test$plusargs("udp_echo") && served!=9) $fatal(1,"incomplete UDP run");
        if ($test$plusargs("bad_udp") && (served!=1 || requests!=2)) $fatal(1,"bad UDP rejection");
        if ($test$plusargs("arp_repeat") && served!=8) $fatal(1,"incomplete ARP run");
        if ($test$plusargs("usb") && !verified) $fatal(1,"USB exchange incomplete");
        if ($test$plusargs("arp") && !verified) $fatal(1,"no correct ARP reply");
        if ($test$plusargs("bad_fcs") && verified) $fatal(1,"replied to corrupt ARP");
        $display("PASS host descriptors on frozen RTL");
        $finish;
      end
      begin : burst
      for(i=0;i<count;i=i+1) begin
        rc=$fscanf(32'h80000000,"%x",desc);
        if(rc!=1) $fatal(1,"descriptor parse");
        repeat(3) @(posedge pio);
        if(desc[0]) begin
          if(count==129 && i==1) requests=requests+1;
          waits=0;
          @(posedge pio);
          while(sync2[6]!==1) begin
            @(posedge pio);
            waits=waits+1;
            if(waits>($test$plusargs("fixture") ? 500000 : 5000)) begin
              if (!$test$plusargs("phase_edge") || count!=129 || i!=57)
                $fatal(1,"DREQ timeout at beat %0d of %0d",i,count);
              // The driver has already queued the rest of the DMA burst.
              // Consume it so a zero data byte cannot end the run as a PASS.
              for (i=i+1;i<count;i=i+1) begin
                rc=$fscanf(32'h80000000,"%x",desc);
                if(rc!=1) $fatal(1,"truncated burst after timeout");
              end
              $display("TIMEOUT");
              $fflush();
              disable burst;
            end
          end
        end
        ui_in={1'b0,desc[1],desc[7:2]};
        @(posedge pio);
        ui_in[7]=1;
        repeat(3) @(posedge pio);
        // Command beats never consume data. The empty FIFO can present
        // an uninitialised next nibble until the first paced data beat.
        if(desc[1] && !prev_cmd) read_op=desc[7];
        prev_cmd=desc[1];
        ret[i]=(desc[1] || !read_op) ? 0 : sync2&63;
        @(posedge pio);
        ui_in[7]=0;
        @(posedge pio);
      end
      $write("RX");
      for(i=0;i<count;i=i+1) $write(" %02x",ret[i]);
      $display("");
      $fflush();
      end
    end
  end

  reg [575:0] req=0,reply=0;
  integer b,phase_ps,half_ps;
`include "sim/usb_host.svh"
`include "sim/fixtures.svh"
  initial if(!$test$plusargs("fixture") && !$test$plusargs("loop") && !$test$plusargs("usb")) begin
    repeat ($test$plusargs("arp_repeat") ? 8 : $test$plusargs("udp_echo") ? 9 : $test$plusargs("bad_udp") ? 2 : 1) begin
    wait(requests>served);
    req[0+:64]=64'hd555555555555555;
    req[64+:112]=112'h0608_010000000002_ffffffffffff;
    req[176+:64]=64'h0100_0406_0008_0100;
    req[240+:80]=80'h010200c0_010000000002;
    req[320+:80]=80'h020200c0_000000000000;
    req[544+:32]=$test$plusargs("bad_fcs") ? 32'h1c8da750 : 32'h1c8da751;
    reply[0+:64]=req[0+:64];
    reply[64+:112]=112'h0608_020000000002_010000000002;
    reply[176+:64]=64'h0200_0406_0008_0100;
    reply[240+:80]=80'h020200c0_020000000002;
    reply[320+:80]=80'h010200c0_010000000002;
    reply[544+:32]=32'h6ad935b8;
    if(served>0 && ($test$plusargs("udp_echo") || $test$plusargs("bad_udp"))) begin
`include "udp.svh"
    end
    // The core is 40 ppm fast. Vary peer half-period and launch phase
    // independently, including the original six-clock CDR failure.
    if (!$value$plusargs("phase_ps=%d",phase_ps) ||
        !$value$plusargs("half_ps=%d",half_ps)) $fatal(1,"missing peer timing");
    @(posedge clk);
    #(1000.0 + phase_ps * 0.001);
    for(b=0;b<576;b=b+1) begin
      rd=~req[b]; #(half_ps * 0.001);
      rd=req[b]; #(half_ps * 0.001);
    end
    rd=1;
    wait(uio_oe[7] && uio_out[7]);
    if ($test$plusargs("bad_fcs") || $test$plusargs("phase_edge")) $fatal(1,"TX on rejected request");
    if ($test$plusargs("bad_udp") && served==1) $fatal(1,"TX on invalid UDP checksum");
    // TX_ACTIVE also covers link pulses, but the reply precedes the first NLP.
    #24;
    for(b=0;b<576;b=b+1) begin
      if(uio_out[0]!==~reply[b]) $fatal(1,"first half %0d",b);
      #50;
      if(uio_out[0]!==reply[b]) $fatal(1,"second half %0d",b);
      #50;
    end
    verified=1;
    served=served+1;
    end
  end
endmodule
