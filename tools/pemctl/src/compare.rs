//! Align single-burst mode-0 captures at CS assertion and compare SCK landmarks.
use crate::model::{Capture, Error, Result};
use serde::Serialize;

#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Edge {
    Select,
    Rising,
    Falling,
    Release,
}

#[derive(Clone, Copy, Serialize)]
pub struct Point {
    pub edge: Edge,
    pub tick: u64,
    pub elapsed_ns: f64,
    pub mosi: u8,
    pub miso: u8,
}

fn landmarks(c: &Capture) -> Vec<Point> {
    let mut result = Vec::new();
    let mut anchor = None;
    for pair in c.edges.windows(2) {
        let prev = pair[0].1;
        let (tick, p) = pair[1];
        let edge = if prev & 8 != p & 8 {
            if p & 8 == 0 {
                Edge::Select
            } else {
                Edge::Release
            }
        } else if p & 8 == 0 && prev & 4 != p & 4 {
            if p & 4 == 0 {
                Edge::Falling
            } else {
                Edge::Rising
            }
        } else {
            continue;
        };
        if edge == Edge::Select {
            anchor.get_or_insert(tick);
        }
        if let Some(start) = anchor {
            result.push(Point {
                edge,
                tick,
                elapsed_ns: (tick - start) as f64 * 1e9 / c.status.clock_hz as f64,
                mosi: (p >> 1) & 1,
                miso: p & 1,
            });
        }
    }
    result
}

#[derive(Serialize)]
pub struct Difference {
    pub field: &'static str,
    pub byte_index: Option<usize>,
    pub bit_index: Option<usize>,
    pub reference: Option<String>,
    pub observed: Option<String>,
    pub row: usize,
    pub reference_edge: Option<Point>,
    pub observed_edge: Option<Point>,
}

impl Difference {
    pub fn location(&self) -> String {
        let mut location = self.field.to_owned();
        if let Some(byte) = self.byte_index {
            location.push_str(&format!(" byte {byte}"));
        }
        if let Some(bit) = self.bit_index {
            location.push_str(&format!(" bit {bit}"));
        }
        location
    }
}

#[derive(Serialize)]
pub struct Comparison {
    pub reference_clock_hz: u64,
    pub observed_clock_hz: u64,
    pub reference_clock_domain: String,
    pub observed_clock_domain: String,
    pub reference_failed_checks: Vec<&'static str>,
    pub observed_failed_checks: Vec<&'static str>,
    pub tolerance_ns: Option<f64>,
    pub max_abs_delta_ns: Option<f64>,
    pub landmark_pairs: usize,
    pub first_fifo_difference_byte: Option<usize>,
    pub first_difference: Option<Difference>,
    #[serde(skip)]
    pub rows: Vec<String>,
}

impl Comparison {
    pub fn passed(&self) -> bool {
        self.first_difference.is_none()
            && self.reference_failed_checks.is_empty()
            && self.observed_failed_checks.is_empty()
    }
    pub fn summary(&self) -> Vec<String> {
        let mut lines = vec![
            format!(
                "Clocks       reference {} @ {} Hz · observed {} @ {} Hz",
                self.reference_clock_domain,
                self.reference_clock_hz,
                self.observed_clock_domain,
                self.observed_clock_hz
            ),
            format!(
                "Alignment    CS# falling edge · {} paired landmarks",
                self.landmark_pairs
            ),
            format!(
                "Timing       max |Δ| {} · {}",
                self.max_abs_delta_ns
                    .map_or_else(|| "unavailable".into(), |n| format!("{n:.2} ns")),
                self.tolerance_ns
                    .map_or_else(|| "reported only".into(), |n| format!("tolerance {n} ns"))
            ),
            format!(
                "RX FIFO      {}",
                self.first_fifo_difference_byte
                    .map_or_else(|| "identical".into(), |i| format!("differs at byte {i}"))
            ),
            format!(
                "Comparison   {}",
                if self.passed() { "PASS" } else { "FAIL" }
            ),
        ];
        if let Some(d) = &self.first_difference {
            lines.push(format!(
                "First diff   {} · reference {} → observed {}",
                d.location(),
                d.reference.as_deref().unwrap_or("missing"),
                d.observed.as_deref().unwrap_or("missing")
            ));
            lines.push(format!("At           {}", self.rows[d.row]));
        }
        for (side, checks) in [
            ("Reference", &self.reference_failed_checks),
            ("Observed", &self.observed_failed_checks),
        ] {
            if !checks.is_empty() {
                lines.push(format!("{side} checks failed: {}", checks.join(", ")));
            }
        }
        lines
    }
}

