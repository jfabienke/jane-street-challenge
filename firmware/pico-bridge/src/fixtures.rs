//! Bench sessions on a freshly reset core. Only the explicitly
//! selected EEPROM fixture performs a persistent write.
use crate::{Bus, EMPTY, Error, Wire, catalog};
use host_bus::{RxStatus, codecs::*};

pub async fn jedec(bus: &mut Bus<impl Wire>) -> Result<[u8; 3], Error> {
    let ready = catalog::SPI_FLASH
        .prepare_with(bus, &[(8, 16), (14, 8), (0x12, 0x17)])
        .await?;
    let mut link = ready.start(&[0x9f000000, 0, 0, 0]).await?;
    let mut rx = [EMPTY; 4];
    link.receive(&mut rx).await?;
    link.stop().await?;
    if rx.iter().any(|w| w.is_status) {
        return Err(Error::Tag);
    }
    Ok([rx[1].data as u8, rx[2].data as u8, rx[3].data as u8])
}

pub async fn idcode(bus: &mut Bus<impl Wire>) -> Result<u32, Error> {
    let ready = catalog::SWD.prepare_with(bus, &[(8, 60), (14, 30)]).await?;
    let mut link = ready
        .start(&[SwdRequestPacket::dp_read_idcode().encode_byte() as u32])
        .await?;
    let mut word = [EMPTY];
    link.receive(&mut word).await?;
    if word[0].is_status {
        link.stop().await?;
        return Err(Error::Peer);
    }
    let value = word[0].data;
    link.receive(&mut word).await?;
    link.stop().await?;
    if !word[0].is_status {
        return Err(Error::Tag);
    }
    SwdIdcodeWord::checked(value, RxStatus::from_raw(word[0].data)).ok_or(Error::Integrity)
}

/// Execute one DP/AP transaction on a freshly reset core. AP reads are posted.
/// The caller supplies data only on writes. Reset before issuing another command.
pub async fn swd_rw(
    bus: &mut Bus<impl Wire>,
    request: SwdRwRequest,
    data: Option<u32>,
) -> Result<Option<u32>, Error> {
    if request.addr2_3 > 3 || request.rnw == data.is_some() {
        return Err(Error::Protocol);
    }
    let flags = if request.rnw { 0x20 } else { 0x60 };
    let ready = catalog::SWD_RW
        .prepare_with(bus, &[(8, 60), (14, 29), (7, flags)])
        .await?;
    let tx = [u32::from(request.encode_byte()), data.unwrap_or_default()];
    let mut link = ready.start(&tx[..if request.rnw { 1 } else { 2 }]).await?;
    let mut rx = [EMPTY];
    link.receive(&mut rx).await?;
    let value = if rx[0].is_status {
        None
    } else {
        let value = rx[0].data;
        link.receive(&mut rx).await?;
        Some(value)
    };
    link.stop().await?;
    if !rx[0].is_status {
        return Err(Error::Tag);
    }
    let st = RxStatus::from_raw(rx[0].data);
    match (request.rnw, st.ucode_flags, value) {
        (true, 1, Some(v)) => SwdRwDataWord::checked(v, st)
            .map(Some)
            .ok_or(Error::Integrity),
        (false, 0x11, None) if st.is_ok() => Ok(None),
        _ => Err(Error::Peer),
    }
}

/// Writes DE AD BE EF at byte 0x10. Capture the eight echoed bits and
/// the target's ACK on each ninth SCL edge.
pub async fn write_scratch(bus: &mut Bus<impl Wire>) -> Result<(), Error> {
    let ready = catalog::I2C_EEPROM_LOOPED
        .prepare_with(
            bus,
            &[(8, 200), (0x14, 2), (0x15, 3), (0x13, 9), (0x12, 0x17)],
        )
        .await?;
    let [a, h, l, d] = I2cEepromWrite {
        dev_addr7: 0x50,
        mem_addr16: 0x10,
        data_byte: 0xde,
    }
    .encode_word()
    .to_le_bytes();
    let bytes = [a, h, l, d, 0xad, 0xbe, 0xef];
    let mut link = ready
        .start(&bytes.map(|v| (v as u32) << 24 | 0xffffff))
        .await?;
    let mut rx = [EMPTY; 7];
    link.receive(&mut rx).await?;
    // Allow time for ACK release and STOP at 100 kHz before halting.
    for _ in 0..24 {
        link.read_csr(3).await?;
    }
    link.stop().await?;
    for (w, b) in rx.iter().zip(bytes) {
        if w.is_status || w.data & 511 != u32::from(b) << 1 {
            return Err(Error::Peer);
        }
    }
    Ok(())
}

