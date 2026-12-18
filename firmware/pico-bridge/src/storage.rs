//! Single-LUN read-only Bulk-Only Transport. Sector data is generated on demand.
use crate::Error;

pub const BLOCKS: u32 = 2880;
pub const SIZE: usize = 512;
const TEXT: &[u8] =
    b"ProtoSeq\r\n\r\nThis read-only FAT12 volume comes from the Pico 2 SCSI target.\r\n";
const LABEL: &[u8; 11] = b"PROTOSEQ   ";

/// Standard 1.44 MB superfloppy layout, two FATs, 224 root directory slots.
pub fn sector(lba: u32, buf: &mut [u8; SIZE]) -> Result<(), Error> {
    buf.fill(0);
    match lba {
        0 => {
            buf[..11].copy_from_slice(b"\xeb\x3c\x90PROTOSEQ");
            buf[11..28]
                .copy_from_slice(&[0, 2, 1, 1, 0, 2, 224, 0, 64, 11, 0xf0, 9, 0, 18, 0, 2, 0]);
            buf[38..43].copy_from_slice(&[0x29, 0x53, 0x45, 0x51, 1]);
            buf[43..54].copy_from_slice(LABEL);
            buf[54..62].copy_from_slice(b"FAT12   ");
            buf[510..].copy_from_slice(&[0x55, 0xaa]);
        }
        1 | 10 => buf[..5].copy_from_slice(&[0xf0, 0xff, 0xff, 0xff, 0x0f]),
        19 => {
            buf[..11].copy_from_slice(LABEL);
            buf[11] = 8;
            buf[32..43].copy_from_slice(b"README  TXT");
            buf[43] = 0x21;
            let date: u16 = ((2026 - 1980) << 9) | (12 << 5) | 18;
            for at in [48, 50, 56] {
                buf[at..at + 2].copy_from_slice(&date.to_le_bytes());
            }
            buf[58] = 2;
            buf[60..64].copy_from_slice(&(TEXT.len() as u32).to_le_bytes());
        }
        33 => buf[..TEXT.len()].copy_from_slice(TEXT),
        BLOCKS.. => return Err(Error::Length),
        _ => {}
    }
    Ok(())
}

pub trait Bulk {
    /// Exactly one packet, including a zero-length packet when requested.
    fn send(&mut self, data: &[u8]) -> impl core::future::Future<Output = Result<(), Error>>;
    fn receive(&mut self, data: &mut [u8])
    -> impl core::future::Future<Output = Result<(), Error>>;
}

#[derive(Default)]
pub struct Disk {
    sense: (u8, u8),
}

