pub struct Ws2812bGrbPixel;
impl Ws2812bGrbPixel {
    pub fn words(red: u8, green: u8, blue: u8) -> [u32; 3] {
        [green, red, blue].map(|b| {
            let mut v = 0;
            for i in (0..8).rev() {
                v = (v << 3) | if b >> i & 1 == 0 { 4 } else { 6 };
            }
            v << 8
        })
    }
}
pub struct Apa102LedStripFrame;
impl Apa102LedStripFrame {
    pub fn pixel(level: u8, red: u8, green: u8, blue: u8) -> Option<u32> {
        (level < 32).then_some(u32::from_be_bytes([0xe0 | level, blue, green, red]))
    }
}
pub struct Dshot600Frame;
impl Dshot600Frame {
    pub fn packet(value: u16, telemetry: bool) -> Option<u16> {
        if value > 2047 {
            return None;
        }
        let v = (value << 1) | telemetry as u16;
        Some((v << 4) | ((v ^ (v >> 4) ^ (v >> 8)) & 15))
    }
    pub fn words(packet: u16) -> [u32; 4] {
        core::array::from_fn(|i| {
            u32::from_be_bytes(core::array::from_fn(|j| {
                if packet & (0x8000 >> (i * 4 + j)) != 0 {
                    0xfc
                } else {
                    0xe0
                }
            }))
        })
    }
}
pub struct I2sStereoPcm16;
impl I2sStereoPcm16 {
    pub fn words(left: i16, right: i16) -> [u32; 2] {
        [left, right].map(|s| (s as u32) << 16)
    }
}
pub struct TdmAudioFrame;
impl TdmAudioFrame {
    pub fn words(ch: [i16; 4]) -> [u32; 2] {
        [0, 2].map(|i| (ch[i] as u32) << 16 | u32::from(ch[i + 1] as u16))
    }
}
pub struct SpdifBmcSubframe;
impl SpdifBmcSubframe {
    pub fn words(pre: u8, sample24: u32, flags: u8, previous: bool) -> Option<[u32; 2]> {
        if sample24 >= 1 << 24 || flags >= 8 || !matches!(pre, 0xe8 | 0xe2 | 0xe4) {
            return None;
        }
        let mut pay = sample24 | ((flags as u32) << 24);
        pay |= (pay.count_ones() & 1) << 27;
        let mut stream = u64::from(if previous { !pre } else { pre });
        for i in 0..28 {
            let a = 1 ^ (stream & 1);
            let b = a ^ u64::from(pay >> i & 1);
            stream = stream << 2 | a << 1 | b;
        }
        Some([(stream >> 32) as u32, stream as u32])
    }
}
pub struct QiBmcPacket;
impl QiBmcPacket {
    pub fn words(header: u8, value: u8) -> [u32; 3] {
        let mut bits = 0x7ffu64;
        for (i, b) in [header, value, header ^ value].into_iter().enumerate() {
            bits |= u64::from(super::even(b) ^ 0x200) << (11 + i * 11);
        }
        let mut cells = 0u128;
        for i in 0..44 {
            let a = 1 ^ (cells & 1);
            let b = a ^ u128::from(bits >> i & 1);
            cells = cells << 2 | a << 1 | b;
        }
        cells = (cells << 8) | ((1 ^ (cells & 1)) << 7);
        [(cells >> 64) as u32, (cells >> 32) as u32, cells as u32]
    }
}
pub struct NecIrFrame32;
impl NecIrFrame32 {
    pub fn words(addr: u8, command: u8) -> [u32; 4] {
        let frame = u32::from_le_bytes([addr, !addr, command, !command]);
        let mut cells = 0xffffu128;
        let mut pos = 24;
        for n in 0..32 {
            cells |= 1 << pos;
            pos += if frame >> n & 1 == 0 { 2 } else { 4 };
        }
        cells |= 1 << pos;
        core::array::from_fn(|i| (cells >> (32 * i)) as u32)
    }
}
pub struct Rc5Word14;
impl Rc5Word14 {
    pub fn word(toggle: bool, addr: u8, cmd: u8) -> Option<u32> {
        if addr >= 32 || cmd >= 128 {
            return None;
        }
        Some(
            (0x2000
                | ((cmd as u32 & 64) ^ 64) << 6
                | (toggle as u32) << 11
                | (addr as u32) << 6
                | (cmd as u32 & 63))
                << 18,
        )
    }
}
pub struct Rc6Mode0Ir;
impl Rc6Mode0Ir {
    pub fn words(toggle: bool, addr: u8, cmd: u8) -> [u32; 2] {
        let mut v = if toggle { 0xfc95cu64 } else { 0xfc953 };
        for byte in [addr, cmd] {
            for i in (0..8).rev() {
                v = v << 2 | if (byte >> i) & 1 != 0 { 2 } else { 1 };
            }
        }
        [(v >> 20) as u32, (v << 12) as u32]
    }
}
pub struct Em4100Rfid64;
impl Em4100Rfid64 {
    pub fn words(id: [u8; 5]) -> [u32; 2] {
        let mut frame = 0x1ffu64;
        let mut cols = 0;
        for b in id {
            for n in [b >> 4, b & 15] {
                frame = frame << 5 | u64::from(n) << 1 | u64::from(n.count_ones() & 1);
                cols ^= n;
            }
        }
        frame = frame << 5 | u64::from(cols) << 1;
        [(frame >> 32) as u32, frame as u32]
    }
}
pub struct MorseCwStream;
impl MorseCwStream {
    /// Up to 64 dot-times, MSB first. A space separates letters.
    pub fn words(symbols: &str) -> Option<[u32; 2]> {
        let mut cells = 0u64;
        let mut len = 0;
        let mut gap = 0;
        for b in symbols.bytes() {
            let mark = match b {
                b'.' => 1,
                b'-' => 3,
                b' ' if gap == 1 => {
                    gap = 3;
                    continue;
                }
                _ => return None,
            };
            len += gap + mark;
            if len > 64 {
                return None;
            }
            cells |= ((1u64 << mark) - 1) << (64 - len);
            gap = 1;
        }
        (gap == 1).then_some([(cells >> 32) as u32, cells as u32])
    }
}
pub struct DsiLightingFrame;
impl DsiLightingFrame {
    pub fn word(level: u8) -> u32 {
        0x80000000 | (level as u32) << 23
    }
}
pub struct DaliManchester;
impl DaliManchester {
    pub fn word(addr: u8, cmd: u8) -> u32 {
        0x80000000 | (addr as u32) << 23 | (cmd as u32) << 15
    }
}
