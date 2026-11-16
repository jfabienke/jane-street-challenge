//! CAN 2.0B / ISO 11898-1 Fault Confinement in Host Firmware (Layer 1).
//!
//! Defined in `docs/plans/FOUNDATIONS.md` (Step F6) and `docs/claude/DESIGN_ASSESSMENT.md` (§3).
//!
//! Protocol fault confinement is offloaded from hardware to firmware:
//! - Firmware tracks Transmit Error Counter (`tec`) and Receive Error Counter (`rec`).
//! - Error-Active: `tec <= 127 && rec <= 127`
//! - Error-Passive: `tec > 127 || rec > 127` (drives passive error flags; ACK errors do not count)
//! - Bus-Off: `tec >= 256` (suppresses transmission; requires 128 runs of 11 recessive bits to recover)
//! - Firmware updates ASIC host condition flags via `CSR_COND_PIN_SEL` (`host_error_passive` = bit 6, `host_bus_off` = bit 7, `HOST_FLAGS_ONLY` = bit 5).

use crate::{csr, HostBus};

/// CAN 2.0B / ISO 11898-1 fault confinement states.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum CanState {
    /// Error Active: fully participating on the bus; sends active (dominant) error flags.
    ErrorActive,
    /// Error Passive: sends passive (recessive) error flags; ACK errors do not increment TEC.
    ErrorPassive,
    /// Bus Off: completely isolated from the bus; line output held recessive.
    BusOff,
}

/// CAN fault confinement manager tracking ISO 11898-1 error counters and states.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CanFaultConfinement {
    /// Transmit Error Counter (0..256+; saturates at 256/bus-off).
    pub tec: u16,
    /// Receive Error Counter (0..255).
    pub rec: u8,
    /// Current node state.
    pub state: CanState,
    /// Number of 11-recessive-bit runs observed during bus-off recovery (0..128).
    pub bus_off_recovery_runs: u8,
    /// Whether host allows bus-off recovery.
    pub recovery_allowed: bool,
}

impl Default for CanFaultConfinement {
    fn default() -> Self {
        Self::new()
    }
}

impl CanFaultConfinement {
    /// Create a new CAN fault confinement manager in Error Active state with zeroed counters.
    pub const fn new() -> Self {
        Self {
            tec: 0,
            rec: 0,
            state: CanState::ErrorActive,
            bus_off_recovery_runs: 0,
            recovery_allowed: false,
        }
    }

    /// True if the node is currently in Error Passive state.
    #[inline]
    pub const fn is_error_passive(&self) -> bool {
        matches!(self.state, CanState::ErrorPassive)
    }

    /// True if the node is currently Bus Off.
    #[inline]
    pub const fn is_bus_off(&self) -> bool {
        matches!(self.state, CanState::BusOff)
    }

    /// Handle successful frame reception.
    ///
    /// ISO 11898-1 Rule 11:
    /// - If REC > 127, it is set to a value between 119 and 127 (set to 127 here).
    /// - Else if REC > 0, it is decremented by 1.
    pub fn on_rx_success(&mut self) {
        if self.is_bus_off() {
            return;
        }
        if self.rec > 127 {
            self.rec = 127;
        } else if self.rec > 0 {
            self.rec -= 1;
        }
        self.update_state();
    }

    /// Handle receive error (stuff, CRC, or form error detected by receiver).
    ///
    /// ISO 11898-1 Rule 9:
    /// - REC is incremented by 1 (or 8 for certain conditions; 1 here).
    pub fn on_rx_error(&mut self) {
        if self.is_bus_off() {
            return;
        }
        self.rec = self.rec.saturating_add(1);
        self.update_state();
    }

    /// Handle successful frame transmission.
    ///
    /// ISO 11898-1 Rule 10:
    /// - If TEC > 0, it is decremented by 1.
    pub fn on_tx_success(&mut self) {
        if self.is_bus_off() {
            return;
        }
        if self.tec > 0 {
            self.tec -= 1;
        }
        self.update_state();
    }

    /// Handle transmit error (bit error, stuff error, form error, or ACK error).
    ///
    /// ISO 11898-1 Rule 1:
    /// - When a transmitter detects a bit error, stuff error, or form error: TEC += 8.
    /// - Exception (ISO 11898-1 Rule 6): ACK error of an Error Passive node does NOT increment TEC.
    pub fn on_tx_error(&mut self, is_ack_error: bool) {
        if self.is_bus_off() {
            return;
        }
        if is_ack_error && self.is_error_passive() {
            // Error passive transmitter does not increment TEC on ACK error
            return;
        }
        self.tec = self.tec.saturating_add(8);
        self.update_state();
    }

    /// Advance bus-off recovery when an 11-recessive-bit run is detected.
    ///
    /// ISO 11898-1 Rule 12:
    /// - A node that is bus-off is permitted to become error-active with both counters at 0
    ///   after 128 occurrences of 11 consecutive recessive bits have been monitored.
    pub fn on_bus_off_recovery_run(&mut self) -> bool {
        if !self.is_bus_off() || !self.recovery_allowed {
            return false;
        }
        self.bus_off_recovery_runs = self.bus_off_recovery_runs.saturating_add(1);
        if self.bus_off_recovery_runs >= 128 {
            self.tec = 0;
            self.rec = 0;
            self.bus_off_recovery_runs = 0;
            self.state = CanState::ErrorActive;
            true
        } else {
            false
        }
    }

