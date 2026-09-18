# IHP 130nm (SG13G2 / CMOS5L) SRAM Macro Reference

> **Reference Macro:** `RM_IHPSG13_1P_1024x8_c2_bm_bist`  
> **Source:** [Tiny Tapeout IHP SRAM Test Design](https://github.com/urish/ttihp-sram-test) / IHP Microelectronics  
> **Capacity:** 1024 words × 8 bits (1 KB per macro block)  
> **Type:** Single-Port Synchronous Static RAM with Byte/Bit Masking and BIST  

---

## 1. Module Port Interface

```verilog
RM_IHPSG13_1P_1024x8_c2_bm_bist sram (
    .A_CLK     (clk),         // Clock input
    .A_MEN     (rst_n),       // Memory enable (active high)
    .A_WEN     (wen),         // Write enable (active high)
    .A_REN     (ren),         // Read enable (active high)
    .A_ADDR    (addr[9:0]),   // 10-bit address bus (1024 entries)
    .A_DIN     (din[7:0]),    // 8-bit data input
    .A_DLY     (1'b1),        // Delay margin select (tie to 1'b1 for default)
    .A_DOUT    (dout[7:0]),   // 8-bit registered data output
    .A_BM      (8'b11111111), // Bit/Byte mask (1 = bit enabled)
    // Built-In Self-Test (BIST) Ports - tie low in user application
    .A_BIST_CLK (1'b0),
    .A_BIST_EN  (1'b0),
    .A_BIST_MEN (1'b0),
    .A_BIST_WEN (1'b0),
    .A_BIST_REN (1'b0),
    .A_BIST_ADDR(10'b0),
    .A_BIST_DIN (8'b0),
    .A_BIST_BM  (8'b0)
);
```

---

## 2. Microcode Instruction Memory Application

In our architecture:
- Microcode instructions are 64 bits wide ($8 \text{ bytes}$).
- Using this macro, each 64-bit microcode word spans 8 sequential byte addresses (or can be configured with multiple macros in parallel if area permits, or fetched sequentially during execution).
- A single 1 KB macro yields **128 full 64-bit microcode instruction slots**—more than sufficient for complete multi-protocol state machines without utilizing flip-flops from standard cell tiles!
