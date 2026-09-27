// ============================================================================
// File: compiler/proto-asm/examples/uart_tx.pasm
// Description: Autonomous 8N1 UART Transmit Microcode Engine (SBB-08 VLIW)
// Hardware Target: IHP SG13CMOS5L Tiny Tapeout / Tang Nano 20K FPGA
//
// Register Setup by Host DPU prior to release:
//   CSR_TIMER0_RELOAD_LO = 234, CSR_TIMER0_FRAC = 96 (115200 baud @ 27 MHz)
//   CSR_TX_SHIFTER_CTRL  = 0x01 (Timer 0 clock)
//   CSR_TX_FRAME_LEN     = 10   (1 Start + 8 Data + 1 Stop)
//   CSR_DMA_CTRL         = 0x01 (TX Flow control enabled)
// ============================================================================

.org 0

poll_tx:
    // PC 0: Branch to poll_tx while TX FIFO is empty (spin awaiting data from host DREQ stream)
    branch_abs poll_tx if tx_fifo_empty

    // PC 1: Delay slot for PC 0 (executed unconditionally on branch)
    nop

    // PC 2: Parallel-load TX serializer from FIFO head, pop TX FIFO, start Timer 0 in periodic auto-reload mode
    shift_load, tx_pop, timer0 start periodic

wait_wire:
    // PC 3: Spin while TX serializer is shifting frame onto wire
    branch_abs wait_wire if tx_frame_busy

    // PC 4: Delay slot for PC 3
    nop

    // PC 5: Frame complete, loop back to poll_tx for next 32-bit word
    branch_abs poll_tx always

    // PC 6: Delay slot for PC 5
    nop
