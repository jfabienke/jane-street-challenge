//! Mock HostBus implementation for software testing and simulation.

use crate::{csr, HostBus, HostStatus};

#[derive(Clone, Debug)]
pub struct MockHostBus {
    pub csrs: [u8; 128],
    pub ucode_ram: [u64; 256],
    pub status: HostStatus,
}

impl Default for MockHostBus {
    fn default() -> Self {
        Self {
            csrs: [0u8; 128],
            ucode_ram: [0u64; 256],
            status: HostStatus::default(),
        }
    }
}

impl MockHostBus {
    pub fn new() -> Self {
        Self::default()
    }
}

impl HostBus for MockHostBus {
    type Error = core::convert::Infallible;

    fn read_csr(&mut self, addr: u8) -> impl core::future::Future<Output = Result<u8, Self::Error>> {
        let val = self.csrs[(addr & 0x7F) as usize];
        async move { Ok(val) }
    }

    fn write_csr(&mut self, addr: u8, val: u8) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        let idx = (addr & 0x7F) as usize;
        match addr {
            csr::CSR_CORE_CTRL => {
                self.csrs[idx] = val;
                if val & csr::CoreCtrl::RESET != 0 {
                    self.csrs[csr::CSR_CORE_STATUS as usize] = csr::CoreStatus::HALTED;
                } else if val & csr::CoreCtrl::RUN != 0 {
                    self.csrs[csr::CSR_CORE_STATUS as usize] &= !csr::CoreStatus::HALTED;
                } else {
                    self.csrs[csr::CSR_CORE_STATUS as usize] |= csr::CoreStatus::HALTED;
                }
            }
            csr::CSR_IRQ_STATUS => {
                // W1C semantics
                self.csrs[idx] &= !val;
            }
            _ => {
                self.csrs[idx] = val;
            }
        }
        async move { Ok(()) }
    }

    fn query_status(&mut self) -> impl core::future::Future<Output = Result<HostStatus, Self::Error>> {
        let st = self.status;
        async move { Ok(st) }
    }

    fn write_microcode_word(&mut self, pc: u8, word: u64) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        self.ucode_ram[pc as usize] = word;
        async move { Ok(()) }
    }

    fn write_tx_fifo(&mut self, _word: u32) -> impl core::future::Future<Output = Result<(), Self::Error>> {
        async move { Ok(()) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use futures_lite::future::block_on;

    #[test]
    fn test_mock_csr_and_control() {
        block_on(async {
            let mut host = MockHostBus::new();

            // Initial status
            let st = host.query_status().await.unwrap();
            assert!(!st.busy);
            assert!(!st.irq);
            assert!(!st.dreq);

            // Write timer reload
            host.write_csr(csr::CSR_TIMER0_RELOAD_LO, 0x55).await.unwrap();
            assert_eq!(host.read_csr(csr::CSR_TIMER0_RELOAD_LO).await.unwrap(), 0x55);

            // W1C IRQ semantics
            host.csrs[csr::CSR_IRQ_STATUS as usize] = 0x0F;
            host.ack_trap().await.unwrap();
            assert_eq!(host.read_csr(csr::CSR_IRQ_STATUS).await.unwrap(), 0x07);

            // Load microcode
            let code = [0x0123_4567_89AB_CDEF_u64, 0xFEDC_BA98_7654_3210_u64];
            host.load_microcode(10, &code).await.unwrap();
            assert_eq!(host.ucode_ram[10], code[0]);
            assert_eq!(host.ucode_ram[11], code[1]);

            // Execution control
            host.reset_core().await.unwrap();
            assert_eq!(host.read_exec_pc().await.unwrap(), 0);
            assert_eq!(host.read_core_status().await.unwrap() & csr::CoreStatus::HALTED, csr::CoreStatus::HALTED);

            host.run_core().await.unwrap();
            assert_eq!(host.read_core_status().await.unwrap() & csr::CoreStatus::HALTED, 0);

            host.halt_core().await.unwrap();
            assert_eq!(host.read_core_status().await.unwrap() & csr::CoreStatus::HALTED, csr::CoreStatus::HALTED);
        });
    }
}
