//! End-to-End Integration Test: TLS 1.3 + HTTPS over `smoltcp` (`embassy-net` TCP/IP + ARP stack),
//! `EthTxSession` Typestate Machine, `GeneratedHostEndpoint`, `Layer1Driver`, and 10BASE-T Manchester PHY.
//!
//! Includes two tests sharing the identical 7-layer hardware/firmware/protocol stack:
//! 1. `test_e2e_tls13_https_over_smoltcp_and_10baset_local_loopback` (active by default for deterministic offline CI):
//!    Connects through the 10BASE-T Manchester PHY + `smoltcp` to a local `127.0.0.1:0` `rustls::ServerConnection`
//!    (TLS 1.3-only, ECDSA P-256 X.509 certificate chain verified against `TEST_CA_CERT_DER`).
//! 2. `test_e2e_tls13_https_over_smoltcp_and_10baset_to_janestreet_live` (`#[ignore]` + graceful offline skip):
//!    Connects through the 10BASE-T Manchester PHY + `smoltcp` to the live `blog.janestreet.com:443` server
//!    (verified against Mozilla `webpki_roots::TLS_SERVER_ROOTS`). Run explicitly via:
//!    `cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset -- --ignored --nocapture`
//!
//! Set `PROTOSEQ_ETH_RTL=1` after `bash sim/sessions/build.sh` to exchange
//! Ethernet frames through a persistent Verilated core. The collision
//! injection and virtual gateway remain in Rust. Use `PROTOSEQ_ETH_RTL=pio`
//! to execute the Pico TX/RX programs in the pin adapter with ideal DMA.
//!
//! Architecture exercised end-to-end on every packet:
//!   [Layer 7: HTTPS GET /protocol-emulator-asic-competition/]
//!        ↕
//!   [Layer 6: TLS 1.3 (`rustls` TLS 1.3-only + X.509 Certificate Chain Verification)]
//!        ↕
//!   [Layer 4/3: `smoltcp` TCP + IPv4 + ARP state machines (`embassy-net` network engine)]
//!        ↕
//!   [Layer 3 MCU Driver: `EthTxSession` ZST Typestate Machine + `GeneratedHostEndpoint` + `EthernetArpFrame`]
//!        ↕
//!   [Layer 2 Host-Bus: `Layer1Driver<TenBaseTLinkBus>` (`F1` W1C, `F3` `HOST_DREQ` pacing, 33-bit `TaggedWord`)]
//!        ↕
//!   [Layer 1 ASIC PHY: 64-bit `0x55..55D5` Preamble/SFD + 60B Pad + IEEE 802.3 Galois CRC-32 FCS
//!                      + 10BASE-T Differential Manchester Half-Bit Encoder/CDR + `TP_IDL`]
//!        ↕
//!   [Virtual 10BASE-T Gateway (`10.0.2.2` / `02:00:00:00:00:FE`) <-> Target TCP Socket]

use std::collections::VecDeque;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream, ToSocketAddrs};
use std::sync::Arc;
use std::time::Duration;

use futures_lite::future::block_on;
use host_bus::generated_host::{
    EthTxOutcome, EthTxSession, EthernetArpFrame, GeneratedHostEndpoint,
};
use host_bus::{csr, HostBus, HostStatus, Layer1Driver, RxStatus, TaggedWord};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName};
use rustls::{ClientConfig, ClientConnection, RootCertStore, ServerConfig, ServerConnection, StreamOwned};
use smoltcp::iface::{Config as IfaceConfig, Interface, SocketSet};
use smoltcp::phy::{Device, DeviceCapabilities, Medium, RxToken, TxToken};
use smoltcp::socket::tcp::{Socket as TcpSocket, SocketBuffer as TcpSocketBuffer};
use smoltcp::time::Instant as SmolInstant;
use smoltcp::wire::{
    ArpOperation, ArpPacket, ArpRepr, EthernetAddress, EthernetFrame, EthernetProtocol,
    EthernetRepr, IpAddress, IpCidr, IpProtocol, Ipv4Address, Ipv4Packet, Ipv4Repr, TcpControl,
    TcpPacket, TcpRepr, TcpSeqNumber,
};

const MCU_MAC: [u8; 6] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x01];
const GW_MAC: [u8; 6] = [0x02, 0x00, 0x00, 0x00, 0x00, 0xFE];
const MCU_IP: Ipv4Address = Ipv4Address::new(10, 0, 2, 15);
const GW_IP: Ipv4Address = Ipv4Address::new(10, 0, 2, 2);

// Pre-generated ECDSA P-256 Root CA & Server Certificate (`notBefore=2020-01-01`, `notAfter=2049-12-31`,
// `SAN = DNS:blog.janestreet.com, IP:127.0.0.1`) for deterministic offline CI loopback testing.
const TEST_CA_CERT_DER: &[u8] = &[
    0x30, 0x82, 0x01, 0x89, 0x30, 0x82, 0x01, 0x30, 0xa0, 0x03, 0x02, 0x01, 0x02, 0x02, 0x02, 0x10,
    0x00, 0x30, 0x0a, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02, 0x30, 0x2c, 0x31,
    0x2a, 0x30, 0x28, 0x06, 0x03, 0x55, 0x04, 0x03, 0x0c, 0x21, 0x4a, 0x61, 0x6e, 0x65, 0x20, 0x53,
    0x74, 0x72, 0x65, 0x65, 0x74, 0x20, 0x50, 0x72, 0x6f, 0x74, 0x6f, 0x45, 0x6d, 0x75, 0x20, 0x54,
    0x65, 0x73, 0x74, 0x20, 0x52, 0x6f, 0x6f, 0x74, 0x20, 0x43, 0x41, 0x30, 0x1e, 0x17, 0x0d, 0x32,
    0x30, 0x30, 0x31, 0x30, 0x31, 0x30, 0x30, 0x30, 0x30, 0x30, 0x30, 0x5a, 0x17, 0x0d, 0x34, 0x39,
    0x31, 0x32, 0x33, 0x31, 0x32, 0x33, 0x35, 0x39, 0x35, 0x39, 0x5a, 0x30, 0x2c, 0x31, 0x2a, 0x30,
    0x28, 0x06, 0x03, 0x55, 0x04, 0x03, 0x0c, 0x21, 0x4a, 0x61, 0x6e, 0x65, 0x20, 0x53, 0x74, 0x72,
    0x65, 0x65, 0x74, 0x20, 0x50, 0x72, 0x6f, 0x74, 0x6f, 0x45, 0x6d, 0x75, 0x20, 0x54, 0x65, 0x73,
    0x74, 0x20, 0x52, 0x6f, 0x6f, 0x74, 0x20, 0x43, 0x41, 0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a,
    0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07,
    0x03, 0x42, 0x00, 0x04, 0x87, 0x6e, 0xf8, 0x6e, 0x24, 0x50, 0x74, 0x6d, 0x8e, 0xb7, 0x4a, 0xe2,
    0x59, 0x33, 0xb2, 0xba, 0x87, 0x54, 0xe7, 0x23, 0x77, 0x5b, 0x56, 0x1a, 0xdc, 0x3e, 0x0e, 0x08,
    0x50, 0x59, 0xf7, 0xfd, 0x4a, 0xf2, 0x75, 0x76, 0xa4, 0x63, 0x53, 0xd4, 0x7f, 0x49, 0xb5, 0xd8,
    0x35, 0xc2, 0xd1, 0x76, 0x96, 0xa0, 0x83, 0x06, 0x58, 0x64, 0x25, 0x9f, 0xac, 0xfc, 0x3c, 0x4b,
    0x02, 0xcb, 0x72, 0x06, 0xa3, 0x42, 0x30, 0x40, 0x30, 0x0f, 0x06, 0x03, 0x55, 0x1d, 0x13, 0x01,
    0x01, 0xff, 0x04, 0x05, 0x30, 0x03, 0x01, 0x01, 0xff, 0x30, 0x0e, 0x06, 0x03, 0x55, 0x1d, 0x0f,
    0x01, 0x01, 0xff, 0x04, 0x04, 0x03, 0x02, 0x01, 0x06, 0x30, 0x1d, 0x06, 0x03, 0x55, 0x1d, 0x0e,
    0x04, 0x16, 0x04, 0x14, 0xfc, 0x16, 0xa6, 0xf8, 0xa2, 0xd6, 0x22, 0xf2, 0x90, 0xbb, 0x0b, 0x18,
    0x83, 0x55, 0x10, 0x91, 0x97, 0x13, 0xab, 0xab, 0x30, 0x0a, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce,
    0x3d, 0x04, 0x03, 0x02, 0x03, 0x47, 0x00, 0x30, 0x44, 0x02, 0x20, 0x6c, 0xcc, 0xf0, 0xb6, 0x8b,
    0x36, 0xd6, 0xd8, 0x4b, 0x14, 0x45, 0xda, 0x72, 0xff, 0xb0, 0x45, 0x53, 0xb2, 0xd1, 0xbc, 0xfc,
    0x9b, 0xff, 0x14, 0x2f, 0x89, 0x44, 0x1b, 0xb2, 0x0b, 0xe6, 0x82, 0x02, 0x20, 0x0b, 0x51, 0x50,
    0xab, 0x99, 0x1c, 0x32, 0xed, 0x37, 0xca, 0xe6, 0xd3, 0x72, 0x88, 0xa4, 0x49, 0x8c, 0x60, 0xbb,
    0xea, 0x5d, 0x06, 0x1e, 0x83, 0x7d, 0x0c, 0x31, 0x03, 0xb5, 0x8b, 0xbf, 0x2d,
];

