//! Layer 1 Frame-Stream Contract & Tagged Status Word Driver.
//!
//! Defined in `docs/plans/FOUNDATIONS.md` (Step F4) and `docs/architecture/SBB-07.md` (Section 8).
//!
//! Layer 1 separates protocol physical-layer timing (microcode running on the
//! ASIC core) from protocol state machine logic (host driver running on the companion MCU):
//! - Every received frame stream consists of K >= 0 payload data words followed
//!   by exactly one tagged status word.
//! - The status word is queued directly into the RX FIFO as a 33-bit entry with `is_status = 1`.
//! - On the host bus, status words carry egress tag bits `10` / `11` on `uo_out[5:4]`,
//!   providing unambiguous multi-frame demarcation without register polling.
//! - Microcode pushes status words via `CSR_PUSH_RX_STATUS` (0x1F), which hardware
//!   packs with real-time timestamp, CRC residue validity, and error flags.

#[cfg(feature = "std")]
extern crate std;

use crate::{csr, HostBus, HostStatus};

/// A 32-bit word received from the RX FIFO, annotated with its Layer 1 status tag.
#[derive(Copy, Clone, Debug, Default, PartialEq, Eq)]
pub struct TaggedWord {
    /// 32-bit payload data or packed status word.
    pub data: u32,
    /// Layer 1 status tag: `false` for normal data word, `true` for frame status word.
    pub is_status: bool,
}

impl TaggedWord {
    #[inline]
    pub const fn data(data: u32) -> Self {
        Self { data, is_status: false }
    }

    #[inline]
    pub const fn status(data: u32) -> Self {
        Self { data, is_status: true }
    }
}

/// Decoded Layer 1 frame status word packed by hardware and microcode.
///
/// Format (SBB-07 §8.3):
/// ```text
/// +-------------------------------------------------------------------------------+
/// |                       32-BIT TAGGED RX STATUS WORD FORMAT                     |
/// | 31          24 23          16 15  14  13  12  11  10   9   8 7              0 |
/// | +-------------+-------------+---+---+---+---+---+---+---+---+---------------+ |
/// | | UCODE_FLAGS |  TIMESTAMP  |FD |CV |FE |OV |SE |SL |TU |RES| LAST_WORD_BITS| |
/// | +-------------+-------------+---+---+---+---+---+---+---+---+---------------+ |
/// +-------------------------------------------------------------------------------+
/// ```
#[derive(Copy, Clone, Debug, Default, PartialEq, Eq)]
pub struct RxStatus {
    /// Protocol-specific user flags or event code (bits [31:24], written to `CSR_PUSH_RX_STATUS`).
    pub ucode_flags: u8,
    /// Captured low 8 bits of free-running timer / timestamp counter (bits [23:16]).
    pub timestamp: u8,
    /// Sticky frame completion flag (bit 15).
    pub rx_frame_done: bool,
    /// Hardware CRC expected residue match flag (bit 14).
    pub crc_valid: bool,
    /// RX deserializer stop-bit framing error flag (bit 13).
    pub rx_framing_err: bool,
    /// RX holding register overrun or RX FIFO overflow (bit 12).
    pub rx_overrun: bool,
    /// Line coding / destuffing error flag (bit 11).
    pub stuff_err: bool,
    /// RX sync-word detector lock state (bit 10).
    pub sync_locked: bool,
    /// TX FIFO underrun flag (bit 9).
    pub tx_underrun: bool,
    /// Number of valid bits in the last received word (bits [7:0], 1..32; 0 encodes 32).
    pub last_word_bits: u8,
    /// Raw unparsed 32-bit status word.
    pub raw: u32,
}

