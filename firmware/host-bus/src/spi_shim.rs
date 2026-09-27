//! BL616 SPI-to-Host-Bus driver matching fpga_spi_shim.sv.
//!
//! Provides the `SpiHostBus` implementation over any async or synchronous SPI transport,
//! enabling Embassy firmware on the BL616 MCU to interact with the FPGA emulator.

use crate::{HostBus, HostStatus};

pub mod cmd {
    pub const STATUS_QUERY: u8  = 0x00;
    pub const CSR_WRITE: u8     = 0x01;
    pub const CSR_READ: u8      = 0x02;
    pub const SRAM_WRITE: u8    = 0x03;
    pub const TX_FIFO_WRITE: u8 = 0x04;
    /// One CMD_RX_FIFO word; the next frame returns [status, w7:0 .. w31:24].
    pub const RX_FIFO_READ: u8  = 0x05;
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

/// Driver-level error for SPI host operations.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SpiDriverError<E> {
    /// Error originating from the underlying SPI transport.
    Transport(E),
    /// Operation timed out waiting for hardware ready or polling completion.
    Timeout,
    /// Chip signature mismatch during initialization.
    ChipIdMismatch { expected: u8, actual: u8 },
}

impl<E: core::fmt::Debug> core::fmt::Display for SpiDriverError<E> {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::Transport(e) => write!(f, "Transport error: {:?}", e),
            Self::Timeout => write!(f, "Hardware wait_ready / polling timeout"),
            Self::ChipIdMismatch { expected, actual } => {
                write!(f, "Chip ID mismatch: expected 0x{:02X}, read 0x{:02X}", expected, actual)
            }
        }
    }
}

impl<E> From<E> for SpiDriverError<E> {
    fn from(err: E) -> Self {
        Self::Transport(err)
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

    /// Wait until the SPI shim indicates BUSY is deasserted, with a bounded iteration timeout.
    pub async fn wait_ready(&mut self) -> Result<HostStatus, SpiDriverError<T::Error>> {
        const MAX_POLLS: usize = 10_000;
        for _ in 0..MAX_POLLS {
            let status = self.query_status().await?;
            if !status.busy {
                return Ok(status);
            }
        }
        Err(SpiDriverError::Timeout)
    }

    /// Wait until the shim is idle and `HOST_DREQ` is asserted, with a
    /// bounded poll. DREQ follows `CSR_DMA_CTRL`: with TX flow control it
    /// means the TX FIFO can take another word, with RX flow control that a
    /// received word is waiting; it is low while DMA is disabled.
    pub async fn wait_dreq(&mut self) -> Result<HostStatus, SpiDriverError<T::Error>> {
        // A word drains at the line rate: 4 bytes at 115200 baud are about
        // 350 us, far below this bound at any practical SPI clock.
        const MAX_DREQ_POLLS: usize = 100_000;
        for _ in 0..MAX_DREQ_POLLS {
            let status = self.query_status().await?;
            if !status.busy && status.dreq {
                return Ok(status);
            }
        }
        Err(SpiDriverError::Timeout)
    }
}

impl<T: SpiTransport> HostBus for SpiHostBus<T> {
    type Error = SpiDriverError<T::Error>;

    fn read_csr(&mut self, addr: u8) -> impl core::future::Future<Output = Result<u8, Self::Error>> {
        async move {
            // Wait for any prior transaction to finish before issuing read request
            self.wait_ready().await?;

            // Frame 1: Issue CSR Read request [0x02, addr]
            let req = [cmd::CSR_READ, addr];
            self.transport.write(&req).await.map_err(SpiDriverError::Transport)?;

            // Frame 2: Transfer 2 bytes [0x00, 0x00] to receive [status, data].
            // Bounded poll until BUSY deasserts in status byte (bit 7 == 0).
            const MAX_READ_POLLS: usize = 10_000;
            for _ in 0..MAX_READ_POLLS {
                let mut rx = [0u8; 2];
                self.transport.transfer(&mut rx, &[0x00, 0x00]).await.map_err(SpiDriverError::Transport)?;
                let status_byte = rx[0];
                let data = rx[1];
                if (status_byte & 0x80) == 0 {
                    return Ok(data);
                }
            }
            Err(SpiDriverError::Timeout)
        }
    }

    fn write_csr(&mut self, addr: u8, val: u8) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            // Wait for shim to be idle before starting write command
            self.wait_ready().await?;

