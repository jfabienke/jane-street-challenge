mod compare;
mod model;
mod source;
mod tui;

use clap::{CommandFactory, Parser, Subcommand, ValueEnum, error::ErrorKind};
use model::{Capture, Error, Result, Status, Verification, hex};
use serde_json::{Value, json};
use std::io::{self, IsTerminal};
use std::path::PathBuf;
use std::process::ExitCode;

/// Inspect protocol-emulator telemetry or verify an SPI flash-ID capture.
#[derive(Parser)]
#[command(version, disable_help_subcommand = true)]
struct Cli {
    /// Emit a single versioned JSON result (also for errors).
    #[arg(long, global = true, conflicts_with = "tui")]
    agent_json: bool,
    /// Explore telemetry and pin samples in an interactive terminal.
    #[arg(long, global = true)]
    tui: bool,
    /// Pico instrumentation service serial port (status and run).
    #[arg(long, global = true)]
    port: Option<String>,
    #[command(subcommand)]
    command: Option<Action>,
}
#[derive(Subcommand)]
enum Action {
    /// List USB serial port candidates without opening them.
    Devices,
    /// Read telemetry. Defaults to the bundled RTL recording.
    Status {
        /// Read the snapshot from a saved capture.
        #[arg(long)]
        input: Option<PathBuf>,
    },
    /// Run a transaction on the RTL bench or the selected USB service.
    Run {
        #[arg(value_enum)]
        operation: Operation,
        /// Save the complete capture to a new JSON file.
        #[arg(long)]
        capture: Option<PathBuf>,
    },
    /// Decode and check a saved capture, or the bundled example.
    Verify { file: Option<PathBuf> },
    /// Compare recorded SPI transactions, aligning their clocks at chip select.
    Compare {
        /// Reference capture path or bundled name (`puya-rtl`, `winbond-w25q32jv`).
        reference: PathBuf,
        observed: PathBuf,
        /// Fail when the elapsed times of corresponding clock edges differ by more than this.
        #[arg(long, conflicts_with = "clock_drift_ppm")]
        tolerance_ns: Option<f64>,
        /// Derive edge timing limit from both capture clocks (`1/f_ref + 1/f_obs`) plus clock drift (ppm).
        #[arg(long)]
        clock_drift_ppm: Option<f64>,
    },
}
#[derive(Clone, ValueEnum)]
enum Operation {
    SpiFlashId,
}