const TEST_SERVER_CERT_DER: &[u8] = &[
    0x30, 0x82, 0x01, 0x92, 0x30, 0x82, 0x01, 0x38, 0xa0, 0x03, 0x02, 0x01, 0x02, 0x02, 0x02, 0x10,
    0x01, 0x30, 0x0a, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02, 0x30, 0x2c, 0x31,
    0x2a, 0x30, 0x28, 0x06, 0x03, 0x55, 0x04, 0x03, 0x0c, 0x21, 0x4a, 0x61, 0x6e, 0x65, 0x20, 0x53,
    0x74, 0x72, 0x65, 0x65, 0x74, 0x20, 0x50, 0x72, 0x6f, 0x74, 0x6f, 0x45, 0x6d, 0x75, 0x20, 0x54,
    0x65, 0x73, 0x74, 0x20, 0x52, 0x6f, 0x6f, 0x74, 0x20, 0x43, 0x41, 0x30, 0x1e, 0x17, 0x0d, 0x32,
    0x30, 0x30, 0x31, 0x30, 0x31, 0x30, 0x30, 0x30, 0x30, 0x30, 0x30, 0x5a, 0x17, 0x0d, 0x34, 0x39,
    0x31, 0x32, 0x33, 0x31, 0x32, 0x33, 0x35, 0x39, 0x35, 0x39, 0x5a, 0x30, 0x1e, 0x31, 0x1c, 0x30,
    0x1a, 0x06, 0x03, 0x55, 0x04, 0x03, 0x0c, 0x13, 0x62, 0x6c, 0x6f, 0x67, 0x2e, 0x6a, 0x61, 0x6e,
    0x65, 0x73, 0x74, 0x72, 0x65, 0x65, 0x74, 0x2e, 0x63, 0x6f, 0x6d, 0x30, 0x59, 0x30, 0x13, 0x06,
    0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03,
    0x01, 0x07, 0x03, 0x42, 0x00, 0x04, 0xda, 0x8c, 0xc0, 0x38, 0xde, 0x7a, 0x7d, 0x4a, 0xbc, 0x83,
    0x04, 0x66, 0x93, 0x72, 0xdf, 0xfb, 0x65, 0x8e, 0xdb, 0xd4, 0x82, 0x50, 0x92, 0x94, 0x20, 0x9f,
    0x6c, 0x13, 0x7b, 0x80, 0x57, 0x0a, 0xbd, 0x66, 0x33, 0x45, 0x7d, 0xd3, 0x85, 0xa0, 0xd7, 0xa9,
    0xfb, 0xfb, 0xb7, 0xe9, 0xa9, 0x97, 0x9f, 0x17, 0xe8, 0x71, 0x54, 0x9c, 0xe9, 0x31, 0x23, 0x5d,
    0x11, 0x14, 0x38, 0xa6, 0x2c, 0xfb, 0xa3, 0x58, 0x30, 0x56, 0x30, 0x09, 0x06, 0x03, 0x55, 0x1d,
    0x13, 0x04, 0x02, 0x30, 0x00, 0x30, 0x0e, 0x06, 0x03, 0x55, 0x1d, 0x0f, 0x01, 0x01, 0xff, 0x04,
    0x04, 0x03, 0x02, 0x07, 0x80, 0x30, 0x13, 0x06, 0x03, 0x55, 0x1d, 0x25, 0x04, 0x0c, 0x30, 0x0a,
    0x06, 0x08, 0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01, 0x30, 0x24, 0x06, 0x03, 0x55, 0x1d,
    0x11, 0x04, 0x1d, 0x30, 0x1b, 0x82, 0x13, 0x62, 0x6c, 0x6f, 0x67, 0x2e, 0x6a, 0x61, 0x6e, 0x65,
    0x73, 0x74, 0x72, 0x65, 0x65, 0x74, 0x2e, 0x63, 0x6f, 0x6d, 0x87, 0x04, 0x7f, 0x00, 0x00, 0x01,
    0x30, 0x0a, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02, 0x03, 0x48, 0x00, 0x30,
    0x45, 0x02, 0x21, 0x00, 0x8b, 0x91, 0x5b, 0x38, 0x73, 0x46, 0x6e, 0x7e, 0x68, 0xbe, 0xf1, 0x62,
    0xbe, 0x7d, 0x56, 0x4a, 0xdd, 0x52, 0x5c, 0x66, 0xae, 0x41, 0x78, 0x1e, 0xee, 0xd4, 0xae, 0x85,
    0x01, 0x95, 0x75, 0xf0, 0x02, 0x20, 0x36, 0x43, 0xfa, 0xef, 0xc0, 0x01, 0xb0, 0x5e, 0xb4, 0xed,
    0xf8, 0x65, 0xf4, 0xf2, 0xa4, 0x38, 0xdb, 0x64, 0xf5, 0xda, 0x1e, 0x78, 0x21, 0x6b, 0x87, 0xe1,
    0xc8, 0x5c, 0xea, 0x51, 0xfb, 0x87,
];

