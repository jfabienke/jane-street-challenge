
.org 0

start:
    timer0 start periodic
    pace_wait timer0, pin_out 0x1

    // Reset Pulse: 24 ticks low
    loop_load 23
reset_loop:
    pace_wait timer0, pin_oe 0x1
    loop_decr_branch reset_loop
    nop

    // Presence wait: 15 ticks high
    loop_load 14
pres_loop:
    pace_wait timer0, pin_out 0x1
    loop_decr_branch pres_loop
    nop

    // Command 0x33 = 0011_0011b (LSB first: 1, 1, 0, 0, 1, 1, 0, 0)
    // Write 1: 1 tick low, 5 ticks high
    // Write 0: 4 ticks low, 2 ticks high

    // Bit 0 = 1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Bit 1 = 1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Bit 2 = 0
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Bit 3 = 0
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Bit 4 = 1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Bit 5 = 1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Bit 6 = 0
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // Bit 7 = 0
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_oe 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1

    // 64 Read Slots
    loop_load 63
read_slot:
    pace_wait timer0, pin_oe 0x1
    pin_out 0x1, timer1 start oneshot
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    pace_wait timer0, pin_out 0x1
    loop_decr_branch read_slot
    nop

    // Check CRC
    branch_abs done if crc_valid
    nop
    trap always
    nop

done:
    branch_abs done always
    nop
