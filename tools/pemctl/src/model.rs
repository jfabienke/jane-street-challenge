use host_bus::csr::{CoreStatus, DmaStatus, IrqFlags};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

pub const SAMPLE: &str = include_str!("../examples/spi-flash-id.json");
pub const SAMPLE_WINBOND_W25Q32JV: &str =
    include_str!("../examples/spi-flash-id-winbond-w25q32jv.json");

pub fn identify_flash_part(jedec_id: Option<&str>) -> Option<&'static str> {
    match jedec_id {
        Some("85 60 17") => Some("Puya P25Q64H (RTL flash model)"),
        Some("EF 40 16") => Some("Winbond W25Q32JV (ProtoSeq Wing BOM)"),
        _ => None,
    }
}

#[derive(Debug)]
pub struct Error {
    pub code: &'static str,
    pub message: String,
}
impl Error {
    pub fn new(code: &'static str, message: impl ToString) -> Self {
        Self {
            code,
            message: message.to_string(),
        }
    }
    pub fn input(message: impl ToString) -> Self {
        Self::new("invalid_input", message)
    }
    pub fn io(message: impl ToString) -> Self {
        Self::new("io_error", message)
    }
}
pub type Result<T> = std::result::Result<T, Error>;

#[derive(Debug, Serialize, Deserialize)]
pub struct Status {
    pub board: String,
    pub firmware: Option<String>,
    pub image: Option<String>,
    pub image_sha256: Option<String>,
    pub clock_domain: String,
    pub clock_hz: u64,
    pub tick: u64,
    pub core_status: u8,
    pub dma_status: u8,
    pub irq_status: u8,
    pub dreq: bool,
    pub irq: bool,
    pub asic_timestamp: Option<u32>,
    pub dropped_records: u64,
}

impl Status {
    pub fn validate(&self) -> Result<()> {
        if self.clock_hz == 0 || self.board.is_empty() || self.clock_domain.is_empty() {
            return Err(Error::input("missing board or sample clock"));
        }
        if self.tx_words() > 4 || self.rx_words() > 4 {
            return Err(Error::input("FIFO occupancy exceeds the four-word depth"));
        }
        Ok(())
    }
    pub fn tx_words(&self) -> u8 {
        self.dma_status & DmaStatus::TX_OCC_MASK
    }
    pub fn rx_words(&self) -> u8 {
        (self.dma_status & DmaStatus::RX_OCC_MASK) >> 3
    }
    pub fn flags(&self) -> Vec<&'static str> {
        let mut flags = Vec::new();
        for (byte, mask, name) in [
            (self.core_status, CoreStatus::TRAPPED, "trapped"),
            (self.core_status, CoreStatus::ERROR, "core_error"),
            (
                self.core_status,
                CoreStatus::RX_FRAMING_ERR,
                "rx_framing_error",
            ),
            (self.dma_status, DmaStatus::RX_OVERRUN, "rx_overrun"),
            (self.dma_status, DmaStatus::TX_UNDERRUN, "tx_underrun"),
        ] {
            if byte & mask != 0 {
                flags.push(name);
            }
        }
        flags
    }
    pub fn interrupts(&self) -> Vec<&'static str> {
        [
            (IrqFlags::TX_EMPTY, "tx_empty"),
            (IrqFlags::RX_READY, "rx_ready"),
            (IrqFlags::FRAME_DONE, "frame_done"),
            (IrqFlags::TRAP_ACK, "error_trap"),
            (IrqFlags::UCODE_IRQ, "microcode"),
        ]
        .into_iter()
        .filter_map(|(mask, name)| (self.irq_status & mask != 0).then_some(name))
        .collect()
    }
    pub fn halted(&self) -> bool {
        self.core_status & CoreStatus::HALTED != 0
    }
    pub fn telemetry(&self) -> Value {
        json!({"snapshot":self, "halted":self.halted(), "tx_fifo_words":self.tx_words(),
            "rx_fifo_words":self.rx_words(), "faults":self.flags(), "latched_irqs":self.interrupts()})
    }
}

