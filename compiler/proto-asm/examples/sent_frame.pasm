// ============================================================================
// File: compiler/proto-asm/examples/sent_frame.pasm
// Description: SAE J2716 SENT Automotive Sensor Frame Generator
// Features: 56-tick Sync, Status Nibble, 6 Data Nibbles, CRC-4 Nibble
// SBB-04 Pinout: CH0 -> uio[0] Push-Pull (OUT_SRC 0 = Pin Latch, OE_SRC 4 = Output)
// ============================================================================

.org 0

start_sent:
    timer0 start periodic
    pace_wait timer0, pin_out 0x1

    // 1. Calibration / Sync Pulse: 56 ticks (5 low, 51 high)
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Status Nibble: val=0 -> 12 ticks (5 low, 7 high)
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Data Nibble 0 (Channel 1 MSN): val=1 -> 13 ticks (5 low, 8 high)
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Data Nibble 1 (Channel 1 MidN): val=2 -> 14 ticks (5 low, 9 high)
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Data Nibble 2 (Channel 1 LSN): val=3 -> 15 ticks (5 low, 10 high)
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Data Nibble 3 (Channel 2 MSN): val=4 -> 16 ticks (5 low, 11 high)
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Data Nibble 4 (Channel 2 MidN): val=5 -> 17 ticks (5 low, 12 high)
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Data Nibble 5 (Channel 2 LSN): val=6 -> 18 ticks (5 low, 13 high)
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // CRC-4 Nibble (SAE J2716 polynomial 0x1D, seed 5): val=8 -> 20 ticks (5 low, 15 high)
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Trailing pulse (5 ticks low) + return to idle high
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1

poll_done:
    branch_abs poll_done always
    nop
