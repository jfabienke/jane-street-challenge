//! Fixed, verified RP2040 / RP2350 PIO transport program (`ParallelHostBus`).
//!
//! Defined in `docs/plans/FOUNDATIONS.md` (Step F4(d)), `docs/architecture/SBB-07.md` (§7.2, §7.3, §8),
//! and `docs/plans/OCAML-DSL.md` (§7.2, §7.3).
//!
//! Pin Mapping on RP2040 / Pico (SBB-07 §7.3):
//! - GPIO 2:      `HOST_STROBE`       (1-bit mandatory side-set pin)
//! - GPIO 3:      `HOST_CMD_DATA_N`   (OUT pin 0: 1=Cmd/Addr, 0=Data)
//! - GPIO 4..7:   `HOST_PAYLOAD[3:0]` (OUT pins 1..4: data/addr nibble)
//! - GPIO 8..9:   `HOST_TAG[1:0]`     (OUT pins 5..6: nibble index tags)
//! - GPIO 10..13: `ASIC_DATA[3:0]`    (IN pins 0..3: read nibble data)
//! - GPIO 14..15: `ASIC_TAG[1:0]`     (IN pins 4..5: read tags; bit 15 = `is_status`)
//! - GPIO 16:     `HOST_DREQ`         (WAIT / flow control pin)
//! - GPIO 17:     `IRQ_LINE`          (Edge interrupt pin)
//!
//! Hand-written, fixed PIO programs:
//! - `parallel_tx`: Streams 32-bit words paced by `HOST_DREQ`.
//! - `parallel_rx`: Streams 32-bit words paced by `HOST_DREQ`, inspecting GPIO 15
//!                  (`is_status`) to demarcate frame boundaries.
//! - `parallel_beat`: Flexible single-beat executor for command headers and CSRs.
//!
//! Timing Contract & F2 Check:
//! - $T_{high} \ge 3$, $T_{low} \ge 3$ (minimum legal beat = 6 cycles).
//! - $T_{high} + T_{low} \ge 7 + D$ (where $D$ is the host DREQ latency).
//! - Default: 8-cycle beat (4 cycles high, 4 cycles low = 6.25 MHz @ 50 MHz core).

use crate::{HostBus, HostStatus, TaggedWord};

/// Timing configuration for the RP2040 PIO state machine.
///
/// Validates the F2 check ($T_{high} + T_{low} \ge 7 + D$) and beat length limits.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub struct PioTimingConfig {
    /// Number of PIO clock cycles `HOST_STROBE` remains high (1..16).
    pub t_high: u8,
    /// Number of PIO clock cycles `HOST_STROBE` remains low (1..16).
    pub t_low: u8,
    /// 16-bit integer clock divider for the PIO state machine (1..65535).
    pub clk_div_int: u16,
    /// 8-bit fractional clock divider for the PIO state machine (0..255).
    pub clk_div_frac: u8,
    /// Host DREQ synchronizer latency in core clock cycles ($D$, typically 1 for direct / registered).
    pub dreq_latency_d: u8,
}

impl Default for PioTimingConfig {
    /// Default recommended configuration (SBB-07 §2.3, §7.2):
    /// 8-cycle beat (4 cycles high, 4 cycles low), integer divider 1, $D = 1$.
    /// At 50 MHz core, yields 6.25 MHz bus clock, 1.28 µs per 32-bit word transfer.
    fn default() -> Self {
        Self {
            t_high: 4,
            t_low: 4,
            clk_div_int: 1,
            clk_div_frac: 0,
            dreq_latency_d: 1,
        }
    }
}

/// Timing validation error returned when a configuration violates SBB-07 contracts.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TimingError {
    /// High phase is shorter than the minimum permissible 3 cycles ($T_{high} < 3$).
    HighPhaseTooShort,
    /// Low phase is shorter than the minimum permissible 3 cycles ($T_{low} < 3$).
    LowPhaseTooShort,
    /// Phase exceeds maximum instruction delay capacity of 16 cycles ($T > 16$).
    PhaseExceedsLimit,
    /// Violates the TLA+ F2 check: $T_{high} + T_{low} < 7 + D$.
    F2CheckViolation { total: u8, required: u8 },
    /// Invalid clock divider (must be $\ge 1$).
    InvalidClockDivider,
}

impl core::fmt::Display for TimingError {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::HighPhaseTooShort => write!(f, "T_high < 3 violates SBB-07 minimum setup margin"),
            Self::LowPhaseTooShort => write!(f, "T_low < 3 violates SBB-07 minimum hold margin"),
            Self::PhaseExceedsLimit => write!(f, "Beat phase exceeds 16 PIO cycles limit"),
            Self::F2CheckViolation { total, required } => {
                write!(
                    f,
                    "F2 check failed: Th + Tl = {} < 7 + D (required >= {})",
                    total, required
                )
            }
            Self::InvalidClockDivider => write!(f, "Clock divider integer part must be >= 1"),
        }
    }
}

impl PioTimingConfig {
    /// Create and validate a new timing configuration.
    pub const fn new(
        t_high: u8,
        t_low: u8,
        clk_div_int: u16,
        clk_div_frac: u8,
        dreq_latency_d: u8,
    ) -> Result<Self, TimingError> {
        if t_high < 3 {
            return Err(TimingError::HighPhaseTooShort);
        }
        if t_low < 3 {
            return Err(TimingError::LowPhaseTooShort);
        }
        if t_high > 16 || t_low > 16 {
            return Err(TimingError::PhaseExceedsLimit);
        }
        let total = t_high + t_low;
        let required = 7 + dreq_latency_d;
        if total < required {
            return Err(TimingError::F2CheckViolation { total, required });
        }
        if clk_div_int == 0 {
            return Err(TimingError::InvalidClockDivider);
        }
        Ok(Self {
            t_high,
            t_low,
            clk_div_int,
            clk_div_frac,
            dreq_latency_d,
        })
    }

    /// Total PIO clock cycles per beat ($T_{high} + T_{low}$).
    #[inline]
    pub const fn cycles_per_beat(&self) -> u32 {
        (self.t_high as u32) + (self.t_low as u32)
    }

    /// Total PIO clock cycles for a 32-bit word transfer (8 beats).
    #[inline]
    pub const fn cycles_per_word(&self) -> u32 {
        self.cycles_per_beat() * 8
    }

