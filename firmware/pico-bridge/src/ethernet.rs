//! ARP and fixed-length UDP exchanges on a dedicated, isolated V3 bench, matching tb_eth_10baset.
use crate::{Bus, EMPTY, Error, Wire, configure, load};
use host_bus::{EthernetArpFrame, HostBus, RxStatus, format_tx_frame};

const PEER: [u8; 6] = [2, 0, 0, 0, 0, 1];
const LOCAL: [u8; 6] = [2, 0, 0, 0, 0, 2];
const PEER_IP: [u8; 4] = [192, 0, 2, 1];
const LOCAL_IP: [u8; 4] = [192, 0, 2, 2];

fn reply(frame: &[u8; 64]) -> Result<[u32; 18], Error> {
    // Limit this instrument to one exact broadcast request. Hardware checks
    // the received FCS, including padding. No proxying or address discovery.
    if frame[..6] != [255; 6]
        || frame[6..12] != PEER
        || frame[12..22] != [8, 6, 0, 1, 8, 0, 6, 4, 0, 1]
        || frame[22..28] != PEER
        || frame[28..32] != PEER_IP
        || frame[38..42] != LOCAL_IP
    {
        return Err(Error::Peer);
    }
    let arp = EthernetArpFrame {
        sender_mac: LOCAL,
        sender_ip: LOCAL_IP,
        target_mac: PEER,
        target_ip: PEER_IP,
        is_reply: true,
    };
    let mut words = [0; 18];
    if format_tx_frame(&arp.encode_bytes(), &mut words) != Ok(18) {
        return Err(Error::Length);
    }
    Ok(words)
}

// The bench uses only even-sized IPv4 and UDP fields.
fn checksum(data: &[u8], seed: u32) -> u16 {
    let mut sum = seed;
    for &w in data.as_chunks::<2>().0 {
        sum += u16::from_be_bytes(w) as u32;
    }
    while sum > 65535 {
        sum = (sum & 65535) + (sum >> 16);
    }
    !(sum as u16)
}

fn udp(frame: &[u8; 64]) -> Result<[u32; 18], Error> {
    // One fixed-size datagram per minimum Ethernet frame. Only accept
    // unfragmented IPv4, no options, and a checksum on both layers.
    if frame[..6] != LOCAL
        || frame[6..12] != PEER
        || frame[12..15] != [8, 0, 0x45]
        || frame[16..18] != [0, 46]
        || frame[20] & 0xbf != 0
        || frame[21] != 0
        || frame[22] == 0
        || frame[23] != 17
        || frame[26..30] != PEER_IP
        || frame[30..34] != LOCAL_IP
        || frame[34..40] != [0xc0, 0, 0xc0, 1, 0, 26]
        || frame[40..42] == [0, 0]
    {
        return Err(Error::Peer);
    }
    let pseudo = u32::from(!checksum(&frame[26..34], 17 + 26));
    if checksum(&frame[14..34], 0) != 0 || checksum(&frame[34..60], pseudo) != 0 {
        return Err(Error::Integrity);
    }
    let mut bytes = [0; 60];
    bytes.copy_from_slice(&frame[..60]);
    // The address and port swaps preserve both one's complement sums.
    bytes[..12].rotate_left(6);
    bytes[26..34].rotate_left(4);
    bytes[34..38].rotate_left(2);
    bytes[22] = 64;
    bytes[24..26].fill(0);
    let ip_sum = checksum(&bytes[14..34], 0);
    bytes[24..26].copy_from_slice(&ip_sum.to_be_bytes());
    let mut words = [0; 18];
    if format_tx_frame(&bytes, &mut words) != Ok(18) {
        return Err(Error::Length);
    }
    Ok(words)
}

pub async fn respond(bus: &mut Bus<impl Wire>) -> Result<(), Error> {
    // At 60 MHz two Manchester centres are six clocks apart. SBB-02
    // rephases after every accepted centre. Reload 7 admits the next
    // edge at +5..+8, excluding boundary edges at +2..+4. Timer 0
    // independently drives TX at exactly six clocks per bit.
    serve(bus, 1).await
}

pub async fn serve(bus: &mut Bus<impl Wire>, requests: usize) -> Result<(), Error> {
    if requests == 0 {
        return Err(Error::Length);
    }
    run(bus, requests - 1, reply).await
}