            // Frame: [0x01, addr, data]
            let frame = [cmd::CSR_WRITE, addr, val];
            self.transport.write(&frame).await.map_err(SpiDriverError::Transport)
        }
    }

    fn query_status(&mut self) -> impl core::future::Future<Output = Result<HostStatus, Self::Error>> {
        async move {
            // Frame: [0x00] -> MISO returns {BUSY, OVERRUN, 4'b0, DREQ, IRQ}
            let mut rx = [0u8; 1];
            self.transport.transfer(&mut rx, &[cmd::STATUS_QUERY]).await.map_err(SpiDriverError::Transport)?;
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
            self.transport.write(&frame).await.map_err(SpiDriverError::Transport)
        }
    }

    fn write_tx_fifo(&mut self, word: u32) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            // Pace on HOST_DREQ, not just shim idle: a word sent while the
            // holding register is full would overwrite it (formal/tla F3).
            self.wait_dreq().await?;
            let mut frame = [0u8; 5];
            frame[0] = cmd::TX_FIFO_WRITE;
            frame[1..5].copy_from_slice(&word.to_le_bytes());
            self.transport.write(&frame).await.map_err(SpiDriverError::Transport)
        }
    }

    fn read_rx_fifo(&mut self) -> impl core::future::Future<Output = Result<u32, Self::Error>> {
        async move {
            // SBB-07 section 2.5 host rule: start a word only while DREQ
            // (RX direction) is high; the shim pops the word as it reads it.
            self.wait_dreq().await?;
            self.transport.write(&[cmd::RX_FIFO_READ]).await.map_err(SpiDriverError::Transport)?;

            // Poll 5-byte frames [status, w7:0, w15:8, w23:16, w31:24] until
            // BUSY clears; that frame carries the word.
            const MAX_READ_POLLS: usize = 10_000;
            for _ in 0..MAX_READ_POLLS {
                let mut rx = [0u8; 5];
                self.transport.transfer(&mut rx, &[0u8; 5]).await.map_err(SpiDriverError::Transport)?;
                if (rx[0] & 0x80) == 0 {
                    return Ok(u32::from_le_bytes([rx[1], rx[2], rx[3], rx[4]]));
                }
            }
            Err(SpiDriverError::Timeout)
        }
    }

    /// Initialize the emulator host interface: verifies chip signature 0x53 ('S'),
    /// acknowledges power-up IRQ flags (read first: W1C only clears events the
    /// host has read, SBB-07 §4), and halts the core.
    fn init(&mut self) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            let chip_id = self.read_csr(crate::csr::CSR_CHIP_ID_REV).await?;
            if chip_id != 0x53 {
                return Err(SpiDriverError::ChipIdMismatch {
                    expected: 0x53,
                    actual: chip_id,
                });
            }
            self.read_csr(crate::csr::CSR_IRQ_STATUS).await?;
            self.write_csr(crate::csr::CSR_IRQ_STATUS, 0xFF).await?;
            self.halt_core().await?;
            Ok(())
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

    struct FloatingMisoTransport;
    impl SpiTransport for FloatingMisoTransport {
        type Error = core::convert::Infallible;
        async fn transfer(&mut self, read: &mut [u8], _write: &[u8]) -> Result<(), Self::Error> {
            read.fill(0xFF); // Floating MISO with pull-up reads 0xFF
            Ok(())
        }
    }

    #[test]
    fn test_wait_ready_timeout_on_floating_miso() {
        block_on(async {
            let mut bus = SpiHostBus::new(FloatingMisoTransport);
            let res = bus.wait_ready().await;
            assert_eq!(res, Err(SpiDriverError::Timeout));
        });
    }

    #[test]
    fn test_init_chip_id_validation() {
        block_on(async {
            // Case 1: Valid chip ID 0x53 ('S')
            let mut t_valid = MockSpiTransport::default();
            t_valid.rx_queue.push(vec![0x00]);       // wait_ready
            t_valid.rx_queue.push(vec![0x00, 0x00]); // CSR_READ dummy rx
            t_valid.rx_queue.push(vec![0x00, 0x53]); // CSR_CHIP_ID_REV response
            t_valid.rx_queue.push(vec![0x00]);       // wait_ready for IRQ_STATUS read
            t_valid.rx_queue.push(vec![0x00, 0x00]); // CSR_READ dummy rx
            t_valid.rx_queue.push(vec![0x00, 0x11]); // IRQ_STATUS response
            t_valid.rx_queue.push(vec![0x00]);       // wait_ready for write_csr
            t_valid.rx_queue.push(vec![0x00]);       // wait_ready for halt_core
            let mut bus_valid = SpiHostBus::new(t_valid);
            assert!(bus_valid.init().await.is_ok());
            // IRQ_STATUS is read before the 0xFF write-back
            let w = &bus_valid.transport_mut().written;
            let rd = w.iter().position(|f| f == &vec![cmd::CSR_READ, crate::csr::CSR_IRQ_STATUS]).unwrap();
            let wr = w.iter().position(|f| f == &vec![cmd::CSR_WRITE, crate::csr::CSR_IRQ_STATUS, 0xFF]).unwrap();
            assert!(rd < wr);

            // Case 2: Chip ID mismatch (returns 0x00)
            let mut t_bad = MockSpiTransport::default();
            t_bad.rx_queue.push(vec![0x00]);       // wait_ready
            t_bad.rx_queue.push(vec![0x00, 0x00]); // CSR_READ dummy rx
            t_bad.rx_queue.push(vec![0x00, 0x00]); // Mismatched ID 0x00
            let mut bus_bad = SpiHostBus::new(t_bad);
            assert_eq!(
                bus_bad.init().await,
                Err(SpiDriverError::ChipIdMismatch { expected: 0x53, actual: 0x00 })
            );
        });
    }

    /// Status replies for successive STATUS_QUERY polls; records other frames.
    struct DreqModelTransport {
        pub replies: Vec<u8>,
        pub frames: Vec<Vec<u8>>,
    }

    impl SpiTransport for DreqModelTransport {
        type Error = core::convert::Infallible;
        async fn transfer(&mut self, read: &mut [u8], write: &[u8]) -> Result<(), Self::Error> {
            if write == [cmd::STATUS_QUERY] {
                read[0] = if self.replies.is_empty() { 0x00 } else { self.replies.remove(0) };
            } else {
                self.frames.push(write.to_vec());
            }
            Ok(())
        }
    }

    #[test]
    fn test_write_tx_fifo_waits_for_dreq() {
        block_on(async {
            // idle but DREQ low, busy with DREQ high, then idle with DREQ high
            let t = DreqModelTransport { replies: vec![0x00, 0x00, 0x82, 0x02], frames: Vec::new() };
            let mut bus = SpiHostBus::new(t);
            bus.write_tx_fifo(0xDEAD_BEEF).await.unwrap();
            assert!(bus.transport.replies.is_empty(), "sent before DREQ was seen with the shim idle");
            let mut expected = vec![cmd::TX_FIFO_WRITE];
            expected.extend_from_slice(&0xDEAD_BEEF_u32.to_le_bytes());
            assert_eq!(bus.transport.frames, vec![expected]);
        });
    }

    #[test]
    fn test_read_rx_fifo_waits_for_dreq_and_decodes_le() {
        block_on(async {
            let mut bus = SpiHostBus::new(MockSpiTransport::default());
            let t = bus.transport_mut();
            t.rx_queue.push(vec![0x00]);                         // idle, DREQ low: keep waiting
            t.rx_queue.push(vec![0x02]);                         // idle, DREQ high: start the word
            t.rx_queue.push(vec![0x00]);                         // (reply to the command frame)
            t.rx_queue.push(vec![0x80, 0x80, 0x80, 0x80, 0x80]); // still reading: BUSY
            t.rx_queue.push(vec![0x00, 0x44, 0x33, 0x22, 0x11]); // word, LSB first
            assert_eq!(bus.read_rx_fifo().await.unwrap(), 0x1122_3344);
            let w = &bus.transport_mut().written;
            assert_eq!(w[0], vec![cmd::STATUS_QUERY]);
            assert_eq!(w[1], vec![cmd::STATUS_QUERY]);
            assert_eq!(w[2], vec![cmd::RX_FIFO_READ]);
            assert_eq!(w[3], vec![0u8; 5]);
            assert_eq!(w[4], vec![0u8; 5]);
            assert_eq!(w.len(), 5);
        });
    }

    #[test]
    fn test_try_read_rx_fifo_without_dreq_sends_nothing() {
        block_on(async {
            let mut bus = SpiHostBus::new(MockSpiTransport::default());
            bus.transport_mut().rx_queue.push(vec![0x00]); // DREQ low
            assert_eq!(bus.try_read_rx_fifo().await.unwrap(), None);
            assert_eq!(bus.transport_mut().written, vec![vec![cmd::STATUS_QUERY]]);
        });
    }

    #[test]
    fn test_write_tx_fifo_times_out_without_dreq() {
        block_on(async {
            // TX flow control never enabled: DREQ stays low, nothing is sent
            let t = DreqModelTransport { replies: Vec::new(), frames: Vec::new() };
            let mut bus = SpiHostBus::new(t);
            assert_eq!(bus.write_tx_fifo(1).await, Err(SpiDriverError::Timeout));
            assert!(bus.transport.frames.is_empty());
        });
    }
}
