//! Run the board's transaction code against a child Icarus simulation.
use host_bus::HostStatus;
use pico_bridge::{Bus, Error, Transport, Wire, ethernet, loopback, probe};
use std::io::{BufRead, BufReader, Write};
use std::process::{ChildStdin, ChildStdout, Command, Stdio};

struct Sim(ChildStdin, BufReader<ChildStdout>);
impl Wire for Sim {
    async fn exchange(&mut self, data: &[u8], samples: &mut [u8]) -> Result<(), Error> {
        let mut line = format!("{}", data.len());
        for byte in data {
            line.push_str(&format!(" {byte:02x}"));
        }
        writeln!(self.0, "{line}").unwrap();
        self.0.flush().unwrap();
        line.clear();
        self.1.read_line(&mut line).unwrap();
        if line.trim() == "TIMEOUT" {
            return Err(Error::Timeout);
        }
        let mut fields = line.split_whitespace();
        assert_eq!(fields.next(), Some("RX"), "{line}");
        for v in samples {
            *v = u8::from_str_radix(fields.next().unwrap(), 16)
                .unwrap_or_else(|_| panic!("unknown samples {line} from {data:?}"));
        }
        Ok(())
    }
    fn pins(&self) -> HostStatus {
        unreachable!()
    }
}

fn main() {
    let image = std::env::args().nth(1).unwrap();
    // Keep the original failing stimulus, then exercise the production
    // receiver at the same launch instant and across a whole clock period.
    let edges = [49_995, 50_000, 50_005].into_iter().flat_map(|half_ps| {
        (0..=16)
            .map(|ns| ns * 1000)
            .chain([15_455])
            .map(move |phase_ps| ("arp", phase_ps, half_ps))
    });
    let fixtures = [
        "dp_write",
        "ap_read",
        "ap_wait",
        "swd_bad_parity",
        "swd_rp2350",
        "i2c_write_scratch_nack",
        "can_extended",
        "spi_flash",
        "swd",
        "fs_host",
        "onewire_master",
        "i2c_write_scratch",
        "can_2_0b",
    ];
    let filter = std::env::args().nth(2);
    let mut ran = false;
    for (mode, phase_ps, half_ps) in [("phase_edge", 15_455, 50_000)]
        .into_iter()
        .chain(edges)
        .chain([
            ("bad_fcs", 1000, 50_000),
            ("loop", 0, 0),
            ("usb", 0, 0),
            ("arp_repeat", 0, 50000),
            ("udp_echo", 0, 50000),
            ("bad_udp", 0, 50000),
        ])
        .chain(fixtures.map(|name| (name, 0, 0)))
    {
        if filter.as_ref().is_some_and(|f| f != mode) {
            continue;
        }
        ran = true;
        println!("{mode}: launch offset {phase_ps} ps, half-bit {half_ps} ps");
        let mut child = Command::new("vvp")
            .args(["-N", &image, &format!("+{mode}")])
            .args([
                format!("+phase_ps={phase_ps}"),
                format!("+half_ps={half_ps}"),
            ])
            .args(fixtures.contains(&mode).then_some("+fixture"))
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let io = Sim(
            child.stdin.take().unwrap(),
            BufReader::new(child.stdout.take().unwrap()),
        );
        let mut bus = Bus::new(Transport(io));
        let result = embassy_futures::block_on(async {
            probe(&mut bus).await?;
            match mode {
                "usb" => {
                    let mut ep = pico_bridge::usb::Endpoint::enumerate(&mut bus, 6).await?;
                    let mut disk = pico_bridge::storage::Disk::default();
                    for _ in 0..9 {
                        disk.command(&mut ep).await?;
                    }
                    Ok(())
                }
                "udp_echo" => pico_bridge::fixtures::run(&mut bus, mode).await,
                "bad_udp" => ethernet::datagrams(&mut bus, 1).await,
                "arp_repeat" => ethernet::serve(&mut bus, 8).await,
                "dp_write" | "ap_read" | "ap_wait" => {
                    let read = mode != "dp_write";
                    let request = host_bus::codecs::SwdRwRequest {
                        ap_ndp: read,
                        rnw: read,
                        addr2_3: if read { 3 } else { 2 },
                    };
                    let response = pico_bridge::fixtures::swd_rw(
                        &mut bus,
                        request,
                        (!read).then_some(0x010000f0),
                    )
                    .await?;
                    assert_eq!(response, read.then_some(0x11223344));
                    Ok(())
                }
                "swd_bad_parity" | "swd_rp2350" => {
                    pico_bridge::fixtures::run(&mut bus, "swd").await
                }
                "i2c_write_scratch_nack" => {
                    pico_bridge::fixtures::run(&mut bus, "i2c_write_scratch").await
                }
                name if fixtures.contains(&name) => {
                    pico_bridge::fixtures::run(&mut bus, name).await
                }
                "loop" => loopback(&mut bus, 64).await,
                "phase_edge" => ethernet::reproduce_boundary_loss(&mut bus).await,
                _ => ethernet::respond(&mut bus).await,
            }
        });
        let io = &mut bus.transport_mut().0;
        writeln!(io.0, "0").unwrap();
        io.0.flush().unwrap();
        let mut banner = String::new();
        io.1.read_line(&mut banner).unwrap();
        assert_eq!(
            result,
            match mode {
                "ap_wait" | "i2c_write_scratch_nack" => Err(Error::Peer),
                "swd_bad_parity" | "bad_fcs" | "bad_udp" => Err(Error::Integrity),
                "phase_edge" => Err(Error::Timeout),
                _ => Ok(()),
            },
            "{mode} {banner}"
        );
        assert!(
            child.wait().unwrap().success() && banner.starts_with("PASS"),
            "{mode} {banner}"
        );
        println!("{mode}: {result:?}  {banner}");
    }
    assert!(ran, "unknown test filter");
}