pub fn compare(
    reference: &Capture,
    observed: &Capture,
    tolerance: Option<f64>,
) -> Result<Comparison> {
    if tolerance.is_some_and(|n| !n.is_finite() || n < 0.0) {
        return Err(Error::input(
            "timing tolerance must be finite and nonnegative",
        ));
    }
    let failed = |c: &Capture| {
        c.verify()
            .checks
            .into_iter()
            .filter(|x| !x.passed)
            .map(|x| x.name)
            .collect()
    };
    let left = landmarks(reference);
    let right = landmarks(observed);
    let mut report = Comparison {
        reference_clock_hz: reference.status.clock_hz,
        observed_clock_hz: observed.status.clock_hz,
        reference_clock_domain: reference.status.clock_domain.clone(),
        observed_clock_domain: observed.status.clock_domain.clone(),
        reference_failed_checks: failed(reference),
        observed_failed_checks: failed(observed),
        tolerance_ns: tolerance,
        max_abs_delta_ns: None,
        landmark_pairs: 0,
        first_fifo_difference_byte: None,
        first_difference: None,
        rows: Vec::new(),
    };
    let mut sample_index = 0;
    let mut aligned = true;
    for index in 0..left.len().max(right.len()) {
        let a = left.get(index).copied();
        let b = right.get(index).copied();
        let describe = |p: Option<Point>| {
            p.map_or_else(
                || "missing".into(),
                |p| {
                    format!(
                        "{:?} @{} ({:.1} ns) {}{}",
                        p.edge, p.tick, p.elapsed_ns, p.mosi, p.miso
                    )
                },
            )
        };
        report
            .rows
            .push(format!("{index:>3}  {}  |  {}", describe(a), describe(b)));
        let sampling = a.is_some_and(|p| p.edge == Edge::Rising);
        let difference = match (a, b) {
            (Some(x), Some(y)) if x.edge == y.edge && aligned => {
                let delta = (y.elapsed_ns - x.elapsed_ns).abs();
                report.landmark_pairs += 1;
                report.max_abs_delta_ns = Some(report.max_abs_delta_ns.unwrap_or(0.0).max(delta));
                if sampling && x.mosi != y.mosi {
                    Some(("MOSI", Some(x.mosi.to_string()), Some(y.mosi.to_string())))
                } else if sampling && x.miso != y.miso {
                    Some(("MISO", Some(x.miso.to_string()), Some(y.miso.to_string())))
                } else if tolerance.is_some_and(|limit| delta > limit) {
                    Some((
                        "timing_ns",
                        Some(x.elapsed_ns.to_string()),
                        Some(y.elapsed_ns.to_string()),
                    ))
                } else {
                    None
                }
            }
            _ => {
                aligned = false;
                Some((
                    "edge",
                    a.map(|p| format!("{:?}", p.edge)),
                    b.map(|p| format!("{:?}", p.edge)),
                ))
            }
        };
        if let Some((field, expected, actual)) = difference {
            report.first_difference.get_or_insert_with(|| Difference {
                field,
                byte_index: sampling.then_some(sample_index / 8),
                bit_index: sampling.then_some(7 - sample_index % 8),
                reference: expected,
                observed: actual,
                row: index,
                reference_edge: a,
                observed_edge: b,
            });
        }
        if sampling {
            sample_index += 1;
        }
    }
    for i in 0..reference.rx_fifo.len().max(observed.rx_fifo.len()) {
        let a = reference.rx_fifo.get(i);
        let b = observed.rx_fifo.get(i);
        let row = report.rows.len();
        let fmt = |v: Option<&u8>| v.map(|v| format!("0x{v:02X}"));
        report.rows.push(format!(
            "RX FIFO [{i}]   {}  |  {}",
            fmt(a).as_deref().unwrap_or("missing"),
            fmt(b).as_deref().unwrap_or("missing")
        ));
        if a != b {
            report.first_fifo_difference_byte.get_or_insert(i);
            report.first_difference.get_or_insert_with(|| Difference {
                field: "RX FIFO",
                byte_index: Some(i),
                bit_index: a.zip(b).map(|(a, b)| 7 - (a ^ b).leading_zeros() as usize),
                reference: fmt(a),
                observed: fmt(b),
                row,
                reference_edge: None,
                observed_edge: None,
            });
        }
    }
    Ok(report)
}