const TEST_SERVER_KEY_PKCS8_DER: &[u8] = &[
    0x30, 0x81, 0x87, 0x02, 0x01, 0x00, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02,
    0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x04, 0x6d, 0x30, 0x6b, 0x02,
    0x01, 0x01, 0x04, 0x20, 0x79, 0x14, 0x15, 0x3e, 0xfa, 0x42, 0x34, 0x6b, 0x15, 0xcf, 0x90, 0x02,
    0x44, 0x76, 0xb3, 0x00, 0x58, 0x26, 0x6c, 0xd4, 0x1a, 0x26, 0x3f, 0x8d, 0xf2, 0x39, 0x2e, 0x29,
    0xbb, 0x4e, 0x8c, 0x40, 0xa1, 0x44, 0x03, 0x42, 0x00, 0x04, 0xda, 0x8c, 0xc0, 0x38, 0xde, 0x7a,
    0x7d, 0x4a, 0xbc, 0x83, 0x04, 0x66, 0x93, 0x72, 0xdf, 0xfb, 0x65, 0x8e, 0xdb, 0xd4, 0x82, 0x50,
    0x92, 0x94, 0x20, 0x9f, 0x6c, 0x13, 0x7b, 0x80, 0x57, 0x0a, 0xbd, 0x66, 0x33, 0x45, 0x7d, 0xd3,
    0x85, 0xa0, 0xd7, 0xa9, 0xfb, 0xfb, 0xb7, 0xe9, 0xa9, 0x97, 0x9f, 0x17, 0xe8, 0x71, 0x54, 0x9c,
    0xe9, 0x31, 0x23, 0x5d, 0x11, 0x14, 0x38, 0xa6, 0x2c, 0xfb,
];

// ============================================================================
// 1. Layer 1: SBB-01 IEEE 802.3 CRC-32 FCS & SBB-02 10BASE-T Manchester PHY
// ============================================================================

/// Compute standard IEEE 802.3 Ethernet CRC-32 (poly `0x04C11DB7`, reflected `0xEDB88320`).
fn ieee8023_crc32(data: &[u8]) -> u32 {
    let mut crc: u32 = 0xFFFF_FFFF;
    for &b in data {
        crc ^= b as u32;
        for _ in 0..8 {
            if (crc & 1) != 0 {
                crc = (crc >> 1) ^ 0xEDB8_8320;
            } else {
                crc >>= 1;
            }
        }
    }
    !crc
}

/// Encode pre-formatted TX FIFO words (beginning with `0x5555_5555`, `0xD555_5555` preamble/SFD,
/// followed by word-aligned padded payload AND 4-byte IEEE 802.3 FCS supplied by `format_tx_frame`)
/// into 10BASE-T Manchester half-bits (`0 -> [1,0]`, `1 -> [0,1]`) + 6-half-bit `TP_IDL` delimiter.
/// NOTE: Serializes ALL 32 bits of EVERY word in `tx_fifo_words` with NO payload-length hint,
/// NO software FCS computation, and NO byte truncation — identical to `eth_10baset.pasm` hardware!
fn encode_tx_words_to_10baset_manchester(tx_fifo_words: &[u32]) -> Vec<u8> {
    assert!(
        tx_fifo_words.len() >= 18,
        "10BASE-T TX frame from format_tx_frame must include 2 preamble + >=15 frame + FCS words"
    );
    assert_eq!(tx_fifo_words[0], 0x5555_5555, "Preamble word 0 mismatch");
    assert_eq!(tx_fifo_words[1], 0xD555_5555, "Preamble+SFD word 1 mismatch");

    let mut raw_bytes = Vec::with_capacity(tx_fifo_words.len() * 4);
    for &w in tx_fifo_words {
        raw_bytes.extend_from_slice(&w.to_le_bytes());
    }

    encode_raw_bytes_to_10baset_manchester(&raw_bytes)
}

/// Remote partner / gateway wire encoder: builds preamble/SFD + payload + FCS for inbound RX frames.
fn encode_remote_frame_to_10baset_manchester(eth_frame: &[u8]) -> Vec<u8> {
    let mut padded = eth_frame.to_vec();
    if padded.len() < 60 {
        padded.resize(60, 0);
    }
    let fcs = ieee8023_crc32(&padded);
    let mut raw_bytes = Vec::with_capacity(8 + padded.len() + 4);
    raw_bytes.extend_from_slice(&0x5555_5555u32.to_le_bytes());
    raw_bytes.extend_from_slice(&0xD555_5555u32.to_le_bytes());
    raw_bytes.extend_from_slice(&padded);
    raw_bytes.extend_from_slice(&fcs.to_le_bytes());
    encode_raw_bytes_to_10baset_manchester(&raw_bytes)
}

/// SBB-02 IEEE 802.3 Manchester encoding (LSB-first per byte: 0 -> [1,0], 1 -> [0,1]) + `TP_IDL`.
fn encode_raw_bytes_to_10baset_manchester(raw_bytes: &[u8]) -> Vec<u8> {
    let mut half_bits = Vec::with_capacity(raw_bytes.len() * 16 + 6);
    for &byte in raw_bytes {
        for bit_idx in 0..8 {
            let bit = (byte >> bit_idx) & 1;
            if bit == 0 {
                half_bits.push(1);
                half_bits.push(0);
            } else {
                half_bits.push(0);
                half_bits.push(1);
            }
        }
    }
    // 10BASE-T TP_IDL end-of-frame delimiter (sustained high)
    half_bits.extend_from_slice(&[1, 1, 1, 1, 1, 1]);
    half_bits
}

/// Decode a 10BASE-T Manchester half-bit waveform, hunt for SFD (`0xD5`), strip `TP_IDL`,
/// and verify the SBB-01 IEEE 802.3 CRC-32 FCS.
fn decode_10baset_manchester_wire(half_bits: &[u8]) -> Result<Vec<u8>, &'static str> {
    if half_bits.len() < (8 + 60 + 4) * 16 + 6 {
        return Err("Manchester waveform shorter than 64-byte minimum 10BASE-T frame");
    }
    let mut decoded_bits = Vec::with_capacity(half_bits.len() / 2);
    let mut idx = 0;
    while idx + 1 < half_bits.len() {
        match (half_bits[idx], half_bits[idx + 1]) {
            (1, 0) => decoded_bits.push(0u8),
            (0, 1) => decoded_bits.push(1u8),
            (1, 1) => break, // TP_IDL reached
            _ => return Err("Manchester phase violation"),
        }
        idx += 2;
    }
    if decoded_bits.len() % 8 != 0 {
        return Err("Non-integral byte count before TP_IDL");
    }
    let mut bytes = Vec::with_capacity(decoded_bits.len() / 8);
    for chunk in decoded_bits.chunks_exact(8) {
        let mut b = 0u8;
        for (i, &bit) in chunk.iter().enumerate() {
            b |= bit << i;
        }
        bytes.push(b);
    }
    if bytes.len() < 8 + 60 + 4 || bytes[0..7] != [0x55; 7] || bytes[7] != 0xD5 {
        return Err("Missing 10BASE-T 56-bit preamble + 0xD5 SFD");
    }
    let frame_with_fcs = &bytes[8..];
    let split = frame_with_fcs.len() - 4;
    let payload = &frame_with_fcs[..split];
    let rx_fcs = u32::from_le_bytes(frame_with_fcs[split..].try_into().unwrap());
    if ieee8023_crc32(payload) != rx_fcs {
        return Err("SBB-01 IEEE 802.3 CRC-32 FCS mismatch");
    }
    Ok(payload.to_vec())
}

// ============================================================================
// 2. Full-MTU Streaming HostBus Backing `Layer1Driver` & `GeneratedHostEndpoint`
// ============================================================================

/// Optional persistent Verilator peer. Fail closed if requested but unavailable.
struct RtlPeer {
    child: std::process::Child,
    pico: bool,
}

