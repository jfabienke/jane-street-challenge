// ============================================================================
// File: sim/regress/tb_fpga_bist.sv
// Project: Jane Street Protocol Emulator (Tang Nano 20K Bring-Up Target)
// Description: Testbench for the Autonomous In-Fabric Oracle BIST Engine.
//              Verifies CAN-15, USB-5, Ethernet-32, UART, and Frac-N baud.
// ============================================================================

`timescale 1ns / 1ps
`default_nettype none

module tb_fpga_bist;

  reg clk;
  reg rst_n;
  reg retest_btn;

  wire pass_can15;
  wire pass_usb;
  wire pass_eth32;
  wire pass_uart;
  wire pass_frac_baud;
  wire bist_all_pass;
  wire bist_running;

  fpga_oracle_bist dut (
      .clk            (clk),
      .rst_n          (rst_n),
      .retest_btn     (retest_btn),
      .pass_can15     (pass_can15),
      .pass_usb       (pass_usb),
      .pass_eth32     (pass_eth32),
      .pass_uart      (pass_uart),
      .pass_frac_baud (pass_frac_baud),
      .bist_all_pass  (bist_all_pass),
      .bist_running   (bist_running)
  );

  // 27 MHz Clock Generator (Period ~37.037 ns)
  always #18.518 clk = ~clk;

  initial begin
    $display("\n=======================================================");
    $display("=== TB_FPGA_BIST: Autonomous Oracle Verification Test ===");
    $display("=======================================================");

    clk = 0;
    rst_n = 0;
    retest_btn = 0;

    // Reset sequence
    #100;
    @(posedge clk);
    rst_n = 1;
    $display("[TB] Reset released, BIST running...");

    // Wait for BIST completion
    wait (!bist_running);
    #100;

    $display("[TB] BIST Evaluation Complete:");
    $display("     - CAN 2.0B CRC-15 Oracle Pass : %b", pass_can15);
    $display("     - USB 1.1 CRC-5 Oracle Pass   : %b", pass_usb);
    $display("     - Ethernet CRC-32 Oracle Pass : %b", pass_eth32);
    $display("     - UART 8E1 Parity Oracle Pass : %b", pass_uart);
    $display("     - Frac-N Baud Oracle Pass     : %b", pass_frac_baud);
    $display("     ---------------------------------------------");
    $display("     - OVERALL BIST ALL PASS       : %b", bist_all_pass);

    if (bist_all_pass) begin
      $display("REGRESS PASS: tb_fpga_bist");
      $display("[PASS] ALL IN-FABRIC ORACLE TESTS PASSED (0 errors).\n");
    end else begin
      $display("[FAIL] BIST VERIFICATION FAILED!\n");
      $fatal(1, "BIST verification failed");
    end

    // Test re-trigger via button S1
    $display("[TB] Testing S1 retest button re-trigger...");
    @(posedge clk);
    retest_btn = 1;
    #100;
    @(posedge clk);
    retest_btn = 0;

    wait (!bist_running);
    #100;
    if (bist_all_pass) begin
      $display("[PASS] S1 RETEST RE-RUN VERIFIED CLEAN (0 errors).\n");
    end else begin
      $fatal(1, "Retest re-run failed");
    end

    $finish;
  end

endmodule