/// One ARP handshake followed by a paced sequence of UDP echoes.
pub async fn datagrams(bus: &mut Bus<impl Wire>, count: usize) -> Result<(), Error> {
    if count == 0 {
        return Err(Error::Length);
    }
    run(bus, count, udp).await
}

type Handler = fn(&[u8; 64]) -> Result<[u32; 18], Error>;
async fn run(bus: &mut Bus<impl Wire>, extra: usize, handler: Handler) -> Result<(), Error> {
    exchange(bus, 7).await?;
    for _ in 0..extra {
        configure(bus, &[(0x12, 0x52), (0x1e, 0x3f), (2, 3)]).await?;
        respond_once(bus, handler).await?;
    }
    Ok(())
}

/// Desktop negative control for the original six-clock receive window.
#[cfg(not(target_os = "none"))]
pub async fn reproduce_boundary_loss(bus: &mut Bus<impl Wire>) -> Result<(), Error> {
    exchange(bus, 6).await
}

async fn exchange(bus: &mut Bus<impl Wire>, rx_window: u8) -> Result<(), Error> {
    load(bus, include_str!("../wing60.hex")).await?;
    configure(
        bus,
        &[
            (0x30, 0),
            (0x31, 4),
            (0x38, 0),
            (7, 2),
            (0x18, 2),
            (0x0e, 2),
            (0x10, 0x41),
            (0x11, 0),
            (11, rx_window),
            (12, 0),
            (0x15, 2),
            (0x13, 0),
            (0x12, 0x52),
            (0x20, 0x1f),
            (0x21, 0xb7),
            (0x22, 0x1d),
            (0x23, 0xc1),
            (0x24, 4),
            (0x25, 255),
            (0x26, 255),
            (0x27, 255),
            (0x28, 255),
            (0x29, 0x7b),
            (0x2a, 0xdd),
            (0x2b, 4),
            (0x2c, 0xc7),
            (0x16, 0xab),
            (0x17, 0xaa),
            (0x1e, 0x3f),
            (2, 3),
            (0, 1),
        ],
    )
    .await?;
    respond_once(bus, reply).await
}

async fn respond_once(bus: &mut Bus<impl Wire>, handler: Handler) -> Result<(), Error> {
    let mut received = [EMPTY; 16];
    bus.transport_mut().rx(&mut received).await?;
    bus.write_csr(0x1f, 0xa5).await?;
    let tag = bus.read_rx_tagged().await?;
    let status = RxStatus::from_raw(tag.data);
    if !tag.is_status || status.ucode_flags != 0xa5 || !status.crc_valid || !status.is_ok() {
        return Err(Error::Integrity);
    }
    let mut frame = [0; 64];
    for (bytes, word) in frame.as_chunks_mut::<4>().0.iter_mut().zip(received) {
        if word.is_status {
            return Err(Error::Tag);
        }
        bytes.copy_from_slice(&word.data.to_le_bytes());
    }
    let words = handler(&frame)?;
    configure(bus, &[(0x12, 0), (0x1e, 0), (2, 1)]).await?;
    let stale = bus.read_csr(5).await?;
    bus.write_csr(5, stale).await?;
    bus.transport_mut().tx(&words).await?;
    for _ in 0..128 {
        if bus.read_csr(5).await? & 0x10 != 0 {
            if bus.read_csr(3).await? != 0 {
                return Err(Error::Device);
            }
            return Ok(());
        }
    }
    Err(Error::Timeout)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn exact_peer_only() {
        let request = EthernetArpFrame {
            sender_mac: PEER,
            sender_ip: PEER_IP,
            target_mac: [0; 6],
            target_ip: LOCAL_IP,
            is_reply: false,
        };
        let mut data = [0; 64];
        data[..42].copy_from_slice(&request.encode_bytes());
        data[..6].fill(255);
        assert_eq!(reply(&data).unwrap()[17], 0x6ad935b8);
        for i in [0, 6, 13, 16, 21, 24, 30, 40] {
            data[i] ^= 1;
            assert_eq!(reply(&data), Err(Error::Peer));
            data[i] ^= 1;
        }
    }
}