impl RtlPeer {
    fn from_env() -> Option<Self> {
        use std::process::{Command, Stdio};
        let pico = match std::env::var("PROTOSEQ_ETH_RTL").as_deref() {
            Err(std::env::VarError::NotPresent) | Ok("0") => return None,
            Ok("1") => false,
            Ok("pio") => true,
            _ => panic!("PROTOSEQ_ETH_RTL must be 0, 1 or pio"),
        };
        let script = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../sim/sessions")
            .join(if pico { "pico.py" } else { "ethernet.py" });
        let mut child = Command::new("python3")
            .arg(script)
            .arg("--pipe")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .expect("start the Verilated proto_core peer");
        if pico {
            use host_bus::parallel::{PARALLEL_RX_PROG_DEFAULT, PARALLEL_TX_PROG_DEFAULT};
            let writer = child.stdin.as_mut().unwrap();
            for op in PARALLEL_TX_PROG_DEFAULT
                .into_iter()
                .chain(PARALLEL_RX_PROG_DEFAULT)
            {
                writer.write_all(&op.to_le_bytes()).unwrap();
            }
            eprintln!("Pico transport = simulated parallel_tx / parallel_rx");
        }
        eprintln!("10BASE-T backend = Verilated proto_core");
        Some(Self { child, pico })
    }

    fn transmit(&mut self, words: &[u32]) -> Vec<u8> {
        use host_bus::parallel::encode_tx_word_dma;
        let frame: Vec<u8> = if self.pico {
            words
                .iter()
                .flat_map(|&w| encode_tx_word_dma(w))
                .flat_map(u32::to_le_bytes)
                .collect()
        } else {
            words.iter().flat_map(|w| w.to_le_bytes()).collect()
        };
        self.exchange(b'T', &frame, words.len() * 64 + 6)
    }

    fn exchange(&mut self, op: u8, input: &[u8], expected: usize) -> Vec<u8> {
        let writer = self.child.stdin.as_mut().unwrap();
        writer.write_all(&[op]).unwrap();
        writer
            .write_all(&(input.len() as u32).to_le_bytes())
            .unwrap();
        writer.write_all(input).unwrap();
        writer.flush().unwrap();
        let reader = self.child.stdout.as_mut().unwrap();
        let mut length = [0; 4];
        reader
            .read_exact(&mut length)
            .expect("RTL peer exited before reply");
        assert_eq!(u32::from_le_bytes(length) as usize, expected);
        let mut reply = vec![0; expected];
        reader.read_exact(&mut reply).unwrap();
        reply
    }
}

impl Drop for RtlPeer {
    fn drop(&mut self) {
        self.child.stdin.take();
        let status = self.child.wait();
        if !std::thread::panicking() {
            assert!(status.expect("wait for the RTL peer").success());
        }
    }
}

struct TenBaseTLinkBus {
    rtl: Option<RtlPeer>,
    csrs: [u8; 128],
    status: HostStatus,
    irq_since_read: u8,
    tx_words: Vec<u32>,
    tx_unpaced_writes: usize,
    rx_queue: VecDeque<TaggedWord>,
}

impl TenBaseTLinkBus {
    fn new() -> Self {
        let mut csrs = [0u8; 128];
        csrs[csr::CSR_CHIP_ID_REV as usize] = 0x53;
        Self {
            csrs,
            rtl: RtlPeer::from_env(),
            status: HostStatus::default(),
            irq_since_read: 0,
            tx_words: Vec::new(),
            tx_unpaced_writes: 0,
            rx_queue: VecDeque::new(),
        }
    }

    /// Encode an inbound Ethernet frame into Manchester 10BASE-T + CRC-32 FCS, decode it through
    /// the SBB-02/SBB-01 PHY model, and push the resulting 32-bit words + 33rd-bit `RxStatus`
    /// word into the ASIC RX FIFO queue.
    fn inject_inbound_ethernet_frame_via_10baset_phy(&mut self, eth_frame: &[u8]) {
        if let Some(rtl) = &mut self.rtl {
            // The partner pads before computing FCS. The RTL returns the
            // received words (including FCS) followed by the actual status.
            let mut padded = eth_frame.to_vec();
            padded.resize(eth_frame.len().max(60).next_multiple_of(4), 0);
            let wire = encode_remote_frame_to_10baset_manchester(&padded);
            let raw = rtl.exchange(b'R', &wire, padded.len() + 8);
            let (body, trailer) = raw.split_at(padded.len());
            assert_eq!(body, padded);
            assert_eq!(trailer[..4], ieee8023_crc32(body).to_le_bytes());
            for chunk in body.chunks_exact(4) {
                self.rx_queue.push_back(TaggedWord::data(u32::from_le_bytes(
                    chunk.try_into().unwrap(),
                )));
            }
            self.rx_queue
                .push_back(TaggedWord::status(u32::from_le_bytes(
                    trailer[4..].try_into().unwrap(),
                )));
            return;
        }
        let manchester = encode_remote_frame_to_10baset_manchester(eth_frame);
        let verified_payload =
            decode_10baset_manchester_wire(&manchester).expect("Inbound 10BASE-T Manchester/CRC32 OK");

        for chunk in verified_payload.chunks(4) {
            let mut b = [0u8; 4];
            b[..chunk.len()].copy_from_slice(chunk);
            self.rx_queue
                .push_back(TaggedWord::data(u32::from_le_bytes(b)));
        }
        let rem_bits = ((verified_payload.len() % 4) * 8) as u8;
        let st = RxStatus {
            crc_valid: true,
            rx_frame_done: true,
            last_word_bits: if rem_bits == 0 { 32 } else { rem_bits },
            ucode_flags: 0x10,
            ..Default::default()
        };
        self.rx_queue.push_back(TaggedWord::status(st.to_raw()));
    }
}

impl HostBus for TenBaseTLinkBus {
    type Error = ();

    async fn read_csr(&mut self, addr: u8) -> Result<u8, Self::Error> {
        let idx = (addr & 0x7F) as usize;
        if (addr & 0x7F) == csr::CSR_IRQ_STATUS {
            self.irq_since_read = 0;
        }
        Ok(self.csrs[idx])
    }

    async fn write_csr(&mut self, addr: u8, val: u8) -> Result<(), Self::Error> {
        let idx = (addr & 0x7F) as usize;
        if (addr & 0x7F) == csr::CSR_IRQ_STATUS {
            let clearable = val & !self.irq_since_read;
            self.csrs[idx] &= !clearable;
        } else {
            self.csrs[idx] = val;
        }
        Ok(())
    }

    async fn query_status(&mut self) -> Result<HostStatus, Self::Error> {
        let dma = self.csrs[csr::CSR_DMA_CTRL as usize];
        let rx_flow = (dma & csr::DmaCtrl::DMA_EN != 0) && (dma & csr::DmaCtrl::DIR_RX != 0);
        let mut st = self.status;
        if rx_flow {
            st.dreq = !self.rx_queue.is_empty();
        } else {
            st.dreq = true;
        }
        Ok(st)
    }

    async fn write_microcode_word(&mut self, _pc: u8, _word: u64) -> Result<(), Self::Error> {
        Ok(())
    }

    async fn write_tx_fifo(&mut self, word: u32) -> Result<(), Self::Error> {
        let dma_ctrl = self.csrs[csr::CSR_DMA_CTRL as usize];
        let tx_flow_en = (dma_ctrl & csr::DmaCtrl::DMA_EN) != 0
            && (dma_ctrl & csr::DmaCtrl::DIR_RX) == 0;
        if !tx_flow_en {
            self.tx_unpaced_writes += 1;
        }
        self.tx_words.push(word);
        Ok(())
    }

    async fn read_rx_fifo(&mut self) -> Result<u32, Self::Error> {
        let dma_ctrl = self.csrs[csr::CSR_DMA_CTRL as usize];
        assert!(
            (dma_ctrl & csr::DmaCtrl::DMA_EN) != 0 && (dma_ctrl & csr::DmaCtrl::DIR_RX) != 0,
            "HostBus direction contract violated: RX read while CSR_DMA_CTRL=0x{:02X} (DIR_RX=0)",
            dma_ctrl
        );
        Ok(self.rx_queue.pop_front().unwrap_or_default().data)
    }

