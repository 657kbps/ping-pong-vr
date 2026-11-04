use pingpong_core::{integrate_flight, DVec3, PhysicsProfile};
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
fn rollout_request() -> serde_json::Value {
    serde_json::json!({
        "schema_version": 1,
        "flights": [
            {"id": "low", "initial": {"position": [1.2, 1.1, 0.1],
                "velocity": [-6.0, 1.2, 0.3], "spin": [30.0, 10.0, 100.0]},
                "times": [0.0, 0.0013, 0.017, 0.041]},
            {"id": "high", "initial": {"position": [-1.0, 1.3, -0.1],
                "velocity": [15.0, 0.8, -0.3], "spin": [-20.0, 50.0, -400.0]},
                "times": [0.0, 0.0027, 0.03, 0.1]}
        ]
    })
}

#[test]
fn rollout_matches_exact_runtime_for_each_requested_interval() {
    let temp = Temp::new();
    let input = temp.path("rollout.json");
    let output = temp.path("states.json");
    let profile_path = temp.path("profile.json");
    let request = rollout_request();
    fs::write(&input, serde_json::to_vec(&request).unwrap()).unwrap();
    for text in [
        include_str!("../../../physics_profiles/measured-v4.json"),
        include_str!("../../../physics_profiles/measured-v5.json"),
    ] {
        fs::write(&profile_path, text).unwrap();
        let profile = PhysicsProfile::from_json(text).unwrap();
        let result = cli(&[
            "rollout", "--input", &input, "--profile", &profile_path, "--output", &output,
        ]);
        assert!(result.status.success(), "{}", String::from_utf8_lossy(&result.stderr));
        let response: serde_json::Value = serde_json::from_slice(&fs::read(&output).unwrap()).unwrap();
        assert_eq!(response["schema_version"], 1);
        assert_eq!(response["profile_id"], profile.profile_id);
        let flights = response["flights"].as_array().unwrap();
        assert_eq!(flights.len(), 2);
        let vector = |value: &serde_json::Value| {
            DVec3::new(value[0].as_f64().unwrap(), value[1].as_f64().unwrap(), value[2].as_f64().unwrap())
        };
        for (flight, expected_input) in flights.iter().zip(request["flights"].as_array().unwrap()) {
            assert_eq!(flight["id"], expected_input["id"]);
            let initial = &expected_input["initial"];
            assert_eq!(flight["states"][0], *initial);
            let (mut position, mut velocity, mut spin) = (
                vector(&initial["position"]), vector(&initial["velocity"]), vector(&initial["spin"]),
            );
            let times = expected_input["times"].as_array().unwrap();
            assert_eq!(flight["states"].as_array().unwrap().len(), times.len());
            let mut previous_time = 0.0;
            for (state, time) in flight["states"].as_array().unwrap().iter().zip(times) {
                let time = time.as_f64().unwrap();
                (position, velocity, spin) = integrate_flight(
                    position, velocity, spin, time - previous_time, &profile,
                );
                previous_time = time;
                assert!(vector(&state["position"]).distance(position) < 1e-12);
                assert!(vector(&state["velocity"]).distance(velocity) < 1e-12);
                assert!(vector(&state["spin"]).distance(spin) < 1e-12);
            }
        }
    }
}

#[test]
fn rollout_rejects_invalid_batches_without_overwriting_output() {
    let temp = Temp::new();
    let input = temp.path("request.json");
    let output = temp.path("response.json");
    let profile = temp.path("profile.json");
    fs::write(&profile, include_str!("../../../physics_profiles/measured-v5.json")).unwrap();
    fs::write(&output, b"previous valid output").unwrap();
    let base = rollout_request();
    let mut invalid = Vec::new();
    for times in [vec![], vec![0.0, 0.0], vec![0.2, 0.1], vec![-0.1], vec![5.001], vec![0.0; 2001]] {
        let mut request = base.clone();
        request["flights"][1]["times"] = serde_json::json!(times);
        invalid.push(request);
    }
    for level in 0..3 {
        let mut request = base.clone();
        match level {
            0 => request["extra"] = true.into(),
            1 => request["flights"][0]["extra"] = true.into(),
            _ => request["flights"][0]["initial"]["extra"] = true.into(),
        }
        invalid.push(request);
    }
    let mut request = base.clone();
    request["schema_version"] = 2.into();
    invalid.push(request);
    let mut request = base.clone();
    request["flights"] = serde_json::json!([]);
    invalid.push(request);
    let mut request = base.clone();
    request["flights"][1]["id"] = request["flights"][0]["id"].clone();
    invalid.push(request);
    let mut request = base.clone();
    request["flights"][0]["id"] = "".into();
    invalid.push(request);
    let mut request = base.clone();
    request["flights"] = serde_json::json!(vec![base["flights"][0].clone(); 10_001]);
    invalid.push(request);
    let times: Vec<_> = (0..2000).map(|index| index as f64 * 0.001).collect();
    let flights: Vec<_> = (0..501).map(|index| {
        let mut flight = base["flights"][0].clone();
        flight["id"] = format!("flight-{index}").into();
        flight["times"] = serde_json::json!(times);
        flight
    }).collect();
    invalid.push(serde_json::json!({"schema_version": 1, "flights": flights}));
    let mut texts: Vec<_> = invalid.iter().map(|request| serde_json::to_string(request).unwrap()).collect();
    texts.push(serde_json::to_string(&base).unwrap().replace("0.0013", "NaN"));
    texts.push(serde_json::to_string(&base).unwrap().replace("0.0013", "1e400"));
    texts.push(serde_json::to_string(&base).unwrap().replace("-6.0", "1e400"));
    for text in texts {
        fs::write(&input, text).unwrap();
        let result = cli(&[
            "rollout", "--input", &input, "--profile", &profile, "--output", &output,
        ]);
        assert_eq!(result.status.code(), Some(2), "{result:?}");
        assert_eq!(fs::read(&output).unwrap(), b"previous valid output");
    }
}

#[test]
fn rollout_rejects_input_profile_output_aliases_atomically() {
    let temp = Temp::new();
    let input = temp.path("request.json");
    let profile = temp.path("profile.json");
    let request = serde_json::to_vec(&rollout_request()).unwrap();
    let profile_text = include_str!("../../../physics_profiles/measured-v5.json");
    fs::write(&input, &request).unwrap();
    fs::write(&profile, profile_text).unwrap();
    let input_alias = temp.0.join(".").join("request.json");
    for output in [input.as_str(), profile.as_str(), input_alias.to_str().unwrap()] {
        let result = cli(&[
            "rollout", "--input", &input, "--profile", &profile, "--output", output,
        ]);
        assert_eq!(result.status.code(), Some(2));
        assert_eq!(fs::read(&input).unwrap(), request);
        assert_eq!(fs::read_to_string(&profile).unwrap(), profile_text);
    }
    #[cfg(unix)]
    {
        let alias = temp.path("request-alias.json");
        std::os::unix::fs::symlink(&input, &alias).unwrap();
        assert_eq!(cli(&[
            "rollout", "--input", &input, "--profile", &profile, "--output", &alias,
        ]).status.code(), Some(2));
        assert_eq!(fs::read(&input).unwrap(), request);
        let hard_alias = temp.path("request-hardlink.json");
        fs::hard_link(&input, &hard_alias).unwrap();
        assert_eq!(cli(&[
            "rollout", "--input", &input, "--profile", &profile, "--output", &hard_alias,
        ]).status.code(), Some(2));
        assert_eq!(fs::read(&input).unwrap(), request);
    }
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
