use super::{UsbSetupPacket, UsbTokenPacket};
pub type UsbFsTokenPacket = UsbTokenPacket;

pub struct UsbFsDataPacket;
impl UsbFsDataPacket {
    /// SYNC, PID, up to 64 bytes, and reflected CRC-16. Return valid byte count.
    pub fn encode(data1: bool, data: &[u8], words: &mut [u32]) -> Option<usize> {
        let len = data.len().checked_add(4)?;
        if len > 68 || words.len() < len.div_ceil(4) {
            return None;
        }
        words[..len.div_ceil(4)].fill(0);
        let crc = UsbSetupPacket::crc16(data).to_le_bytes();
        for (i, b) in [0x80, if data1 { 0x4b } else { 0xc3 }]
            .into_iter()
            .chain(data.iter().copied())
            .chain(crc)
            .enumerate()
        {
            words[i / 4] |= u32::from(b) << (8 * (i % 4));
        }
        Some(len)
    }
}
pub struct UsbLsDeviceData1;
impl UsbLsDeviceData1 {
    /// The fixed four-byte path appends CRC-16 in SBB-01.
    pub fn words(payload: [u8; 4]) -> [u32; 2] {
        [0x4b80, u32::from_le_bytes(payload)]
    }
}
pub struct UsbLsHostFrame;
impl UsbLsHostFrame {
    pub fn setup(addr: u8, ep: u8, request: UsbSetupPacket) -> Option<[u32; 4]> {
        if addr >= 128 || ep >= 16 {
            return None;
        }
        let [a, b, c] = request.encode_data0_words();
        Some([UsbTokenPacket::encode_setup(addr, ep), a, b, c])
    }
    pub fn input(addr: u8, ep: u8) -> Option<u32> {
        if addr >= 128 || ep >= 16 {
            return None;
        }
        Some(
            UsbTokenPacket {
                pid: 0x69,
                addr7: addr,
                endp4: ep,
            }
            .encode_word(),
        )
    }
}
pub type UsbFsHostFrame = UsbLsHostFrame;

pub struct HdlcFrame;
impl HdlcFrame {
    /// Flags and payload only. The line engine inserts FCS and stuff bits.
    pub fn words(payload: u32) -> [u32; 3] {
        [0x7e, payload, 0x7e]
    }
}
pub struct HdmiCecBlock;
impl HdmiCecBlock {
    pub fn word(data: u8, eom: bool) -> u32 {
        (data as u32) << 24 | (eom as u32) << 23
    }
}
pub struct Mil1553Word20;
impl Mil1553Word20 {
    pub fn word(data: u16) -> u32 {
        (data as u32) << 16 | (1 ^ (data.count_ones() & 1)) << 15
    }
}
pub struct FlexRayDualCrc;
impl FlexRayDualCrc {
    /// The demo applies CRC-11 to the header and CRC-24 to the payload.
    pub fn words(header: u32, data: u32) -> Option<[u32; 2]> {
        (header < 1 << 20).then_some([header << 12, data])
    }
}
pub struct CanFdBrsCrc17;
impl CanFdBrsCrc17 {
    /// Standard ID, BRS, ESI=0, DLC=2. Hardware switches rates and appends CRC.
    pub fn words(id: u16, data: [u8; 2]) -> Option<[u32; 3]> {
        if id > 0x7ff {
            return None;
        }
        Some([
            ((id as u32) << 5 | 5) << 15,
            (2 << 16 | u16::from_be_bytes(data) as u32) << 11,
            !0,
        ])
    }
}

pub struct UsbPdBmc4b5b;
impl UsbPdBmc4b5b {
    /// Stream path. BMC cells are MSB first. Returns the exact number of cells
    /// including the trailing edge, with the final idle level filling the tail.
    pub fn cells(header: u16, objects: &[u32], dst: &mut [u32]) -> Option<usize> {
        const CODES: [u8; 16] = [
            30, 9, 20, 21, 10, 11, 14, 15, 18, 19, 22, 23, 26, 27, 28, 29,
        ];
        if objects.len() != usize::from(header >> 12 & 7) || header & 0x8000 != 0 {
            return None;
        }
        let bytes = 2 + objects.len() * 4;
        let n = (64 + (5 + (bytes + 4) * 2) * 5) * 2 + 1;
        if dst.len() < n.div_ceil(32) {
            return None;
        }
        let mut frame = [0u8; 34];
        frame[..2].copy_from_slice(&header.to_le_bytes());
        for (i, v) in objects.iter().enumerate() {
            frame[2 + 4 * i..6 + 4 * i].copy_from_slice(&v.to_le_bytes());
        }
        let crc = crate::ieee8023_crc32_padded(&frame[..bytes], bytes);
        frame[bytes..bytes + 4].copy_from_slice(&crc.to_le_bytes());
        let mut level = 0u32;
        let mut pos = 0;
        dst[..n.div_ceil(32)].fill(0);
        let mut emit = |bit: u8| {
            level ^= 1;
            dst[pos / 32] |= level << (31 - pos % 32);
            pos += 1;
            level ^= u32::from(bit);
            dst[pos / 32] |= level << (31 - pos % 32);
            pos += 1;
        };
        for _ in 0..32 {
            emit(0);
            emit(1);
        }
        let data = frame[..bytes + 4]
            .iter()
            .flat_map(|&b| [CODES[(b & 15) as usize], CODES[(b >> 4) as usize]]);
        for symbol in [24, 24, 24, 17].into_iter().chain(data).chain([13]) {
            for i in 0..5 {
                emit((symbol >> i) & 1);
            }
        }
        if level == 0 {
            dst[pos / 32] |= u32::MAX >> (pos % 32);
        }
        Some(n)
    }
}
