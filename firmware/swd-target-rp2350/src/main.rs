//! Designated RP2350 SWD verification target for live Arm ADIv6 MEM-AP
//! write, readback, and restoration testing.
//!
//! Reserves a dedicated 32-bit SRAM scratch word (`SWD_SCRATCH`, initialized to
//! `0xCAFE_BABE`) alongside a constant sentinel (`SWD_SCRATCH_MAGIC = 0x5357_4431`).
//! The host queries the target independently over USB CDC-ACM (`READ\n`) and
//! receives the exact SRAM address and live volatile value seen by Core 0.

#![no_std]
#![no_main]

use core::fmt::Write as _;
use core::sync::atomic::{AtomicU32, Ordering};

use embassy_executor::Spawner;
use embassy_rp::bind_interrupts;
use embassy_rp::peripherals::USB;
use embassy_rp::usb::{Driver, InterruptHandler};
use embassy_usb::class::cdc_acm::{CdcAcmClass, State};
use embassy_usb::driver::EndpointError;
use embassy_usb::UsbDevice;
use panic_halt as _;
use static_cell::StaticCell;

/// Constant sentinel ("SWD1") so the host can verify address alignment over SWD.
#[unsafe(no_mangle)]
pub static SWD_SCRATCH_MAGIC: AtomicU32 = AtomicU32::new(0x5357_4431);

/// Dedicated 32-bit SRAM scratch word mutated and restored over live SWD MEM-AP.
#[unsafe(no_mangle)]
pub static SWD_SCRATCH: AtomicU32 = AtomicU32::new(0xCAFE_BABE);

bind_interrupts!(struct Irqs {
    USBCTRL_IRQ => InterruptHandler<USB>;
});

struct LineBuf {
    buf: [u8; 128],
    len: usize,
}

impl LineBuf {
    const fn new() -> Self {
        Self {
            buf: [0; 128],
            len: 0,
        }
    }

    fn as_bytes(&self) -> &[u8] {
        &self.buf[..self.len]
    }
}

impl core::fmt::Write for LineBuf {
    fn write_str(&mut self, s: &str) -> core::fmt::Result {
        let bytes = s.as_bytes();
        let avail = self.buf.len().saturating_sub(self.len);
        let n = bytes.len().min(avail);
        self.buf[self.len..self.len + n].copy_from_slice(&bytes[..n]);
        self.len += n;
        Ok(())
    }
}

#[embassy_executor::main]
async fn main(spawner: Spawner) {
    let p = embassy_rp::init(Default::default());
    let driver = Driver::new(p.USB, Irqs);

    let mut config = embassy_usb::Config::new(0x2E8A, 0x000A);
    config.manufacturer = Some("ProtoEmu");
    config.product = Some("SWD Scratch Target RP2350");
    config.serial_number = Some("protoemu-swd-target");
    config.max_power = 100;
    config.max_packet_size_0 = 64;

    static CONFIG_DESCRIPTOR: StaticCell<[u8; 256]> = StaticCell::new();
    static BOS_DESCRIPTOR: StaticCell<[u8; 256]> = StaticCell::new();
    static CONTROL_BUF: StaticCell<[u8; 64]> = StaticCell::new();

    let mut builder = embassy_usb::Builder::new(
        driver,
        config,
        CONFIG_DESCRIPTOR.init([0; 256]),
        BOS_DESCRIPTOR.init([0; 256]),
        &mut [],
        CONTROL_BUF.init([0; 64]),
    );

    static STATE: StaticCell<State> = StaticCell::new();
    let mut class = CdcAcmClass::new(&mut builder, STATE.init(State::new()), 64);

    let usb = builder.build();
    spawner.spawn(usb_task(usb).unwrap());

    loop {
        class.wait_connection().await;
        let _ = serve_cdc(&mut class).await;
    }
}

#[embassy_executor::task]
async fn usb_task(mut usb: UsbDevice<'static, Driver<'static, USB>>) -> ! {
    usb.run().await
}

async fn write_all<'d>(
    class: &mut CdcAcmClass<'d, Driver<'d, USB>>,
    data: &[u8],
) -> Result<(), EndpointError> {
    for chunk in data.chunks(64) {
        class.write_packet(chunk).await?;
    }
    Ok(())
}

async fn serve_cdc<'d>(
    class: &mut CdcAcmClass<'d, Driver<'d, USB>>,
) -> Result<(), EndpointError> {
    let mut rx_pkt = [0u8; 64];
    let mut cmd_buf = [0u8; 64];
    let mut cmd_len = 0usize;

    loop {
        let n = class.read_packet(&mut rx_pkt).await?;
        for &b in &rx_pkt[..n] {
            if b == b'\r' || b == b'\n' {
                let cmd = &cmd_buf[..cmd_len];
                if cmd == b"BOOTSEL" {
                    let _ = write_all(class, b"OK BOOTSEL\r\n").await;
                    embassy_time::Timer::after_millis(50).await;
                    embassy_rp::rom_data::reboot(0x0002, 50, 0, 0);
                } else if cmd_len > 0 || b == b'\n' {
                    // Always read live SRAM with SeqCst + compiler fence so external
                    // SWD AHB5 MEM-AP writes are observed immediately by Core 0.
                    let addr = (&raw const SWD_SCRATCH) as u32;
                    let magic_addr = (&raw const SWD_SCRATCH_MAGIC) as u32;
                    let val = SWD_SCRATCH.load(Ordering::SeqCst);
                    let magic = SWD_SCRATCH_MAGIC.load(Ordering::SeqCst);
                    let mut line = LineBuf::new();
                    let _ = write!(
                        line,
                        "SWD_TARGET addr=0x{:08X} val=0x{:08X} magic_addr=0x{:08X} magic=0x{:08X}\r\n",
                        addr, val, magic_addr, magic
                    );
                    write_all(class, line.as_bytes()).await?;
                }
                cmd_len = 0;
            } else if cmd_len < cmd_buf.len() {
                cmd_buf[cmd_len] = b;
                cmd_len += 1;
            }
        }
    }
}