    /// Setup margin in core clock cycles relative to ASIC output update:
    /// $\approx T_{beat} - 4$ core cycles.
    #[inline]
    pub const fn setup_margin_cycles(&self) -> i32 {
        (self.cycles_per_beat() as i32) - 4
    }

    /// Hold margin in core clock cycles: $\approx 4$ core cycles.
    #[inline]
    pub const fn hold_margin_cycles(&self) -> i32 {
        4
    }

    /// Recommended timing configuration for an Adafruit Metro RP2350 (`150.000 MHz` `sys_clk`)
    /// driving the `50.143 MHz` Tang Nano 20K (`rPLL`) or `50.000 MHz` ASIC core:
    /// 8-cycle beat ($T_{high} = 4$, $T_{low} = 4$), `16.8` fractional divider `2 + 254/256`
    /// (`766/256 = 2.9921875` $\to$ `50.1305 MHz` PIO tick, `1.277 µs` per 32-bit word).
    #[inline]
    pub const fn rp2350_metro_150mhz() -> Self {
        Self {
            t_high: 4,
            t_low: 4,
            clk_div_int: 2,
            clk_div_frac: 254,
            dreq_latency_d: 1,
        }
    }
}

// ============================================================================
// RP2040 PIO Instruction Encodings (1-bit side-set mandatory on bit 12)
// ============================================================================

/// Assembled RP2040 PIO program for streaming TX words (`parallel_tx`).
///
/// Assembly:
/// ```text
/// .wrap_target
///     wait 1 gpio 16          side 0       ; [0] 0x2090
///     set x, 7                side 0       ; [1] 0xE027
/// tx_loop:
///     pull ifempty block      side 0       ; [2] 0x80E0
///     out pins, 7             side 1 [d_hi]; [3] 0x7007 | (d_hi << 8)
///     out null, 1             side 0 [d_lo]; [4] 0x6061 | (d_lo << 8)
///     jmp x-- tx_loop         side 0       ; [5] 0x0042
/// .wrap
/// ```
pub const PARALLEL_TX_PROG_DEFAULT: [u16; 6] = [
    0x2090, // wait 1 gpio 16 side 0
    0xE027, // set x, 7 side 0
    0x80E0, // pull ifempty block side 0
    0x7307, // out pins, 7 side 1 [3] (4 cycles high)
    0x6261, // out null, 1 side 0 [2] (3 cycles low)
    0x0042, // jmp x-- 2 side 0       (4th cycle low)
];

/// Dynamically assemble `parallel_tx` for arbitrary $(T_{high}, T_{low})$.
pub const fn assemble_tx_program(cfg: &PioTimingConfig) -> [u16; 6] {
    let d_hi = ((cfg.t_high - 1) as u16) & 0x0F;
    let d_lo = ((cfg.t_low - 2) as u16) & 0x0F;
    [
        0x2090,
        0xE027,
        0x80E0,
        0x7007 | (d_hi << 8),
        0x6061 | (d_lo << 8),
        0x0042,
    ]
}

/// Encodes a 32-bit data word into two 32-bit words formatted for PIO DMA transmission via `parallel_tx`.
///
/// Each 32-bit word consists of 8 tagged nibble beats. Each beat is packed into 1 byte:
/// - bit 0: `HOST_CMD_DATA_N` (0 for data)
/// - bits [4:1]: `HOST_PAYLOAD[3:0]` (nibble)
/// - bits [6:5]: `HOST_TAG[1:0]` (alternating phase tag: 0 or 1)
/// - bit 7: padding (0, discarded by `out null, 1`)
pub const fn encode_tx_word_dma(word: u32) -> [u32; 2] {
    let mut w0 = 0u32;
    let mut w1 = 0u32;
    let mut b = 0;
    while b < 4 {
        let tag = (b & 1) as u32;
        let nib = (word >> (b * 4)) & 0x0F;
        let beat_byte = (tag << 5) | (nib << 1);
        w0 |= beat_byte << (b * 8);
        b += 1;
    }
    while b < 8 {
        let tag = (b & 1) as u32;
        let nib = (word >> (b * 4)) & 0x0F;
        let beat_byte = (tag << 5) | (nib << 1);
        w1 |= beat_byte << ((b - 4) * 8);
        b += 1;
    }
    [w0, w1]
}

/// Assembled RP2040 PIO program for streaming RX words (`parallel_rx`).
///
/// Assembly:
/// ```text
/// .wrap_target
///     wait 1 gpio 16          side 0       ; [0] 0x2090
///     jmp pin frame_status    side 0       ; [1] 0x00C7
///     set x, 7                side 0       ; [2] 0xE027
/// rx_data_loop:
///     nop                     side 1 [d_hi]; [3] 0xB042 | (d_hi << 8)
///     in pins, 4              side 1 [0]   ; [4] 0x5004 (sample before deassert)
///     nop                     side 0 [d_lo]; [5] 0xA042 | (d_lo << 8)
///     jmp x-- rx_data_loop    side 0       ; [6] 0x0043
///     push block              side 0       ; [7] 0x8020
///     jmp 0                   side 0       ; [8] 0x0000 (jump to .wrap_target)
/// frame_status:
///     irq set 0               side 0       ; [9] 0xC000
///     set x, 7                side 0       ; [10] 0xE027
/// rx_status_loop:
///     nop                     side 1 [d_hi]; [11] 0xB042 | (d_hi << 8)
///     in pins, 4              side 1 [0]   ; [12] 0x5004
///     nop                     side 0 [d_lo]; [13] 0xA042 | (d_lo << 8)
///     jmp x-- rx_status_loop  side 0       ; [14] 0x004B
///     push block              side 0       ; [15] 0x8020
/// end_word:
/// .wrap
/// ```
pub const PARALLEL_RX_PROG_DEFAULT: [u16; 16] = [
    0x2090, // wait 1 gpio 16 side 0
    0x00C9, // jmp pin 9 (frame_status) side 0
    0xE027, // set x, 7 side 0
    0xB242, // nop side 1 [2] (cycles 1..3 high)
    0x5004, // in pins, 4 side 1 [0] (cycle 4 high, sample before fall)
    0xA242, // nop side 0 [2] (cycles 1..3 low)
    0x0043, // jmp x-- 3 side 0 (cycle 4 low)
    0x8020, // push block side 0
    0x0000, // jmp 0 side 0 (wrap to start of next word)
    0xC000, // irq set 0 side 0
    0xE027, // set x, 7 side 0
    0xB242, // nop side 1 [2]
    0x5004, // in pins, 4 side 1 [0]
    0xA242, // nop side 0 [2]
    0x004B, // jmp x-- 11 side 0
    0x8020, // push block side 0
];

