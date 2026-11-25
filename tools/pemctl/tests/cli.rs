use serde_json::Value;
use std::process::{Command, Output};

const EXAMPLE: &str = include_str!("../examples/spi-flash-id.json");

fn cli(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_pemctl"))
        .args(args)
        .output()
        .unwrap()
}

fn agent(args: &[&str], expected: i32) -> Value {
    let mut argv = vec!["--agent-json"];
    argv.extend_from_slice(args);
    let output = cli(&argv);
    assert_eq!(output.status.code(), Some(expected), "{output:?}");
    assert!(output.stderr.is_empty(), "{output:?}");
    let json: Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(json["schema"], "pemctl.v1");
    assert_eq!(json["ok"], expected == 0);
    json
}

#[test]
fn console_and_agent_report_observed_values() {
    let result = agent(&["verify"], 0);
    assert_eq!(result["data"]["verification"]["jedec_id"], "85 60 17");
    assert_eq!(result["data"]["verification"]["rising_edges"], 32);
    let status = agent(&["status"], 0);
    assert_eq!(
        status["data"]["latched_irqs"],
        serde_json::json!(["tx_empty", "rx_ready", "frame_done"])
    );
    assert_eq!(status["data"]["snapshot"]["clock_domain"], "asic_core");
    let text = String::from_utf8(cli(&["verify"]).stdout).unwrap();
    assert!(text.contains("replay:bundled") && text.contains("85 60 17") && text.contains("PASS"));
}

#[test]
fn evidence_gaps_and_fifo_mismatches_fail_verification() {
    let mut capture: Value = serde_json::from_str(EXAMPLE).unwrap();
    capture["rx_fifo"][1] = 255.into();
    capture["status"]["dropped_records"] = 1.into();
    let file = tempfile::NamedTempFile::new().unwrap();
    std::fs::write(file.path(), serde_json::to_vec(&capture).unwrap()).unwrap();
    let result = agent(&["verify", file.path().to_str().unwrap()], 1);
    let failed: Vec<_> = result["data"]["verification"]["checks"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|c| c["passed"] == false)
        .map(|c| c["name"].as_str().unwrap())
        .collect();
    assert_eq!(failed, ["wire_matches_rx_fifo", "telemetry_complete"]);
}

#[test]
fn invalid_requests_are_json_and_noninteractive() {
    assert_eq!(agent(&["invalid-command"], 2)["error"]["code"], "usage");
    assert_eq!(agent(&["--tui"], 2)["error"]["code"], "usage");
    assert_eq!(
        agent(&["verify", "--port", "unused"], 2)["error"]["code"],
        "invalid_input"
    );
    assert!(
        agent(&["--help"], 0)["data"]["commands"]
            .as_array()
            .unwrap()
            .iter()
            .any(|c| c == "compare")
    );
    assert_eq!(
        agent(&["--port", "unused", "status", "--input", "unused"], 2)["error"]["code"],
        "invalid_input"
    );
    let f = tempfile::NamedTempFile::new().unwrap();
    assert_eq!(
        agent(&["verify", f.path().to_str().unwrap()], 2)["error"]["code"],
        "invalid_input"
    );
    assert_eq!(cli(&["--tui", "verify"]).status.code(), Some(2));
}

const REFERENCE: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/examples/spi-flash-id.json");

fn observed(edit: impl FnOnce(&mut Value)) -> tempfile::NamedTempFile {
    let mut capture = serde_json::from_str(EXAMPLE).unwrap();
    edit(&mut capture);
    let file = tempfile::NamedTempFile::new().unwrap();
    std::fs::write(file.path(), serde_json::to_vec(&capture).unwrap()).unwrap();
    file
}

#[test]
fn comparison_aligns_different_sampling_clocks_and_origins() {
    let file = observed(|c| {
        let shift = |tick: &mut Value| *tick = (2 * tick.as_u64().unwrap() + 100_000).into();
        for edge in c["edges"].as_array_mut().unwrap() {
            shift(&mut edge[0]);
        }
        for event in c["bus_events"].as_array_mut().unwrap() {
            shift(&mut event["tick"]);
        }
        shift(&mut c["status"]["tick"]);
        c["status"]["clock_hz"] = 100_000_000.into();
        c["status"]["clock_domain"] = "capture_clock".into();
    });
    let data = &agent(
        &[
            "compare",
            REFERENCE,
            file.path().to_str().unwrap(),
            "--tolerance-ns",
            "0",
        ],
        0,
    )["data"];
    assert_eq!(data["landmark_pairs"], 66);
    assert_eq!(data["max_abs_delta_ns"], 0.0);
    assert!(data["first_difference"].is_null());
}

