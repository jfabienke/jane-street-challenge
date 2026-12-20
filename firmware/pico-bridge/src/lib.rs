//! Shared by the Pico 2 board image and the host process driving frozen RTL.
#![no_std]

use host_bus::{
    HostBus, HostStatus, ParallelHostBus, ParallelTransport, TaggedWord, encode_tx_word_dma,
};

#[rustfmt::skip]
pub mod catalog;
mod program;
pub use program::{Binding, Prepared, Program, Running, Session};
pub mod ethernet;
pub mod fixtures;
pub mod storage;
pub mod usb;
pub mod usb_host;

#[derive(Debug, PartialEq)]
pub enum Error {
    Timeout,
    Tag,
    Length,
    Signature,
    Integrity,
    Device,
    Peer,
    Protocol,
}

/// Each descriptor clocks one beat. Bit 0 requests DREQ before the strobe,
/// bit 1 selects command, bits 2..7 carry payload and phase.
pub trait Wire {
    fn exchange(
        &mut self,
        send: &[u8],
        samples: &mut [u8],
    ) -> impl core::future::Future<Output = Result<(), Error>>;
    fn pins(&self) -> HostStatus;
}

pub struct Transport<W>(pub W);
pub type Bus<W> = ParallelHostBus<Transport<W>>;
const MAX_WORDS: usize = 18;

fn unpack(samples: &[u8]) -> Result<TaggedWord, Error> {
    let status = samples[0] & 0x20;
    let mut data = 0;
    for (i, &v) in samples.iter().enumerate() {
        if v & 0x30 != status | ((i as u8 & 1) << 4) {
            return Err(Error::Tag);
        }
        data |= u32::from(v & 15) << (4 * i);
    }
    Ok(TaggedWord {
        data,
        is_status: status != 0,
    })
}

impl<W: Wire> Transport<W> {
    // One header per burst. SBB-07 accounts for an open word in DREQ.
    pub async fn tx(&mut self, words: &[u32]) -> Result<(), Error> {
        if !(1..=MAX_WORDS).contains(&words.len()) {
            return Err(Error::Length);
        }
        let mut send = [0; 1 + MAX_WORDS * 8];
        let mut samples = [0; 1 + MAX_WORDS * 8];
        send[0] = 2 | (2 << 2);
        for (out, &word) in send[1..].as_chunks_mut::<8>().0.iter_mut().zip(words) {
            for (dst, b) in out.iter_mut().zip(
                encode_tx_word_dma(word)
                    .into_iter()
                    .flat_map(u32::to_le_bytes),
            ) {
                *dst = b << 1;
            }
            out[0] |= 1;
        }
        let n = 1 + words.len() * 8;
        self.0.exchange(&send[..n], &mut samples[..n]).await
    }

    pub async fn rx(&mut self, out: &mut [TaggedWord]) -> Result<(), Error> {
        if !(1..=MAX_WORDS).contains(&out.len()) {
            return Err(Error::Length);
        }
        let mut send = [0; 1 + MAX_WORDS * 8];
        let mut samples = [0; 1 + MAX_WORDS * 8];
        send[0] = 2 | (0x23 << 2);
        for b in send[1..].iter_mut().step_by(8) {
            *b = 1;
        }
        let n = 1 + out.len() * 8;
        self.0.exchange(&send[..n], &mut samples[..n]).await?;
        for (word, s) in out.iter_mut().zip(samples[1..n].as_chunks::<8>().0.iter()) {
            *word = unpack(s)?;
        }
        Ok(())
    }
}

impl<W: Wire> ParallelTransport for Transport<W> {
    type Error = Error;
    async fn beat(&mut self, cmd: bool, payload: u8) -> Result<u8, Error> {
        let mut response = [0];
        self.0
            .exchange(&[(cmd as u8) << 1 | (payload << 2)], &mut response)
            .await?;
        Ok(response[0] & 63)
    }
    async fn query_pins(&mut self) -> Result<HostStatus, Error> {
        Ok(self.0.pins())
    }
    async fn write_tx_word(&mut self, word: u32) -> Result<(), Error> {
        self.tx(&[word]).await
    }
    async fn read_rx_word(&mut self) -> Result<TaggedWord, Error> {
        let mut word = [EMPTY];
        self.rx(&mut word).await?;
        Ok(word[0])
    }
}