/// Dynamically assemble `parallel_rx` for arbitrary $(T_{high}, T_{low})$.
pub const fn assemble_rx_program(cfg: &PioTimingConfig) -> [u16; 16] {
    let d_hi = ((cfg.t_high - 2) as u16) & 0x0F;
    let d_lo = ((cfg.t_low - 2) as u16) & 0x0F;
    [
        0x2090,
        0x00C9,
        0xE027,
        0xB042 | (d_hi << 8),
        0x5004,
        0xA042 | (d_lo << 8),
        0x0043,
        0x8020,
        0x0000,
        0xC000,
        0xE027,
        0xB042 | (d_hi << 8),
        0x5004,
        0xA042 | (d_lo << 8),
        0x004B,
        0x8020,
    ]
}

/// Assembled RP2040 PIO program for flexible single-beat transfers (`parallel_beat`).
///
/// Assembly:
/// ```text
/// .wrap_target
///     pull block              side 0       ; [0] 0x80A0
///     out pins, 7             side 1 [d_hi]; [1] 0x7007 | (d_hi << 8)
///     in pins, 6              side 1 [0]   ; [2] 0x5006
///     nop                     side 0 [d_lo]; [3] 0xA042 | (d_lo << 8)
///     push block              side 0       ; [4] 0x8020
/// .wrap
/// ```
pub const PARALLEL_BEAT_PROG_DEFAULT: [u16; 5] = [
    0x80A0, // pull block side 0
    0x7207, // out pins, 7 side 1 [2] (cycles 1..3 high)
    0x5006, // in pins, 6 side 1 [0]  (cycle 4 high, sample before fall)
    0xA342, // nop side 0 [3]         (4 cycles low)
    0x8020, // push block side 0
];

/// Dynamically assemble `parallel_beat` for arbitrary $(T_{high}, T_{low})$.
pub const fn assemble_beat_program(cfg: &PioTimingConfig) -> [u16; 5] {
    let d_hi = ((cfg.t_high - 2) as u16) & 0x0F;
    let d_lo = ((cfg.t_low - 1) as u16) & 0x0F;
    [
        0x80A0,
        0x7007 | (d_hi << 8),
        0x5006,
        0xA042 | (d_lo << 8),
        0x8020,
    ]
}

// ============================================================================
// Parallel Transport Trait & ParallelHostBus Driver
// ============================================================================

/// Trait abstracting the physical or simulated RP2040 PIO parallel interface.
pub trait ParallelTransport {
    type Error: core::fmt::Debug;

    /// Execute a single host bus beat.
    /// Drives `cmd_data_n` and `payload` onto `ui_in[6:0]` while pulsing `HOST_STROBE` (`ui_in[7]`).
    /// Returns the 6-bit sampled egress value from `uo_out[5:0]` (`{tag[1:0], data[3:0]}`).
    fn beat(
        &mut self,
        cmd_data_n: bool,
        payload: u8,
    ) -> impl core::future::Future<Output = Result<u8, Self::Error>>;

    /// Query registered flow control lines (`HOST_DREQ` and `IRQ_LINE`).
    fn query_pins(&mut self)
    -> impl core::future::Future<Output = Result<HostStatus, Self::Error>>;

    /// Stream a 32-bit word to TX FIFO (8 beats), paced on `HOST_DREQ`.
    fn write_tx_word(
        &mut self,
        word: u32,
    ) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            // Header: RNW=0, TYPE=00010 (CMD_TX_FIFO)
            self.beat(true, 0x02).await?;
            for b in 0..8 {
                let tag = (b & 1) as u8;
                let nib = ((word >> (b * 4)) & 0x0F) as u8;
                self.beat(false, (tag << 4) | nib).await?;
            }
            Ok(())
        }
    }

    /// Stream a 32-bit word from RX FIFO (8 beats), paced on `HOST_DREQ`.
    fn read_rx_word(
        &mut self,
    ) -> impl core::future::Future<Output = Result<TaggedWord, Self::Error>> {
        async move {
            // Header: RNW=1, TYPE=00011 (CMD_RX_FIFO)
            self.beat(true, 0x23).await?;
            let mut word = 0u32;
            let mut is_status = false;
            for b in 0..8 {
                let s = self.beat(false, 0x00).await?;
                let tag = (s >> 4) & 0x03;
                let nib = s & 0x0F;
                if b == 0 {
                    is_status = (tag & 0x02) != 0;
                }
                let expected_phase = (b & 1) as u8;
                let actual_phase = tag & 0x01;
                let actual_status = (tag & 0x02) != 0;
                if actual_phase != expected_phase || actual_status != is_status {
                    // Tag mismatch detected
                }
                word |= (nib as u32) << (b * 4);
            }
            Ok(TaggedWord {
                data: word,
                is_status,
            })
        }
    }
}

/// HostBus driver communicating over the 16-wire RP2040 parallel PIO interface.
pub struct ParallelHostBus<T: ParallelTransport> {
    transport: T,
    timing: PioTimingConfig,
}

impl<T: ParallelTransport> ParallelHostBus<T> {
    /// Create a new `ParallelHostBus` driver with default 8-cycle timing.
    pub fn new(transport: T) -> Self {
        Self {
            transport,
            timing: PioTimingConfig::default(),
        }
    }

    /// Create with explicit timing configuration.
    pub fn with_timing(transport: T, timing: PioTimingConfig) -> Self {
        Self { transport, timing }
    }

    /// Access the underlying transport.
    pub fn transport(&self) -> &T {
        &self.transport
    }

    /// Access the underlying transport mutably.
    pub fn transport_mut(&mut self) -> &mut T {
        &mut self.transport
    }

    /// Current timing configuration.
    pub fn timing(&self) -> &PioTimingConfig {
        &self.timing
    }
}