enum Data {
    Comparison(Box<compare::Comparison>),
    Ports(Vec<PathBuf>),
    Status(Status),
    Transfer(Box<Capture>, Verification),
}
struct Report {
    command: &'static str,
    source: String,
    saved: Option<PathBuf>,
    data: Data,
}
impl Report {
    fn ok(&self) -> bool {
        match &self.data {
            Data::Transfer(_, v) => v.passed(),
            Data::Comparison(c) => c.passed(),
            _ => true,
        }
    }
    fn json(&self) -> Value {
        let data = match &self.data {
            Data::Comparison(c) => json!(c),
            Data::Ports(paths) => json!({"ports":paths}),
            Data::Status(s) => s.telemetry(),
            Data::Transfer(c, v) => {
                json!({"origin":c.origin,"operation":c.operation,"telemetry":c.status.telemetry(),
                "bus_event_count":c.bus_events.len(),"bus_events_preview":c.bus_events.iter().take(32).collect::<Vec<_>>(),
                "verification":v,"rx_fifo":c.rx_fifo,"pin_records":c.edges.len(),"capture_path":self.saved})
            }
        };
        json!({"schema":"pemctl.v1","ok":self.ok(),"command":self.command,"source":self.source,
            "data":data,"error":if self.ok() {Value::Null} else if self.command == "compare" {json!({"code":"comparison_failed","message":"Inspect first_difference and per-capture checks"})} else {json!({"code":"verification_failed","message":"One or more capture checks failed; inspect data.verification.checks"})}})
    }
    fn lines(&self) -> Vec<String> {
        let mut lines = vec![format!("Source       {}", self.source)];
        let status = match &self.data {
            Data::Comparison(c) => {
                lines.extend(c.summary());
                return lines;
            }
            Data::Ports(ports) => {
                if ports.is_empty() {
                    lines.push("No USB serial ports found".into());
                }
                lines.extend(ports.iter().map(|p| p.display().to_string()));
                return lines;
            }
            Data::Status(status) => status,
            Data::Transfer(c, _) => &c.status,
        };
        lines.extend([
            format!("Board        {}", status.board),
            format!(
                "Firmware     {}",
                status.firmware.as_deref().unwrap_or("unavailable")
            ),
            format!(
                "Image        {}",
                status.image.as_deref().unwrap_or("unknown")
            ),
            format!(
                "Clock        {} Hz ({}) · snapshot tick {}",
                status.clock_hz, status.clock_domain, status.tick
            ),
            format!(
                "Core         {} · faults: {}",
                if status.halted() { "halted" } else { "running" },
                names(status.flags())
            ),
            format!(
                "FIFO         TX {}/4   RX {}/4   DREQ {}",
                status.tx_words(),
                status.rx_words(),
                status.dreq
            ),
            format!(
                "IRQ          line {} · latched: {}",
                status.irq,
                names(status.interrupts())
            ),
            format!(
                "ASIC stamp   {} · dropped records {}",
                status
                    .asic_timestamp
                    .map(|v| v.to_string())
                    .unwrap_or_else(|| "unavailable".into()),
                status.dropped_records
            ),
        ]);
        if let Data::Transfer(c, v) = &self.data {
            lines.extend([
                format!(
                    "SPI mode 0   {} rising edges · {} pin records",
                    v.rising_edges,
                    c.edges.len()
                ),
                format!(
                    "Bus events   {} records · peak TX {} / RX {} words",
                    c.bus_events.len(),
                    c.bus_events
                        .iter()
                        .map(|e| e.tx_words)
                        .max()
                        .map_or_else(|| "unknown".into(), |v| v.to_string()),
                    c.bus_events
                        .iter()
                        .map(|e| e.rx_words)
                        .max()
                        .map_or_else(|| "unknown".into(), |v| v.to_string())
                ),
                format!("MOSI         {}", hex(&v.mosi)),
                format!(
                    "MISO         {}   |   RX FIFO {}",
                    hex(&v.miso),
                    hex(&c.rx_fifo)
                ),
                format!(
                    "JEDEC ID     {}{}",
                    v.jedec_id.as_deref().unwrap_or("incomplete"),
                    v.flash_part.map(|p| format!(" ({p})")).unwrap_or_default()
                ),
                format!(
                    "Verification {} ({}/{} checks)",
                    if v.passed() { "PASS" } else { "FAIL" },
                    v.checks.iter().filter(|c| c.passed).count(),
                    v.checks.len()
                ),
            ]);
            lines.extend(
                v.checks
                    .iter()
                    .filter(|c| !c.passed)
                    .map(|c| format!("Failed       {}", c.name)),
            );
        }
        if let Some(path) = &self.saved {
            lines.push(format!("Saved        {}", path.display()));
        }
        lines
    }
}
fn names(flags: Vec<&str>) -> String {
    if flags.is_empty() {
        "none".into()
    } else {
        flags.join(", ")
    }
}

