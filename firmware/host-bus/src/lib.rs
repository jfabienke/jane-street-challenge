//! Async HostBus trait and protocol drivers for the Jane Street Protocol Emulator ASIC/FPGA.
//!
//! Provides a unified async interface (`HostBus`) for interacting with the hardware emulator,
//! decoupled from whether the host is:
//! - An onboard Bouffalo Lab BL616 MCU running Embassy over SPI (`SpiHostBus`)
//! - An RP2040 companion MCU over the 16-wire parallel PIO interface (`ParallelHostBus`)
//! - A software simulation/mock testbench (`MockHostBus`)

#![cfg_attr(not(feature = "std"), no_std)]

pub mod can;
pub mod codecs;
pub mod csr;
pub mod generated_host;
pub mod layer1;
pub mod mock;
pub mod parallel;
pub mod spi_shim;

pub use can::*;
pub use csr::*;
pub use generated_host::*;
pub use layer1::*;
pub use mock::MockHostBus;
pub use parallel::*;
pub use spi_shim::{SpiDriverError, SpiHostBus, SpiTransport};

/// Raw hardware status flags queried from the emulator.
#[derive(Copy, Clone, Debug, Default, PartialEq, Eq)]
pub struct HostStatus {
    /// BUSY (bit 7): Host bus / SRAM write transaction currently executing.
    pub busy: bool,
    /// OVERRUN (bit 6): Command frame arrived while BUSY.
    pub overrun: bool,
    /// HOST_DREQ (uo_out[6]): Core is requesting DMA/data streaming.
    pub dreq: bool,
    /// IRQ_LINE (uo_out[7]): Unmasked hardware interrupt asserted.
    pub irq: bool,
}

/// Unified asynchronous host bus interface for controlling the emulator core,
/// writing microcode into SRAM, and accessing the 128-byte flat CSR bank.
pub trait HostBus {
    type Error: core::fmt::Debug;

    /// Read an 8-bit register from the 128-byte CSR bank.
    fn read_csr(&mut self, addr: u8) -> impl core::future::Future<Output = Result<u8, Self::Error>>;

    /// Write an 8-bit register to the 128-byte CSR bank.
    fn write_csr(&mut self, addr: u8, val: u8) -> impl core::future::Future<Output = Result<(), Self::Error>>;

    /// Query current hardware status flags (`HOST_DREQ` and `IRQ_LINE`).
    fn query_status(&mut self) -> impl core::future::Future<Output = Result<HostStatus, Self::Error>>;

    /// Load a single 64-bit microcode instruction word into the SRAM macro at `pc`.
    fn write_microcode_word(&mut self, pc: u8, word: u64) -> impl core::future::Future<Output = Result<(), Self::Error>>;

    /// Write one 32-bit word to the TX FIFO (SBB-06, 4 words).
    ///
    /// Hardware drivers pace this on `HOST_DREQ`: they wait until DREQ is
    /// asserted before sending the word, so TX flow control must be enabled
    /// first (`enable_tx_flow_control()`, `CSR_DMA_CTRL` = DMA_EN, dir TX).
    /// Without DREQ pacing a word sent to a full FIFO is dropped (formal/tla
    /// finding F3; before SBB-06 it overwrote the holding register).
    fn write_tx_fifo(&mut self, word: u32) -> impl core::future::Future<Output = Result<(), Self::Error>>;

    /// Read (and pop) one 32-bit word from the RX FIFO (SBB-06, 4 words).
    ///
    /// Hardware drivers pace this on `HOST_DREQ` like `write_tx_fifo`: they
    /// wait until DREQ is asserted before starting the word, so RX flow
    /// control must be enabled first (`enable_rx_flow_control()`,
    /// `CSR_DMA_CTRL` = DMA_EN, dir RX). DREQ then means "a whole received
    /// word is waiting" (SBB-07 section 2.5); reading without it returns a
    /// stale word. Use `try_read_rx_fifo()` to poll without waiting.
    fn read_rx_fifo(&mut self) -> impl core::future::Future<Output = Result<u32, Self::Error>>;

    /// Read (and pop) one 32-bit word from the RX FIFO along with its Layer 1 status tag.
    ///
    /// For drivers supporting Layer 1 tagging (e.g. `ParallelHostBus`, `MockHostBus`),
    /// this detects whether the word is a normal data payload word or the frame-terminating
    /// status word (`is_status = true`). Drivers without tag support return `is_status = false`.
    fn read_rx_tagged(&mut self) -> impl core::future::Future<Output = Result<TaggedWord, Self::Error>> {
        async move {
            let data = self.read_rx_fifo().await?;
            Ok(TaggedWord { data, is_status: false })
        }
    }

    /// Read one RX word if `HOST_DREQ` says one is waiting, else `None`.
    /// Requires RX flow control (`enable_rx_flow_control()`).
    fn try_read_rx_fifo(&mut self) -> impl core::future::Future<Output = Result<Option<u32>, Self::Error>> {
        async move {
            let status = self.query_status().await?;
            if status.dreq && !status.busy {
                Ok(Some(self.read_rx_fifo().await?))
            } else {
                Ok(None)
            }
        }
    }