    /// Update internal state based on current counter values.
    fn update_state(&mut self) {
        if self.tec >= 256 {
            self.state = CanState::BusOff;
        } else if self.tec > 127 || self.rec > 127 {
            self.state = CanState::ErrorPassive;
        } else {
            self.state = CanState::ErrorActive;
        }
    }

    /// Sync the current fault-confinement flags to the emulator ASIC CSR bank.
    ///
    /// Writes `CSR_COND_PIN_SEL` with `HOST_FLAGS_ONLY` (bit 5) set so microcode's
    /// active `[3:0]` pin/signal selector is preserved while updating:
    /// - bit 6 (`HOST_ERROR_PASSIVE`, internal signal 11)
    /// - bit 7 (`HOST_BUS_OFF`, internal signal 12)
    pub async fn sync_csr<B: HostBus>(&self, bus: &mut B) -> Result<(), B::Error> {
        let mut flags = csr::CondPinInternal::HOST_FLAGS_ONLY;
        if self.is_error_passive() {
            flags |= csr::CondPinInternal::HOST_ERROR_PASSIVE;
        }
        if self.is_bus_off() {
            flags |= csr::CondPinInternal::HOST_BUS_OFF;
        }
        bus.write_csr(csr::CSR_COND_PIN_SEL, flags).await?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mock::MockHostBus;

    #[test]
    fn test_initial_state() {
        let can = CanFaultConfinement::new();
        assert_eq!(can.state, CanState::ErrorActive);
        assert_eq!(can.tec, 0);
        assert_eq!(can.rec, 0);
        assert!(!can.is_error_passive());
        assert!(!can.is_bus_off());
    }

    #[test]
    fn test_ack_errors_to_error_passive() {
        let mut can = CanFaultConfinement::new();
        // 16 unacknowledged frames: 16 * 8 = 128
        for i in 1..=16 {
            can.on_tx_error(true);
            assert_eq!(can.tec, i * 8);
        }
        assert_eq!(can.tec, 128);
        assert!(can.is_error_passive());
        assert_eq!(can.state, CanState::ErrorPassive);

        // 17th ACK error does not count when error passive
        can.on_tx_error(true);
        assert_eq!(can.tec, 128);
    }

    #[test]
    fn test_bit_errors_to_bus_off() {
        let mut can = CanFaultConfinement::new();
        // 32 bit errors: 32 * 8 = 256 -> Bus-Off
        for _ in 0..32 {
            can.on_tx_error(false);
        }
        assert_eq!(can.tec, 256);
        assert!(can.is_bus_off());
        assert_eq!(can.state, CanState::BusOff);

        // Further errors while bus-off do not change state
        can.on_tx_error(false);
        assert_eq!(can.tec, 256);
    }

    #[test]
    fn test_bus_off_recovery() {
        let mut can = CanFaultConfinement::new();
        can.tec = 256;
        can.state = CanState::BusOff;
        can.recovery_allowed = true;

        for _ in 0..127 {
            assert!(!can.on_bus_off_recovery_run());
            assert!(can.is_bus_off());
        }
        // 128th run recovers
        assert!(can.on_bus_off_recovery_run());
        assert_eq!(can.state, CanState::ErrorActive);
        assert_eq!(can.tec, 0);
        assert_eq!(can.rec, 0);
    }

    #[test]
    fn test_rx_counters_and_clamp() {
        let mut can = CanFaultConfinement::new();
        for _ in 0..130 {
            can.on_rx_error();
        }
        assert_eq!(can.rec, 130);
        assert!(can.is_error_passive());

        can.on_rx_success();
        assert_eq!(can.rec, 127);
    }

    #[test]
    fn test_tx_success_decrement() {
        let mut can = CanFaultConfinement::new();
        can.tec = 10;
        can.on_tx_success();
        assert_eq!(can.tec, 9);
    }

    #[test]
    fn test_sync_csr() {
        futures_lite::future::block_on(async {
            let mut mock = MockHostBus::new();
            let mut can = CanFaultConfinement::new();
            can.tec = 128;
            can.rec = 10;
            can.state = CanState::ErrorPassive;

            can.sync_csr(&mut mock).await.unwrap();

            let cond_csr = mock.read_csr(csr::CSR_COND_PIN_SEL).await.unwrap();
            assert_eq!(
                cond_csr & csr::CondPinInternal::HOST_ERROR_PASSIVE,
                csr::CondPinInternal::HOST_ERROR_PASSIVE
            );
            assert_eq!(cond_csr & csr::CondPinInternal::HOST_BUS_OFF, 0);
            assert_eq!(can.tec, 128);
            assert_eq!(can.rec, 10);
        });
    }
}