#[test]
fn comparison_locates_the_sampled_miso_bit_and_checks_the_fifo_independently() {
    let file = observed(|c| {
        let sample = c["edges"]
            .as_array_mut()
            .unwrap()
            .iter_mut()
            .find(|e| e[0] == 3056)
            .unwrap();
        sample[1] = (sample[1].as_u64().unwrap() ^ 1).into();
    });
    let args = ["compare", REFERENCE, file.path().to_str().unwrap()];
    let result = agent(&args, 1);
    assert_eq!(result["error"]["code"], "comparison_failed");
    let data = &result["data"];
    let diff = &data["first_difference"];
    assert_eq!(diff["field"], "MISO");
    assert_eq!(diff["byte_index"], 1);
    assert_eq!(diff["bit_index"], 7);
    assert_eq!(diff["reference"], "1");
    assert_eq!(diff["observed"], "0");
    assert_eq!(diff["observed_edge"]["tick"], 3056);
    assert!(data["first_fifo_difference_byte"].is_null());
    assert_eq!(
        data["observed_failed_checks"],
        serde_json::json!(["wire_matches_rx_fifo"])
    );
    assert!(
        String::from_utf8(cli(&args).stdout)
            .unwrap()
            .contains("MISO byte 1 bit 7")
    );
}

#[test]
fn fifo_difference_has_a_byte_position_without_a_wire_timestamp() {
    let file = observed(|c| c["rx_fifo"][1] = 0x84.into());
    let data = &agent(&["compare", REFERENCE, file.path().to_str().unwrap()], 1)["data"];
    assert_eq!(data["first_fifo_difference_byte"], 1);
    let diff = &data["first_difference"];
    assert_eq!(diff["field"], "RX FIFO");
    assert_eq!(diff["bit_index"], 0);
    assert!(diff["observed_edge"].is_null());
}

#[test]
fn timing_threshold_is_optional_and_inclusive() {
    let file = observed(|c| {
        c["edges"][3][0] = 2929.into();
    });
    let path = file.path().to_str().unwrap();
    assert_eq!(
        agent(&["compare", REFERENCE, path], 0)["data"]["max_abs_delta_ns"],
        20.0
    );
    let diff = &agent(&["compare", REFERENCE, path, "--tolerance-ns", "19"], 1)["data"]["first_difference"];
    assert_eq!(diff["field"], "timing_ns");
    assert_eq!(diff["reference_edge"]["tick"], 2928);
    agent(&["compare", REFERENCE, path, "--tolerance-ns", "20"], 0);
    agent(&["compare", REFERENCE, path, "--tolerance-ns", "NaN"], 2);
}

#[test]
fn incomplete_burst_and_identically_invalid_captures_fail() {
    let file = observed(|c| {
        c["edges"].as_array_mut().unwrap().truncate(4);
    });
    let path = file.path().to_str().unwrap();
    let diff = &agent(&["compare", REFERENCE, path], 1)["data"]["first_difference"];
    assert_eq!(diff["field"], "edge");
    assert!(diff["observed_edge"].is_null());
    let data = &agent(&["compare", path, path], 1)["data"];
    assert!(data["first_difference"].is_null());
    assert!(
        !data["reference_failed_checks"]
            .as_array()
            .unwrap()
            .is_empty()
    );
}

#[test]
fn winbond_reference_verifies_and_compares_cleanly() {
    let v = agent(&["verify", "winbond-w25q32jv"], 0);
    assert_eq!(v["data"]["verification"]["jedec_id"], "EF 40 16");
    assert_eq!(
        v["data"]["verification"]["flash_part"],
        "Winbond W25Q32JV (ProtoSeq Wing BOM)"
    );
    let cmp = agent(&["compare", "winbond-w25q32jv", "winbond-w25q32jv"], 0);
    assert_eq!(cmp["data"]["reference_jedec_id"], "EF 40 16");
    assert_eq!(cmp["data"]["observed_jedec_id"], "EF 40 16");
    assert_eq!(cmp["data"]["quantization_floor_ns"], 40.0);
    assert!(cmp["data"]["first_difference"].is_null());
}

