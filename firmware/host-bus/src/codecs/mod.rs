//! FIFO layouts for the protocol programs in compiler/proto-asm/examples.
//! Encoders produce words in bus order. Shifter alignment is profile specific.
mod buses;
mod links;
mod symbols;

pub use crate::generated_host::{
    CanFrame20B, DmxUniverseFrame, EthernetArpFrame, I2cEepromWrite, JtagIdcode32, LinFrame,
    OnewireRom64, Ps2ScanCodeFrame, SentFastFrame, SmbusWriteBytePec, SpiFlashCmd,
    SwdRequestPacket, UartFrameCodec, UsbSetupPacket, UsbTokenPacket,
};
pub use buses::*;
pub use links::*;
pub use symbols::*;

pub fn uart8(byte: u8) -> u32 {
    0x200 | u32::from(byte) << 1
}

fn even(byte: u8) -> u32 {
    0x400 | ((byte.count_ones() & 1) << 9) | u32::from(byte) << 1
}

pub struct IoLinkCom2Mseq;
impl IoLinkCom2Mseq {
    pub fn words(control: u8, ckt: u8, data: u8) -> [u32; 3] {
        [control, ckt, data].map(even)
    }
}

pub struct MbusShortFrame8E1;
impl MbusShortFrame8E1 {
    /// The four-word fixture stops after the checksum. Supply the stop
    /// character separately when using a streaming transmitter.
    pub fn words(control: u8, address: u8) -> [u32; 4] {
        [0x10, control, address, control.wrapping_add(address)].map(even)
    }
    pub fn stop() -> u32 {
        even(0x16)
    }
}

pub struct AvrPdi12Bit;
impl AvrPdi12Bit {
    pub fn word(data: u8) -> u32 {
        even(data) | 0x800
    }
}

pub struct Iso7816ApduHeader;
pub struct Iso7816T0Byte;
impl Iso7816T0Byte {
    pub fn word(byte: u8) -> u32 {
        even(byte) & 0x3ff
    }
}
impl Iso7816ApduHeader {
    pub fn words(header: [u8; 5]) -> [u32; 5] {
        header.map(Iso7816T0Byte::word)
    }
}

pub struct MidiMessageByte;
impl MidiMessageByte {
    pub fn note_on(channel: u8, note: u8, velocity: u8) -> Option<[u32; 3]> {
        (channel < 16 && note < 128 && velocity < 128)
            .then(|| [0x90 | channel, note, velocity].map(uart8))
    }
}

pub struct IrdaSir316;
impl IrdaSir316 {
    pub fn word(byte: u8) -> u32 {
        uart8(byte)
    }
}

pub struct Lin22MasterFrame;
impl Lin22MasterFrame {
    /// The master supplies break, sync, PID, two bytes and enhanced checksum.
    pub fn words(frame: LinFrame) -> [u32; 6] {
        let pid = LinFrame::compute_pid(frame.id6);
        [
            0x2000,
            uart8(0x55),
            uart8(pid),
            uart8(frame.data[0]),
            uart8(frame.data[1]),
            uart8(LinFrame::enhanced_checksum(pid, &frame.data)),
        ]
    }
}

pub struct ModbusRtuFrame;
impl ModbusRtuFrame {
    pub fn crc(bytes: &[u8]) -> u16 {
        let mut r = 0xffff;
        for &b in bytes {
            r ^= u16::from(b);
            for _ in 0..8 {
                r = (r >> 1) ^ if r & 1 != 0 { 0xa001 } else { 0 };
            }
        }
        r
    }
    pub fn encode(bytes: &[u8], out: &mut [u32]) -> Option<usize> {
        if !(2..=254).contains(&bytes.len()) || out.len() < bytes.len() + 2 {
            return None;
        }
        let crc = Self::crc(bytes).to_le_bytes();
        for (dst, b) in out.iter_mut().zip(bytes.iter().chain(&crc)) {
            *dst = uart8(*b);
        }
        Some(bytes.len() + 2)
    }
}

pub struct BusProbeSniffReply;
impl BusProbeSniffReply {
    pub fn interval(start: u32, stop: u32) -> u32 {
        stop.wrapping_sub(start)
    }
    pub fn reply(byte: u8) -> u32 {
        uart8(byte)
    }
}

pub struct HftSymbolTick;
impl HftSymbolTick {
    pub fn matched(word: u32, status: crate::RxStatus) -> Option<u16> {
        (status.ucode_flags == 0x51 && status.is_ok()).then_some(word as u16)
    }
}
