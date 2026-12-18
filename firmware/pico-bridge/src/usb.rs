//! Experimental 60 MHz, 8-byte EP1 adapter for the macOS enumeration fixture.
//! The fixed ACK skip window does not detect lost acknowledgements.
use crate::{
    Bus, EMPTY, Error, Wire, configure,
    storage::{Bulk, Disk},
};
use host_bus::HostBus;

const DEVICE: &[u8] = &[18, 1, 16, 1, 0, 0, 0, 8, 9, 18, 3, 83, 0, 1, 0, 0, 0, 1];
const CONFIG: &[u8] = &[
    9, 2, 32, 0, 1, 1, 0, 128, 50, 9, 4, 0, 0, 2, 8, 6, 80, 0, 7, 5, 1, 2, 8, 0, 0, 7, 5, 129, 2,
    8, 0, 0,
];

fn crc16(data: &[u8]) -> u16 {
    let mut r = 0xffffu16;
    for &byte in data {
        r ^= byte as u16;
        for _ in 0..8 {
            r = (r >> 1) ^ if r & 1 != 0 { 0xa001 } else { 0 };
        }
    }
    !r
}

fn packet(data: &[u8], data1: bool) -> [u32; 3] {
    let mut bytes = [0u8; 12];
    bytes[0] = 0x80;
    bytes[1] = if data1 { 0x4b } else { 0xc3 };
    bytes[2..2 + data.len()].copy_from_slice(data);
    bytes[2 + data.len()..4 + data.len()].copy_from_slice(&crc16(data).to_le_bytes());
    core::array::from_fn(|i| u32::from_le_bytes(bytes[i * 4..i * 4 + 4].try_into().unwrap()))
}

pub struct Endpoint<'a, W: Wire> {
    bus: &'a mut Bus<W>,
    address: u8,
    receiving: bool,
    in_toggle: bool,
    out_toggle: bool,
}

impl<'a, W: Wire> Endpoint<'a, W> {
    async fn wait_complete(&mut self, status_out: bool) -> Result<(), Error> {
        // CSR_GLITCH_WIDTH is a mailbox while the glitch trigger is disabled.
        for _ in 0..250_000 {
            let marker = self.bus.read_csr(0x40).await?;
            if (marker == 2 || (!status_out && marker == 1)) && self.bus.read_csr(3).await? & 7 == 0
            {
                return Ok(());
            }
        }
        Err(Error::Timeout)
    }

    async fn stage(
        &mut self,
        data: &[u8],
        data1: bool,
        config_zlp: bool,
        status_out: bool,
    ) -> Result<(), Error> {
        if data.len() > 8 {
            return Err(Error::Length);
        }
        let [a, b, c] = packet(data, data1);
        let mut words = [a, b, c, 0];
        let (n, flags, ctrl) = match data.len() {
            0 => (1, 0x60, 1),
            1 => (4, 0xe0, 0x41), // two dummy words select the 8-bit tail
            2 => (2, 0xe0, 0x41),
            4 => (2, 0x60, 0xc1),
            5 => (3, 0xa0, 0x41),
            6 => {
                words[2] = (b >> 16) | (c << 16); // manual 32 + 16 + 32
                (3, 0xe0, 0x41)
            }
            8 if config_zlp => {
                words[3] = packet(&[], true)[0];
                (4, 0xa0, 0x41)
            }
            8 => (3, 0x60, 0xc1),
            _ => return Err(Error::Length),
        };
        configure(
            self.bus,
            &[(7, 0x20), (0x40, 0), (2, 1), (0x10, ctrl), (0x11, 0)],
        )
        .await?;
        self.bus.transport_mut().tx(&words[..n]).await?;
        self.bus.write_csr(7, flags).await?;
        self.wait_complete(status_out).await
    }

