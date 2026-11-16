//! Mock HostBus implementation for software testing and simulation.

use crate::{csr, HostBus, HostStatus, RxStatus, TaggedWord};

#[derive(Clone, Debug)]
pub struct MockHostBus {
    pub csrs: [u8; 128],
    pub ucode_ram: [u64; 256],
    pub status: HostStatus,
    /// IRQ events latched since the host last read `CSR_IRQ_STATUS`
    /// (`irq_since_read` in sbb07_csr_bank.sv); W1C cannot clear these.
    pub irq_since_read: u8,
    /// RX FIFO (SBB-06): up to `RX_FIFO_DEPTH` received words, oldest first,
    /// annotated with Layer 1 status tags.
    pub rx_fifo: [TaggedWord; MockHostBus::RX_FIFO_DEPTH],
    pub rx_count: usize,
    /// Recorded TX FIFO words written by the host.
    pub tx_words: [u32; 64],
    pub tx_count: usize,
    /// Count of TX FIFO writes performed without TX DREQ flow control enabled (TLA+ F3 violation).
    pub tx_unpaced_writes: usize,
}

impl Default for MockHostBus {
    fn default() -> Self {
        Self {
            csrs: [0u8; 128],
            ucode_ram: [0u64; 256],
            status: HostStatus::default(),
            irq_since_read: 0,
            rx_fifo: [TaggedWord::default(); MockHostBus::RX_FIFO_DEPTH],
            rx_count: 0,
            tx_words: [0u32; 64],
            tx_count: 0,
            tx_unpaced_writes: 0,
        }
    }
}

impl MockHostBus {
    pub fn new() -> Self {
        Self::default()
    }

    pub const RX_FIFO_DEPTH: usize = 4;

    /// Simulate the deserializer completing a frame: the word is appended to
    /// the RX FIFO, or dropped with RX overrun (`CSR_DMA_STATUS[6]`) when the
    /// FIFO is full, as in sbb06_fifo.sv. Returns whether it was kept.
    pub fn push_rx_word(&mut self, word: u32) -> bool {
        self.push_rx_tagged(TaggedWord::data(word))
    }

    /// Push a tagged frame status word to the RX FIFO.
    pub fn push_rx_status_word(&mut self, status_word: u32) -> bool {
        self.push_rx_tagged(TaggedWord::status(status_word))
    }

    /// Push an arbitrary tagged word to the RX FIFO.
    pub fn push_rx_tagged(&mut self, tagged: TaggedWord) -> bool {
        let kept = self.rx_count < Self::RX_FIFO_DEPTH;
        if kept {
            self.rx_fifo[self.rx_count] = tagged;
            self.rx_count += 1;
        } else {
            self.csrs[csr::CSR_DMA_STATUS as usize] |= csr::DmaStatus::RX_OVERRUN;
        }
        self.update_rx_occ();
        kept
    }

    /// Push a complete frame consisting of payload data words followed by a terminating status word.
    pub fn push_rx_frame(&mut self, data: &[u32], status: RxStatus) -> bool {
        for &w in data {
            if !self.push_rx_word(w) {
                return false;
            }
        }
        self.push_rx_status_word(status.to_raw())
    }

    fn update_rx_occ(&mut self) {
        let st = &mut self.csrs[csr::CSR_DMA_STATUS as usize];
        *st = (*st & !csr::DmaStatus::RX_OCC_MASK) | (((self.rx_count as u8) << 3) & csr::DmaStatus::RX_OCC_MASK);
    }

    fn pop_rx_fifo(&mut self) -> TaggedWord {
        if self.rx_count > 0 {
            let w = self.rx_fifo[0];
            self.rx_fifo.copy_within(1.., 0);
            self.rx_count -= 1;
            self.update_rx_occ();
            w
        } else {
            TaggedWord::default()
        }
    }

    fn rx_flow_control(&self) -> bool {
        let rx = csr::DmaCtrl::DMA_EN | csr::DmaCtrl::DIR_RX;
        self.csrs[csr::CSR_DMA_CTRL as usize] & rx == rx
    }

    /// Simulate hardware interrupt events latching into `CSR_IRQ_STATUS`.
    pub fn raise_irq(&mut self, bits: u8) {
        self.csrs[csr::CSR_IRQ_STATUS as usize] |= bits;
        self.irq_since_read |= bits;
    }
}

impl HostBus for MockHostBus {
    type Error = core::convert::Infallible;

    fn read_csr(&mut self, addr: u8) -> impl core::future::Future<Output = Result<u8, Self::Error>> {
        let val = self.csrs[(addr & 0x7F) as usize];
        if addr == csr::CSR_IRQ_STATUS {
            self.irq_since_read = 0;
        }
        async move { Ok(val) }
    }

