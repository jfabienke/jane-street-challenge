//! Async HostBus trait and protocol drivers for the Jane Street Protocol Emulator ASIC/FPGA.
//!
//! Provides a unified async interface (`HostBus`) for interacting with the hardware emulator,
//! decoupled from whether the host is:
//! - An onboard Bouffalo Lab BL616 MCU running Embassy over SPI (`SpiHostBus`)
//! - An RP2040 companion MCU over the 16-wire parallel PIO interface (`ParallelHostBus`)
//! - A software simulation/mock testbench (`MockHostBus`)

#![cfg_attr(not(feature = "std"), no_std)]

pub mod csr;
pub mod mock;
pub mod spi_shim;

pub use csr::*;
pub use mock::MockHostBus;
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

    /// Write a 32-bit word directly to the TX FIFO / holding register.
    fn write_tx_fifo(&mut self, word: u32) -> impl core::future::Future<Output = Result<(), Self::Error>>;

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
    /// At power-up and whenever the TX FIFO is empty, `CSR_IRQ_STATUS[0]` (TX empty)
    /// remains asserted as a level-sensitive status condition (similar to a UART TX empty flag).
    /// This method writes `0xFF` to `CSR_IRQ_STATUS` to acknowledge/clear any latched edge-triggered
    /// interrupt flags, and halts the core prior to microcode loading. Note that `IRQ_STATUS[0]`
    /// will re-arm immediately if `tx_fifo_empty` is asserted.
    fn init(&mut self) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            self.write_csr(csr::CSR_IRQ_STATUS, 0xFF).await?;
            self.halt_core().await?;
            Ok(())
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

    /// Read current execution program counter from active ucode field in `CSR_CORE_STATUS`.
    fn read_exec_pc(&mut self) -> impl core::future::Future<Output = Result<u8, Self::Error>> {
        async move {
            let status = self.read_csr(csr::CSR_CORE_STATUS).await?;
            Ok((status >> 3) & 0x1F)
        }
    }

    /// Acknowledge a trap and clear the trap IRQ sticky bit (W1C on `CSR_IRQ_STATUS[3]`).
    fn ack_trap(&mut self) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            self.write_csr(csr::CSR_IRQ_STATUS, csr::IrqFlags::TRAP_ACK).await
        }
    }
}