pub async fn can(bus: &mut Bus<impl Wire>, frame: CanFrame20B) -> Result<(), Error> {
    if frame.dlc > 8 || frame.id > if frame.ide { 0x1fff_ffff } else { 0x7ff } {
        return Err(Error::Length);
    }
    // Stream the TX monitor into the FIFO. With auto-push disabled the
    // second 32-bit sample overwrites the holding register and sets RX_OVERRUN.
    const CAN: crate::Binding<CanFrame20B> = crate::Binding::new(
        "can60",
        60_000_000,
        catalog::CAN_2_0B.program.csrs,
        include_str!("../can60.hex"),
    );
    let ready = CAN
        .prepare_with(bus, &[(8, 60), (11, 60), (14, 29), (7, 0x20)])
        .await?;
    let (words, n) = frame.encode_words();
    let mut link = ready.start(&words[..n]).await?;
    let mut status = [EMPTY];
    let bits = if frame.ide { 39 } else { 19 }
        + if frame.rtr {
            0
        } else {
            usize::from(frame.dlc) * 8
        };
    let mut echoed = 0;
    let mut valid = true;
    loop {
        link.receive(&mut status).await?;
        if status[0].is_status {
            break;
        }
        if echoed == 4 {
            link.stop().await?;
            return Err(Error::Length);
        }
        let significant = bits.saturating_sub(32 * echoed).min(32);
        let mask = (1u64 << significant) - 1;
        valid &= (status[0].data ^ words[echoed]) & mask as u32 == 0;
        echoed += 1;
    }
    link.stop().await?;
    let s = RxStatus::from_raw(status[0].data);
    if !s.is_ok() || s.ucode_flags != 0x10 || !valid || echoed < bits / 32 {
        return Err(Error::Peer);
    }
    Ok(())
}

/// Single-drop READ ROM. 600 clocks per tick and 240 clocks from release to sample.
pub async fn read_rom(bus: &mut Bus<impl Wire>) -> Result<[u8; 8], Error> {
    const ROM: crate::Binding<OnewireRom64> = crate::Binding::new(
        "onewire60",
        60_000_000,
        &[
            (0x30, 0),
            (0x31, 3),
            (0x38, 0),
            (8, 88),
            (9, 2),
            (11, 240),
            (12, 0),
            (0x20, 0x47),
            (0x21, 0x31),
            (0x13, 0),
            (0x15, 0),
            (0x12, 0x52),
        ],
        include_str!("../onewire60.hex"),
    );
    let mut link = ROM.prepare(bus, 60_000_000).await?.start(&[]).await?;
    let mut rx = [EMPTY; 2];
    link.receive(&mut rx).await?;
    // Give the final slot time to finish and the microcode time to check CRC.
    for _ in 0..56 {
        link.read_csr(3).await?;
    }
    let status = link.read_csr(1).await?;
    link.stop().await?;
    let rom = (rx[0].data as u64 | (rx[1].data as u64) << 32).to_le_bytes();
    if rx.iter().any(|w| w.is_status)
        || status & 0x0e != 0
        || matches!(rom[0], 0 | 255)
        || OnewireRom64::crc8_dallas(rom.first_chunk().unwrap()) != rom[7]
    {
        return Err(Error::Integrity);
    }
    Ok(rom)
}

pub async fn run(bus: &mut Bus<impl Wire>, name: &str) -> Result<(), Error> {
    match name {
        "onewire_master" => read_rom(bus).await.map(|_| ()),
        "udp_echo" => crate::ethernet::datagrams(bus, 8).await,
        "keyboard" => crate::usb_host::keyboard(bus).await,
        "fs_host" => crate::usb_host::hub(bus).await,
        "spi_flash" => match jedec(bus).await? {
            [0x85, 0x60, 0x17] | [0xef, 0x40, 0x16] => Ok(()),
            _ => Err(Error::Peer),
        },
        "i2c_write_scratch" => write_scratch(bus).await,
        "swd" => {
            if matches!(idcode(bus).await?, 0x0bc12477 | 0x4c013477) {
                Ok(())
            } else {
                Err(Error::Peer)
            }
        }
        "can_2_0b" | "can_extended" => {
            can(
                bus,
                CanFrame20B {
                    id: if name == "can_extended" {
                        0x1234567
                    } else {
                        0x123
                    },
                    ide: name == "can_extended",
                    rtr: false,
                    dlc: 2,
                    data: [0xa5, 0x5a, 0, 0, 0, 0, 0, 0],
                },
            )
            .await
        }
        _ => Err(Error::Protocol),
    }
}