    fn write_csr(&mut self, addr: u8, val: u8) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        let idx = (addr & 0x7F) as usize;
        match addr {
            csr::CSR_CORE_CTRL => {
                self.csrs[idx] = val;
                if val & csr::CoreCtrl::RESET != 0 {
                    self.csrs[csr::CSR_CORE_STATUS as usize] = csr::CoreStatus::HALTED;
                } else if val & csr::CoreCtrl::RUN != 0 {
                    self.csrs[csr::CSR_CORE_STATUS as usize] &= !csr::CoreStatus::HALTED;
                } else {
                    self.csrs[csr::CSR_CORE_STATUS as usize] |= csr::CoreStatus::HALTED;
                }
            }
            csr::CSR_IRQ_STATUS => {
                // W1C, except events the host has not read yet (SBB-07 §4)
                self.csrs[idx] = (self.csrs[idx] & !val) | self.irq_since_read;
            }
            csr::CSR_PUSH_RX_STATUS => {
                // Hardware packs status word and pushes to RX FIFO (SBB-07 §8.3)
                let ts = self.csrs[csr::CSR_TIMESTAMP_B0 as usize];
                let len = self.csrs[csr::CSR_RX_FRAME_LEN as usize] & 0x1F;
                let last_bits = if len == 0 { 32 } else { len };
                let mut hw_flags = 0u8;
                if self.csrs[csr::CSR_IRQ_STATUS as usize] & csr::IrqFlags::FRAME_DONE != 0 {
                    hw_flags |= 1 << 7;
                }
                if self.csrs[csr::CSR_CRC_CONFIG as usize] & 0x80 != 0 {
                    hw_flags |= 1 << 6;
                }
                let status = RxStatus {
                    ucode_flags: val,
                    timestamp: ts,
                    rx_frame_done: (hw_flags & (1 << 7)) != 0,
                    crc_valid: true,
                    rx_framing_err: false,
                    rx_overrun: (self.csrs[csr::CSR_DMA_STATUS as usize] & csr::DmaStatus::RX_OVERRUN) != 0,
                    stuff_err: false,
                    sync_locked: false,
                    tx_underrun: false,
                    last_word_bits: last_bits,
                    raw: 0,
                };
                self.push_rx_status_word(status.to_raw());
            }
            _ => {
                self.csrs[idx] = val;
            }
        }
        async move { Ok(()) }
    }

    fn query_status(&mut self) -> impl core::future::Future<Output = Result<HostStatus, Self::Error>> {
        let mut st = self.status;
        if self.rx_flow_control() {
            // RX direction, watermark 00: DREQ while a received word is waiting
            st.dreq = self.rx_count > 0;
        }
        async move { Ok(st) }
    }

    fn write_microcode_word(&mut self, pc: u8, word: u64) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        self.ucode_ram[pc as usize] = word;
        async move { Ok(()) }
    }

    fn write_tx_fifo(&mut self, word: u32) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        let dma = self.csrs[csr::CSR_DMA_CTRL as usize];
        let tx_flow_en = (dma & csr::DmaCtrl::DMA_EN != 0) && (dma & csr::DmaCtrl::DIR_RX == 0);
        if !tx_flow_en {
            self.tx_unpaced_writes += 1;
        }
        if self.tx_count < self.tx_words.len() {
            self.tx_words[self.tx_count] = word;
            self.tx_count += 1;
        }
        async move { Ok(()) }
    }

    /// Pops the oldest word. On an empty FIFO the hardware ignores the pop and
    /// the host reads a stale word (a host-rule violation); the mock returns 0.
    fn read_rx_fifo(&mut self) -> impl core::future::Future<Output = Result<u32, Self::Error>> {
        let word = self.pop_rx_fifo().data;
        async move { Ok(word) }
    }

    fn read_rx_tagged(&mut self) -> impl core::future::Future<Output = Result<TaggedWord, Self::Error>> {
        let tagged = self.pop_rx_fifo();
        async move { Ok(tagged) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use futures_lite::future::block_on;

    #[test]
    #[allow(deprecated)]
    fn test_mock_csr_and_control() {
        block_on(async {
            let mut host = MockHostBus::new();

            // Initial status
            let st = host.query_status().await.unwrap();
            assert!(!st.busy);
            assert!(!st.irq);
            assert!(!st.dreq);

            // Write timer reload
            host.write_csr(csr::CSR_TIMER0_RELOAD_LO, 0x55).await.unwrap();
            assert_eq!(host.read_csr(csr::CSR_TIMER0_RELOAD_LO).await.unwrap(), 0x55);

            // W1C IRQ semantics
            host.csrs[csr::CSR_IRQ_STATUS as usize] = 0x0F;
            host.ack_trap().await.unwrap();
            assert_eq!(host.read_csr(csr::CSR_IRQ_STATUS).await.unwrap(), 0x07);

            // Load microcode
            let code = [0x0123_4567_89AB_CDEF_u64, 0xFEDC_BA98_7654_3210_u64];
            host.load_microcode(10, &code).await.unwrap();
            assert_eq!(host.ucode_ram[10], code[0]);
            assert_eq!(host.ucode_ram[11], code[1]);

            // Execution control
            host.reset_core().await.unwrap();
            assert_eq!(host.read_core_status().await.unwrap() & csr::CoreStatus::HALTED, csr::CoreStatus::HALTED);

            host.run_core().await.unwrap();
            assert_eq!(host.read_core_status().await.unwrap() & csr::CoreStatus::HALTED, 0);

            host.halt_core().await.unwrap();
            assert_eq!(host.read_core_status().await.unwrap() & csr::CoreStatus::HALTED, csr::CoreStatus::HALTED);
        });
    }

    #[test]
    fn test_irq_events_delivered_exactly_once() {
        block_on(async {
            let mut host = MockHostBus::new();

            // A blind W1C does not clear an event the host never read
            host.raise_irq(csr::IrqFlags::UCODE_IRQ);
            host.write_csr(csr::CSR_IRQ_STATUS, 0xFF).await.unwrap();
            assert_eq!(host.csrs[csr::CSR_IRQ_STATUS as usize], csr::IrqFlags::UCODE_IRQ);

            // take_irq_status returns it once and clears it
            assert_eq!(host.take_irq_status().await.unwrap(), csr::IrqFlags::UCODE_IRQ);
            assert_eq!(host.take_irq_status().await.unwrap(), 0);

            // An event between the read and the write-back survives the write-back
            host.raise_irq(csr::IrqFlags::FRAME_DONE);
            let seen = host.read_csr(csr::CSR_IRQ_STATUS).await.unwrap();
            host.raise_irq(csr::IrqFlags::FRAME_DONE);
            host.write_csr(csr::CSR_IRQ_STATUS, seen).await.unwrap();
            assert_eq!(host.take_irq_status().await.unwrap(), csr::IrqFlags::FRAME_DONE);
            assert_eq!(host.take_irq_status().await.unwrap(), 0);

            // Bit 3 is reported but left for ack_trap()
            host.raise_irq(csr::IrqFlags::TRAP_ACK | csr::IrqFlags::TX_EMPTY);
            assert_eq!(host.take_irq_status().await.unwrap(), csr::IrqFlags::TRAP_ACK | csr::IrqFlags::TX_EMPTY);
            assert_eq!(host.csrs[csr::CSR_IRQ_STATUS as usize], csr::IrqFlags::TRAP_ACK);
            host.ack_trap().await.unwrap();
            assert_eq!(host.csrs[csr::CSR_IRQ_STATUS as usize], 0);

            // (see test_rx_fifo_flow_control for the RX path)
            // init() clears everything latched before it runs
            host.raise_irq(csr::IrqFlags::TX_EMPTY | csr::IrqFlags::RX_READY);
            host.init().await.unwrap();
            assert_eq!(host.csrs[csr::CSR_IRQ_STATUS as usize], 0);
        });
    }
    #[test]
    fn test_rx_fifo_flow_control() {
        block_on(async {
            let mut host = MockHostBus::new();
            host.enable_rx_flow_control().await.unwrap();
            assert_eq!(host.try_read_rx_fifo().await.unwrap(), None);

            for w in 1..=5u32 {
                host.push_rx_word(w * 0x1111_1111);
            }
            let st = host.read_csr(csr::CSR_DMA_STATUS).await.unwrap();
            assert_eq!(st & csr::DmaStatus::RX_OCC_MASK, 4 << 3);
            assert_ne!(st & csr::DmaStatus::RX_OVERRUN, 0, "fifth word dropped and flagged");

            let mut got = [0u32; 4];
            let mut n = 0;
            while let Some(w) = host.try_read_rx_fifo().await.unwrap() {
                got[n] = w;
                n += 1;
            }
            assert_eq!(n, 4);
            assert_eq!(got, [0x1111_1111, 0x2222_2222, 0x3333_3333, 0x4444_4444]);
            assert!(!host.query_status().await.unwrap().dreq);
        });
    }
}