#[test]
fn wrong_flash_reference_produces_explainable_failure() {
    let res = agent(&["compare", "puya-rtl", "winbond-w25q32jv"], 1);
    assert_eq!(res["error"]["code"], "comparison_failed");
    let data = &res["data"];
    assert_eq!(data["reference_jedec_id"], "85 60 17");
    assert_eq!(data["observed_jedec_id"], "EF 40 16");
    assert_eq!(
        data["reference_flash_part"],
        "Puya P25Q64H (RTL flash model)"
    );
    assert_eq!(
        data["observed_flash_part"],
        "Winbond W25Q32JV (ProtoSeq Wing BOM)"
    );
    assert_eq!(data["reference_failed_checks"], serde_json::json!([]));
    assert_eq!(data["observed_failed_checks"], serde_json::json!([]));
    assert_eq!(data["max_abs_delta_ns"], 0.0);
    assert_eq!(data["first_fifo_difference_byte"], 1);
    let diff = &data["first_difference"];
    assert_eq!(diff["field"], "MISO");
    assert_eq!(diff["byte_index"], 1);
    assert_eq!(diff["bit_index"], 6); // 0x85 (1000_0101) vs 0xEF (1110_1111)
    assert_eq!(diff["reference"], "0");
    assert_eq!(diff["observed"], "1");
    let text = String::from_utf8(cli(&["compare", "puya-rtl", "winbond-w25q32jv"]).stdout).unwrap();
    assert!(
        text.contains("85 60 17") && text.contains("EF 40 16") && text.contains("Winbond W25Q32JV")
    );
}

#[test]
fn clock_drift_ppm_derives_physical_tolerance_from_capture_clocks() {
    // 50 MHz ref (20 ns tick) vs 100 MHz obs (10 ns tick) -> quantization floor = 30.0 ns.
    // Shift one edge by +31 ns (+3.1 ticks at 100 MHz -> use +4 ticks = 40 ns at 100 MHz,
    // or shift by +3 ticks = 30 ns + 1 ns drift via 1000 ppm over 10,940 ns = +10.94 ns!).
    let file = observed(|c| {
        let scale = |tick: &mut Value| *tick = (2 * tick.as_u64().unwrap() + 100_000).into();
        for edge in c["edges"].as_array_mut().unwrap() {
            scale(&mut edge[0]);
        }
        // Shift one landmark by +4 ticks @ 100 MHz = +40.0 ns (exceeds 30 ns quant floor)
        let shifted = c["edges"][3][0].as_u64().unwrap() + 4;
        c["edges"][3][0] = shifted.into();
        for event in c["bus_events"].as_array_mut().unwrap() {
            scale(&mut event["tick"]);
        }
        scale(&mut c["status"]["tick"]);
        c["status"]["clock_hz"] = 100_000_000.into();
        c["status"]["clock_domain"] = "capture_clock".into();
    });
    let path = file.path().to_str().unwrap();

    // At 100 ppm over ~10.94 us burst: budget = 30.0 + 1.094 = 31.094 ns < 40.0 ns -> FAIL
    let tight = agent(
        &["compare", "puya-rtl", path, "--clock-drift-ppm", "100"],
        1,
    );
    assert_eq!(tight["data"]["quantization_floor_ns"], 30.0);
    assert_eq!(tight["data"]["first_difference"]["field"], "timing_ns");

    // At 1000 ppm over ~10.94 us burst: budget = 30.0 + 10.94 = 40.94 ns >= 40.0 ns -> PASS
    let loose = agent(
        &["compare", "puya-rtl", path, "--clock-drift-ppm", "1000"],
        0,
    );
    assert_eq!(loose["data"]["quantization_floor_ns"], 30.0);
    assert!(loose["data"]["tolerance_ns"].as_f64().unwrap() > 40.0);
    assert!(loose["data"]["first_difference"].is_null());

    // Conflicting flags or invalid ppm rejected with exit 2
    assert_eq!(
        agent(
            &[
                "compare",
                "puya-rtl",
                path,
                "--tolerance-ns",
                "20",
                "--clock-drift-ppm",
                "100"
            ],
            2
        )["error"]["code"],
        "usage"
    );
    assert_eq!(
        agent(
            &["compare", "puya-rtl", path, "--clock-drift-ppm", "NaN"],
            2
        )["error"]["code"],
        "invalid_input"
    );
}
