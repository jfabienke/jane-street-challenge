//! BL616 SPI-to-Host-Bus driver matching fpga_spi_shim.sv.
//!
//! Provides the `SpiHostBus` implementation over any async or synchronous SPI transport,
//! enabling Embassy firmware on the BL616 MCU to interact with the FPGA emulator.

use crate::{HostBus, HostStatus};

pub mod cmd {
    pub const STATUS_QUERY: u8 = 0x00;
    pub const CSR_WRITE: u8    = 0x01;
    pub const CSR_READ: u8     = 0x02;
    pub const SRAM_WRITE: u8   = 0x03;
}

/// Generic SPI transport trait allowing `SpiHostBus` to be used with Embassy,
/// embedded-hal, or mock testbenches.
pub trait SpiTransport {
    type Error: core::fmt::Debug;

    /// Transmit `write` buffer while receiving into `read` buffer.
    fn transfer(&mut self, read: &mut [u8], write: &[u8]) -> impl core::future::Future<Output = Result<(), Self::Error>>;

    /// Transmit `write` buffer (ignoring receive).
    fn write(&mut self, write: &[u8]) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            let mut dummy = [0u8; 16];
            let mut remaining = write;
            while !remaining.is_empty() {
                let chunk_len = remaining.len().min(dummy.len());
                self.transfer(&mut dummy[..chunk_len], &remaining[..chunk_len]).await?;
                remaining = &remaining[chunk_len..];
            }
            Ok(())
        }
    }
}

/// Driver translating `HostBus` calls into SPI frames for `fpga_spi_shim.sv`.
pub struct SpiHostBus<T: SpiTransport> {
    transport: T,
}

impl<T: SpiTransport> SpiHostBus<T> {
    pub fn new(transport: T) -> Self {
        Self { transport }
    }

    /// Access the underlying SPI transport directly.
    pub fn transport_mut(&mut self) -> &mut T {
        &mut self.transport
    }

    /// Wait until the SPI shim indicates BUSY is deasserted.
    pub async fn wait_ready(&mut self) -> Result<HostStatus, T::Error> {
        loop {
            let status = self.query_status().await?;
            if !status.busy {
                return Ok(status);
            }
        }
    }
}

impl<T: SpiTransport> HostBus for SpiHostBus<T> {
    type Error = T::Error;

    fn read_csr(&mut self, addr: u8) -> impl core::future::Future<Output = Result<u8, Self::Error>> {
        async move {
            // Wait for any prior transaction to finish before issuing read request
            self.wait_ready().await?;

            // Frame 1: Issue CSR Read request [0x02, addr]
            let req = [cmd::CSR_READ, addr];
            self.transport.write(&req).await?;

            // Frame 2: Transfer 2 bytes [0x00, 0x00] to receive [status, data].
            // Poll until BUSY deasserts in status byte (bit 7 == 0).
            loop {
                let mut rx = [0u8; 2];
                self.transport.transfer(&mut rx, &[0x00, 0x00]).await?;
                let status_byte = rx[0];
                let data = rx[1];
                if (status_byte & 0x80) == 0 {
                    return Ok(data);
                }
            }
        }
    }

    fn write_csr(&mut self, addr: u8, val: u8) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            // Wait for shim to be idle before starting write command
            self.wait_ready().await?;

