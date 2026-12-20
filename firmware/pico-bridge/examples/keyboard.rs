//! Replay Python-generated USB host transactions through the board's actual
//! descriptor transport. This peer models FIFO responses, not the USB wire.
use pico_bridge::{Bus, Error, Transport, Wire, usb_host};
use std::collections::VecDeque;
use std::io::stdin;
struct Replay {
    steps: VecDeque<Vec<u32>>,
    response: VecDeque<u32>,
    mode: u8,
    beat: Vec<u8>,
    n: usize,
}
impl Replay {
    fn step(&mut self, mode: u8, tx: [u32; 4]) {
        assert!(self.response.is_empty());
        let next = self.steps.pop_front().unwrap();
        assert_eq!(next[0], mode as u32);
        assert_eq!(next[1..5], tx);
        self.response.extend(&next[5..]);
    }
}
impl Wire for Replay {
    fn pins(&self) -> host_bus::HostStatus {
        unreachable!()
    }
    async fn exchange(&mut self, send: &[u8], rx: &mut [u8]) -> Result<(), Error> {
        match send {
            [byte] => {
                self.beat.push(*byte >> 2);
                let b = &self.beat;
                let n = if b[0] == 1 { 19 } else { 5 };
                if b[0] == 32 && b.get(1) == Some(&15) && b.get(2) == Some(&23) {
                    rx[0] = match b.len() {
                        4 => 3,
                        5 => 5,
                        _ => 0,
                    };
                }
                if b.len() == n {
                    if b[0] == 0 && b[2] == 16 {
                        let value = b[3] | (b[4] << 4);
                        match b[1] {
                            7 => self.mode = value,
                            0 if value == 1 => self.step(0, [0; 4]),
                            _ => (),
                        }
                    }
                    self.beat.clear();
                }
            }
            [10, rest @ ..] => {
                assert_eq!(rest.len(), 32);
                let mut words = [0; 4];
                for (i, b) in rest.iter().enumerate() {
                    assert_eq!(b & 1, u8::from(i % 8 == 0));
                    words[i / 8] |= u32::from((b >> 2) & 15) << (i % 8 * 4);
                }
                self.step(self.mode, words);
                self.n += 1;
            }
            [142, ..] => {
                let word = self.response.pop_front().unwrap();
                for (i, s) in rx[1..].iter_mut().enumerate() {
                    *s = ((word >> (i * 4)) & 15) as u8
                        | ((i as u8 & 1) << 4)
                        | if self.response.is_empty() { 32 } else { 0 };
                }
            }
            _ => panic!("invalid burst"),
        }
        Ok(())
    }
}
fn main() {
    let steps = stdin()
        .lines()
        .map(|line| {
            line.unwrap()
                .split_whitespace()
                .map(|w| w.parse().unwrap())
                .collect()
        })
        .collect();
    let mut bus = Bus::new(Transport(Replay {
        steps,
        response: VecDeque::new(),
        mode: 0,
        beat: Vec::new(),
        n: 0,
    }));
    embassy_futures::block_on(usb_host::keyboard(&mut bus)).unwrap();
    let r = &bus.transport_mut().0;
    assert!(r.steps.is_empty() && r.response.is_empty() && r.beat.is_empty());
    println!("Passed {} hub and keyboard FIFO transactions", r.n);
}