impl RxStatus {
    /// Decode a packed 32-bit status word into structured fields.
    pub const fn from_raw(raw: u32) -> Self {
        let ucode_flags = ((raw >> 24) & 0xFF) as u8;
        let timestamp = ((raw >> 16) & 0xFF) as u8;
        let flags = (raw >> 8) as u16;

        let rx_frame_done = (flags & (1 << 7)) != 0;
        let crc_valid = (flags & (1 << 6)) != 0;
        let rx_framing_err = (flags & (1 << 5)) != 0;
        let rx_overrun = (flags & (1 << 4)) != 0;
        let stuff_err = (flags & (1 << 3)) != 0;
        let sync_locked = (flags & (1 << 2)) != 0;
        let tx_underrun = (flags & (1 << 1)) != 0;

        let last_bits_raw = (raw & 0xFF) as u8;
        let last_word_bits = if last_bits_raw == 0 || last_bits_raw >= 32 { 32 } else { last_bits_raw };

        Self {
            ucode_flags,
            timestamp,
            rx_frame_done,
            crc_valid,
            rx_framing_err,
            rx_overrun,
            stuff_err,
            sync_locked,
            tx_underrun,
            last_word_bits,
            raw,
        }
    }

    /// Pack structured fields into the 32-bit format.
    pub const fn to_raw(&self) -> u32 {
        let mut flags: u8 = 0;
        if self.rx_frame_done { flags |= 1 << 7; }
        if self.crc_valid     { flags |= 1 << 6; }
        if self.rx_framing_err{ flags |= 1 << 5; }
        if self.rx_overrun    { flags |= 1 << 4; }
        if self.stuff_err     { flags |= 1 << 3; }
        if self.sync_locked   { flags |= 1 << 2; }
        if self.tx_underrun   { flags |= 1 << 1; }

        let last_bits = if self.last_word_bits >= 32 { 0 } else { self.last_word_bits };

        ((self.ucode_flags as u32) << 24)
            | ((self.timestamp as u32) << 16)
            | ((flags as u32) << 8)
            | (last_bits as u32)
    }

    /// Returns `true` if the frame completed cleanly without hardware errors.
    #[inline]
    pub const fn is_ok(&self) -> bool {
        !self.rx_framing_err && !self.rx_overrun && !self.stuff_err && !self.tx_underrun
    }

    /// Returns `true` if any hardware error flag is set.
    #[inline]
    pub const fn has_error(&self) -> bool {
        !self.is_ok()
    }
}

/// A complete Layer 1 received frame consisting of payload words and a terminating status word.
#[cfg(feature = "std")]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RxFrame {
    /// Payload data words (0 or more).
    pub data: std::vec::Vec<u32>,
    /// Frame-terminating status word.
    pub status: RxStatus,
}

/// Error type for Layer 1 driver operations.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Layer1Error<E> {
    /// Underlying bus transport error.
    Bus(E),
    /// Frame payload exceeded caller's buffer capacity.
    BufferOverflow,
    /// Operation timed out waiting for DREQ or hardware response.
    Timeout,
    /// Protocol contract violation (e.g. stream terminated without status word).
    ProtocolError(&'static str),
}

impl<E: core::fmt::Debug> core::fmt::Display for Layer1Error<E> {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::Bus(e) => write!(f, "HostBus transport error: {:?}", e),
            Self::BufferOverflow => write!(f, "Layer 1 RX buffer overflow"),
            Self::Timeout => write!(f, "Layer 1 timeout waiting for hardware"),
            Self::ProtocolError(msg) => write!(f, "Layer 1 protocol violation: {}", msg),
        }
    }
}

impl<E> From<E> for Layer1Error<E> {
    fn from(err: E) -> Self {
        Self::Bus(err)
    }
}

/// Generic Layer 1 Frame-Stream driver wrapping any `HostBus`.
///
/// Enforces the Layer 1 contracts (SBB-07 §8):
/// - Paces writes on `HOST_DREQ`.
/// - Demarcates received frames using tagged status words (`is_status = 1`).
/// - Never directly polls protocol CSRs during streaming.
pub struct Layer1Driver<B: HostBus> {
    bus: B,
}