impl<T: ParallelTransport> HostBus for ParallelHostBus<T> {
    type Error = T::Error;

    fn read_csr(
        &mut self,
        addr: u8,
    ) -> impl core::future::Future<Output = Result<u8, Self::Error>> {
        async move {
            // Beat 1: Command Header (RNW=1, TYPE=CMD_CSR)
            self.transport.beat(true, 0x20).await?;
            // Beat 2: Addr Low (tag 00)
            self.transport.beat(true, addr & 0x0F).await?;
            // Beat 3: Addr High (tag 01)
            self.transport
                .beat(true, 0x10 | ((addr >> 4) & 0x07))
                .await?;
            // Beat 4: Read Low Nibble
            let s0 = self.transport.beat(false, 0x00).await?;
            // Beat 5: Read High Nibble
            let s1 = self.transport.beat(false, 0x00).await?;
            Ok(((s1 & 0x0F) << 4) | (s0 & 0x0F))
        }
    }

    fn write_csr(
        &mut self,
        addr: u8,
        val: u8,
    ) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            // Beat 1: Command Header (RNW=0, TYPE=CMD_CSR)
            self.transport.beat(true, 0x00).await?;
            // Beat 2: Addr Low (tag 00)
            self.transport.beat(true, addr & 0x0F).await?;
            // Beat 3: Addr High (tag 01)
            self.transport
                .beat(true, 0x10 | ((addr >> 4) & 0x07))
                .await?;
            // Beat 4: Data Low (tag 00)
            self.transport.beat(false, val & 0x0F).await?;
            // Beat 5: Data High (tag 01)
            self.transport
                .beat(false, 0x10 | ((val >> 4) & 0x0F))
                .await?;
            Ok(())
        }
    }

    fn query_status(
        &mut self,
    ) -> impl core::future::Future<Output = Result<HostStatus, Self::Error>> {
        self.transport.query_pins()
    }

    fn write_microcode_word(
        &mut self,
        pc: u8,
        word: u64,
    ) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move {
            // Beat 1: Command Header (RNW=0, TYPE=CMD_SRAM)
            self.transport.beat(true, 0x01).await?;
            // Beat 2: Target PC Low (tag 00)
            self.transport.beat(true, pc & 0x0F).await?;
            // Beat 3: Target PC High (tag 01)
            self.transport.beat(true, 0x10 | ((pc >> 4) & 0x0F)).await?;
            // Beats 4..19: 16 nibbles of 64-bit microcode word
            for b in 0..16 {
                let tag = (b & 1) as u8;
                let nib = ((word >> (b * 4)) & 0x0F) as u8;
                self.transport.beat(false, (tag << 4) | nib).await?;
            }
            Ok(())
        }
    }

    fn write_tx_fifo(
        &mut self,
        word: u32,
    ) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        self.transport.write_tx_word(word)
    }

    fn read_rx_fifo(&mut self) -> impl core::future::Future<Output = Result<u32, Self::Error>> {
        async move {
            let tagged = self.transport.read_rx_word().await?;
            Ok(tagged.data)
        }
    }

    fn read_rx_tagged(
        &mut self,
    ) -> impl core::future::Future<Output = Result<TaggedWord, Self::Error>> {
        self.transport.read_rx_word()
    }
}

