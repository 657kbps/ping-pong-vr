mod rollout;

use pingpong_calibrate::{evaluate, fit, read_measurements, strict_profile, synthetic, FitOptions};
use pingpong_core::PhysicsProfile;
use serde_json::json;
use std::{collections::BTreeMap, env, fs, process};

const HELP:&str="physics-calibrate — reproducible offline physics profile fitting\n\nCommands:\n  validate --profile PROFILE.json\n  evaluate --input HOLDOUT.json|TELEMETRY.jsonl --profile PROFILE.json\n      [--output REPORT.json] [--huber 2] [--position-sigma 0.002]\n      [--velocity-sigma 0.03] [--spin-sigma 2]\n  rollout --input REQUEST.json --profile PROFILE.json --output RESPONSE.json\n      Exact runtime flight, no contacts; schema 1 flights: id, initial, times.\n      Initial has position/velocity/spin SI vectors; times strictly increase in 0..5s.\n      Time 0 returns initial state; response flights contain id and ordered states.\n      Limits: 10000 flights, 2000 times/flight, 1000000 total states.\n  synthesize --output SYNTHETIC.json [--profile PROFILE.json]\n  fit --input MEASUREMENTS.json|TELEMETRY.jsonl --output PROFILE.json\n      [--initial PROFILE.json] [--diagnostics REPORT.json] [--profile-id ID]\n      [--fit drag,magnus,spin,table,rubber] [--iterations 100] [--huber 2]\n      [--position-sigma 0.002] [--velocity-sigma 0.03] [--spin-sigma 2]\n\nAll units SI: seconds, metres, m/s, rad/s; Y up. No random seed or network.\nSynthetic data is explicitly marked and is not evidence of physical accuracy.\nSee docs/physics-calibration.md for schemas, capture steps and limitations.\n";
fn read(path: &str) -> Result<String, String> {
    fs::read_to_string(path).map_err(|e| format!("{}: {}", path, e))
}
fn write(path: &str, v: &impl serde::Serialize) -> Result<(), String> {
    let s = serde_json::to_string_pretty(v).map_err(|e| e.to_string())?;
    fs::write(path, s + "\n").map_err(|e| format!("{}: {}", path, e))
}
fn required<'a>(options: &'a BTreeMap<String, String>, key: &str) -> Result<&'a str, String> {
    options
        .get(key)
        .map(|s| s.as_str())
        .ok_or_else(|| format!("missing --{}", key))
}
fn number(options: &BTreeMap<String, String>, key: &str, default: f64) -> Result<f64, String> {
    match options.get(key) {
        Some(s) => s.parse().map_err(|_| format!("invalid --{}", key)),
        None => Ok(default),
    }
}
fn distinct_paths(paths: &[&str]) -> Result<(), String> {
    let mut seen = std::collections::BTreeSet::new();
    #[cfg(unix)]
    let mut seen_files = std::collections::BTreeSet::new();
    for path in paths {
        let path = std::path::Path::new(path);
        #[cfg(unix)]
        if let Ok(metadata) = fs::metadata(path) {
            use std::os::unix::fs::MetadataExt;
            if !seen_files.insert((metadata.dev(), metadata.ino())) {
                return Err("input, profile and output paths must not be hard-link aliases".into());
            }
        }
        let canonical = if path.exists() {
            fs::canonicalize(path)
        } else {
            let parent = path
                .parent()
                .filter(|p| !p.as_os_str().is_empty())
                .unwrap_or(std::path::Path::new("."));
            fs::canonicalize(parent).map(|p| p.join(path.file_name().unwrap_or_default()))
        }
        .map_err(|e| format!("{}: {}", path.display(), e))?;
        if !seen.insert(canonical) {
            return Err(
                "input, profile, output and diagnostics paths must be distinct (including aliases)"
                    .into(),
            );
        }
    }
    Ok(())
}
fn run() -> Result<(), String> {
    let args: Vec<_> = env::args().skip(1).collect();
    if args.is_empty() || args[0] == "--help" || args[0] == "-h" {
        print!("{}", HELP);
        return Ok(());
    }
    let command = &args[0];
    let allowed: &[&str] = match command.as_str() {
        "validate" => &["profile"],
        "rollout" => &["input", "profile", "output"],
        "synthesize" => &["output", "profile"],
        "evaluate" => &[
            "input",
            "profile",
            "output",
            "huber",
            "position-sigma",
            "velocity-sigma",
            "spin-sigma",
        ],
        "fit" => &[
            "input",
            "output",
            "initial",
            "diagnostics",
            "profile-id",
            "fit",
            "iterations",
            "huber",
            "position-sigma",
            "velocity-sigma",
            "spin-sigma",
        ],
        _ => return Err(format!("unknown command {}", command)),
    };
    let mut options = BTreeMap::new();
    let mut i = 1;
    while i < args.len() {
        let key = args[i]
            .strip_prefix("--")
            .ok_or("expected --option value")?;
        if !allowed.contains(&key) {
            return Err(format!("unknown --{}", key));
        }
        let value = args
            .get(i + 1)
            .ok_or_else(|| format!("missing value for --{}", key))?;
        if value.starts_with("--") {
            return Err(format!("missing value for --{}", key));
        }
        if options.insert(key.into(), value.clone()).is_some() {
            return Err(format!("duplicate --{}", key));
        }
        i += 2;
    }
    match command.as_str() {
        "validate" => {
            let p = strict_profile(&read(required(&options, "profile")?)?)?;
            println!(
                "valid schema_version={} profile_id={}",
                p.schema_version, p.profile_id
            );
        }
        "rollout" => {
            let input = required(&options, "input")?;
            let profile = required(&options, "profile")?;
            let output = required(&options, "output")?;
            distinct_paths(&[input, profile, output])?;
            let p = strict_profile(&read(profile)?)?;
            let response = rollout::run(&read(input)?, &p)?;
            write(output, &response)?;
        }
        "synthesize" => {
            if let Some(profile) = options.get("profile") {
                distinct_paths(&[profile, required(&options, "output")?])?;
            }
            let p = match options.get("profile") {
                Some(path) => strict_profile(&read(path)?)?,
                None => PhysicsProfile::default(),
            };
            write(required(&options, "output")?, &synthetic(&p))?;
            println!("wrote SYNTHETIC observations; no real measurements");
        }
        "evaluate" => {
            let input = required(&options, "input")?;
            let profile = required(&options, "profile")?;
            if let Some(output) = options.get("output") {
                distinct_paths(&[input, profile, output])?;
            }
            let data = read_measurements(&read(input)?)?;
            let p = strict_profile(&read(profile)?)?;
            let mut config = FitOptions::default();
            config.huber_delta = number(&options, "huber", config.huber_delta)?;
            config.position_sigma = number(&options, "position-sigma", config.position_sigma)?;
            config.velocity_sigma = number(&options, "velocity-sigma", config.velocity_sigma)?;
            config.spin_sigma = number(&options, "spin-sigma", config.spin_sigma)?;
            let report = evaluate(&p, &data, &config)?;
            let value = json!({"schema_version": 1, "profile_id": p.profile_id, "measurement_provenance": data.provenance, "evaluation": report});
            if let Some(output) = options.get("output") {
                write(output, &value)?;
            } else {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&value).map_err(|e| e.to_string())?
                );
            }
        }
        "fit" => {
            let input = required(&options, "input")?;
            let output = required(&options, "output")?;
            let mut paths = vec![input, output];
            if let Some(initial) = options.get("initial") {
                paths.push(initial);
            }
            if let Some(diagnostics) = options.get("diagnostics") {
                paths.push(diagnostics);
            }
            distinct_paths(&paths)?;
            let data = read_measurements(&read(input)?)?;
            let initial = match options.get("initial") {
                Some(path) => strict_profile(&read(path)?)?,
                None => PhysicsProfile::default(),
            };
            let mut config = FitOptions::default();
            if let Some(groups) = options.get("fit") {
                config.groups = groups.split(',').map(str::to_string).collect();
            }
            if let Some(iterations) = options.get("iterations") {
                config.max_iterations = iterations.parse().map_err(|_| "invalid --iterations")?;
            }
            config.huber_delta = number(&options, "huber", config.huber_delta)?;
            config.position_sigma = number(&options, "position-sigma", config.position_sigma)?;
            config.velocity_sigma = number(&options, "velocity-sigma", config.velocity_sigma)?;
            config.spin_sigma = number(&options, "spin-sigma", config.spin_sigma)?;
            let (mut p, diagnostics) = fit(&initial, &data, &config)?;
            p.profile_id = options
                .get("profile-id")
                .cloned()
                .unwrap_or_else(|| format!("{}-calibrated-v1", initial.profile_id));
            p.validate()?;
            let mut value = serde_json::to_value(&p).map_err(|e| e.to_string())?;
            value["calibration"] = json!({"tool":"pingpong-calibrate","tool_version":env!("CARGO_PKG_VERSION"),"method":"bounded finite-difference Levenberg-Marquardt with Huber IRLS","measurement_provenance":data.provenance,"groups":config.groups,"huber_delta":config.huber_delta,"position_sigma":config.position_sigma,"velocity_sigma":config.velocity_sigma,"spin_sigma":config.spin_sigma,"max_iterations":config.max_iterations,"diagnostics":diagnostics});
            // Validate exactly the serialized artifact before committing it.
            strict_profile(&serde_json::to_string(&value).map_err(|e| e.to_string())?)?;
            if let Some(path) = options.get("diagnostics") {
                write(path, &diagnostics)?;
            }
            write(output, &value)?;
            println!(
                "profile={} objective={:.9} -> {:.9} iterations={} converged={} warnings={}",
                p.profile_id,
                diagnostics.initial_objective,
                diagnostics.final_objective,
                diagnostics.iterations,
                diagnostics.converged,
                diagnostics.warnings.len()
            );
            if !diagnostics.converged {
                eprintln!(
                    "warning: fit reached iteration/stall limit; inspect embedded diagnostics"
                );
            }
        }
        _ => unreachable!(),
    }
    Ok(())
}
fn main() {
    if let Err(error) = run() {
        eprintln!("physics-calibrate: {}", error);
        process::exit(2);
    }
}