    pub async fn enumerate(bus: &'a mut Bus<W>, address: u8) -> Result<Self, Error> {
        if !(1..128).contains(&address) {
            return Err(Error::Protocol);
        }
        let mut patched = false;
        for (i, line) in include_str!("../msc.hex").split_whitespace().enumerate() {
            let mut word = u64::from_str_radix(line, 16).map_err(|_| Error::Protocol)?;
            // The desktop RTL replay shortens only the initial soft disconnect.
            #[cfg(not(target_os = "none"))]
            if (24..=26).contains(&i) {
                word &= 0x00ff_ffff_ffff_ffff;
                if i == 24 {
                    word |= 100 << 56;
                }
            }
            if word == 0x3ec00000000000c9 {
                if patched {
                    return Err(Error::Protocol);
                }
                word = 0x00c00000000000c9 | ((address as u64) << 56);
                patched = true;
            }
            bus.write_microcode_word(i.try_into().map_err(|_| Error::Length)?, word)
                .await?;
        }
        if !patched {
            return Err(Error::Protocol);
        }
        configure(
            bus,
            &[
                (8, 5),
                (9, 0),
                (11, 5),
                (12, 0),
                (14, 2),
                (4, 16),
                (6, 33),
                (0x49, 0),
                (0x10, 1),
                (0x11, 0),
                (0x41, 0),
                (0x40, 0),
                (2, 1),
            ],
        )
        .await?;
        let [a, b, c] = packet(&DEVICE[..8], true);
        bus.transport_mut()
            .tx(&[packet(&[], true)[0], a, b, c])
            .await?;
        configure(bus, &[(7, 0x60), (0, 1)]).await?;
        let mut ep = Self {
            bus,
            address,
            receiving: false,
            in_toggle: false,
            out_toggle: false,
        };
        ep.wait_complete(true).await?;
        if ep.bus.read_csr(0x49).await? != address {
            return Err(Error::Peer);
        }
        for (i, desc) in [DEVICE, &CONFIG[..9], CONFIG, &[0]].into_iter().enumerate() {
            for (j, chunk) in desc.chunks(8).enumerate() {
                let last = (j + 1) * 8 >= desc.len();
                // The final configuration descriptor carries a pre-staged
                // SET_CONFIGURATION status packet in its fourth FIFO word.
                ep.stage(chunk, j % 2 == 0, i == 2 && last, i != 2 && last)
                    .await?;
            }
        }
        configure(ep.bus, &[(7, 0x20), (2, 3)]).await?;
        // Drain EP0 token copies before changing the endpoint filter.
        for _ in 0..8 {
            if ep.bus.read_csr(3).await? & 0x38 == 0 {
                break;
            }
            ep.bus.read_rx_tagged().await?;
        }
        let irq = ep.bus.read_csr(5).await?;
        ep.bus.write_csr(5, irq).await?;
        ep.bus.write_csr(0x49, 0x80 | address).await?;
        Ok(ep)
    }
}

impl<W: Wire> Bulk for Endpoint<'_, W> {
    async fn send(&mut self, data: &[u8]) -> Result<(), Error> {
        self.receiving = false;
        self.stage(data, self.in_toggle, false, false).await?;
        self.in_toggle = !self.in_toggle;
        Ok(())
    }

    async fn receive(&mut self, buf: &mut [u8]) -> Result<(), Error> {
        if !matches!(buf.len(), 7 | 8) {
            return Err(Error::Length);
        }
        if !self.receiving {
            configure(self.bus, &[(7, 0x20), (2, 3)]).await?;
            self.receiving = true;
        }
        // SOF and IN token copies share the RX stream. Never parse them as CBWs.
        // An idle, configured device may see an arbitrary number of SOFs.
        // Every DREQ wait remains bounded by the board transport timeout.
        loop {
            let token = self.bus.read_rx_tagged().await?;
            if !token.is_status
                && token.data & 0x7ffff == 0xe1 | ((self.address as u32 | 0x80) << 8)
            {
                break;
            }
        }
        let mut raw = [0u8; 11];
        let mut words = [EMPTY; 3];
        self.bus.transport_mut().rx(&mut words).await?;
        // First RX word is 24 bits (PID + two bytes), followed by 32 and 32/24.
        for (word, range) in words.iter().zip([0..3, 3..7, 7..11]) {
            if word.is_status {
                return Err(Error::Tag);
            }
            raw[range.clone()].copy_from_slice(&word.data.to_le_bytes()[..range.len()]);
        }
        if raw[0] != if self.out_toggle { 0x4b } else { 0xc3 } {
            return Err(Error::Protocol);
        }
        let n = buf.len();
        buf.copy_from_slice(&raw[1..1 + n]);
        if crc16(buf).to_le_bytes() != raw[1 + n..3 + n] {
            return Err(Error::Integrity);
        }
        self.out_toggle = !self.out_toggle;
        Ok(())
    }
}

pub async fn serve(bus: &mut Bus<impl Wire>, address: u8) -> Result<(), Error> {
    let mut ep = Endpoint::enumerate(bus, address).await?;
    let mut disk = Disk::default();
    loop {
        disk.command(&mut ep).await?;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn usb_data() {
        assert_eq!(crc16(b"123456789"), 0xb4c8);
        assert_eq!(packet(&[], true), [0x4b80, 0, 0]);
        assert_eq!(CONFIG.len(), 32);
        assert_eq!(DEVICE.len(), 18);
    }
}