impl PioTimingConfig {
    /// Test whether this configuration satisfies the TLA+ F2 check for a specific DREQ latency:
    /// Th + Tl >= 7 + d.
    pub const fn check_f2_contract(&self, d: u8) -> Result<(), TimingError> {
        let total = self.t_high + self.t_low;
        let required = 7 + d;
        if total < required {
            Err(TimingError::F2CheckViolation { total, required })
        } else {
            Ok(())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use futures_lite::future::block_on;

    #[test]
    fn test_timing_config_validation() {
        // Default 4+4 beat with D=1
        let def = PioTimingConfig::default();
        assert_eq!(def.cycles_per_beat(), 8);
        assert_eq!(def.cycles_per_word(), 64);
        assert_eq!(def.setup_margin_cycles(), 4);
        assert_eq!(def.hold_margin_cycles(), 4);
        assert!(def.check_f2_contract(1).is_ok());
        assert!(def.check_f2_contract(0).is_ok());

        // D=2 with 4+4 fails F2 check (8 < 9)
        assert_eq!(
            def.check_f2_contract(2),
            Err(TimingError::F2CheckViolation {
                total: 8,
                required: 9
            })
        );

        // 5+5 beat satisfies D=2 (10 >= 9)
        let ten = PioTimingConfig::new(5, 5, 1, 0, 2).unwrap();
        assert_eq!(ten.cycles_per_beat(), 10);
        assert!(ten.check_f2_contract(2).is_ok());

        // High phase < 3 rejected
        assert_eq!(
            PioTimingConfig::new(2, 4, 1, 0, 0),
            Err(TimingError::HighPhaseTooShort)
        );
        // Low phase < 3 rejected
        assert_eq!(
            PioTimingConfig::new(4, 2, 1, 0, 0),
            Err(TimingError::LowPhaseTooShort)
        );
        // Phase > 16 rejected
        assert_eq!(
            PioTimingConfig::new(17, 4, 1, 0, 0),
            Err(TimingError::PhaseExceedsLimit)
        );
        // Divider 0 rejected
        assert_eq!(
            PioTimingConfig::new(4, 4, 0, 0, 0),
            Err(TimingError::InvalidClockDivider)
        );
    }

    #[test]
    fn test_assembled_bytecode_encodings() {
        let def = PioTimingConfig::default();
        let tx = assemble_tx_program(&def);
        assert_eq!(tx, PARALLEL_TX_PROG_DEFAULT);

        let rx = assemble_rx_program(&def);
        assert_eq!(rx, PARALLEL_RX_PROG_DEFAULT);

        let beat = assemble_beat_program(&def);
        assert_eq!(beat, PARALLEL_BEAT_PROG_DEFAULT);

        // Verify side-set STROBE bit (bit 12) is 1 for high instructions and 0 for low
        // tx[3] is out pins side 1: (tx[3] & 0x1000) != 0
        assert_ne!(tx[3] & 0x1000, 0);
        // tx[4] is out null side 0: (tx[4] & 0x1000) == 0
        assert_eq!(tx[4] & 0x1000, 0);
    }

    #[test]
    fn test_encode_tx_word_dma() {
        let word = 0xDEADBEEFu32;
        let [w0, w1] = encode_tx_word_dma(word);

        // Verify beat by beat
        let words = [w0, w1];
        for b in 0..8 {
            let w = words[b / 4];
            let byte = ((w >> ((b % 4) * 8)) & 0xFF) as u8;
            let cmd_data_n = byte & 0x01;
            let nib = (byte >> 1) & 0x0F;
            let tag = (byte >> 5) & 0x03;
            let pad = (byte >> 7) & 0x01;

            assert_eq!(cmd_data_n, 0, "beat {} cmd_data_n must be 0", b);
            assert_eq!(pad, 0, "beat {} pad must be 0", b);
            assert_eq!(
                nib,
                ((word >> (b * 4)) & 0x0F) as u8,
                "beat {} nibble mismatch",
                b
            );
            assert_eq!(tag, (b & 1) as u8, "beat {} tag mismatch", b);
        }
    }

    /// Emulated SBB-07 framer for bus transport tests
    struct MockParallelDevice {
        csrs: [u8; 128],
        sram: [u64; 256],
        tx_fifo: [u32; 4],
        tx_count: usize,
        rx_fifo: [TaggedWord; 4],
        rx_count: usize,
        status: HostStatus,

        // SBB-07 Framer State Machine
        state: u8,
        cmd_rnw: bool,
        cmd_type: u8,
        addr: u8,
        beat_cnt: u8,
        csr_wbuf: u8,
        sram_wbuf: u64,
        tx_wbuf: u32,
        csr_rd_snapshot: u8,
    }

    impl MockParallelDevice {
        fn new() -> Self {
            Self {
                csrs: [0; 128],
                sram: [0; 256],
                tx_fifo: [0; 4],
                tx_count: 0,
                rx_fifo: [TaggedWord::default(); 4],
                rx_count: 0,
                status: HostStatus::default(),
                state: 0, // ST_IDLE
                cmd_rnw: false,
                cmd_type: 0,
                addr: 0,
                beat_cnt: 0,
                csr_wbuf: 0,
                sram_wbuf: 0,
                tx_wbuf: 0,
                csr_rd_snapshot: 0,
            }
        }

        fn handle_cmd_header(&mut self, payload: u8) {
            const CMD_TX_FIFO: u8 = 2;
            const CMD_RX_FIFO: u8 = 3;
            const ST_ADDR_WAIT: u8 = 1;
            const ST_DATA_WRITE: u8 = 3;
            const ST_DATA_READ: u8 = 4;

            self.cmd_rnw = (payload & 0x20) != 0;
            self.cmd_type = payload & 0x1F;
            self.beat_cnt = 0;
            if self.cmd_type == CMD_TX_FIFO {
                self.state = ST_DATA_WRITE;
            } else if self.cmd_type == CMD_RX_FIFO {
                self.state = ST_DATA_READ;
            } else {
                self.state = ST_ADDR_WAIT;
            }
        }

        fn step_beat(&mut self, cmd_data_n: bool, payload: u8) -> Result<u8, &'static str> {
            const ST_IDLE: u8 = 0;
            const ST_ADDR_WAIT: u8 = 1;
            const ST_ADDR_HI: u8 = 2;
            const ST_DATA_WRITE: u8 = 3;
            const ST_DATA_READ: u8 = 4;

            const CMD_CSR: u8 = 0;
            const CMD_SRAM: u8 = 1;
            const CMD_TX_FIFO: u8 = 2;
            const CMD_RX_FIFO: u8 = 3;

            let tag = (payload >> 4) & 0x03;
            let nib = payload & 0x0F;
            let mut egress = 0u8;

            match self.state {
                ST_IDLE => {
                    if cmd_data_n && (payload & 0x1F) <= CMD_RX_FIFO {
                        self.handle_cmd_header(payload);
                    }
                }
                ST_ADDR_WAIT => {
                    if cmd_data_n {
                        if tag == 0b00 {
                            self.addr = nib;
                            self.state = ST_ADDR_HI;
                        } else if (payload & 0x1F) <= CMD_RX_FIFO {
                            self.handle_cmd_header(payload);
                        } else {
                            self.state = ST_IDLE;
                            return Err("Tag mismatch on low address nibble");
                        }
                    } else {
                        self.state = ST_IDLE;
                    }
                }
                ST_ADDR_HI => {
                    if cmd_data_n {
                        if tag == 0b01 {
                            self.addr |= nib << 4;
                            self.beat_cnt = 0;
                            if self.cmd_rnw {
                                self.state = ST_DATA_READ;
                                self.csr_rd_snapshot = self.csrs[(self.addr & 0x7F) as usize];
                            } else {
                                self.state = ST_DATA_WRITE;
                            }
                        } else if (payload & 0x1F) <= CMD_RX_FIFO {
                            self.handle_cmd_header(payload);
                        } else {
                            self.state = ST_IDLE;
                            return Err("Tag mismatch on high address nibble");
                        }
                    } else {
                        self.state = ST_IDLE;
                    }
                }
                ST_DATA_WRITE => {
                    if cmd_data_n {
                        if (payload & 0x1F) <= CMD_RX_FIFO {
                            self.handle_cmd_header(payload);
                        } else {
                            self.state = ST_IDLE;
                        }
                    } else {
                        let expected_tag = (self.beat_cnt & 1) as u8;
                        if tag != expected_tag {
                            self.state = ST_IDLE;
                            return Err("Tag mismatch in data write");
                        }
                        match self.cmd_type {
                            CMD_CSR => {
                                if self.beat_cnt == 0 {
                                    self.csr_wbuf = nib;
                                    self.beat_cnt = 1;
                                } else {
                                    let val = (nib << 4) | self.csr_wbuf;
                                    self.csrs[(self.addr & 0x7F) as usize] = val;
                                    self.addr = self.addr.wrapping_add(1);
                                    self.beat_cnt = 0;
                                }
                            }
                            CMD_SRAM => {
                                self.sram_wbuf |= (nib as u64) << (self.beat_cnt * 4);
                                if self.beat_cnt == 15 {
                                    self.sram[self.addr as usize] = self.sram_wbuf;
                                    self.sram_wbuf = 0;
                                    self.addr = self.addr.wrapping_add(1);
                                    self.beat_cnt = 0;
                                } else {
                                    self.beat_cnt += 1;
                                }
                            }
                            CMD_TX_FIFO => {
                                self.tx_wbuf |= (nib as u32) << (self.beat_cnt * 4);
                                if self.beat_cnt == 7 {
                                    if self.tx_count < 4 {
                                        self.tx_fifo[self.tx_count] = self.tx_wbuf;
                                        self.tx_count += 1;
                                    }
                                    self.tx_wbuf = 0;
                                    self.beat_cnt = 0;
                                } else {
                                    self.beat_cnt += 1;
                                }
                            }
                            _ => self.state = ST_IDLE,
                        }
                    }
                }
                ST_DATA_READ => {
                    if cmd_data_n {
                        if (payload & 0x1F) <= CMD_RX_FIFO {
                            self.handle_cmd_header(payload);
                        } else {
                            self.state = ST_IDLE;
                        }
                    } else {
                        match self.cmd_type {
                            CMD_CSR => {
                                let nib = if self.beat_cnt == 0 {
                                    self.csr_rd_snapshot & 0x0F
                                } else {
                                    (self.csr_rd_snapshot >> 4) & 0x0F
                                };
                                let tag = self.beat_cnt & 1;
                                egress = (tag << 4) | nib;
                                if self.beat_cnt == 0 {
                                    self.beat_cnt = 1;
                                } else {
                                    self.addr = self.addr.wrapping_add(1);
                                    self.csr_rd_snapshot = self.csrs[(self.addr & 0x7F) as usize];
                                    self.beat_cnt = 0;
                                }
                            }
                            CMD_RX_FIFO => {
                                let head = if self.rx_count > 0 {
                                    self.rx_fifo[0]
                                } else {
                                    TaggedWord::default()
                                };
                                let nib = ((head.data >> (self.beat_cnt * 4)) & 0x0F) as u8;
                                let status_bit = if head.is_status { 1 } else { 0 };
                                let phase_bit = self.beat_cnt & 1;
                                let tag = (status_bit << 1) | phase_bit;
                                egress = (tag << 4) | nib;
                                if self.beat_cnt == 7 {
                                    if self.rx_count > 0 {
                                        self.rx_fifo.copy_within(1.., 0);
                                        self.rx_count -= 1;
                                    }
                                    self.beat_cnt = 0;
                                } else {
                                    self.beat_cnt += 1;
                                }
                            }
                            _ => self.state = ST_IDLE,
                        }
                    }
                }
                _ => self.state = ST_IDLE,
            }

            Ok(egress)
        }
    }

    struct MockTransport(MockParallelDevice);

    impl ParallelTransport for MockTransport {
        type Error = &'static str;

        async fn beat(&mut self, cmd_data_n: bool, payload: u8) -> Result<u8, Self::Error> {
            self.0.step_beat(cmd_data_n, payload)
        }

        async fn query_pins(&mut self) -> Result<HostStatus, Self::Error> {
            let mut st = self.0.status;
            st.dreq = self.0.rx_count > 0;
            Ok(st)
        }
    }

    #[test]
    fn test_parallel_host_bus_operations() {
        block_on(async {
            let device = MockParallelDevice::new();
            let mut bus = ParallelHostBus::new(MockTransport(device));

            // 1. CSR Write & Read
            bus.write_csr(0x08, 0x55).await.unwrap();
            bus.write_csr(0x09, 0xAA).await.unwrap();
            assert_eq!(bus.read_csr(0x08).await.unwrap(), 0x55);
            assert_eq!(bus.read_csr(0x09).await.unwrap(), 0xAA);

            // 2. Microcode 64-bit word write
            let word = 0x0123_4567_89AB_CDEF_u64;
            bus.write_microcode_word(10, word).await.unwrap();
            assert_eq!(bus.transport().0.sram[10], word);

            // 3. TX FIFO stream
            bus.write_tx_fifo(0xDEAD_BEEF).await.unwrap();
            assert_eq!(bus.transport().0.tx_count, 1);
            assert_eq!(bus.transport().0.tx_fifo[0], 0xDEAD_BEEF);

            // 4. RX FIFO stream with status word
            bus.transport_mut().0.rx_fifo[0] = TaggedWord::data(0x1122_3344);
            bus.transport_mut().0.rx_fifo[1] = TaggedWord::status(0x8877_6655);
            bus.transport_mut().0.rx_count = 2;

            let w0 = bus.read_rx_tagged().await.unwrap();
            assert_eq!(w0.data, 0x1122_3344);
            assert!(!w0.is_status);

            let w1 = bus.read_rx_tagged().await.unwrap();
            assert_eq!(w1.data, 0x8877_6655);
            assert!(w1.is_status);
        });
    }

    /// Cycle-accurate RP2040/RP2350 PIO state-machine interpreter with 2-FF ASIC STROBE synchronizer.
    struct PioSmInterpreter {
        pc: usize,
        x: u32,
        osr: u32,
        osr_count: u8, // bits shifted out (32 = empty)
        isr: u32,
        isr_count: u8,
        delay: u8,
        strobe_pin: bool,
        out_pins: u8, // 7 bits: GPIO 3..9 = {tag[1:0], payload[3:0], cmd_data_n}
        in_pins: u8,  // 6 bits: GPIO 10..15 = {tag[1:0], data[3:0]}
        irq0: bool,
        tx_fifo: [u32; 8],
        tx_head: usize,
        tx_tail: usize,
        rx_fifo: [u32; 8],
        rx_len: usize,
        // 2-FF synchronizer modeling SBB-07 HOST_STROBE CDC
        sync0: bool,
        sync1: bool,
        sync_d: bool,
        cycles: u32,
    }

    impl PioSmInterpreter {
        fn new() -> Self {
            Self {
                pc: 0,
                x: 0,
                osr: 0,
                osr_count: 32, // initially empty
                isr: 0,
                isr_count: 0,
                delay: 0,
                strobe_pin: false,
                out_pins: 0,
                in_pins: 0,
                irq0: false,
                tx_fifo: [0; 8],
                tx_head: 0,
                tx_tail: 0,
                rx_fifo: [0; 8],
                rx_len: 0,
                sync0: false,
                sync1: false,
                sync_d: false,
                cycles: 0,
            }
        }

        fn push_tx(&mut self, word: u32) {
            self.tx_fifo[self.tx_tail] = word;
            self.tx_tail += 1;
        }

        fn step_cycle(
            &mut self,
            prog: &[u16],
            dev: &mut MockParallelDevice,
            dreq: bool,
        ) -> Result<(), &'static str> {
            // Update GPIO 15 (is_status) before instruction decode when RX FIFO has a status head
            if dev.rx_count > 0 && dev.rx_fifo[0].is_status {
                self.in_pins |= 0x20;
            } else {
                self.in_pins &= !0x20;
            }

            if self.delay > 0 {
                self.delay -= 1;
            } else {
                let instr = prog[self.pc];
                let op = (instr >> 13) & 0x07;
                let side = ((instr >> 12) & 0x01) != 0;
                let dly = ((instr >> 8) & 0x0F) as u8;
                let arg_hi = ((instr >> 5) & 0x07) as u8;
                let arg_lo = (instr & 0x1F) as u8;

                self.strobe_pin = side;
                self.delay = dly;
                let mut next_pc = (self.pc + 1) % prog.len();

                match op {
                    0b000 => {
                        // JMP
                        let cond = match arg_hi {
                            0b000 => true,
                            0b010 => {
                                let take = self.x != 0;
                                self.x = self.x.wrapping_sub(1);
                                take
                            }
                            0b110 => (self.in_pins & 0x20) != 0, // JMP PIN (GPIO 15 = is_status)
                            _ => return Err("Unsupported JMP condition"),
                        };
                        if cond {
                            next_pc = (arg_lo as usize) % prog.len();
                        }
                    }
                    0b001 => {
                        // WAIT 1 GPIO 16 (HOST_DREQ)
                        if !dreq {
                            next_pc = self.pc;
                            self.delay = 0;
                        }
                    }
                    0b010 => {
                        // IN PINS, bit_count (right-shift into ISR for LSB-first assembly)
                        let n = arg_lo;
                        let mask = (1u32 << n) - 1;
                        let val = (self.in_pins as u32) & mask;
                        if n == 4 {
                            self.isr = (self.isr >> 4) | (val << 28);
                        } else {
                            self.isr = val;
                        }
                        self.isr_count += n;
                    }
                    0b011 => {
                        // OUT
                        let n = arg_lo;
                        let mask = (1u32 << n) - 1;
                        let val = (self.osr & mask) as u8;
                        self.osr >>= n;
                        self.osr_count = self.osr_count.saturating_add(n);
                        if arg_hi == 0b000 {
                            // OUT PINS
                            self.out_pins = val & 0x7F;
                        }
                    }
                    0b100 => {
                        // PUSH / PULL
                        let is_pull = (arg_hi & 0b100) != 0;
                        let if_empty = (arg_hi & 0b010) != 0;
                        if is_pull {
                            if !if_empty || self.osr_count >= 32 {
                                if self.tx_head < self.tx_tail {
                                    self.osr = self.tx_fifo[self.tx_head];
                                    self.tx_head += 1;
                                    self.osr_count = 0;
                                } else {
                                    next_pc = self.pc;
                                    self.delay = 0;
                                }
                            }
                        } else {
                            // PUSH
                            self.rx_fifo[self.rx_len] = self.isr;
                            self.rx_len += 1;
                            self.isr = 0;
                            self.isr_count = 0;
                        }
                    }
                    0b101 => {
                        // MOV / NOP
                    }
                    0b110 => {
                        // IRQ SET 0
                        self.irq0 = true;
                    }
                    0b111 => {
                        // SET X, data
                        if arg_hi == 0b001 {
                            self.x = arg_lo as u32;
                        }
                    }
                    _ => unreachable!(),
                }
                self.pc = next_pc;
            }

            // Step 2-FF ASIC synchronizer on HOST_STROBE
            let strobe_rise = self.sync1 && !self.sync_d;
            self.sync_d = self.sync1;
            self.sync1 = self.sync0;
            self.sync0 = self.strobe_pin;

            if strobe_rise {
                let cmd_data_n = (self.out_pins & 0x01) != 0;
                let payload = (self.out_pins >> 1) & 0x3F;
                let egress = dev.step_beat(cmd_data_n, payload)?;
                self.in_pins = egress & 0x3F;
            }

            self.cycles += 1;
            Ok(())
        }
    }

