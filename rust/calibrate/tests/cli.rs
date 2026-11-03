use pingpong_core::PhysicsProfile;
use std::{
    fs,
    path::PathBuf,
    process::Command,
    sync::atomic::{AtomicUsize, Ordering},
};
static NEXT: AtomicUsize = AtomicUsize::new(0);
struct Temp(PathBuf);
impl Temp {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!(
            "pingpong-calibrate-test-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::SeqCst)
        ));
        fs::create_dir_all(&dir).unwrap();
        Self(dir)
    }
    fn path(&self, name: &str) -> String {
        self.0.join(name).to_str().unwrap().into()
    }
}
impl Drop for Temp {
    fn drop(&mut self) {
        let expected = std::env::temp_dir();
        if self.0.parent() == Some(expected.as_path())
            && self
                .0
                .file_name()
                .unwrap()
                .to_string_lossy()
                .starts_with("pingpong-calibrate-test-")
        {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
}
fn cli(args: &[&str]) -> std::process::Output {
    Command::new(env!("CARGO_BIN_EXE_physics-calibrate"))
        .args(args)
        .output()
        .unwrap()
}
#[test]
fn cli_help_and_failures() {
    assert!(cli(&["--help"]).status.success());
    for args in [
        vec!["fit"],
        vec!["unknown"],
        vec!["validate", "--profile", "/does/not/exist"],
        vec!["fit", "--bogus", "1"],
    ] {
        let output = cli(&args);
        assert_eq!(output.status.code(), Some(2));
        assert!(String::from_utf8_lossy(&output.stderr).contains("physics-calibrate:"));
    }
}
#[test]
fn cli_synthetic_fit_reproducible_and_validated() {
    let temp = Temp::new();
    let input = temp.path("synthetic.json");
    let initial = temp.path("initial.json");
    let output = temp.path("fitted.json");
    let output2 = temp.path("fitted-again.json");
    let report = temp.path("report.json");
    let mut p = PhysicsProfile::default();
    p.table_restitution = 0.86;
    p.table_friction = 0.32;
    fs::write(&initial, serde_json::to_string(&p).unwrap()).unwrap();
    let generated = cli(&["synthesize", "--output", &input, "--profile", &initial]);
    assert!(generated.status.success(), "{:?}", generated);
    let text = fs::read_to_string(&input).unwrap();
    assert!(text.contains("SYNTHETIC"));
    for out in [&output, &output2] {
        let result = cli(&[
            "fit",
            "--input",
            &input,
            "--output",
            out,
            "--fit",
            "table",
            "--diagnostics",
            &report,
            "--profile-id",
            "synthetic-recovered-v1",
        ]);
        assert!(
            result.status.success(),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
    }
    assert_eq!(fs::read(&output).unwrap(), fs::read(&output2).unwrap());
    let result = cli(&["validate", "--profile", &output]);
    assert!(result.status.success());
    let evaluation = cli(&["evaluate", "--input", &input, "--profile", &output]);
    assert!(evaluation.status.success());
    let report_value: serde_json::Value = serde_json::from_slice(&evaluation.stdout).unwrap();
    assert!(
        report_value["evaluation"]["robust_objective"]
            .as_f64()
            .unwrap()
            < 1e-6
    );
    assert!(
        report_value["evaluation"]["experiments"]
            .as_array()
            .unwrap()
            .len()
            > 1
    );
    let alias = temp.0.join(".").join("synthetic.json");
    assert_eq!(
        cli(&[
            "fit",
            "--input",
            &input,
            "--output",
            alias.to_str().unwrap()
        ])
        .status
        .code(),
        Some(2)
    );
    assert_eq!(
        cli(&["synthesize", "--profile", &initial, "--output", &initial])
            .status
            .code(),
        Some(2)
    );
    let value: serde_json::Value =
        serde_json::from_str(&fs::read_to_string(&output).unwrap()).unwrap();
    assert!((value["table_restitution"].as_f64().unwrap() - 0.86).abs() < 1e-5);
    assert!((value["table_friction"].as_f64().unwrap() - 0.32).abs() < 1e-5);
    assert!(value["calibration"]["measurement_provenance"]
        .as_str()
        .unwrap()
        .contains("SYNTHETIC"));
    assert!(
        cli(&["fit", "--input", &input, "--output", &input])
            .status
            .code()
            == Some(2)
    );
}
#[test]
fn malformed_profiles_and_measurements_exit_nonzero() {
    let temp = Temp::new();
    let profile = temp.path("bad.json");
    fs::write(&profile, "{}").unwrap();
    assert_eq!(
        cli(&["validate", "--profile", &profile]).status.code(),
        Some(2)
    );
    fs::write(
        &profile,
        r#"{"schema_version":1,"provenance":"SYNTHETIC empty","trajectories":[],"contacts":[]}"#,
    )
    .unwrap();
    assert_eq!(
        cli(&[
            "fit",
            "--input",
            &profile,
            "--output",
            &temp.path("out.json")
        ])
        .status
        .code(),
        Some(2)
    );
}
