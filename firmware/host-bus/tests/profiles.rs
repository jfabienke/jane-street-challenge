//! Values taken from the independent pin benches and the fixed protocol examples.
use host_bus::{RxStatus, codecs::*};

#[test]
fn memory_and_sensor_buses() {
    assert_eq!(MdioClause22Frame::read(5, 2), Some([!0, 0x62880000]));
    assert_eq!(MdioClause22Frame::read(32, 2), None);
    assert_eq!(
        MdioC45Frame::Address(0x1234).encode(3, 1),
        Some((false, [!0, 0x01861234]))
    );
    assert_eq!(
        MdioC45Frame::Read.encode(3, 1),
        Some((true, [!0, 0x31840000]))
    );
    assert_eq!(
        MdioC45Data16::read(0xbeef, RxStatus::from_raw(0x02000000)),
        None
    );
    assert_eq!(
        SpiTargetBurst::words([0xa5, 0x3c]),
        [0xa5000000, 0x3c000000]
    );
    assert_eq!(I2cTargetTransfer::reply(0xd7), 0xd7000000);
    assert_eq!(MipiI3cCcc::address(0x7e, false), Some(0x1f9 << 23));
    assert_eq!(MipiI3cCcc::odd_parity_byte(6), 0x06800000);
    assert_eq!(Sda2506Cmd::write(42, 0xa5), Some(0xaaa5));
    assert_eq!(Microwire93c46Cmd::read(5), Some(0x185 << 23));
    assert_eq!(SdCardNativeCmd::words(0, 0), Some([0x40000000, 0, !0]));
    assert_eq!(SdCardSpiCmd::crc_byte(0, 0), Some(0x95));
    assert_eq!(SdCardNativeCmd::crc_byte(8, 0x1aa), Some(0x87));
    assert_eq!(
        Dht22Reading40b::decode([0x028c80eb, 0xf9]),
        Some((652, -235))
    );
    assert_eq!(Dht22Reading40b::decode([0x028c80eb, 0xfa]), None);
    assert_eq!(BissCSensor24::payload(0xa9569f), Some(0xa9569f >> 6));
    for bit in 0..24 {
        assert_eq!(BissCSensor24::payload(0xa9569f ^ (1 << bit)), None);
    }
    assert_eq!(NesGamepad8Bit::pressed(0x5a, 0), Some(true));
    assert_eq!(NesGamepad8Bit::pressed(0x5a, 1), Some(false));
    assert_eq!(
        SpaceWireDs10::decode([2, 0, 1, 0, 1, 0, 2, 3, 2, 3]),
        Some(0xa5)
    );
    assert_eq!(SpaceWireDs10::decode([0; 10]), None);
    assert_eq!(SpaceWireDs10::trigger(0xff), None);
    assert_eq!(BusProbeSniffReply::interval(u32::MAX, 5), 6);
    assert_eq!(
        HftSymbolTick::matched(0xcafe, RxStatus::from_raw(0x51000010)),
        Some(0xcafe)
    );
}

#[test]
fn serial_and_parity() {
    assert_eq!(IrdaSir316::word(0x55), 0x2aa);
    assert_eq!(
        Iso7816ApduHeader::words([0xa4, 0x55, 0, 0, 0]),
        [0x348, 0xaa, 0, 0, 0]
    );
    assert_eq!(
        MidiMessageByte::note_on(0, 60, 127),
        Some([0x320, 0x278, 0x2fe])
    );
    assert_eq!(IoLinkCom2Mseq::words(0xa2, 3, 0x55), [0x744, 0x406, 0x4aa]);
    assert_eq!(
        MbusShortFrame8E1::words(0x40, 1),
        [0x620, 0x680, 0x602, 0x482]
    );
    assert_eq!(AvrPdi12Bit::word(0xa5), 0xd4a);
    let mut out = [0; 8];
    let payload = [1, 3, 0, 0, 0, 10];
    assert_eq!(ModbusRtuFrame::encode(&payload, &mut out), Some(8));
    assert_eq!(out[6..], [uart8(0xc5), uart8(0xcd)]);
    assert_eq!(ModbusRtuFrame::encode(&payload, &mut out[..7]), None);
    assert_eq!(
        Lin22MasterFrame::words(LinFrame {
            id6: 0x23,
            data: [0x11, 0x22]
        }),
        [
            0x2000,
            uart8(0x55),
            uart8(0xa3),
            uart8(0x11),
            uart8(0x22),
            uart8(0x29)
        ]
    );
    for n in 0..=255 {
        let w = Wiegand26Credential::word(n, 0xabcd);
        assert_eq!((w >> 19).count_ones() % 2, 0);
        assert_eq!(((w >> 6) & 0x1fff).count_ones() % 2, 1);
    }
    assert_eq!(JtagTapHeader::idcode(), [95, 1 << 31, 1]);
    assert_eq!(SwdRwRequest::dp_read_idcode().encode_byte(), 0xa5);
    assert_eq!(
        SwdRwDataWord::checked(0x0bc12477, RxStatus::from_raw(0x01004020)),
        Some(0x0bc12477)
    );
    assert_eq!(
        SwdIdcodeWord::checked(0, RxStatus::from_raw(0x01000020)),
        None
    );
    let r = Stm8SwimCmd::words(0).unwrap();
    assert_eq!(
        (r[0] as u64) << 32 | u64::from(r[1]),
        (1 << 53) | (1 << 42) | (1 << 31) | (1 << 20) | (1 << 9) | 0x1ff
    );
}

