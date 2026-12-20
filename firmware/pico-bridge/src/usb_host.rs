//! Host side of the Pi keyboard demo. The dedicated 60 MHz SOF/PRE
//! programs wait for a full TX FIFO. The ordinary 48 MHz image does not.
use crate::{Bus, EMPTY, Error, Wire, catalog, configure, load};
use host_bus::{
    HostBus,
    codecs::{UsbFsHostFrame, UsbSetupPacket, UsbTokenPacket},
};

#[derive(Clone, Copy, PartialEq)]
enum Engine {
    Direct,
    Sof,
    Pre,
}
struct Host<'a, W: Wire> {
    bus: &'a mut Bus<W>,
    engine: Engine,
}
struct Response {
    words: [u32; 5],
    len: usize,
    code: u8,
}
impl Response {
    fn payload(&self) -> &[u32] {
        &self.words[..self.len]
    }
}

impl<'a, W: Wire> Host<'a, W> {
    async fn start(bus: &'a mut Bus<W>, engine: Engine) -> Result<Self, Error> {
        let (image, t, rx, pt, code) = match engine {
            Engine::Direct => (catalog::USB_FS_HOST.program.image, 4, 4, 2, 0x21),
            Engine::Sof => (
                include_str!("../../../fpga/demos/usb_fs_host_sof.hex"),
                5,
                5,
                2,
                0x21,
            ),
            Engine::Pre => (
                include_str!("../../../fpga/demos/usb_fs_hub_ls_pre.hex"),
                5,
                40,
                20,
                0x22,
            ),
        };
        configure(bus, &[(0x31, 0), (0x33, 0), (0x35, 0), (0x37, 0)]).await?;
        load(bus, image).await?;
        let flags = if cfg!(target_os = "none") || engine != Engine::Direct {
            0x20
        } else {
            0xa0
        };
        configure(
            bus,
            &[
                (8, t),
                (9, 0),
                (11, rx),
                (12, 0),
                (14, pt),
                (7, flags),
                (5, 255),
                (2, 3),
                (0, 1),
            ],
        )
        .await?;
        let mut host = Self { bus, engine };
        let r = host.response().await?;
        if r.code != code || r.len != 0 {
            return Err(Error::Device);
        }
        Ok(host)
    }
    async fn response(&mut self) -> Result<Response, Error> {
        let mut r = Response {
            words: [0; 5],
            len: 0,
            code: 0,
        };
        loop {
            let mut next = [EMPTY];
            self.bus.transport_mut().rx(&mut next).await?;
            if next[0].is_status {
                r.code = (next[0].data >> 24) as u8;
                return Ok(r);
            }
            if r.len == r.words.len() {
                return Err(Error::Length);
            }
            r.words[r.len] = next[0].data;
            r.len += 1;
        }
    }
    async fn transfer(&mut self, mode: u8, words: &[u32]) -> Result<Response, Error> {
        let mut tx = [0; 4];
        tx[..words.len()].copy_from_slice(words);
        let n = if self.engine == Engine::Direct {
            words.len()
        } else {
            4
        };
        for _ in 0..8 {
            self.bus.write_csr(7, mode).await?;
            self.bus.enable_tx_flow_control().await?;
            self.bus.transport_mut().tx(&tx[..n]).await?;
            self.bus.enable_rx_flow_control().await?;
            let r = self.response().await?;
            match (r.code, r.payload()) {
                (0x10, [0x5a]) | (0x12 | 0x13, _) => continue,
                (0x10, [0xd2]) | (0x11, [0xc3 | 0x4b, ..]) => return Ok(r),
                _ => return Err(Error::Peer),
            }
        }
        Err(Error::Timeout)
    }
    async fn ack(&mut self, mode: u8, words: &[u32]) -> Result<(), Error> {
        if self.transfer(mode, words).await?.code != 0x10 {
            return Err(Error::Protocol);
        }
        Ok(())
    }
    async fn setup(
        &mut self,
        addr: u8,
        bm: u8,
        req: u8,
        val: u16,
        index: u16,
        len: u16,
    ) -> Result<(), Error> {
        let packet = UsbSetupPacket {
            bm_request_type: bm,
            b_request: req,
            w_value: val,
            w_index: index,
            w_length: len,
        };
        let w = UsbFsHostFrame::setup(addr, 0, packet).ok_or(Error::Protocol)?;
        self.ack(0x20, &w).await
    }
    async fn input(
        &mut self,
        addr: u8,
        ep: u8,
        short: bool,
        pid: u32,
        n: usize,
    ) -> Result<[u8; 12], Error> {
        let tok = UsbFsHostFrame::input(addr, ep).ok_or(Error::Protocol)?;
        let r = self
            .transfer(if short { 0xa0 } else { 0x60 }, &[tok])
            .await?;
        let width = if short { 2 } else { 4 };
        // Only complete words are pushed. For 16-bit reads the final
        // word is the CRC, validated by the ASIC before the automatic ACK.
        if r.code != 0x11 || r.words[0] != pid || r.len != 1 + (n + 2) / width || n > 12 {
            return Err(Error::Integrity);
        }
        let mut data = [0; 12];
        for (i, b) in data[..n].iter_mut().enumerate() {
            *b = (r.words[1 + i / width] >> (8 * (i % width))) as u8;
        }
        Ok(data)
    }
    async fn status(&mut self, addr: u8) -> Result<(), Error> {
        self.input(addr, 0, self.engine != Engine::Pre, 0x4b, 0)
            .await?;
        Ok(())
    }
    async fn set(&mut self, addr: u8, bm: u8, req: u8, val: u16, idx: u16) -> Result<(), Error> {
        self.setup(addr, bm, req, val, idx, 0).await?;
        self.status(addr).await
    }
    async fn out_status(&mut self, addr: u8) -> Result<(), Error> {
        self.ack(0xe0, &[out(addr), 0x4b80]).await
    }
    async fn get(
        &mut self,
        addr: u8,
        bm: u8,
        req: u8,
        val: u16,
        idx: u16,
        len: u16,
    ) -> Result<[u8; 12], Error> {
        self.setup(addr, bm, req, val, idx, len).await?;
        let b = self.input(addr, 0, len == 4, 0x4b, len.into()).await?;
        self.out_status(addr).await?;
        Ok(b)
    }
}
fn out(addr7: u8) -> u32 {
    UsbTokenPacket {
        pid: 0xe1,
        addr7,
        endp4: 0,
    }
    .encode_word()
}