    async fn read_rx_tagged(&mut self) -> Result<TaggedWord, Self::Error> {
        let dma_ctrl = self.csrs[csr::CSR_DMA_CTRL as usize];
        assert!(
            (dma_ctrl & csr::DmaCtrl::DMA_EN) != 0 && (dma_ctrl & csr::DmaCtrl::DIR_RX) != 0,
            "HostBus direction contract violated: read_rx_tagged while CSR_DMA_CTRL=0x{:02X} (DIR_RX=0)",
            dma_ctrl
        );
        self.rx_queue.pop_front().ok_or(())
    }
}

// ============================================================================
// 3. `smoltcp::phy::Device` Driving `EthTxSession` + `GeneratedHostEndpoint`
//    + User-Space NAT Bridge to Target TCP Endpoint
// ============================================================================

struct TenBaseTAsicDevice {
    ep: GeneratedHostEndpoint<TenBaseTLinkBus>,
    rx_frames: VecDeque<Vec<u8>>,
    remote_ip: Ipv4Address,
    remote_port: u16,
    tcp_stream: Option<TcpStream>,
    gw_seq: u32,
    gw_ack: u32,
    client_port: u16,
    injected_first_syn_collision: bool,
    pub total_10baset_tx_frames: usize,
    pub total_10baset_rx_frames: usize,
    pub total_manchester_half_bits: usize,
    pub arp_resolved: bool,
    pub collision_backoff_exercised: bool,
}

impl TenBaseTAsicDevice {
    fn new(remote_ip: Ipv4Address, remote_port: u16) -> Self {
        let bus = TenBaseTLinkBus::new();
        let driver = Layer1Driver::new(bus);
        let mut ep = GeneratedHostEndpoint::new(driver, MCU_MAC);
        block_on(ep.driver.init()).expect("Layer1Driver init");

        Self {
            ep,
            rx_frames: VecDeque::new(),
            remote_ip,
            remote_port,
            tcp_stream: None,
            gw_seq: 0x5000_0000,
            gw_ack: 0,
            client_port: 0,
            injected_first_syn_collision: false,
            total_10baset_tx_frames: 0,
            total_10baset_rx_frames: 0,
            total_manchester_half_bits: 0,
            arp_resolved: false,
            collision_backoff_exercised: false,
        }
    }

    /// Transmit an Ethernet frame from `smoltcp` through `EthTxSession` -> `GeneratedHostEndpoint`
    /// -> `Layer1Driver` -> 10BASE-T Manchester encoder/decoder + IEEE 802.3 CRC-32 FCS,
    /// and process it at the virtual 10BASE-T gateway connected to the target TCP endpoint.
    fn transmit_ethernet_via_asic(&mut self, eth_frame: &[u8]) {
        let mut scratch = [0u32; 512];
        self.ep.driver.bus_mut().tx_words.clear();

        // Exercise CSMA/CD collision + truncated binary exponential backoff typestate on first TCP SYN!
        let mut sess = EthTxSession::new(&mut self.ep);
        let mut aborted_words = 0usize;
        let is_tcp_syn = eth_frame.len() >= 34 && eth_frame[12..14] == [0x08, 0x00] && !self.injected_first_syn_collision;
        if is_tcp_syn {
            self.injected_first_syn_collision = true;
            let in_flight = block_on(sess.start_tx(eth_frame, &mut scratch)).expect("first TX attempt");
            match in_flight.resolve_outcome(true) {
                EthTxOutcome::Collided(backoff_req) => {
                    let (delay_ns, idle_sess) = backoff_req
                        .apply_backoff(1)
                        .expect("IEEE 802.3 binary exponential backoff");
                    assert_eq!(delay_ns, 51_200, "Slot 1 backoff @ 10 Mbit/s = 51.2 us (512 bit times)");
                    assert_eq!(idle_sess.next_attempt(), 2, "Retry attempt must advance to 2");
                    self.collision_backoff_exercised = true;
                    // Count aborted TX words emitted during collision attempt so we slice the clean retry frame below
                    aborted_words = (8 + ((eth_frame.len().max(60) + 3) & !3) + 4) / 4;
                    sess = idle_sess;
                }
                EthTxOutcome::Sent(_) => unreachable!(),
            }
        }

        // Normal clean transmission through `EthTxSession`: EthIdle -> EthInFlight -> Sent(EthIdle)
        let in_flight = block_on(sess.start_tx(eth_frame, &mut scratch)).expect("EthTxSession::start_tx");
        match in_flight.resolve_outcome(false) {
            EthTxOutcome::Sent(_idle) => {}
            EthTxOutcome::Collided(_) => unreachable!(),
        }
        assert_eq!(
            self.ep.driver.bus().tx_unpaced_writes,
            0,
            "TLA+ F3: all TX FIFO writes must be HOST_DREQ-paced"
        );

        // Encode ALL `tx_words` (zero length hint, zero truncation) into Manchester wire & verify FCS
        let bus = self.ep.driver.bus_mut();
        let tx_words = &bus.tx_words[aborted_words..];
        let manchester = if let Some(rtl) = &mut bus.rtl {
            let measured = rtl.transmit(tx_words);
            assert_eq!(measured, encode_tx_words_to_10baset_manchester(tx_words));
            measured
        } else {
            encode_tx_words_to_10baset_manchester(tx_words)
        };
        self.total_manchester_half_bits += manchester.len();
        let wire_decoded = decode_10baset_manchester_wire(&manchester)
            .expect("10BASE-T Manchester + CRC-32 decode at gateway");
        self.total_10baset_tx_frames += 1;

        self.gateway_handle_wire_frame(&wire_decoded);
    }