    /// Read one tagged RX word if `HOST_DREQ` says one is waiting, else `None`.
    fn try_read_rx_tagged(&mut self) -> impl core::future::Future<Output = Result<Option<TaggedWord>, Self::Error>> {
        async move {
            let status = self.query_status().await?;
            if status.dreq && !status.busy {
                Ok(Some(self.read_rx_tagged().await?))
            } else {
                Ok(None)
            }
        }
    }

    /// Enable HOST_DREQ flow control for host-to-ASIC streaming
    /// (`CSR_DMA_CTRL` = DMA_EN, direction TX, watermark 00).
    fn enable_tx_flow_control(&mut self) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            self.write_csr(csr::CSR_DMA_CTRL, csr::DmaCtrl::DMA_EN | csr::DmaCtrl::WM_NOT_FULL_EMPTY).await
        }
    }

    /// Enable HOST_DREQ flow control for ASIC-to-host streaming
    /// (`CSR_DMA_CTRL` = DMA_EN, direction RX, watermark 00: DREQ while at
    /// least one received word is waiting). DREQ reports one direction at a
    /// time; switch back with `enable_tx_flow_control()` before sending.
    fn enable_rx_flow_control(&mut self) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            self.write_csr(
                csr::CSR_DMA_CTRL,
                csr::DmaCtrl::DMA_EN | csr::DmaCtrl::DIR_RX | csr::DmaCtrl::WM_NOT_FULL_EMPTY,
            )
            .await
        }
    }

    /// Load a contiguous block of 64-bit microcode words into the SRAM macro starting at `start_pc`.
    fn load_microcode(&mut self, start_pc: u8, words: &[u64]) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            for (offset, &word) in words.iter().enumerate() {
                self.write_microcode_word(start_pc.wrapping_add(offset as u8), word).await?;
            }
            Ok(())
        }
    }

    /// Initialize the emulator host interface after power-up.
    ///
    /// Acknowledges every interrupt flag latched so far and halts the core
    /// prior to microcode loading. `CSR_IRQ_STATUS` W1C only clears events the
    /// host has read since they fired (SBB-07 §4), so the status is read
    /// before the `0xFF` write-back; a blind write would leave unread events
    /// set. Writing bit 3 also pulses the trap/error acknowledge, as before.
    /// `IRQ_STATUS[0]` (TX empty) re-arms immediately while `tx_fifo_empty`
    /// is asserted.
    fn init(&mut self) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            self.read_csr(csr::CSR_IRQ_STATUS).await?;
            self.write_csr(csr::CSR_IRQ_STATUS, 0xFF).await?;
            self.halt_core().await?;
            Ok(())
        }
    }

    /// Interrupt service: read `CSR_IRQ_STATUS` and acknowledge exactly what
    /// was read, returning it.
    ///
    /// Every interrupt event is returned by exactly one call: an event that
    /// fires between the read and the write-back stays latched (and keeps
    /// `IRQ_LINE` asserted) for the next call. Bit 3 (error/trap) is returned
    /// but not written back, because writing it also resumes a trapped core;
    /// acknowledge it with `ack_trap()` once the trap has been handled.
    fn take_irq_status(&mut self) -> impl core::future::Future<Output = Result<u8, Self::Error>> {
        async move {
            let status = self.read_csr(csr::CSR_IRQ_STATUS).await?;
            let ack = status & !csr::IrqFlags::TRAP_ACK;
            if ack != 0 {
                self.write_csr(csr::CSR_IRQ_STATUS, ack).await?;
            }
            Ok(status)
        }
    }

    /// Reset the core microcode execution sequencer via `CSR_CORE_CTRL[2]`.
    fn reset_core(&mut self) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            self.write_csr(csr::CSR_CORE_CTRL, csr::CoreCtrl::RESET).await
        }
    }

    /// Single-step one microcode instruction via `CSR_CORE_CTRL[1]`.
    fn step_core(&mut self) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            self.write_csr(csr::CSR_CORE_CTRL, csr::CoreCtrl::STEP).await
        }
    }

    /// Start continuous microcode execution via `CSR_CORE_CTRL[0]`.
    fn run_core(&mut self) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            self.write_csr(csr::CSR_CORE_CTRL, csr::CoreCtrl::RUN).await
        }
    }

    /// Halt core microcode execution.
    fn halt_core(&mut self) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            self.write_csr(csr::CSR_CORE_CTRL, 0x00).await
        }
    }

    /// Read core execution status flags from `CSR_CORE_STATUS`.
    fn read_core_status(&mut self) -> impl core::future::Future<Output = Result<u8, Self::Error>> {
        async move {
            self.read_csr(csr::CSR_CORE_STATUS).await
        }
    }


    /// Acknowledge a trap and clear the trap IRQ sticky bit (W1C on `CSR_IRQ_STATUS[3]`).
    ///
    /// The status is read first so that the write-back can clear bit 3: W1C
    /// only clears events the host has read since they fired (SBB-07 §4).
    fn ack_trap(&mut self) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            self.read_csr(csr::CSR_IRQ_STATUS).await?;
            self.write_csr(csr::CSR_IRQ_STATUS, csr::IrqFlags::TRAP_ACK).await
        }
    }
}
