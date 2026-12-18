//! Build the entire disk through BOT requests to the actual no_std command engine.
use embassy_futures::block_on;
use pico_bridge::{
    Error,
    storage::{BLOCKS, Bulk, Disk},
};
use std::io::Write;

#[derive(Default)]
struct Endpoint {
    out: Vec<u8>,
    packets: Vec<Vec<u8>>,
}

impl Bulk for Endpoint {
    async fn receive(&mut self, buf: &mut [u8]) -> Result<(), Error> {
        if self.out.len() < buf.len() {
            return Err(Error::Length);
        }
        buf.copy_from_slice(&self.out[..buf.len()]);
        self.out.drain(..buf.len());
        Ok(())
    }
    async fn send(&mut self, buf: &[u8]) -> Result<(), Error> {
        assert!(buf.len() <= 8);
        self.packets.push(buf.to_vec());
        Ok(())
    }
}

fn request(d: &mut Disk, cdb: &[u8], length: u32, write: bool, expected: u8) -> Vec<u8> {
    let mut ep = Endpoint::default();
    let mut cbw = [0u8; 31];
    cbw[..4].copy_from_slice(b"USBC");
    cbw[4..8].copy_from_slice(&[0x42, cdb[0], cdb[2], cdb[5]]);
    cbw[8..12].copy_from_slice(&length.to_le_bytes());
    cbw[12] = if write { 0 } else { 128 };
    cbw[14] = cdb.len() as u8;
    cbw[15..15 + cdb.len()].copy_from_slice(cdb);
    ep.out.extend_from_slice(&cbw);
    if write {
        ep.out.resize(31 + length as usize, 0x55);
    }
    block_on(d.command(&mut ep)).unwrap();
    assert!(ep.out.is_empty());
    let tail = ep.packets.pop().unwrap();
    let head = ep.packets.pop().unwrap();
    assert_eq!((head.len(), tail.len()), (8, 5));
    assert_eq!(&head[..4], b"USBS");
    assert_eq!(&head[4..], &cbw[4..8]);
    assert_eq!(tail[4], expected);
    let bytes: Vec<_> = ep.packets.concat();
    assert_eq!(
        u32::from_le_bytes(tail[..4].try_into().unwrap()),
        length - bytes.len() as u32
    );
    if !write && bytes.len() < length as usize && bytes.len() % 8 == 0 {
        assert_eq!(ep.packets.last().unwrap().len(), 0);
    }
    bytes
}

fn main() {
    let mut d = Disk::default();
    let mut bad = Endpoint {
        out: vec![0; 31],
        ..Default::default()
    };
    assert_eq!(block_on(d.command(&mut bad)), Err(Error::Protocol));
    assert!(bad.packets.is_empty());
    request(&mut d, &[0; 6], 0, false, 0);
    let inquiry = request(&mut d, &[0x12, 0, 0, 0, 36, 0], 36, false, 0);
    assert_eq!(&inquiry[8..16], b"PROTOSEQ");
    assert_eq!(
        request(&mut d, &[0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0], 8, false, 0),
        [0, 0, 11, 63, 0, 0, 2, 0]
    );
    assert_eq!(
        request(&mut d, &[0x1a, 0, 63, 0, 4, 0], 4, false, 0)[2],
        128
    );
    request(
        &mut d,
        &[0x28, 0, 255, 255, 255, 255, 0, 0, 1, 0],
        512,
        false,
        1,
    );
    assert_eq!(
        request(&mut d, &[3, 0, 0, 0, 18, 0], 18, false, 0)[12],
        0x21
    );
    request(&mut d, &[0x2a, 0, 0, 0, 0, 0, 0, 0, 1, 0], 512, true, 1);
    let sense = request(&mut d, &[3, 0, 0, 0, 18, 0], 18, false, 0);
    assert_eq!((sense[2], sense[12]), (7, 0x27));
    let mut file = std::fs::OpenOptions::new()
        .create_new(true)
        .write(true)
        .open(std::env::args().nth(1).expect("new image path"))
        .unwrap();
    for start in (0..BLOCKS).step_by(16) {
        let mut cmd = [0x28, 0, 0, 0, 0, 0, 0, 0, 16, 0];
        cmd[2..6].copy_from_slice(&start.to_be_bytes());
        let bytes = request(&mut d, &cmd, 8192, false, 0);
        assert_eq!(bytes.len(), 8192);
        file.write_all(&bytes).unwrap();
    }
    println!("BOT checks passed, {BLOCKS} sectors transferred via READ(10)");
}