impl<B: HostBus> Layer1Driver<B> {
    /// Create a new Layer 1 driver wrapping `bus`.
    pub fn new(bus: B) -> Self {
        Self { bus }
    }

    /// Access the underlying `HostBus`.
    pub fn bus(&self) -> &B {
        &self.bus
    }

    /// Access the underlying `HostBus` mutably.
    pub fn bus_mut(&mut self) -> &mut B {
        &mut self.bus
    }

    /// Unwrap into the inner `HostBus`.
    pub fn into_bus(self) -> B {
        self.bus
    }

    /// Initialize the emulator host interface and enable RX flow control.
    pub async fn init(&mut self) -> Result<(), Layer1Error<B::Error>> {
        self.bus.init().await?;
        self.bus.enable_rx_flow_control().await?;
        Ok(())
    }

    /// Enable RX flow control on `HOST_DREQ`.
    pub async fn enable_rx_flow_control(&mut self) -> Result<(), Layer1Error<B::Error>> {
        self.bus.enable_rx_flow_control().await?;
        Ok(())
    }

    /// Enable TX flow control on `HOST_DREQ`.
    pub async fn enable_tx_flow_control(&mut self) -> Result<(), Layer1Error<B::Error>> {
        self.bus.enable_tx_flow_control().await?;
        Ok(())
    }

    /// Push a tagged status word to the RX FIFO via `CSR_PUSH_RX_STATUS` (0x1F).
    ///
    /// Microcode or host diagnostics use this to inject in-band status.
    pub async fn push_status(&mut self, flags: u8) -> Result<(), Layer1Error<B::Error>> {
        self.bus.write_csr(csr::CSR_PUSH_RX_STATUS, flags).await?;
        Ok(())
    }

    /// Transmit a frame of 32-bit payload words.
    ///
    /// Automatically ensures TX flow control is active, then writes each word paced by `HOST_DREQ`.
    pub async fn write_frame(&mut self, words: &[u32]) -> Result<(), Layer1Error<B::Error>> {
        self.bus.enable_tx_flow_control().await?;
        for &word in words {
            self.bus.write_tx_fifo(word).await?;
        }
        Ok(())
    }

    /// Read a received frame into a caller-supplied buffer, returning the word count and `RxStatus`.
    ///
    /// Automatically ensures RX flow control (`CSR_DMA_CTRL = DMA_EN | DIR_RX`) is active before
    /// reading, then reads tagged words until a status word (`is_status = 1`) is encountered.
    pub async fn read_frame_buf(
        &mut self,
        buf: &mut [u32],
    ) -> Result<(usize, RxStatus), Layer1Error<B::Error>> {
        self.bus.enable_rx_flow_control().await?;
        let mut count = 0;
        loop {
            let tagged = self.bus.read_rx_tagged().await?;
            if tagged.is_status {
                return Ok((count, RxStatus::from_raw(tagged.data)));
            }
            if count >= buf.len() {
                return Err(Layer1Error::BufferOverflow);
            }
            buf[count] = tagged.data;
            count += 1;
        }
    }

    /// Read a complete received frame, allocating payload into a `Vec<u32>`.
    #[cfg(feature = "std")]
    pub async fn read_frame(&mut self) -> Result<RxFrame, Layer1Error<B::Error>> {
        self.bus.enable_rx_flow_control().await?;
        let mut data = std::vec::Vec::new();
        loop {
            let tagged = self.bus.read_rx_tagged().await?;
            if tagged.is_status {
                return Ok(RxFrame {
                    data,
                    status: RxStatus::from_raw(tagged.data),
                });
            }
            data.push(tagged.data);
        }
    }

    /// Try to read a complete frame if `HOST_DREQ` indicates words are waiting.
    /// Returns `Ok(None)` if no words are available.
    #[cfg(feature = "std")]
    pub async fn try_read_frame(&mut self) -> Result<Option<RxFrame>, Layer1Error<B::Error>> {
        self.bus.enable_rx_flow_control().await?;
        let st = self.bus.query_status().await?;
        if !st.dreq || st.busy {
            return Ok(None);
        }
        self.read_frame().await.map(Some)
    }

