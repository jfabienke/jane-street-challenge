use super::SwdRequestPacket;

pub struct MdioClause22Frame;
impl MdioClause22Frame {
    pub fn read(phy: u8, reg: u8) -> Option<[u32; 2]> {
        (phy < 32 && reg < 32)
            .then_some([!0, 0x6000_0000 | (phy as u32) << 23 | (reg as u32) << 18])
    }
}
pub enum MdioC45Frame {
    Address(u16),
    Write(u16),
    ReadIncrement,
    Read,
}
pub struct MdioC45Data16;
impl MdioC45Frame {
    /// Returns host_flag0 and the preamble/header pair.
    pub fn encode(self, port: u8, device: u8) -> Option<(bool, [u32; 2])> {
        if port >= 32 || device >= 32 {
            return None;
        }
        let (op, tail) = match self {
            Self::Address(a) => (0, 0x20000 | u32::from(a)),
            Self::Write(v) => (1, 0x20000 | u32::from(v)),
            Self::ReadIncrement => (2, 0),
            Self::Read => (3, 0),
        };
        Some((
            op >= 2,
            [
                !0,
                op << 28 | (port as u32) << 23 | (device as u32) << 18 | tail,
            ],
        ))
    }
}
impl MdioC45Data16 {
    pub fn read(word: u32, status: crate::RxStatus) -> Option<u16> {
        (status.ucode_flags == 0x10 && status.is_ok()).then_some(word as u16)
    }
}

pub struct SpiTargetBurst;
impl SpiTargetBurst {
    pub fn words(reply: [u8; 2]) -> [u32; 2] {
        reply.map(|v| u32::from(v) << 24)
    }
}
pub struct I2cTargetTransfer;
impl I2cTargetTransfer {
    pub fn reply(data: u8) -> u32 {
        u32::from(data) << 24
    }
}

pub struct MipiI3cCcc;
impl MipiI3cCcc {
    /// Open-drain address and released ACK. The default CCC is in microcode.
    pub fn address(addr: u8, read: bool) -> Option<u32> {
        (addr <= 0x7e).then_some(((addr as u32) << 25) | ((read as u32) << 24) | (1 << 23))
    }
    pub fn odd_parity_byte(data: u8) -> u32 {
        ((data as u32) << 24) | ((1 ^ (data.count_ones() & 1)) << 23)
    }
}
pub struct Sda2506Cmd;
impl Sda2506Cmd {
    pub fn write(addr: u8, data: u8) -> Option<u32> {
        (addr < 128).then_some(0x8000 | (addr as u32) << 8 | data as u32)
    }
}
pub struct Microwire93c46Cmd;
impl Microwire93c46Cmd {
    pub fn read(addr: u8) -> Option<u32> {
        (addr < 64).then_some((0x180 | addr as u32) << 23)
    }
}

pub struct SdCardSpiCmd;
impl SdCardSpiCmd {
    /// Core appends CRC-7 and shifts the trailing one bits from the third word.
    pub fn words(index: u8, arg: u32) -> Option<[u32; 3]> {
        (index < 64).then_some([((0x40 | index as u32) << 24) | (arg >> 8), arg << 24, !0])
    }
    pub fn crc_byte(index: u8, arg: u32) -> Option<u8> {
        let [first, last, _] = Self::words(index, arg)?;
        let mut r = 0u8;
        for b in first.to_be_bytes().into_iter().chain([(last >> 24) as u8]) {
            r ^= b;
            for _ in 0..8 {
                r = (r << 1) ^ if r & 128 != 0 { 0x12 } else { 0 };
            }
        }
        Some(r | 1)
    }
}
pub type SdCardNativeCmd = SdCardSpiCmd;

pub struct SwdIdcodeWord;
impl SwdIdcodeWord {
    pub fn checked(value: u32, status: crate::RxStatus) -> Option<u32> {
        (status.is_ok() && status.crc_valid && status.ucode_flags & 7 == 1).then_some(value)
    }
}
pub type SwdRwDataWord = SwdIdcodeWord;
pub type SwdRwRequest = SwdRequestPacket;
pub struct JtagTapHeader;
impl JtagTapHeader {
    pub fn idcode() -> [u32; 3] {
        [0x5f, 0x80000000, 1]
    }
}
pub struct Stm8SwimCmd;
impl Stm8SwimCmd {
    /// Five bits (header, opcode, parity), then nine released ACK slots.
    pub fn words(op: u8) -> Option<[u32; 2]> {
        if op > 7 {
            return None;
        }
        let bits = (op << 1) | (op.count_ones() as u8 & 1);
        let mut cells = 0u64;
        for n in (0..5).rev() {
            cells = (cells << 11) | if bits >> n & 1 == 0 { 1 } else { 0x3ff };
        }
        let packet = (cells << 9) | 0x1ff;
        Some([(packet >> 32) as u32, packet as u32])
    }
}

pub struct Wiegand26Credential;
impl Wiegand26Credential {
    pub fn word(facility: u8, card: u16) -> u32 {
        let d = (facility as u32) << 16 | card as u32;
        let hi = (d >> 12).count_ones() & 1;
        let lo = 1 ^ ((d & 0xfff).count_ones() & 1);
        (hi << 31) | (d << 7) | (lo << 6)
    }
}
pub struct Dht22Reading40b;
impl Dht22Reading40b {
    pub fn decode(words: [u32; 2]) -> Option<(u16, i16)> {
        let check = words[0]
            .to_be_bytes()
            .into_iter()
            .fold(0u8, u8::wrapping_add);
        let t = words[0] as u16;
        let rh = (words[0] >> 16) as u16;
        if u32::from(check) != words[1] || rh > 1000 {
            return None;
        }
        let v = (t & 0x7fff) as i16;
        Some((rh, if t & 0x8000 != 0 { -v } else { v }))
    }
}

pub struct BissCSensor24;
impl BissCSensor24 {
    pub fn payload(word: u32) -> Option<u32> {
        let mut c = 0u32;
        for i in (6..24).rev() {
            c = ((c << 1) & 63)
                ^ if ((c >> 5) ^ (word >> i)) & 1 != 0 {
                    3
                } else {
                    0
                };
        }
        (word < 1 << 24 && (word & 63) == (!c & 63)).then_some(word >> 6)
    }
}
pub struct NesGamepad8Bit;
impl NesGamepad8Bit {
    pub fn pressed(sample: u32, button: u8) -> Option<bool> {
        if button >= 8 {
            return None;
        }
        Some(sample & (0x80 >> button) == 0)
    }
}
pub struct SpaceWireDs10;
impl SpaceWireDs10 {
    /// The fixed DS program emits P=0, F=0 and the 0xA5 data character.
    pub fn trigger(data: u8) -> Option<u32> {
        (data == 0xa5).then_some(1)
    }
    pub fn decode(pairs: [u8; 10]) -> Option<u8> {
        let mut last = 0;
        let mut data = 0;
        for (i, pair) in pairs.into_iter().enumerate() {
            if pair > 3 || !matches!(pair ^ last, 1 | 2) || (i < 2 && pair & 1 != 0) {
                return None;
            }
            last = pair;
            if i >= 2 {
                data |= (pair & 1) << (i - 2);
            }
        }
        Some(data)
    }
}