    #[test]
    fn test_pio_programs_cycle_accurate_execution() {
        let mut dev = MockParallelDevice::new();

        // 1. Execute CMD_TX_FIFO header (cmd_data_n=1, payload=0x02) via PARALLEL_BEAT_PROG_DEFAULT
        let mut sm_beat = PioSmInterpreter::new();
        sm_beat.push_tx(((0x02u32) << 1) | 1);
        while sm_beat.rx_len == 0 {
            sm_beat
                .step_cycle(&PARALLEL_BEAT_PROG_DEFAULT, &mut dev, true)
                .unwrap();
        }

        // 2. Stream a 32-bit word (0xCAFE_BABE) using PARALLEL_TX_PROG_DEFAULT and encode_tx_word_dma
        let [dma0, dma1] = encode_tx_word_dma(0xCAFE_BABE);
        let mut sm_tx = PioSmInterpreter::new();
        sm_tx.push_tx(dma0);
        sm_tx.push_tx(dma1);
        // Run until parallel_tx wraps back to PC 0 after completing all 8 nibble beats
        loop {
            let dreq = dev.tx_count < 4;
            sm_tx
                .step_cycle(&PARALLEL_TX_PROG_DEFAULT, &mut dev, dreq)
                .unwrap();
            if sm_tx.pc == 0 && sm_tx.delay == 0 && sm_tx.cycles > 2 {
                break;
            }
        }
        // Flush final falling edge through synchronizer
        for _ in 0..4 {
            sm_tx
                .step_cycle(&PARALLEL_TX_PROG_DEFAULT, &mut dev, true)
                .unwrap();
        }
        assert_eq!(
            sm_tx.tx_head, 2,
            "parallel_tx must pull both 32-bit DMA words"
        );
        assert_eq!(
            dev.tx_count, 1,
            "MockParallelDevice must receive 1 complete 32-bit word"
        );
        assert_eq!(dev.tx_fifo[0], 0xCAFE_BABE);

        // 3. Execute CMD_RX_FIFO header (cmd_data_n=1, payload=0x23) via PARALLEL_BEAT_PROG_DEFAULT
        let mut sm_beat2 = PioSmInterpreter::new();
        sm_beat2.push_tx(((0x23u32) << 1) | 1);
        while sm_beat2.rx_len == 0 {
            sm_beat2
                .step_cycle(&PARALLEL_BEAT_PROG_DEFAULT, &mut dev, true)
                .unwrap();
        }

        // 4. Load 1 data word and 1 status word into MockParallelDevice RX FIFO and run PARALLEL_RX_PROG_DEFAULT
        dev.rx_fifo[0] = TaggedWord::data(0x1234_5678);
        dev.rx_fifo[1] = TaggedWord::status(0x1005_0000);
        dev.rx_count = 2;

        let mut sm_rx = PioSmInterpreter::new();
        sm_rx.out_pins = 0; // cmd_data_n = 0 for data read beats
        while sm_rx.rx_len < 1 {
            let dreq = dev.rx_count > 0;
            sm_rx
                .step_cycle(&PARALLEL_RX_PROG_DEFAULT, &mut dev, dreq)
                .unwrap();
        }
        assert_eq!(sm_rx.rx_fifo[0], 0x1234_5678);
        assert!(!sm_rx.irq0, "Data word must not assert PIO IRQ 0");

        while sm_rx.rx_len < 2 {
            let dreq = dev.rx_count > 0;
            sm_rx
                .step_cycle(&PARALLEL_RX_PROG_DEFAULT, &mut dev, dreq)
                .unwrap();
        }
        assert_eq!(sm_rx.rx_fifo[1], 0x1005_0000);
        assert!(
            sm_rx.irq0,
            "Status word must assert PIO IRQ 0 via jmp pin (GPIO 15)"
        );
    }