impl Disk {
    /// Consume one CBW, data phase and CSW. An invalid CBW requires a
    /// transport reset. Never trust host lengths for allocation or indexing.
    pub async fn command(&mut self, ep: &mut impl Bulk) -> Result<(), Error> {
        let mut cbw = [0u8; 31];
        for chunk in cbw.chunks_mut(8) {
            ep.receive(chunk).await?;
        }
        if &cbw[..4] != b"USBC"
            || cbw[12] & 0x7f != 0
            || cbw[13] != 0
            || !(1..=16).contains(&cbw[14])
        {
            return Err(Error::Protocol);
        }
        let length = u32::from_le_bytes(cbw[8..12].try_into().unwrap());
        let incoming = cbw[12] == 0x80;
        let c = &cbw[15..];
        let mut buf = [0u8; SIZE];
        let mut blocks = 0;
        let mut start = 0;
        let mut status = 0;
        let mut available = 0;
        let mut fault = None;
        let cmd_len = match c[0] {
            0x00 | 0x03 | 0x04 | 0x0a | 0x12 | 0x1a | 0x1b | 0x1e => 6,
            0xaa => 12,
            0x8a => 16,
            _ => 10,
        };
        if cbw[14] < cmd_len {
            fault = Some((5, 0x24));
        } else {
            match c[0] {
                0x00 | 0x1b | 0x1e | 0x35 => {} // ready, start/stop, prevent removal, synchronize
                0x12 => {
                    // Standard INQUIRY plus supported VPD pages and serial
                    let size = match (c[1] & 1, c[2]) {
                        (0, 0) => {
                            buf[..8].copy_from_slice(&[0, 0x80, 5, 2, 31, 0, 0, 0]);
                            buf[8..36].copy_from_slice(b"PROTOSEQREAD ONLY DISK  0001");
                            36
                        }
                        (1, 0) => {
                            buf[..6].copy_from_slice(&[0, 0, 0, 2, 0, 0x80]);
                            6
                        }
                        (1, 0x80) => {
                            buf[..12].copy_from_slice(b"\0\x80\0\x08PS000001");
                            12
                        }
                        _ => {
                            fault = Some((5, 0x24));
                            0
                        }
                    };
                    available = size.min(u16::from_be_bytes([c[3], c[4]]) as u32);
                }
                0x03 => {
                    buf[0] = 0x70;
                    buf[2] = self.sense.0;
                    buf[7] = 10;
                    buf[12] = self.sense.1;
                    self.sense = (0, 0);
                    available = 18.min(c[4] as u32);
                }
                0x1a => {
                    buf[..4].copy_from_slice(&[3, 0, 0x80, 0]);
                    available = 4.min(c[4] as u32);
                }
                0x5a => {
                    buf[1] = 6;
                    buf[3] = 0x80;
                    available = 8.min(u16::from_be_bytes([c[7], c[8]]) as u32);
                }
                0x23 => {
                    buf[3] = 8;
                    buf[4..8].copy_from_slice(&BLOCKS.to_be_bytes());
                    buf[8..12].copy_from_slice(&[2, 0, 2, 0]);
                    available = 12.min(u16::from_be_bytes([c[7], c[8]]) as u32);
                }
                0x25 => {
                    buf[..4].copy_from_slice(&(BLOCKS - 1).to_be_bytes());
                    buf[4..8].copy_from_slice(&(SIZE as u32).to_be_bytes());
                    available = 8;
                }
                0x28 => {
                    start = u32::from_be_bytes(c[2..6].try_into().unwrap());
                    blocks = u16::from_be_bytes([c[7], c[8]]) as u32;
                    if start >= BLOCKS || blocks > BLOCKS - start {
                        fault = Some((5, 0x21));
                    } else {
                        available = blocks * SIZE as u32;
                    }
                }
                0x2a | 0x0a | 0xaa | 0x8a | 0x04 => fault = Some((7, 0x27)), // DATA PROTECT
                _ => fault = Some((5, 0x20)),
            }
        }
        if let Some(sense) = fault {
            self.sense = sense;
            status = 1;
        }
        let mut sent = 0;
        if !incoming && length > 0 {
            if length > BLOCKS * SIZE as u32 {
                return Err(Error::Length);
            }
            // Drain the OUT phase without modifying a sector.
            let mut remaining = length;
            while remaining > 0 {
                let n = remaining.min(8);
                ep.receive(&mut buf[..n as usize]).await?;
                remaining -= n;
            }
            if status == 0 {
                status = 2;
            }
        } else {
            let count = length.min(available);
            if available > length {
                status = 2;
            }
            while sent < count {
                let offset = (sent as usize) % SIZE;
                if blocks > 0 && offset == 0 {
                    sector(start + sent / SIZE as u32, &mut buf)?;
                }
                let n = (count - sent).min(8);
                ep.send(&buf[offset..offset + n as usize]).await?;
                sent += n;
            }
            if sent < length && sent % 8 == 0 {
                ep.send(&[]).await?;
            }
        }
        let mut csw = [0u8; 13];
        csw[..4].copy_from_slice(b"USBS");
        csw[4..8].copy_from_slice(&cbw[4..8]);
        csw[8..12].copy_from_slice(&(length - sent).to_le_bytes());
        csw[12] = status;
        for chunk in csw.chunks(8) {
            ep.send(chunk).await?;
        }
        Ok(())
    }
}