/// 48 MHz FS hub fixture. Configure address 2 and wait for a port-1 change.
pub async fn hub(bus: &mut Bus<impl Wire>) -> Result<(), Error> {
    let mut h = Host::start(bus, Engine::Direct).await?;
    let d = h.get(0, 128, 6, 256, 0, 8).await?;
    if d[..8] != [18, 1, 0, 2, 9, 0, 1, 64] {
        return Err(Error::Peer);
    }
    h.set(0, 0, 5, 2, 0).await?;
    delay(10).await;
    let more = h.get(2, 128, 6, 256, 0, 12).await?;
    if more[..8] != d[..8] || more[8..] != [0x24, 4, 0x14, 0x25] {
        return Err(Error::Peer);
    }
    h.set(2, 0, 9, 1, 0).await?;
    let change = h.input(2, 1, true, 0xc3, 2).await?;
    h.bus.halt_core().await?;
    if change[..2] != [2, 0] {
        return Err(Error::Peer);
    }
    Ok(())
}

async fn delay(_ms: u64) {
    #[cfg(target_os = "none")]
    embassy_time::Timer::after_millis(_ms).await;
}

fn led_report(mask: u8) -> [u32; 3] {
    let crc = UsbSetupPacket::crc16(&[mask]);
    [
        out(3),
        0x4b80 | ((mask as u32) << 16) | ((crc as u32) << 24),
        u32::from(crc >> 8),
    ]
}

/// Recorded GL850G / Holtek keyboard fixture on downstream port one.
/// The second image emits PRE before low-speed traffic through the hub.
pub async fn keyboard(bus: &mut Bus<impl Wire>) -> Result<(), Error> {
    let mut hub = Host::start(bus, Engine::Sof).await?;
    delay(20).await;
    let device = hub.get(0, 128, 6, 256, 0, 12).await?;
    if device != [18, 1, 0, 2, 9, 0, 0, 64, 0xe3, 5, 0x10, 6] {
        return Err(Error::Peer);
    }
    hub.set(0, 0, 5, 2, 0).await?;
    delay(10).await;
    hub.set(2, 0, 9, 1, 0).await?;
    let desc = hub.get(2, 0xa0, 6, 0x2900, 0, 8).await?;
    if desc[..3] != [9, 41, 4] {
        return Err(Error::Peer);
    }
    for port in 1..=4 {
        hub.set(2, 0x23, 3, 8, port).await?;
    }
    delay(150).await;
    if hub.get(2, 0xa3, 0, 0, 1, 4).await?[..2] != [1, 3] {
        return Err(Error::Device);
    }
    hub.set(2, 0x23, 3, 4, 1).await?;
    delay(80).await;
    if hub.get(2, 0xa3, 0, 0, 1, 4).await?[..2] != [3, 3] {
        return Err(Error::Device);
    }
    for feature in [20, 16] {
        hub.set(2, 0x23, 1, feature, 1).await?;
    }
    hub.bus.halt_core().await?;
    hub.bus.reset_core().await?;
    hub.bus.halt_core().await?;
    crate::probe(bus).await?;
    let mut k = Host::start(bus, Engine::Pre).await?;
    delay(30).await;
    let prefix = k.get(0, 128, 6, 256, 0, 8).await?;
    if prefix[..8] != [18, 1, 0, 2, 0, 0, 0, 8] {
        return Err(Error::Peer);
    }
    k.set(0, 0, 5, 3, 0).await?;
    delay(10).await;
    k.setup(3, 128, 6, 256, 0, 18).await?;
    let mut descriptor = [0; 18];
    for (i, chunk) in descriptor.chunks_mut(8).enumerate() {
        let buf = k
            .input(3, 0, false, if i == 1 { 0xc3 } else { 0x4b }, chunk.len())
            .await?;
        chunk.copy_from_slice(&buf[..chunk.len()]);
    }
    k.out_status(3).await?;
    if descriptor[..8] != prefix[..8] || descriptor[8..12] != [0xd9, 4, 6, 0] || descriptor[17] != 1
    {
        return Err(Error::Peer);
    }
    k.set(3, 0, 9, 1, 0).await?;
    for mask in [7, 0, 1, 2, 4, 2, 1, 7, 0] {
        k.setup(3, 0x21, 9, 0x200, 0, 1).await?;
        k.ack(0xa0, &led_report(mask)).await?;
        k.status(3).await?;
        delay(250).await;
    }
    k.bus.halt_core().await
}