#[derive(Debug, Serialize, Deserialize)]
pub struct BusEvent {
    pub tick: u64,
    pub tx_words: u8,
    pub rx_words: u8,
    pub irq_flags: u8,
    pub irq: bool,
    pub dreq: bool,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Capture {
    pub format: String,
    pub origin: String,
    pub operation: String,
    pub status: Status,
    // Change records: [sample tick, CS# SCK MOSI MISO packed MSB first].
    pub edges: Vec<(u64, u8)>,
    pub bus_events: Vec<BusEvent>,
    pub rx_fifo: Vec<u8>,
}

#[derive(Debug, Serialize)]
pub struct Check {
    pub name: &'static str,
    pub passed: bool,
}

#[derive(Debug, Serialize)]
pub struct Verification {
    pub mosi: Vec<u8>,
    pub miso: Vec<u8>,
    pub jedec_id: Option<String>,
    pub flash_part: Option<&'static str>,
    pub rising_edges: usize,
    pub checks: Vec<Check>,
}
impl Verification {
    pub fn passed(&self) -> bool {
        self.checks.iter().all(|c| c.passed)
    }
}
pub fn hex(bytes: &[u8]) -> String {
    bytes
        .iter()
        .map(|x| format!("{x:02X}"))
        .collect::<Vec<_>>()
        .join(" ")
}
impl Capture {
    pub fn validate(&self) -> Result<()> {
        self.status.validate()?;
        if self.format != "pem.capture.v1"
            || self.operation != "spi-flash-id"
            || !matches!(self.origin.as_str(), "rtl" | "pico")
        {
            return Err(Error::input(
                "unsupported capture format, operation or origin",
            ));
        }
        if self.edges.iter().any(|(_, p)| *p > 15)
            || self.edges.windows(2).any(|pair| pair[0].0 >= pair[1].0)
        {
            return Err(Error::input(
                "pin samples require a four-bit value and strictly increasing ticks",
            ));
        }
        if self.bus_events.windows(2).any(|p| p[0].tick >= p[1].tick)
            || self.bus_events.iter().any(|e| {
                e.tick > self.status.tick || e.tx_words > 4 || e.rx_words > 4 || e.irq_flags > 31
            })
        {
            return Err(Error::input(
                "invalid timestamp, FIFO occupancy or IRQ flags in bus events",
            ));
        }
        Ok(())
    }
    pub fn verify(&self) -> Verification {
        let mut mosi = Vec::new();
        let mut miso = Vec::new();
        let (mut tx, mut rx) = (0u8, 0u8);
        let mut rises = 0;
        let mut selects = 0;
        let mut releases = 0;
        let mut clock_idle_at_select = true;
        for pair in self.edges.windows(2) {
            let (prev, pins) = (pair[0].1, pair[1].1);
            if (prev ^ pins) & 8 != 0 {
                if pins & 8 == 0 {
                    selects += 1;
                } else {
                    releases += 1;
                }
                clock_idle_at_select &= (prev | pins) & 4 == 0;
            }
            if (prev | pins) & 8 == 0 && prev & 4 == 0 && pins & 4 != 0 {
                tx = (tx << 1) | ((pins >> 1) & 1);
                rx = (rx << 1) | (pins & 1);
                rises += 1;
                if rises % 8 == 0 {
                    mosi.push(tx);
                    miso.push(rx);
                }
            }
        }
        let complete = self.edges.first().is_some_and(|e| e.1 & 8 != 0)
            && self.edges.last().is_some_and(|e| e.1 & 8 != 0);
        let id = miso.get(1..4).map(hex);
        let checks = [
            (
                "single_mode0_burst",
                complete && selects == 1 && releases == 1 && clock_idle_at_select,
            ),
            ("clock_edges_32", rises == 32),
            ("read_id_command", mosi == [0x9f, 0, 0, 0]),
            (
                "wire_matches_rx_fifo",
                miso.len() == 4 && miso == self.rx_fifo,
            ),
            (
                "flash_response",
                miso.get(1).is_some_and(|b| !matches!(b, 0 | 255)),
            ),
            ("telemetry_complete", self.status.dropped_records == 0),
            ("no_hardware_faults", self.status.flags().is_empty()),
        ]
        .into_iter()
        .map(|(name, passed)| Check { name, passed })
        .collect();
        let flash_part = identify_flash_part(id.as_deref());
        Verification {
            mosi,
            miso,
            jedec_id: id,
            flash_part,
            rising_edges: rises,
            checks,
        }
    }
}