    /// Read unmasked interrupt events from `CSR_IRQ_STATUS` with atomic W1C acknowledge.
    pub async fn take_irq_events(&mut self) -> Result<u8, Layer1Error<B::Error>> {
        self.bus.take_irq_status().await.map_err(Layer1Error::Bus)
    }

    /// Query current hardware status lines (`HOST_DREQ` and `IRQ_LINE`).
    pub async fn query_status(&mut self) -> Result<HostStatus, Layer1Error<B::Error>> {
        self.bus.query_status().await.map_err(Layer1Error::Bus)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::MockHostBus;
    use futures_lite::future::block_on;

    #[test]
    fn test_rx_status_pack_unpack_roundtrip() {
        let status = RxStatus {
            ucode_flags: 0xA5,
            timestamp: 0x3C,
            rx_frame_done: true,
            crc_valid: true,
            rx_framing_err: false,
            rx_overrun: false,
            stuff_err: false,
            sync_locked: true,
            tx_underrun: false,
            last_word_bits: 24,
            raw: 0,
        };
        let raw = status.to_raw();
        let decoded = RxStatus::from_raw(raw);

        assert_eq!(decoded.ucode_flags, 0xA5);
        assert_eq!(decoded.timestamp, 0x3C);
        assert!(decoded.rx_frame_done);
        assert!(decoded.crc_valid);
        assert!(!decoded.rx_framing_err);
        assert!(!decoded.rx_overrun);
        assert!(!decoded.stuff_err);
        assert!(decoded.sync_locked);
        assert!(!decoded.tx_underrun);
        assert_eq!(decoded.last_word_bits, 24);
        assert!(decoded.is_ok());
        assert!(!decoded.has_error());

        // Test 32-bit boundary encoding (last_word_bits 32 encodes as 0)
        let mut st32 = status;
        st32.last_word_bits = 32;
        let raw32 = st32.to_raw();
        assert_eq!(raw32 & 0xFF, 0);
        let dec32 = RxStatus::from_raw(raw32);
        assert_eq!(dec32.last_word_bits, 32);

        // Test error detection
        let mut st_err = status;
        st_err.rx_overrun = true;
        assert!(!st_err.is_ok());
        assert!(st_err.has_error());
    }

    #[test]
    fn test_layer1_driver_single_frame() {
        block_on(async {
            let mock = MockHostBus::new();
            let mut driver = Layer1Driver::new(mock);
            driver.init().await.unwrap();

            // Inject 2 data words + 1 status word
            let status = RxStatus {
                ucode_flags: 0x12,
                timestamp: 0x88,
                rx_frame_done: true,
                crc_valid: true,
                rx_framing_err: false,
                rx_overrun: false,
                stuff_err: false,
                sync_locked: false,
                tx_underrun: false,
                last_word_bits: 32,
                raw: 0,
            };
            driver.bus_mut().push_rx_frame(&[0x1111_1111, 0x2222_2222], status);

            let frame = driver.read_frame().await.unwrap();
            assert_eq!(frame.data, std::vec![0x1111_1111, 0x2222_2222]);
            assert_eq!(frame.status.ucode_flags, 0x12);
            assert_eq!(frame.status.timestamp, 0x88);
            assert!(frame.status.crc_valid);
            assert_eq!(frame.status.last_word_bits, 32);
        });
    }

    #[test]
    fn test_layer1_multi_frame_queue_no_tearing() {
        block_on(async {
            let mock = MockHostBus::new();
            let mut driver = Layer1Driver::new(mock);
            driver.init().await.unwrap();

            // Frame 1: 1 data word + status 1
            let st1 = RxStatus {
                ucode_flags: 0xF1,
                timestamp: 0x10,
                rx_frame_done: true,
                crc_valid: true,
                last_word_bits: 16,
                ..Default::default()
            };
            driver.bus_mut().push_rx_frame(&[0xAAAA_AAAA], st1);

            // Frame 2: 1 data word + status 2
            let st2 = RxStatus {
                ucode_flags: 0xF2,
                timestamp: 0x20,
                rx_frame_done: true,
                crc_valid: true,
                last_word_bits: 32,
                ..Default::default()
            };
            driver.bus_mut().push_rx_frame(&[0xBBBB_BBBB], st2);

            // Read Frame 1
            let frame1 = driver.read_frame().await.unwrap();
            assert_eq!(frame1.data, std::vec![0xAAAA_AAAA]);
            assert_eq!(frame1.status.ucode_flags, 0xF1);
            assert_eq!(frame1.status.last_word_bits, 16);

            // Read Frame 2
            let frame2 = driver.read_frame().await.unwrap();
            assert_eq!(frame2.data, std::vec![0xBBBB_BBBB]);
            assert_eq!(frame2.status.ucode_flags, 0xF2);
            assert_eq!(frame2.status.last_word_bits, 32);
        });
    }

    #[test]
    fn test_layer1_zero_payload_status_frame() {
        block_on(async {
            let mock = MockHostBus::new();
            let mut driver = Layer1Driver::new(mock);
            driver.init().await.unwrap();

            // Zero data words, status word only (e.g. 10BASE-T link pulse or CAN ACK)
            let st = RxStatus {
                ucode_flags: 0xEE,
                timestamp: 0x99,
                rx_frame_done: true,
                crc_valid: true,
                last_word_bits: 32,
                ..Default::default()
            };
            driver.bus_mut().push_rx_frame(&[], st);

            let frame = driver.read_frame().await.unwrap();
            assert!(frame.data.is_empty());
            assert_eq!(frame.status.ucode_flags, 0xEE);
            assert_eq!(frame.status.timestamp, 0x99);
        });
    }

    #[test]
    fn test_layer1_push_status_via_csr() {
        block_on(async {
            let mock = MockHostBus::new();
            let mut driver = Layer1Driver::new(mock);
            driver.init().await.unwrap();

            // Set up mock timestamp and frame len
            driver.bus_mut().csrs[csr::CSR_TIMESTAMP_B0 as usize] = 0x77;
            driver.bus_mut().csrs[csr::CSR_RX_FRAME_LEN as usize] = 20;

            // Push status via CSR_PUSH_RX_STATUS
            driver.push_status(0x33).await.unwrap();

            let frame = driver.read_frame().await.unwrap();
            assert!(frame.data.is_empty());
            assert_eq!(frame.status.ucode_flags, 0x33);
            assert_eq!(frame.status.timestamp, 0x77);
            assert_eq!(frame.status.last_word_bits, 20);
        });
    }

    #[test]
    fn test_layer1_buffer_api() {
        block_on(async {
            let mock = MockHostBus::new();
            let mut driver = Layer1Driver::new(mock);
            driver.init().await.unwrap();

            let st = RxStatus {
                ucode_flags: 0x55,
                timestamp: 0x01,
                last_word_bits: 32,
                ..Default::default()
            };
            driver.bus_mut().push_rx_frame(&[0x1234_5678, 0x9ABC_DEF0], st);

            let mut buf = [0u32; 4];
            let (count, status) = driver.read_frame_buf(&mut buf).await.unwrap();
            assert_eq!(count, 2);
            assert_eq!(buf[0], 0x1234_5678);
            assert_eq!(buf[1], 0x9ABC_DEF0);
            assert_eq!(status.ucode_flags, 0x55);

            // Buffer overflow detection
            driver.bus_mut().push_rx_frame(&[1, 2, 3], st);
            let mut small_buf = [0u32; 2];
            let err = driver.read_frame_buf(&mut small_buf).await;
            assert_eq!(err, Err(Layer1Error::BufferOverflow));
        });
    }
}