#[test]
fn audio_ir_lighting() {
    assert_eq!(
        Ws2812bGrbPixel::words(255, 0, 0xaa),
        [0x92492400, 0xdb6db600, 0xd34d3400]
    );
    assert_eq!(Dshot600Frame::packet(1047, true), Some(0x82f5));
    assert_eq!(Dshot600Frame::words(0x82f5)[0], 0xfce0e0e0);
    assert_eq!(
        Apa102LedStripFrame::pixel(15, 0x33, 0x22, 0x11),
        Some(0xef112233)
    );
    assert_eq!(I2sStereoPcm16::words(-1, 1), [0xffff0000, 0x10000]);
    assert_eq!(
        TdmAudioFrame::words([0x1234, 0x5678, -1, 0]),
        [0x12345678, 0xffff0000]
    );
    assert_eq!(DaliManchester::word(3, 5), 0x10305 << 15);
    assert_eq!(DsiLightingFrame::word(0xa5), 0x1a5 << 23);
    assert_eq!(Rc6Mode0Ir::words(true, 4, 12), [0xfc95c556, 0x555a5000]);
    assert_eq!(Rc5Word14::word(true, 5, 12), Some(0x394c << 18));
    assert_eq!(
        Em4100Rfid64::words([0x12, 0x34, 0x56, 0x78, 0x9a]),
        [0xff8ca64a, 0x98f8ca96]
    );
    assert_eq!(MorseCwStream::words("... --- ..."), Some([0xa8eee2a0, 0]));
    assert_eq!(MorseCwStream::words("bad"), None);
    let nec = NecIrFrame32::words(0, 0x45);
    assert_eq!(nec[0] & 0xffffff, 0xffff);
    assert_eq!(nec.iter().map(|w| w.count_ones()).sum::<u32>(), 49);
    let sf = SpdifBmcSubframe::words(0xe8, 0x5a3c10, 4, false).unwrap();
    assert_eq!(sf[0] >> 24, 0xe8);
    let qi = QiBmcPacket::words(1, 0xc8);
    assert_eq!(qi[0] >> 10, 0x2aaaaa);
}

#[test]
fn packet_contracts() {
    let req = UsbSetupPacket {
        bm_request_type: 0x80,
        b_request: 6,
        w_value: 0x100,
        w_index: 0,
        w_length: 18,
    };
    let setup = UsbFsHostFrame::setup(0, 0, req).unwrap();
    assert_eq!(setup[0], 0x10002d80);
    assert_eq!(UsbLsHostFrame::input(0, 0), Some(0x10006980));
    assert_eq!(UsbLsHostFrame::input(128, 0), None);
    let mut words = [0; 3];
    assert_eq!(
        UsbFsDataPacket::encode(false, &req.to_bytes(), &mut words),
        Some(12)
    );
    assert_eq!(&setup[1..], &words);
    assert_eq!(UsbLsDeviceData1::words([18, 1, 0, 2]), [0x4b80, 0x02000112]);
    assert_eq!(UsbFsDataPacket::encode(true, &[], &mut words), Some(4));
    assert_eq!(words[0], 0x4b80);
    assert_eq!(HdlcFrame::words(0xa5ff3c7e), [126, 0xa5ff3c7e, 126]);
    assert_eq!(
        FlexRayDualCrc::words(0x2a51c, 0xcafebabe),
        Some([0x2a51c000, 0xcafebabe])
    );
    assert_eq!(
        CanFdBrsCrc17::words(0x123, [0xa5, 0x5a]),
        Some([0x12328000, 0x152ad000, !0])
    );
    assert_eq!(Mil1553Word20::word(0x1234), 0x12340000);
    assert_eq!(HdmiCecBlock::word(0x40, true), 0x40800000);
    let mut pd = [0; 32];
    assert_eq!(
        UsbPdBmc4b5b::cells(0x1042, &[0x10019064], &mut pd),
        Some(379)
    );
    assert_eq!(UsbPdBmc4b5b::cells(0x1042, &[], &mut pd), None);
    // Independent sim/sessions/usb_pd.py sink request, including CRC and EOP.
    assert_eq!(pd[..12], [0xd2d2d2d2, 0xd2d2d2d2, 0xd2d2d2d2, 0xd2d2d2d2, 0xcd4cacd5, 0x32cb4b4d, 0x5534d2ca, 0xb2aab2b2, 0xcaad5534, 0xaacb52d3, 0x54acb4b3, 0x554ab53f]);
}
