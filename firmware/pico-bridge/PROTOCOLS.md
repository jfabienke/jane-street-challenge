# Protocol backends

All 65 profiles have [Rust codecs](../host-bus/src/codecs/) and a [Pico binding](src/catalog.rs) for the shared PIO host bus. The ASIC executes the wire protocol at the listed core clock. The [bench fixtures](README.md#protocol-fixtures) use separate timing overrides.

A named standalone lane can also drive pins directly from RP2040 or RP2350 PIO. The lane column describes the exact transaction covered by assembly and pin replay. ASIC entries require the shared bus. Compilation and upload tests do not establish physical interoperability.

Regenerate this table and the bindings from the repository root with `python3 scripts/check_protocol_backends.py --write`.

| Profile | Core MHz | VLIW words | Rust codec types | Standalone PIO |
|---|---:|---:|---|---|
| `uart_tx` | 50 | 7 | `UartFrameCodec` | 8N1 TX. OUT and SIDE on TX. Shift right, one byte per pull. |
| `i2c_eeprom` | 40 | 198 | `I2cEepromWrite` | SET, OUT and IN on SDA. SIDE on SCL. Latches low, external pulls. Shift inverted MSB-first bytes left. Seven pulls, seven ACK bits in ISR, no clock stretching. |
| `i2c_eeprom_looped` | 40 | 81 | `I2cEepromWrite` | SET, OUT and IN on SDA. SIDE on SCL. Latches low, external pulls. Shift inverted MSB-first bytes left. Seven pulls, seven ACK bits in ISR, no clock stretching. |
| `smbus_pec_write` | 40 | 131 | `SmbusWriteBytePec` | ASIC |
| `eth_10baset` | 40 | 111 | `EthernetArpFrame` | ASIC |
| `can_2_0b` | 16 | 254 | `CanFrame20B` | ASIC |
| `spi_flash` | 50 | 13 | `SpiFlashCmd` | Mode 0. OUT MOSI, IN MISO, SIDE SCK. Shift left, autopull and autopush 8. Host drives CS. |
| `onewire_master` | 50 | 74 | `OnewireRom64` | ASIC |
| `sent_frame` | 50 | 191 | `SentFastFrame` | SENT fast TX. SIDE on output. Shift right. Pull total ticks minus seven per pulse (49 for sync, 5+n for each nibble including CRC). Keep FIFO supplied. |
| `dmx512` | 50 | 7 | `DmxUniverseFrame` | OUT and SIDE on TX. Shift right. Pull byte count minus one, then framed bytes including start code or LIN sync, PID, data and checksum. |
| `lin_2_2` | 50 | 7 | `LinFrame` | OUT and SIDE on TX. Shift right. Pull byte count minus one, then framed bytes including start code or LIN sync, PID, data and checksum. |
| `usb_ls` | 24 | 48 | `UsbTokenPacket`, `UsbSetupPacket` | ASIC |
| `swd` | 50 | 106 | `SwdRequestPacket`, `SwdIdcodeWord` | ASIC |
| `jtag` | 50 | 38 | `JtagTapHeader`, `JtagIdcode32` | IDCODE scan. SET and OUT on TMS, SIDE on TCK, IN on TDO, hold TDI low. Shift right both ways. Pull 0x5f then 0x80000000. Push IDCODE. |
| `ps2` | 24 | 46 | `Ps2ScanCodeFrame` | ASIC |
| `hft_tick_trigger` | 50 | 35 | `HftSymbolTick` | ASIC |
| `usb_fs` | 48 | 52 | `UsbFsTokenPacket`, `UsbFsDataPacket` | ASIC |
| `mdio` | 50 | 53 | `MdioClause22Frame` | ASIC |
| `hdlc` | 50 | 74 | `HdlcFrame` | ASIC |
| `ws2812b` | 50 | 30 | `Ws2812bGrbPixel` | WS2812B TX. SIDE on output. Shift left, autopull 24 MSB-aligned GRB bits. Host supplies reset gap. |
| `dshot600` | 50 | 23 | `Dshot600Frame` | DShot600 TX. SIDE on output. Shift left, autopull 16 MSB-aligned bits. Host supplies frame gap. |
| `mdio_c45` | 50 | 68 | `MdioC45Frame`, `MdioC45Data16` | ASIC |
| `mil1553` | 50 | 39 | `Mil1553Word20` | ASIC |
| `i2s_audio` | 50 | 46 | `I2sStereoPcm16` | ASIC |
| `nec_ir` | 50 | 47 | `NecIrFrame32` | ASIC |
| `rc5_ir` | 50 | 27 | `Rc5Word14` | ASIC |
| `iso7816` | 50 | 43 | `Iso7816ApduHeader`, `Iso7816T0Byte` | ASIC |
| `modbus_rtu` | 50 | 56 | `ModbusRtuFrame` | ASIC |
| `midi` | 50 | 33 | `MidiMessageByte` | 8N1 TX. OUT and SIDE on TX. Shift right, one byte per pull. |
| `spi_target` | 50 | 36 | `SpiTargetBurst` | ASIC |
| `i2c_target` | 50 | 106 | `I2cTargetTransfer` | ASIC |
| `swd_rw` | 50 | 140 | `SwdRwRequest`, `SwdRwDataWord` | ASIC |
| `hdmi_cec` | 50 | 98 | `HdmiCecBlock` | ASIC |
| `wiegand26` | 50 | 42 | `Wiegand26Credential` | ASIC |
| `apa102` | 50 | 17 | `Apa102LedStripFrame` | APA102 TX. OUT data, SIDE clock. Shift left, autopull 32 including start and end words. |
| `dht22` | 50 | 55 | `Dht22Reading40b` | ASIC |
| `spdif_bmc` | 50 | 20 | `SpdifBmcSubframe` | ASIC |
| `tdm_audio` | 50 | 34 | `TdmAudioFrame` | ASIC |
| `sda2506` | 50 | 34 | `Sda2506Cmd` | ASIC |
| `swim` | 50 | 30 | `Stm8SwimCmd` | ASIC |
| `morse` | 50 | 20 | `MorseCwStream` | ASIC |
| `dsi` | 50 | 27 | `DsiLightingFrame` | ASIC |
| `qi_wpc` | 50 | 20 | `QiBmcPacket` | ASIC |
| `sdcard_spi` | 50 | 55 | `SdCardSpiCmd` | ASIC |
| `microwire` | 50 | 40 | `Microwire93c46Cmd` | ASIC |
| `usb_ls_host` | 24 | 255 | `UsbLsHostFrame` | ASIC |
| `usb_fs_host` | 48 | 222 | `UsbFsHostFrame` | ASIC |
| `usb_pd` | 50 | 58 | `UsbPdBmc4b5b` | ASIC |
| `dali` | 50 | 21 | `DaliManchester` | ASIC |
| `lin` | 50 | 22 | `Lin22MasterFrame` | OUT and SIDE on TX. Shift right. Pull byte count minus one, then framed bytes including start code or LIN sync, PID, data and checksum. |
| `sdcard_sd` | 50 | 63 | `SdCardNativeCmd` | ASIC |
| `i3c` | 50 | 100 | `MipiI3cCcc` | ASIC |
| `can_fd` | 50 | 78 | `CanFdBrsCrc17` | ASIC |
| `usb_ls_device` | 24 | 144 | `UsbLsDeviceData1` | ASIC |
| `flexray` | 50 | 43 | `FlexRayDualCrc` | ASIC |
| `irda_sir` | 50 | 15 | `IrdaSir316` | Active-high SIR. SIDE on LED. Shift right, autopull 10 bits including start and stop. |
| `bus_probe` | 50 | 24 | `BusProbeSniffReply` | ASIC |
| `io_link` | 50 | 18 | `IoLinkCom2Mseq` | ASIC |
| `mbus` | 50 | 18 | `MbusShortFrame8E1` | ASIC |
| `rc6_ir` | 50 | 20 | `Rc6Mode0Ir` | ASIC |
| `em4100` | 50 | 21 | `Em4100Rfid64` | ASIC |
| `avr_pdi` | 50 | 26 | `AvrPdi12Bit` | ASIC |
| `nes_snes` | 50 | 34 | `NesGamepad8Bit` | ASIC |
| `biss_c` | 50 | 32 | `BissCSensor24` | ASIC |
| `spacewire` | 50 | 26 | `SpaceWireDs10` | ASIC |