    #[test]
    fn test_rp2350_metro_pio_5word_can_streaming() {
        let cfg = PioTimingConfig::rp2350_metro_150mhz();
        assert_eq!(
            PioTimingConfig::new(
                cfg.t_high,
                cfg.t_low,
                cfg.clk_div_int,
                cfg.clk_div_frac,
                cfg.dreq_latency_d
            ),
            Ok(cfg)
        );
        assert_eq!(cfg.cycles_per_word(), 64);

        // Golden Vector 3 CAN words (Words 0..3 preload the 4-word SBB-06 TX FIFO;
        // Word 4 [tail_word = 0x0000_03FF] blocks on HOST_DREQ until RUN pops Word 0).
        let can_words: [u32; 5] = [
            0x088F_76C6,
            0x1840_2008,
            0x0000_0000,
            0xFFFF_FF80,
            0x0000_03FF,
        ];
        let mut dev = MockParallelDevice::new();

        // Enter CMD_TX_FIFO streaming mode
        let mut sm_beat = PioSmInterpreter::new();
        sm_beat.push_tx(((0x02u32) << 1) | 1);
        while sm_beat.rx_len == 0 {
            sm_beat
                .step_cycle(&PARALLEL_BEAT_PROG_DEFAULT, &mut dev, true)
                .unwrap();
        }

        // Preload Words 0..3 before RUN (fills 4-word TX FIFO)
        for &w in &can_words[..4] {
            let [d0, d1] = encode_tx_word_dma(w);
            let mut sm_tx = PioSmInterpreter::new();
            sm_tx.push_tx(d0);
            sm_tx.push_tx(d1);
            loop {
                let dreq = dev.tx_count < 4;
                sm_tx
                    .step_cycle(&PARALLEL_TX_PROG_DEFAULT, &mut dev, dreq)
                    .unwrap();
                if sm_tx.pc == 0 && sm_tx.delay == 0 && sm_tx.cycles > 2 {
                    break;
                }
            }
            for _ in 0..4 {
                let dreq = dev.tx_count < 4;
                sm_tx
                    .step_cycle(&PARALLEL_TX_PROG_DEFAULT, &mut dev, dreq)
                    .unwrap();
            }
        }
        assert_eq!(dev.tx_count, 4, "4-word SBB-06 TX FIFO full before RUN");

        // Queue 5th word (tail_word) in RP2350 PIO TX FIFO: must stall on WAIT 1 GPIO 16 while FIFO full
        let [t0, t1] = encode_tx_word_dma(can_words[4]);
        let mut sm_tail = PioSmInterpreter::new();
        sm_tail.push_tx(t0);
        sm_tail.push_tx(t1);
        for _ in 0..16 {
            let dreq = dev.tx_count < 4;
            sm_tail
                .step_cycle(&PARALLEL_TX_PROG_DEFAULT, &mut dev, dreq)
                .unwrap();
        }
        assert_eq!(
            sm_tail.pc, 0,
            "5th word must wait on HOST_DREQ while 4-word FIFO is full"
        );

        // Simulate RUN popping Word 0 into SBB-01 serializer -> HOST_DREQ re-asserts
        assert_eq!(dev.tx_fifo[0], can_words[0]);
        dev.tx_fifo.copy_within(1..4, 0);
        dev.tx_count = 3;

        let start_cycles = sm_tail.cycles;
        loop {
            let dreq = dev.tx_count < 4;
            sm_tail
                .step_cycle(&PARALLEL_TX_PROG_DEFAULT, &mut dev, dreq)
                .unwrap();
            if sm_tail.pc == 0 && sm_tail.delay == 0 && sm_tail.cycles > start_cycles + 2 {
                break;
            }
        }
        for _ in 0..4 {
            let dreq = dev.tx_count < 4;
            sm_tail
                .step_cycle(&PARALLEL_TX_PROG_DEFAULT, &mut dev, dreq)
                .unwrap();
        }
        let tail_ticks = sm_tail.cycles - start_cycles;
        assert!(
            tail_ticks <= 80,
            "RP2350 PIO delivers tail_word in {} ticks (< 1.6 us @ 50.13 MHz)",
            tail_ticks
        );
        assert_eq!(dev.tx_count, 4);
        assert_eq!(dev.tx_fifo[3], 0x0000_03FF);
    }
}