fn read_report(cli: &Cli) -> Result<Report> {
    let default = Action::Status { input: None };
    let action = cli.command.as_ref().unwrap_or(&default);
    if cli.port.is_some() && matches!(action, Action::Status { input: Some(_) }) {
        return Err(Error::input(
            "status takes one telemetry source; choose --port or --input",
        ));
    }
    let mut saved = None;
    let (command, source, data) = match action {
        Action::Status { input } => match &cli.port {
            Some(port) => (
                "status",
                format!("usb:{port}"),
                Data::Status(source::pico_status(port)?),
            ),
            None => {
                let c = source::recording(input.as_deref())?;
                (
                    "status",
                    replay_name(input.as_ref(), &c),
                    Data::Status(c.status),
                )
            }
        },
        Action::Run {
            operation: Operation::SpiFlashId,
            capture,
        } => {
            let (source, c) = match &cli.port {
                Some(port) => (format!("usb:{port}"), source::pico_run(port)?),
                None => ("rtl:tb_spi_flash".into(), source::rtl()?),
            };
            let verification = c.verify();
            if let Some(path) = capture {
                source::save(path, &c)?;
                saved = Some(path.clone());
            }
            (
                "run.spi-flash-id",
                source,
                Data::Transfer(Box::new(c), verification),
            )
        }
        Action::Verify { file } => {
            if cli.port.is_some() {
                return Err(Error::input("verify takes a recording; omit --port"));
            }
            let c = source::recording(file.as_deref())?;
            let v = c.verify();
            (
                "verify",
                replay_name(file.as_ref(), &c),
                Data::Transfer(Box::new(c), v),
            )
        }
        Action::Compare {
            reference,
            observed,
            tolerance_ns,
            clock_drift_ppm,
        } => {
            if cli.port.is_some() {
                return Err(Error::input("compare takes two recordings; omit --port"));
            }
            let left = source::recording(Some(reference))?;
            let right = source::recording(Some(observed))?;
            let result = compare::compare(&left, &right, *tolerance_ns, *clock_drift_ppm)?;
            (
                "compare",
                format!(
                    "{} → {}",
                    replay_name(Some(reference), &left),
                    replay_name(Some(observed), &right)
                ),
                Data::Comparison(Box::new(result)),
            )
        }
        Action::Devices => {
            if cli.port.is_some() {
                return Err(Error::input(
                    "devices lists all USB serial ports; omit --port",
                ));
            }
            ("devices", "local".into(), Data::Ports(source::ports()?))
        }
    };
    Ok(Report {
        command,
        source,
        saved,
        data,
    })
}
fn replay_name(path: Option<&PathBuf>, c: &Capture) -> String {
    format!(
        "replay:{} ({})",
        path.map_or_else(|| "bundled".into(), |p| p.display().to_string()),
        c.origin
    )
}
fn execute(cli: &Cli) -> Result<u8> {
    if cli.tui && cli.agent_json {
        return Err(Error::input(
            "choose one output mode: --tui or --agent-json",
        ));
    }
    if cli.tui && !(io::stdin().is_terminal() && io::stdout().is_terminal()) {
        return Err(Error::input(
            "--tui requires an interactive terminal; use --agent-json for automation",
        ));
    }
    let mut report = read_report(cli)?;
    if cli.agent_json {
        println!("{}", report.json());
    } else if cli.tui {
        tui::show(cli, &mut report)?;
    } else {
        for line in report.lines() {
            println!("{line}");
        }
    }
    Ok(if report.ok() { 0 } else { 1 })
}
fn main() -> ExitCode {
    let agent = std::env::args_os().any(|arg| arg == "--agent-json");
    let cli = match Cli::try_parse() {
        Ok(cli) => cli,
        Err(e) => {
            let help = matches!(e.kind(), ErrorKind::DisplayHelp | ErrorKind::DisplayVersion);
            if agent {
                let data = if help {
                    json!({"text":e.to_string(),"commands":Cli::command().get_subcommands().map(|s| s.get_name()).collect::<Vec<_>>()})
                } else {
                    Value::Null
                };
                let error = if help {
                    Value::Null
                } else {
                    json!({"code":"usage","message":e.to_string()})
                };
                println!(
                    "{}",
                    json!({"schema":"pemctl.v1","ok":help,"command":null,"source":null,"data":data,"error":error})
                );
            } else {
                let _ = e.print();
            }
            return ExitCode::from(if help { 0 } else { 2 });
        }
    };
    match execute(&cli) {
        Ok(exit) => ExitCode::from(exit),
        Err(e) => {
            if cli.agent_json {
                let command = match &cli.command {
                    Some(Action::Run { .. }) => "run.spi-flash-id",
                    Some(Action::Verify { .. }) => "verify",
                    Some(Action::Devices) => "devices",
                    Some(Action::Compare { .. }) => "compare",
                    _ => "status",
                };
                println!(
                    "{}",
                    json!({"schema":"pemctl.v1","ok":false,"command":command,"source":cli.port,"data":null,"error":{"code":e.code,"message":e.message}})
                );
            } else {
                eprintln!("pemctl: {}", e.message);
            }
            ExitCode::from(if e.code == "invalid_input" { 2 } else { 3 })
        }
    }
}