pub const EMPTY: TaggedWord = TaggedWord {
    data: 0,
    is_status: false,
};

pub async fn probe(bus: &mut Bus<impl Wire>) -> Result<(), Error> {
    if bus.read_csr(0x7f).await? != 0x53 {
        return Err(Error::Signature);
    }
    // Require a freshly reset FPGA. A soft reset alone leaves FIFOs intact.
    if bus.read_csr(0).await? & 1 != 0 || bus.read_csr(3).await? != 0 {
        return Err(Error::Device);
    }
    Ok(())
}

pub async fn configure(bus: &mut Bus<impl Wire>, pairs: &[(u8, u8)]) -> Result<(), Error> {
    for &(address, value) in pairs {
        bus.write_csr(address, value).await?;
    }
    Ok(())
}

pub async fn load(bus: &mut Bus<impl Wire>, image: &str) -> Result<(), Error> {
    let n = image.split_whitespace().count();
    if !(1..=256).contains(&n) {
        return Err(Error::Length);
    }
    if image
        .split_whitespace()
        .any(|s| s.len() != 16 || !s.bytes().all(|c| c.is_ascii_hexdigit()))
    {
        return Err(Error::Protocol);
    }
    for (i, line) in image.split_whitespace().enumerate() {
        let word = u64::from_str_radix(line, 16).map_err(|_| Error::Protocol)?;
        bus.write_microcode_word(i.try_into().map_err(|_| Error::Length)?, word)
            .await?;
    }
    Ok(())
}

/// UART pad read-back at 60 MHz / 30. One DREQ line selects one direction
/// at a time. Four words is the maximum safe unread burst in the RX FIFO.
pub async fn loopback(bus: &mut Bus<impl Wire>, batches: u32) -> Result<(), Error> {
    if batches == 0 {
        return Err(Error::Length);
    }
    let program = [
        (2 << 54) | (2 << 38) | (6 << 34),
        0,
        (1 << 46) | (1 << 17) | (1 << 14) | (1 << 12),
        (3 << 56) | (2 << 54) | (2 << 38) | (14 << 34),
        0,
        (2 << 54) | (2 << 38),
        0,
    ];
    bus.load_microcode(0, &program).await?;
    configure(
        bus,
        &[
            (8, 30),
            (9, 0),
            (11, 30),
            (12, 0),
            (0x10, 1),
            (0x11, 10),
            (0x13, 10),
            (0x15, 0),
            (0x30, 1),
            (0x31, 4),
            (0x38, 0),
            (0x12, 0x3a),
            (0, 1),
        ],
    )
    .await?;
    let mut rng = 0x29bada55u32;
    for _ in 0..batches {
        let words = core::array::from_fn::<_, 4, _>(|_| {
            rng ^= rng << 13;
            rng ^= rng >> 17;
            rng ^= rng << 5;
            0x200 | ((rng & 255) << 1)
        });
        bus.write_csr(2, 1).await?;
        bus.transport_mut().tx(&words).await?;
        bus.write_csr(2, 3).await?;
        let mut read = [EMPTY; 4];
        bus.transport_mut().rx(&mut read).await?;
        for (sent, received) in words.iter().zip(read) {
            if received.is_status || received.data != (sent >> 1) & 255 {
                return Err(Error::Integrity);
            }
        }
    }
    bus.write_csr(0, 0).await?;
    bus.write_csr(2, 0).await?;
    if bus.read_csr(3).await? != 0 || bus.read_csr(1).await? & 0xe != 0 {
        return Err(Error::Device);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_bad_phase_and_mixed_status() {
        let mut s = [0x20, 0x31, 0x22, 0x33, 0x24, 0x35, 0x26, 0x37];
        let word = unpack(&s).unwrap();
        assert_eq!(word.data, 0x76543210);
        assert!(word.is_status);
        s[2] ^= 0x10;
        assert_eq!(unpack(&s), Err(Error::Tag));
        s[2] ^= 0x30;
        assert_eq!(unpack(&s), Err(Error::Tag));
    }
}
