use crate::model::{Capture, Error, Result, SAMPLE, SAMPLE_WINBOND_W25Q32JV, Status};
use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};
use std::fs::File;
use std::io::{ErrorKind, Read, Write};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const MAX_BYTES: usize = 2 * 1024 * 1024;

pub fn bundled_reference(name: &str) -> Option<&'static str> {
    match name {
        "puya-rtl" => Some(SAMPLE),
        "winbond-w25q32jv" => Some(SAMPLE_WINBOND_W25Q32JV),
        _ => None,
    }
}

pub fn recording(path: Option<&Path>) -> Result<Capture> {
    let capture: Capture = if let Some(path) = path {
        if !path.exists()
            && let Some(embedded) = path.to_str().and_then(bundled_reference)
        {
            serde_json::from_str(embedded)
        } else {
            let mut bytes = Vec::new();
            File::open(path)
                .and_then(|file| file.take(MAX_BYTES as u64 + 1).read_to_end(&mut bytes))
                .map_err(|e| Error::io(format!("{}: {e}", path.display())))?;
            if bytes.len() > MAX_BYTES {
                return Err(Error::input("capture exceeds 2 MiB"));
            }
            serde_json::from_slice(&bytes)
        }
    } else {
        serde_json::from_str(SAMPLE)
    }
    .map_err(Error::input)?;
    capture.validate()?;
    Ok(capture)
}

pub fn rtl() -> Result<Capture> {
    let cwd = std::env::current_dir().map_err(Error::io)?;
    let script = cwd
        .ancestors()
        .map(|p| p.join("sim/scope/pem_capture.py"))
        .find(|p| p.is_file())
        .ok_or_else(|| Error::input("run the RTL bench from the repository checkout"))?;
    let output = Command::new("python3")
        .arg(script)
        .output()
        .map_err(Error::io)?;
    if !output.status.success() {
        return Err(Error::new(
            "simulation_failed",
            String::from_utf8_lossy(&output.stderr).trim(),
        ));
    }
    let capture: Capture = serde_json::from_slice(&output.stdout).map_err(Error::input)?;
    capture.validate()?;
    Ok(capture)
}

pub fn save(path: &Path, capture: &Capture) -> Result<()> {
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let mut file = tempfile::NamedTempFile::new_in(parent).map_err(Error::io)?;
    serde_json::to_writer(&mut file, capture).map_err(Error::io)?;
    writeln!(file).map_err(Error::io)?;
    file.persist_noclobber(path)
        .map_err(|e| Error::io(format!("{}: {e}", path.display())))?;
    Ok(())
}

pub fn ports() -> Result<Vec<PathBuf>> {
    let mut paths: Vec<_> = serialport::available_ports()
        .map_err(Error::io)?
        .into_iter()
        .filter(|p| matches!(p.port_type, serialport::SerialPortType::UsbPort(_)))
        .map(|p| PathBuf::from(p.port_name))
        .collect();
    paths.sort();
    Ok(paths)
}

#[derive(Deserialize)]
struct Reply {
    schema: String,
    id: String,
    ok: bool,
    data: Option<Value>,
    error: Option<String>,
}

fn request<T: DeserializeOwned>(port: &str, command: &str) -> Result<T> {
    let device_error = |e: String| Error::new("device_error", format!("{port}: {e}"));
    let mut device = serialport::new(port, 115_200)
        .timeout(Duration::from_millis(200))
        .open()
        .map_err(|e| device_error(e.to_string()))?;
    exchange(device.as_mut(), port, command)
}

fn exchange<T: DeserializeOwned>(
    device: &mut dyn serialport::SerialPort,
    port: &str,
    command: &str,
) -> Result<T> {
    let device_error = |e: String| Error::new("device_error", format!("{port}: {e}"));
    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(Error::io)?
        .as_nanos();
    let id = format!("{}-{nonce}", std::process::id());
    let message = json!({"schema":"pem.usb.v1","id":id,"command":command});
    writeln!(device, "{message}")
        .and_then(|_| device.flush())
        .map_err(|e| device_error(e.to_string()))?;

    let deadline = Instant::now() + Duration::from_secs(5);
    let mut bytes = Vec::new();
    let mut chunk = [0; 4096];
    while Instant::now() < deadline {
        let count = match device.read(&mut chunk) {
            Ok(0) => return Err(device_error("disconnected".into())),
            Ok(n) => n,
            Err(e) if matches!(e.kind(), ErrorKind::TimedOut | ErrorKind::Interrupted) => continue,
            Err(e) => return Err(device_error(e.to_string())),
        };
        for &byte in &chunk[..count] {
            if byte != b'\n' {
                if bytes.len() == MAX_BYTES {
                    return Err(device_error("response exceeds 2 MiB".into()));
                }
                bytes.push(byte);
                continue;
            }
            let reply: Reply =
                serde_json::from_slice(&bytes).map_err(|e| device_error(e.to_string()))?;
            bytes.clear();
            if reply.schema != "pem.usb.v1" {
                return Err(device_error("unknown service version".into()));
            }
            if reply.id != id {
                continue;
            }
            if !reply.ok {
                return Err(device_error(
                    reply
                        .error
                        .unwrap_or_else(|| "service rejected request".into()),
                ));
            }
            return serde_json::from_value(
                reply
                    .data
                    .ok_or_else(|| device_error("missing response data".into()))?,
            )
            .map_err(|e| device_error(e.to_string()));
        }
    }
    Err(Error::new(
        "device_timeout",
        format!("{port}: no matching reply within 5 seconds"),
    ))
}

pub fn pico_status(port: &str) -> Result<Status> {
    let status: Status = request(port, "status")?;
    status.validate()?;
    Ok(status)
}
pub fn pico_run(port: &str) -> Result<Capture> {
    let capture: Capture = request(port, "run.spi-flash-id")?;
    capture.validate()?;
    if capture.origin != "pico" {
        return Err(Error::input("USB capture must declare pico origin"));
    }
    Ok(capture)
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use serialport::{SerialPort, TTYPort};
    use std::io::{BufRead, BufReader};

    #[test]
    fn serial_exchange_correlates_replies_and_decodes_capture() {
        let (mut service, mut client) = TTYPort::pair().unwrap();
        service.set_timeout(Duration::from_secs(2)).unwrap();
        client.set_timeout(Duration::from_secs(2)).unwrap();
        std::thread::scope(|scope| {
            let peer = scope.spawn(|| {
                let mut request = String::new();
                BufReader::new(&mut service)
                    .read_line(&mut request)
                    .unwrap();
                let req: Value = serde_json::from_str(&request).unwrap();
                assert_eq!(req["schema"], "pem.usb.v1");
                assert_eq!(req["command"], "run.spi-flash-id");
                let mut capture: Value = serde_json::from_str(SAMPLE).unwrap();
                capture["origin"] = "pico".into();
                let mut reply = json!({"id":"old","schema":"pem.usb.v1","ok":true,"data":null});
                writeln!(service, "{reply}").unwrap();
                reply["id"] = req["id"].clone();
                reply["data"] = capture;
                writeln!(service, "{reply}").unwrap();
            });
            let capture: Capture = exchange(&mut client, "test-port", "run.spi-flash-id").unwrap();
            capture.validate().unwrap();
            assert!(capture.verify().passed());
            peer.join().unwrap();
        });
    }
}