    /// Virtual 10BASE-T Gateway: handles ARP via `EthernetArpFrame` and NAT-bridges IPv4/TCP
    /// to the target `TcpStream`.
    fn gateway_handle_wire_frame(&mut self, wire_bytes: &[u8]) {
        let eth = EthernetFrame::new_checked(wire_bytes).expect("valid Ethernet II frame");
        match eth.ethertype() {
            EthernetProtocol::Arp => {
                let arp_pkt = ArpPacket::new_checked(eth.payload()).expect("valid ARP packet");
                let arp_repr = ArpRepr::parse(&arp_pkt).expect("valid ARP repr");
                if let ArpRepr::EthernetIpv4 {
                    operation: ArpOperation::Request,
                    source_hardware_addr,
                    source_protocol_addr,
                    target_protocol_addr,
                    ..
                } = arp_repr
                {
                    if target_protocol_addr == GW_IP {
                        // Use our generated `EthernetArpFrame` zero-copy codec to build the ARP Reply!
                        let arp_reply = EthernetArpFrame {
                            sender_mac: GW_MAC,
                            sender_ip: GW_IP.octets(),
                            target_mac: source_hardware_addr.0,
                            target_ip: source_protocol_addr.octets(),
                            is_reply: true,
                        };
                        let reply_bytes = arp_reply.encode_bytes();
                        self.enqueue_inbound_via_asic(&reply_bytes);
                        self.arp_resolved = true;
                    }
                }
            }
            EthernetProtocol::Ipv4 => {
                let ipv4_pkt = Ipv4Packet::new_checked(eth.payload()).expect("valid IPv4 packet");
                if ipv4_pkt.next_header() != IpProtocol::Tcp {
                    return;
                }
                let dst_ip = ipv4_pkt.dst_addr();
                if dst_ip != self.remote_ip {
                    return;
                }
                let tcp_pkt = TcpPacket::new_checked(ipv4_pkt.payload()).expect("valid TCP segment");
                let seg_seq = tcp_pkt.seq_number().0 as u32;
                let payload = tcp_pkt.payload();

                if tcp_pkt.syn() && !tcp_pkt.ack() {
                    self.client_port = tcp_pkt.src_port();
                    self.gw_ack = seg_seq.wrapping_add(1);

                    // Open real OS TCP connection to the target server (`127.0.0.1:<port>` or `blog.janestreet.com:443`)!
                    let o = self.remote_ip.octets();
                    let sock_addr = std::net::SocketAddr::from((o, self.remote_port));
                    let stream = TcpStream::connect_timeout(&sock_addr, Duration::from_secs(10))
                        .expect("TCP connection to target host");
                    stream.set_nodelay(true).unwrap();
                    stream.set_nonblocking(true).unwrap();
                    self.tcp_stream = Some(stream);

                    // Send SYN-ACK back through 10BASE-T PHY -> ASIC RX FIFO
                    self.send_gateway_tcp_segment(TcpControl::Syn, &[]);
                    self.gw_seq = self.gw_seq.wrapping_add(1);
                } else {
                    if !payload.is_empty() {
                        let expected_seq = self.gw_ack;
                        if seg_seq == expected_seq {
                            self.gw_ack = self.gw_ack.wrapping_add(payload.len() as u32);
                            if let Some(stream) = self.tcp_stream.as_mut() {
                                stream
                                    .write_all(payload)
                                    .expect("Forward TCP payload to target socket");
                                stream.flush().unwrap();
                            }
                        }
                        // Send TCP ACK for client payload
                        self.send_gateway_tcp_segment(TcpControl::None, &[]);
                    }
                    if tcp_pkt.fin() {
                        self.gw_ack = self.gw_ack.wrapping_add(1);
                        self.send_gateway_tcp_segment(TcpControl::Fin, &[]);
                        self.gw_seq = self.gw_seq.wrapping_add(1);
                    }
                }
            }
            _ => {}
        }
    }

    /// Poll the target `TcpStream` for incoming TLS 1.3 records and segment them into
    /// 10BASE-T Ethernet frames (<= 1024B TCP MSS) fed through the ASIC RX FIFO!
    fn poll_target_socket(&mut self) {
        if self.rx_frames.len() >= 8 {
            return;
        }
        let mut buf = [0u8; 1024];
        for _ in 0..4 {
            let n = match self.tcp_stream.as_mut() {
                Some(s) => match s.read(&mut buf) {
                    Ok(0) => break,
                    Ok(n) => n,
                    Err(ref e)
                        if e.kind() == std::io::ErrorKind::WouldBlock
                            || e.kind() == std::io::ErrorKind::TimedOut =>
                    {
                        break
                    }
                    Err(_) => break,
                },
                None => break,
            };
            self.send_gateway_tcp_segment(TcpControl::None, &buf[..n]);
            self.gw_seq = self.gw_seq.wrapping_add(n as u32);
        }
    }

    fn send_gateway_tcp_segment(&mut self, control: TcpControl, payload: &[u8]) {
        let tcp_repr = TcpRepr {
            src_port: self.remote_port,
            dst_port: self.client_port,
            control,
            seq_number: TcpSeqNumber(self.gw_seq as i32),
            ack_number: Some(TcpSeqNumber(self.gw_ack as i32)),
            window_len: 65535,
            window_scale: None,
            max_seg_size: if control == TcpControl::Syn {
                Some(1200)
            } else {
                None
            },
            sack_permitted: false,
            sack_ranges: [None, None, None],
            timestamp: None,
            payload,
        };
        let ip_repr = Ipv4Repr {
            src_addr: self.remote_ip,
            dst_addr: MCU_IP,
            next_header: IpProtocol::Tcp,
            payload_len: tcp_repr.buffer_len(),
            hop_limit: 64,
        };
        let eth_repr = EthernetRepr {
            src_addr: EthernetAddress(GW_MAC),
            dst_addr: EthernetAddress(MCU_MAC),
            ethertype: EthernetProtocol::Ipv4,
        };

        let total_len = eth_repr.buffer_len() + ip_repr.buffer_len() + tcp_repr.buffer_len();
        let mut frame = vec![0u8; total_len];
        let mut eth_pkt = EthernetFrame::new_unchecked(&mut frame);
        eth_repr.emit(&mut eth_pkt);
        let mut ip_pkt = Ipv4Packet::new_unchecked(eth_pkt.payload_mut());
        ip_repr.emit(&mut ip_pkt, &smoltcp::phy::ChecksumCapabilities::default());
        let mut tcp_pkt = TcpPacket::new_unchecked(ip_pkt.payload_mut());
        tcp_repr.emit(
            &mut tcp_pkt,
            &ip_repr.src_addr.into(),
            &ip_repr.dst_addr.into(),
            &smoltcp::phy::ChecksumCapabilities::default(),
        );

        self.enqueue_inbound_via_asic(&frame);
    }

    /// Pass an inbound Ethernet frame through the 10BASE-T Manchester PHY + CRC-32 FCS,
    /// push into `TenBaseTLinkBus`, and read it back via `GeneratedHostEndpoint::receive_frame`
    /// (verifying Layer-1 `RxStatus.crc_valid` and destination MAC filtering).
    fn enqueue_inbound_via_asic(&mut self, eth_frame: &[u8]) {
        let actual_len = eth_frame.len().max(60);
        self.ep
            .driver
            .bus_mut()
            .inject_inbound_ethernet_frame_via_10baset_phy(eth_frame);

        let mut rx_words = [0u32; 512];
        let (n_words, status) = block_on(self.ep.receive_frame(&mut rx_words))
            .expect("GeneratedHostEndpoint::receive_frame verified CRC-32 & MAC filter");
        assert!(status.crc_valid, "Hardware SBB-01 CRC-32 must be valid");
        if self.ep.driver.bus().rtl.is_some() {
            // Auto-push clears the per-word done bit. The explicit frame-end
            // snapshot follows the last FIFO word and the FCS on this path.
            assert_eq!(status.ucode_flags, 0xa5);
            assert!(status.is_ok());
            assert_eq!(status.last_word_bits, 32);
            assert_eq!(n_words, actual_len.div_ceil(4));
        } else {
            assert!(status.rx_frame_done, "Layer-1 rx_frame_done must be set");
        }

        let mut bytes = Vec::with_capacity(n_words * 4);
        for &w in &rx_words[..n_words] {
            bytes.extend_from_slice(&w.to_le_bytes());
        }
        bytes.truncate(actual_len);
        self.total_10baset_rx_frames += 1;
        self.rx_frames.push_back(bytes);
    }
}

struct AsicRxToken(Vec<u8>);
impl RxToken for AsicRxToken {
    fn consume<R, F>(self, f: F) -> R
    where
        F: FnOnce(&[u8]) -> R,
    {
        f(&self.0)
    }
}

struct AsicTxToken<'a>(&'a mut TenBaseTAsicDevice);
impl<'a> TxToken for AsicTxToken<'a> {
    fn consume<R, F>(self, len: usize, f: F) -> R
    where
        F: FnOnce(&mut [u8]) -> R,
    {
        let mut buf = vec![0u8; len];
        let res = f(&mut buf);
        self.0.transmit_ethernet_via_asic(&buf);
        res
    }
}

impl Device for TenBaseTAsicDevice {
    type RxToken<'a> = AsicRxToken;
    type TxToken<'a> = AsicTxToken<'a>;

