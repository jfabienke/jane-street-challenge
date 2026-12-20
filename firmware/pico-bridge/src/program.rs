//! Typed, allocation-free loader shared by the board and native test clients.
use crate::{Bus, Error, Wire, configure, load, probe};
use core::marker::PhantomData;
use host_bus::{HostBus, TaggedWord};

#[derive(Clone, Copy)]
pub struct Program {
    pub name: &'static str,
    pub core_hz: u32,
    pub csrs: &'static [(u8, u8)],
    pub image: &'static str,
}

pub struct Binding<Command, Data = ()> {
    pub program: Program,
    codec: PhantomData<(Command, Data)>,
}

pub struct Prepared;
pub struct Running;
pub struct Session<'a, W: Wire, C, D, State> {
    bus: &'a mut Bus<W>,
    state: PhantomData<(C, D, State)>,
}

impl<C, D> Binding<C, D> {
    pub(crate) const fn new(
        name: &'static str,
        core_hz: u32,
        csrs: &'static [(u8, u8)],
        image: &'static str,
    ) -> Self {
        Self {
            program: Program {
                name,
                core_hz,
                csrs,
                image,
            },
            codec: PhantomData,
        }
    }
    /// Requires a freshly reset core clocked at the declared rate.
    pub async fn prepare<'a, W: Wire>(
        &self,
        bus: &'a mut Bus<W>,
        clock: u32,
    ) -> Result<Session<'a, W, C, D, Prepared>, Error> {
        if self.program.core_hz != clock {
            return Err(Error::Protocol);
        }
        self.prepare_with(bus, &[]).await
    }
    // Only the in-tree board adapters use alternate, pin-tested timings.
    pub(crate) async fn prepare_with<'a, W: Wire>(
        &self,
        bus: &'a mut Bus<W>,
        overrides: &[(u8, u8)],
    ) -> Result<Session<'a, W, C, D, Prepared>, Error> {
        probe(bus).await?;
        load(bus, self.program.image).await?;
        for &(reg, value) in self.program.csrs {
            if !overrides.iter().any(|&(address, _)| address == reg) {
                bus.write_csr(reg, value).await?;
            }
        }
        configure(bus, overrides).await?;
        Ok(Session {
            bus,
            state: PhantomData,
        })
    }
}

impl<'a, W: Wire, C, D> Session<'a, W, C, D, Prepared> {
    /// Queue the first four words before RUN. Continue with DREQ pacing.
    pub async fn start(self, words: &[u32]) -> Result<Session<'a, W, C, D, Running>, Error> {
        let (prefix, rest) = words.split_at(words.len().min(4));
        if !prefix.is_empty() {
            self.bus.enable_tx_flow_control().await?;
            self.bus.transport_mut().tx(prefix).await?;
        }
        self.bus.write_csr(0, 1).await?;
        let mut session = Session {
            bus: self.bus,
            state: PhantomData,
        };
        if !rest.is_empty() {
            session.send(rest).await?;
        }
        Ok(session)
    }
}

impl<W: Wire, C, D> Session<'_, W, C, D, Running> {
    pub async fn send(&mut self, words: &[u32]) -> Result<(), Error> {
        self.bus.enable_tx_flow_control().await?;
        for part in words.chunks(crate::MAX_WORDS) {
            self.bus.transport_mut().tx(part).await?;
        }
        Ok(())
    }
    pub async fn receive(&mut self, words: &mut [TaggedWord]) -> Result<(), Error> {
        self.bus.enable_rx_flow_control().await?;
        for part in words.chunks_mut(crate::MAX_WORDS) {
            self.bus.transport_mut().rx(part).await?;
        }
        Ok(())
    }
    pub async fn read_csr(&mut self, reg: u8) -> Result<u8, Error> {
        self.bus.read_csr(reg).await
    }
    pub async fn flags(&mut self, value: u8) -> Result<(), Error> {
        self.bus.write_csr(7, value).await
    }
    pub async fn stop(self) -> Result<(), Error> {
        self.bus.halt_core().await
    }
}

#[cfg(test)]
mod tests {
    extern crate std;
    use super::*;
    use crate::{Transport, catalog};
    use std::vec::Vec;
    struct Trace(Vec<u8>);
    impl Wire for Trace {
        async fn exchange(&mut self, send: &[u8], samples: &mut [u8]) -> Result<(), Error> {
            assert_eq!(send.len(), 1);
            samples[0] = match self.0.len() {
                3 => 3,
                4 => 5,
                _ => 0,
            };
            self.0.push(send[0]);
            Ok(())
        }
        fn pins(&self) -> host_bus::HostStatus {
            unreachable!()
        }
    }

    #[test]
    fn catalog_uploads_complete_images_before_configuration() {
        assert_eq!(catalog::ALL.len(), 65);
        embassy_futures::block_on(async {
            for &program in catalog::ALL {
                let b = Binding::<()> {
                    program,
                    codec: PhantomData,
                };
                let mut bus = Bus::new(Transport(Trace(Vec::new())));
                assert!(matches!(b.prepare(&mut bus, 0).await, Err(Error::Protocol)));
                assert!(bus.transport_mut().0.0.is_empty());
                b.prepare(&mut bus, program.core_hz).await.unwrap();
                let mut stream = &bus.transport_mut().0.0[15..]; // three probe reads
                for (pc, line) in program.image.split_whitespace().enumerate() {
                    let (beat, next) = stream.split_at(19);
                    assert_eq!(beat[0], 6);
                    assert_eq!((beat[1] >> 2) | ((beat[2] & 60) << 2), pc as u8);
                    let mut word = 0u64;
                    for (i, &byte) in beat[3..].iter().enumerate() {
                        assert_eq!(byte & 0xc3, (i as u8 & 1) << 6);
                        word |= u64::from(byte >> 2 & 15) << (4 * i);
                    }
                    assert_eq!(word, u64::from_str_radix(line, 16).unwrap());
                    stream = next;
                }
                for &(addr, v) in program.csrs {
                    assert_ne!(addr, 0, "premature RUN in {}", program.name);
                    let (beat, next) = stream.split_at(5);
                    assert_eq!(
                        beat,
                        [
                            2,
                            2 | ((addr & 15) << 2),
                            66 | (addr >> 2 & 0x1c),
                            (v & 15) << 2,
                            64 | (v >> 2 & 0x3c)
                        ]
                    );
                    stream = next;
                }
                assert!(stream.is_empty());
            }
            let mut bus = Bus::new(Transport(Trace(Vec::new())));
            for image in ["", "0000000000000000 X", &"1234567890123456 ".repeat(257)] {
                assert!(load(&mut bus, image).await.is_err());
            }
            assert!(bus.transport_mut().0.0.is_empty());
        })
    }
}