            // Frame: [0x01, addr, data]
            let frame = [cmd::CSR_WRITE, addr, val];
            self.transport.write(&frame).await
        }
    }

    fn query_status(&mut self) -> impl core::future::Future<Output = Result<HostStatus, Self::Error>> {
        async move {
            // Frame: [0x00] -> MISO returns {BUSY, OVERRUN, 4'b0, DREQ, IRQ}
            let mut rx = [0u8; 1];
            self.transport.transfer(&mut rx, &[cmd::STATUS_QUERY]).await?;
            let status_byte = rx[0];
            Ok(HostStatus {
                busy:    (status_byte & 0x80) != 0,
                overrun: (status_byte & 0x40) != 0,
                dreq:    (status_byte & 0x02) != 0,
                irq:     (status_byte & 0x01) != 0,
            })
        }
    }

    fn write_microcode_word(&mut self, pc: u8, word: u64) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            // Wait for shim to be idle before starting SRAM burst write
            self.wait_ready().await?;

            // Frame: [0x03, pc, word[7:0], ..., word[63:56]] (10 bytes)
            let mut frame = [0u8; 10];
            frame[0] = cmd::SRAM_WRITE;
            frame[1] = pc;
            frame[2..10].copy_from_slice(&word.to_le_bytes());
            self.transport.write(&frame).await
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use futures_lite::future::block_on;
    use std::vec::Vec;

    #[derive(Default)]
    struct MockSpiTransport {
        pub written: Vec<Vec<u8>>,
        pub rx_queue: Vec<Vec<u8>>,
    }

    impl SpiTransport for MockSpiTransport {
        type Error = core::convert::Infallible;

        async fn transfer(&mut self, read: &mut [u8], write: &[u8]) -> Result<(), Self::Error> {
            self.written.push(write.to_vec());
            if !self.rx_queue.is_empty() {
                let reply = self.rx_queue.remove(0);
                let copy_len = read.len().min(reply.len());
                read[..copy_len].copy_from_slice(&reply[..copy_len]);
            }
            Ok(())
        }
    }

    #[test]
    fn test_spi_wire_frames() {
        block_on(async {
            let mut transport = MockSpiTransport::default();

            // Setup response for query_status: IRQ=1, DREQ=1 -> 0b0000_0011 = 0x03
            transport.rx_queue.push(vec![0x03]);

            let mut bus = SpiHostBus::new(transport);

            // Test Query Status
            let st = bus.query_status().await.unwrap();
            assert!(!st.busy);
            assert!(!st.overrun);
            assert!(st.irq);
            assert!(st.dreq);
            assert_eq!(bus.transport_mut().written[0], vec![cmd::STATUS_QUERY]);

            // Test CSR Write: wait_ready() sends query_status (returns 0x00 idle), then sends write frame
            bus.transport_mut().rx_queue.push(vec![0x00]);
            bus.write_csr(0x10, 0xA5).await.unwrap();
            assert_eq!(bus.transport_mut().written[1], vec![cmd::STATUS_QUERY]);
            assert_eq!(bus.transport_mut().written[2], vec![cmd::CSR_WRITE, 0x10, 0xA5]);

            // Test CSR Read: wait_ready() sends query_status (returns 0x00 idle), sends CSR_READ [0x02, 0x20],
            // then polls [0x00, 0x00] returning [0x00, 0x7E]
            bus.transport_mut().rx_queue.push(vec![0x00]);       // wait_ready
            bus.transport_mut().rx_queue.push(vec![0x00, 0x00]); // CSR_READ dummy rx
            bus.transport_mut().rx_queue.push(vec![0x00, 0x7E]); // Data response
            let val = bus.read_csr(0x20).await.unwrap();
            assert_eq!(val, 0x7E);
            assert_eq!(bus.transport_mut().written[3], vec![cmd::STATUS_QUERY]);
            assert_eq!(bus.transport_mut().written[4], vec![cmd::CSR_READ, 0x20]);
            assert_eq!(bus.transport_mut().written[5], vec![0x00, 0x00]);

            // Test Microcode Word Write: wait_ready() sends query_status (0x00 idle), then sends SRAM_WRITE
            bus.transport_mut().rx_queue.push(vec![0x00]);
            let word = 0x0123_4567_89AB_CDEF_u64;
            bus.write_microcode_word(0x42, word).await.unwrap();
            let mut expected = vec![cmd::SRAM_WRITE, 0x42];
            expected.extend_from_slice(&word.to_le_bytes());
            assert_eq!(bus.transport_mut().written[6], vec![cmd::STATUS_QUERY]);
            assert_eq!(bus.transport_mut().written[7], expected);
        });
    }

    /// Mock transport that models hardware busy delay and detects unpaced overrun
    struct BusyModelTransport {
        pub busy_remaining: usize,
        pub overrun: bool,
        pub accepted_writes: Vec<Vec<u8>>,
    }

    impl BusyModelTransport {
        pub fn new(busy_cycles: usize) -> Self {
            Self {
                busy_remaining: busy_cycles,
                overrun: false,
                accepted_writes: Vec::new(),
            }
        }
    }

    impl SpiTransport for BusyModelTransport {
        type Error = core::convert::Infallible;

        async fn transfer(&mut self, read: &mut [u8], write: &[u8]) -> Result<(), Self::Error> {
            if write == [cmd::STATUS_QUERY] {
                let status = if self.busy_remaining > 0 {
                    self.busy_remaining -= 1;
                    0x80 | if self.overrun { 0x40 } else { 0x00 } // BUSY
                } else {
                    if self.overrun { 0x40 } else { 0x00 } // READY
                };
                read[0] = status;
                return Ok(());
            }

            // Command frame sent: if hardware is currently busy, drop frame and flag overrun!
            if self.busy_remaining > 0 {
                self.overrun = true;
                // Frame dropped!
            } else {
                self.accepted_writes.push(write.to_vec());
                // SRAM or CSR write takes 2 busy polling cycles to execute on host bus
                self.busy_remaining = 2;
            }
            Ok(())
        }
    }

    #[test]
    fn test_back_to_back_paced_by_wait_ready() {
        block_on(async {
            let transport = BusyModelTransport::new(0);
            let mut bus = SpiHostBus::new(transport);

            // Send two microcode words back-to-back using driver (which calls wait_ready before each command)
            let w0 = 0x1111_2222_3333_4444_u64;
            let w1 = 0x5555_6666_7777_8888_u64;
            bus.write_microcode_word(0x20, w0).await.unwrap();
            bus.write_microcode_word(0x21, w1).await.unwrap();

            // Verify both words were accepted with ZERO overrun
            assert!(!bus.transport.overrun);
            assert_eq!(bus.transport.accepted_writes.len(), 2);
            assert_eq!(bus.transport.accepted_writes[0][0], cmd::SRAM_WRITE);
            assert_eq!(bus.transport.accepted_writes[0][1], 0x20);
            assert_eq!(bus.transport.accepted_writes[1][0], cmd::SRAM_WRITE);
            assert_eq!(bus.transport.accepted_writes[1][1], 0x21);
        });
    }
}