    fn receive(&mut self, _timestamp: SmolInstant) -> Option<(Self::RxToken<'_>, Self::TxToken<'_>)> {
        self.poll_target_socket();
        let frame = self.rx_frames.pop_front()?;
        Some((AsicRxToken(frame), AsicTxToken(self)))
    }

    fn transmit(&mut self, _timestamp: SmolInstant) -> Option<Self::TxToken<'_>> {
        Some(AsicTxToken(self))
    }

    fn capabilities(&self) -> DeviceCapabilities {
        let mut caps = DeviceCapabilities::default();
        caps.medium = Medium::Ethernet;
        caps.max_transmission_unit = 1512;
        caps
    }
}

// ============================================================================
// 4. Shared 7-Layer Runner (`smoltcp` + `rustls` TLS 1.3 + 10BASE-T PHY)
// ============================================================================

fn run_e2e_tls13_https_over_10baset(
    label: &str,
    host_sni: &'static str,
    remote_ip: Ipv4Address,
    remote_port: u16,
    root_store: RootCertStore,
) {
    // 1. Initialize our 10BASE-T ASIC PHY + Layer-1/Layer-3 Endpoint & `smoltcp` Interface
    let mut device = TenBaseTAsicDevice::new(remote_ip, remote_port);
    let mut iface_cfg = IfaceConfig::new(EthernetAddress(MCU_MAC).into());
    iface_cfg.random_seed = 0xCAFE_BABE_1234_5678;
    let mut iface = Interface::new(iface_cfg, &mut device, SmolInstant::from_millis(0));
    iface.update_ip_addrs(|addrs| {
        addrs.push(IpCidr::new(IpAddress::Ipv4(MCU_IP), 24)).unwrap();
    });
    iface
        .routes_mut()
        .add_default_ipv4_route(GW_IP)
        .expect("add default gateway route 10.0.2.2");

    let tcp_rx_buf = TcpSocketBuffer::new(vec![0u8; 65536]);
    let tcp_tx_buf = TcpSocketBuffer::new(vec![0u8; 65536]);
    let mut tcp_socket = TcpSocket::new(tcp_rx_buf, tcp_tx_buf);
    let mut sockets = SocketSet::new(vec![]);

    // 2. Initiate TCP connection from `smoltcp` (triggers ARP Request -> ARP Reply -> TCP SYN)
    let cx = iface.context();
    tcp_socket
        .connect(cx, (IpAddress::Ipv4(remote_ip), remote_port), 49152)
        .expect("smoltcp tcp connect");
    let tcp_handle = sockets.add(tcp_socket);

    // 3. Configure `rustls` strictly for **TLS 1.3 ONLY**
    let tls_config = ClientConfig::builder_with_protocol_versions(&[&rustls::version::TLS13])
        .with_root_certificates(root_store)
        .with_no_client_auth();
    let server_name = ServerName::try_from(host_sni).unwrap().to_owned();
    let mut tls_conn =
        ClientConnection::new(Arc::new(tls_config), server_name).expect("TLS 1.3 ClientConnection");

    let http_req = concat!(
        "GET /protocol-emulator-asic-competition/ HTTP/1.1\r\n",
        "Host: blog.janestreet.com\r\n",
        "User-Agent: JaneStreet-ProtoEmu-ASIC-10BASET/1.0\r\n",
        "Accept: text/html\r\n",
        "Connection: close\r\n\r\n"
    );
    let mut http_req_sent = false;
    let mut decrypted_response = Vec::new();
    let mut now_ms: i64 = 0;

    // 4. Drive `smoltcp` + `rustls` TLS 1.3 state machines over the 10BASE-T Manchester link
    for _step in 0..400 {
        now_ms += 10;
        let timestamp = SmolInstant::from_millis(now_ms);
        iface.poll(timestamp, &mut device, &mut sockets);

        let sock = sockets.get_mut::<TcpSocket>(tcp_handle);
        while sock.can_recv() {
            sock.recv(|data| {
                let mut rd: &[u8] = data;
                let n = tls_conn.read_tls(&mut rd).unwrap_or(0);
                tls_conn
                    .process_new_packets()
                    .expect("TLS 1.3 certificate & record verification");
                (n, ())
            })
            .unwrap();

            let mut plain_buf = [0u8; 4096];
            while let Ok(n) = tls_conn.reader().read(&mut plain_buf) {
                if n == 0 {
                    break;
                }
                decrypted_response.extend_from_slice(&plain_buf[..n]);
            }
        }

        if sock.may_send() {
            if !http_req_sent && !tls_conn.is_handshaking() {
                tls_conn
                    .writer()
                    .write_all(http_req.as_bytes())
                    .expect("queue HTTPS GET in TLS 1.3 session");
                http_req_sent = true;
            }
            while tls_conn.wants_write() && sock.can_send() {
                let mut tls_out = Vec::new();
                tls_conn.write_tls(&mut tls_out).unwrap();
                if tls_out.is_empty() {
                    break;
                }
                let sent = sock.send_slice(&tls_out).unwrap();
                assert_eq!(sent, tls_out.len());
            }
        }

        if decrypted_response.len() >= 256
            && String::from_utf8_lossy(&decrypted_response)
                .contains("Protocol Emulator ASIC Competition")
        {
            break;
        }
        if device.rx_frames.is_empty() {
            std::thread::sleep(Duration::from_millis(2));
        }
    }

    let body_str = String::from_utf8_lossy(&decrypted_response);
    println!(
        "[E2E TLS 1.3 / 10BASE-T ({})] Negotiated {:?} ({:?}) with {} ({}:{}) | TX={} frames, RX={} frames, Manchester half-bits={} | Decrypted HTTP bytes={}",
        label,
        tls_conn.protocol_version(),
        tls_conn.negotiated_cipher_suite().map(|c| c.suite()),
        host_sni,
        remote_ip,
        remote_port,
        device.total_10baset_tx_frames,
        device.total_10baset_rx_frames,
        device.total_manchester_half_bits,
        decrypted_response.len()
    );

    assert!(device.arp_resolved, "ARP must be resolved via EthernetArpFrame codec");
    assert!(
        device.collision_backoff_exercised,
        "CSMA/CD collision & binary exponential backoff typestate must be exercised"
    );
    assert_eq!(
        tls_conn.protocol_version(),
        Some(rustls::ProtocolVersion::TLSv1_3),
        "Must negotiate TLS 1.3"
    );
    assert!(
        body_str.starts_with("HTTP/1.1 200 OK"),
        "Expected HTTP/1.1 200 OK, got: {:?}",
        &body_str[..body_str.len().min(120)]
    );
    assert!(
        body_str.contains("Jane Street") && body_str.to_lowercase().contains("protocol emulator"),
        "Decrypted TLS 1.3 payload must contain Jane Street Protocol Emulator page content"
    );
}

// ============================================================================
// 5. Test 1 (Active by Default): Deterministic Local Loopback TLS 1.3 CI Test
// ============================================================================

#[test]
fn test_e2e_tls13_https_over_smoltcp_and_10baset_local_loopback() {
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind local loopback TCP listener");
    let local_port = listener.local_addr().unwrap().port();

    // Spawn a deterministic local TLS 1.3 HTTPS server using `rustls::ServerConnection`
    let server_thread = std::thread::spawn(move || {
        let cert_chain = vec![CertificateDer::from(TEST_SERVER_CERT_DER.to_vec())];
        let priv_key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(TEST_SERVER_KEY_PKCS8_DER.to_vec()));
        let srv_cfg = ServerConfig::builder_with_protocol_versions(&[&rustls::version::TLS13])
            .with_no_client_auth()
            .with_single_cert(cert_chain, priv_key)
            .expect("valid P-256 TLS 1.3 ServerConfig");

        let (tcp_stream, _) = listener.accept().expect("accept loopback TCP connection");
        tcp_stream
            .set_read_timeout(Some(Duration::from_secs(5)))
            .unwrap();
        tcp_stream
            .set_write_timeout(Some(Duration::from_secs(5)))
            .unwrap();
        let srv_conn = ServerConnection::new(Arc::new(srv_cfg)).expect("TLS 1.3 ServerConnection");
        let mut tls_stream = StreamOwned::new(srv_conn, tcp_stream);

        let mut req_buf = [0u8; 1024];
        let mut req_accum = Vec::new();
        while !req_accum.windows(4).any(|w| w == b"\r\n\r\n") {
            let n = tls_stream.read(&mut req_buf).expect("read HTTPS request");
            if n == 0 {
                break;
            }
            req_accum.extend_from_slice(&req_buf[..n]);
        }
        let req_str = String::from_utf8_lossy(&req_accum);
        assert!(
            req_str.starts_with("GET /protocol-emulator-asic-competition/ HTTP/1.1"),
            "Unexpected HTTP request line: {}",
            req_str
        );

        let html_body = concat!(
            "<!DOCTYPE html><html><head><title>Jane Street Protocol Emulator ASIC Competition</title></head>",
            "<body><h1>Jane Street Protocol Emulator ASIC Competition</h1>",
            "<p>Verified end-to-end over 10BASE-T Manchester PHY, SBB-01 IEEE 802.3 CRC-32 FCS, ",
            "Layer1Driver, EthTxSession Typestate, smoltcp TCP/IPv4/ARP, and rustls TLS 1.3.</p></body></html>\n"
        );
        let http_resp = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
            html_body.len(),
            html_body
        );
        tls_stream
            .write_all(http_resp.as_bytes())
            .expect("write TLS 1.3 HTTPS response");
        tls_stream.flush().expect("flush TLS 1.3 HTTPS response");
        tls_stream.conn.send_close_notify();
        let _ = tls_stream.flush();
    });

    let mut root_store = RootCertStore::empty();
    root_store
        .add(CertificateDer::from(TEST_CA_CERT_DER.to_vec()))
        .expect("add TEST_CA_CERT_DER to RootCertStore");

    run_e2e_tls13_https_over_10baset(
        "LOCAL-LOOPBACK-CI",
        "blog.janestreet.com",
        Ipv4Address::new(127, 0, 0, 1),
        local_port,
        root_store,
    );

    server_thread.join().expect("local TLS 1.3 server thread completed cleanly");
}

// ============================================================================
// 6. Test 2 (`#[ignore]` + Graceful Offline Skip): Live Internet Target Test
// ============================================================================

#[test]
#[ignore = "live internet test to blog.janestreet.com:443; run explicitly via: cargo test --test e2e_tls13_10baset -- --ignored --nocapture"]
fn test_e2e_tls13_https_over_smoltcp_and_10baset_to_janestreet_live() {
    let host = "blog.janestreet.com";
    let port = 443u16;

    // 1. Resolve live IPv4 address of `blog.janestreet.com:443` (skip gracefully if offline)
    let remote_sock = match (host, port).to_socket_addrs() {
        Ok(mut iter) => match iter.find(|a| a.is_ipv4()) {
            Some(addr) => addr,
            None => {
                eprintln!("[SKIP] No IPv4 address resolved for {}:{} — skipping live test", host, port);
                return;
            }
        },
        Err(e) => {
            eprintln!("[SKIP] Offline or DNS unavailable for {}:{} ({}) — skipping live test", host, port, e);
            return;
        }
    };

    // 2. Verify outbound TCP reachability before starting the full emulation loop (skip gracefully if unreachable)
    if let Err(e) = TcpStream::connect_timeout(&remote_sock, Duration::from_secs(5)) {
        eprintln!(
            "[SKIP] Live target {} ({}) unreachable ({}) — skipping live test",
            host, remote_sock, e
        );
        return;
    }

    let remote_ip = match remote_sock.ip() {
        std::net::IpAddr::V4(v4) => Ipv4Address::from_octets(v4.octets()),
        _ => unreachable!(),
    };

    let mut root_store = RootCertStore::empty();
    root_store.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());

    run_e2e_tls13_https_over_10baset("LIVE-INTERNET", host, remote_ip, port, root_store);
}

#[test]
fn test_ethernet_unaligned_61_62_63_byte_frames_fcs_without_truncation() {
    use host_bus::generated_host::format_tx_frame;
    use smoltcp::phy::ChecksumCapabilities;

    for tcp_payload_len in [7usize, 8, 9, 10] {
        // 14B Ethernet II + 20B IPv4 + 20B TCP + 7..10B payload = 61, 62, 63, 64B Ethernet frames!
        let tcp_payload: Vec<u8> = (0..tcp_payload_len).map(|i| 0xA0u8 + i as u8).collect();
        let tcp_repr = TcpRepr {
            src_port: 49152,
            dst_port: 443,
            control: TcpControl::None,
            seq_number: TcpSeqNumber(1000),
            ack_number: Some(TcpSeqNumber(2000)),
            window_len: 16384,
            window_scale: None,
            max_seg_size: None,
            sack_permitted: false,
            sack_ranges: [None, None, None],
            timestamp: None,
            payload: &tcp_payload,
        };
        let ip_repr = Ipv4Repr {
            src_addr: MCU_IP,
            dst_addr: GW_IP,
            next_header: IpProtocol::Tcp,
            payload_len: tcp_repr.buffer_len(),
            hop_limit: 64,
        };
        let eth_repr = EthernetRepr {
            src_addr: EthernetAddress(MCU_MAC),
            dst_addr: EthernetAddress(GW_MAC),
            ethertype: EthernetProtocol::Ipv4,
        };
        let frame_len = eth_repr.buffer_len() + ip_repr.buffer_len() + tcp_repr.buffer_len();
        assert_eq!(frame_len, 54 + tcp_payload_len);

        let mut frame = vec![0u8; frame_len];
        let mut eth_pkt = EthernetFrame::new_unchecked(&mut frame);
        eth_repr.emit(&mut eth_pkt);
        let mut ip_pkt = Ipv4Packet::new_unchecked(eth_pkt.payload_mut());
        ip_repr.emit(&mut ip_pkt, &ChecksumCapabilities::default());
        let mut tcp_pkt = TcpPacket::new_unchecked(ip_pkt.payload_mut());
        tcp_repr.emit(
            &mut tcp_pkt,
            &MCU_IP.into(),
            &GW_IP.into(),
            &ChecksumCapabilities::default(),
        );

        let mut words = [0u32; 32];
        let nw = format_tx_frame(&frame, &mut words).expect("format_tx_frame on 61..64B frame");
        assert_eq!(nw, 19, "61..64B frame + 8B preamble/SFD + 4B FCS must be 19 FIFO words (76 bytes)");

        // Wire-encode ALL 19 FIFO words with NO length hint and NO truncation, then decode & verify FCS!
        let manchester = encode_tx_words_to_10baset_manchester(&words[..nw]);
        let decoded_eth = decode_10baset_manchester_wire(&manchester)
            .expect("receiver must validate IEEE 802.3 FCS across all 76 FIFO bytes without truncation");
        assert_eq!(decoded_eth.len(), 64);

        let rx_eth = EthernetFrame::new_checked(&decoded_eth).unwrap();
        let rx_ip = Ipv4Packet::new_checked(rx_eth.payload()).unwrap();
        let rx_tcp = TcpPacket::new_checked(rx_ip.payload()).unwrap();
        assert_eq!(rx_tcp.payload(), tcp_payload.as_slice());
    }
}
