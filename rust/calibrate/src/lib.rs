//! Offline calibration against the exact runtime physics kernel.
use glam::DVec3;
use pingpong_core::{air_acceleration, rubber_contact, table_bounce, PhysicsProfile};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;

pub type Result<T> = std::result::Result<T, String>;

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Sample {
    pub t: f64,
    pub position: [f64; 3],
    pub velocity: [f64; 3],
    pub spin: [f64; 3],
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Trajectory {
    pub id: String,
    pub samples: Vec<Sample>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Contact {
    pub kind: String,
    #[serde(default)]
    pub rubber: Option<String>,
    pub velocity_in: [f64; 3],
    pub spin_in: [f64; 3],
    pub velocity_out: [f64; 3],
    pub spin_out: [f64; 3],
    #[serde(default = "up")]
    pub normal: [f64; 3],
    #[serde(default)]
    pub paddle_velocity: [f64; 3],
}
fn up() -> [f64; 3] {
    [0.0, 1.0, 0.0]
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Measurements {
    pub schema_version: u32,
    /// Required provenance. Synthetic fixtures must say synthetic.
    pub provenance: String,
    #[serde(default)]
    pub trajectories: Vec<Trajectory>,
    #[serde(default)]
    pub contacts: Vec<Contact>,
}
impl Measurements {
    pub fn validate(&self) -> Result<()> {
        if self.schema_version != 1 {
            return Err("measurement schema_version must be 1".into());
        }
        if self.provenance.trim().is_empty() {
            return Err("measurement provenance is required".into());
        }
        if self.trajectories.is_empty() && self.contacts.is_empty() {
            return Err("no measurements".into());
        }
        for tr in &self.trajectories {
            if tr.samples.len() < 2 {
                return Err(format!("trajectory {} needs at least two samples", tr.id));
            }
            for (i, s) in tr.samples.iter().enumerate() {
                if !s.t.is_finite()
                    || s.position
                        .iter()
                        .chain(&s.velocity)
                        .chain(&s.spin)
                        .any(|x| !x.is_finite())
                {
                    return Err("nonfinite trajectory sample".into());
                }
                if i > 0 && (s.t <= tr.samples[i - 1].t || s.t - tr.samples[i - 1].t > 1.0) {
                    return Err("timestamps must increase, with gaps <= 1 second".into());
                }
            }
            if tr.samples.last().unwrap().t - tr.samples[0].t > 30.0 {
                return Err("trajectory exceeds 30 second limit; split captures".into());
            }
        }
        for c in &self.contacts {
            if c.kind != "table" && c.kind != "rubber" {
                return Err("contact kind must be table or rubber".into());
            }
            if c.kind == "rubber" && c.rubber.as_deref().unwrap_or("").is_empty() {
                return Err("rubber contact needs rubber preset name".into());
            }
            if c.velocity_in
                .iter()
                .chain(&c.spin_in)
                .chain(&c.velocity_out)
                .chain(&c.spin_out)
                .chain(&c.normal)
                .chain(&c.paddle_velocity)
                .any(|x| !x.is_finite())
            {
                return Err("nonfinite contact".into());
            }
            if c.kind == "rubber" && (DVec3::from_array(c.normal).length() - 1.0).abs() > 0.001 {
                return Err("rubber normal must be unit length".into());
            }
        }
        Ok(())
    }
}

/// Reads strict measurement JSON or the telemetry helper's event envelope JSONL.
/// Each trajectory_sample must carry trajectory_id, t, position, velocity, spin.
/// End flight segments before contact; contact events carry the Contact fields.
pub fn read_measurements(text: &str) -> Result<Measurements> {
    if let Ok(data) = serde_json::from_str::<Measurements>(text) {
        data.validate()?;
        return Ok(data);
    }
    let mut trajectories: BTreeMap<String, Vec<Sample>> = BTreeMap::new();
    let mut contacts = Vec::new();
    let mut provenance =
        "device telemetry; simulated observations, not physical ground truth".to_string();
    for (line_no, line) in text.lines().enumerate() {
        if line.trim().is_empty() {
            continue;
        }
        let v: Value =
            serde_json::from_str(line).map_err(|e| format!("line {}: {}", line_no + 1, e))?;
        if v["schema_version"] != 1 {
            return Err(format!("line {}: unknown telemetry schema", line_no + 1));
        }
        let event = v["event"].as_str().ok_or("missing telemetry event")?;
        let mut data = v["data"].clone();
        match event {
            "session" => {
                if let Some(s) = data["provenance"].as_str() {
                    provenance = s.into();
                }
            }
            "trajectory_sample" => {
                let id = data["trajectory_id"]
                    .as_str()
                    .ok_or("trajectory_sample requires trajectory_id")?
                    .to_string();
                let obj = data.as_object_mut().ok_or("sample data must be object")?;
                obj.remove("trajectory_id");
                let sample: Sample = serde_json::from_value(data)
                    .map_err(|e| format!("line {} sample: {}", line_no + 1, e))?;
                trajectories.entry(id).or_default().push(sample);
            }
            "paddle_hit" | "table_bounced" => {
                let obj = data.as_object_mut().ok_or("contact data must be object")?;
                obj.insert(
                    "kind".into(),
                    json!(if event == "paddle_hit" {
                        "rubber"
                    } else {
                        "table"
                    }),
                );
                // Optional runtime diagnostics do not form measurements.
                let keys = [
                    "kind",
                    "rubber",
                    "velocity_in",
                    "spin_in",
                    "velocity_out",
                    "spin_out",
                    "normal",
                    "paddle_velocity",
                ];
                obj.retain(|k, _| keys.contains(&k.as_str()));
                contacts.push(
                    serde_json::from_value(data)
                        .map_err(|e| format!("line {} contact: {}", line_no + 1, e))?,
                );
            }
            _ => {}
        }
    }
    let data = Measurements {
        schema_version: 1,
        provenance,
        trajectories: trajectories
            .into_iter()
            .filter(|(_, s)| s.len() >= 2)
            .map(|(id, samples)| Trajectory { id, samples })
            .collect(),
        contacts,
    };
    data.validate()?;
    Ok(data)
}

#[derive(Clone, Debug)]
pub struct FitOptions {
    pub groups: Vec<String>,
    pub max_iterations: usize,
    pub huber_delta: f64,
    pub position_sigma: f64,
    pub velocity_sigma: f64,
    pub spin_sigma: f64,
}
impl Default for FitOptions {
    fn default() -> Self {
        Self {
            groups: vec![
                "drag".into(),
                "magnus".into(),
                "spin".into(),
                "table".into(),
                "rubber".into(),
            ],
            max_iterations: 100,
            huber_delta: 2.0,
            position_sigma: 0.002,
            velocity_sigma: 0.03,
            spin_sigma: 2.0,
        }
    }
}
#[derive(Clone, Debug, Serialize)]
pub struct ParameterDiagnostic {
    pub name: String,
    pub value: f64,
    pub lower: f64,
    pub upper: f64,
    pub sensitivity: f64,
    pub at_bound: bool,
}
#[derive(Clone, Debug, Serialize)]
pub struct ExperimentError {
    pub id: String,
    pub kind: String,
    pub position_rmse_m: Option<f64>,
    pub velocity_rmse_m_s: f64,
    pub spin_rmse_rad_s: f64,
}
#[derive(Clone, Debug, Serialize)]
pub struct Evaluation {
    pub robust_objective: f64,
    pub normalized_rms: f64,
    pub outlier_residual_count: usize,
    pub residual_count: usize,
    pub experiments: Vec<ExperimentError>,
}
/// Evaluate an independent holdout capture without changing any coefficients.
pub fn evaluate(
    profile: &PhysicsProfile,
    data: &Measurements,
    options: &FitOptions,
) -> Result<Evaluation> {
    profile.validate()?;
    data.validate()?;
    validate_options(options)?;
    let r = residuals(profile, data, options)?;
    Ok(evaluation_from_residuals(&r, data, options))
}
fn evaluation_from_residuals(r: &[f64], data: &Measurements, options: &FitOptions) -> Evaluation {
    let mut experiments = Vec::new();
    let mut offset = 0;
    let rms = |v: &[f64], start: usize, stride: usize, sigma: f64| {
        let mut sum = 0.0;
        let mut count = 0;
        for sample in v.chunks_exact(stride) {
            for component in &sample[start..start + 3] {
                sum += (component * sigma).powi(2);
                count += 1;
            }
        }
        (sum / count as f64).sqrt()
    };
    for trajectory in &data.trajectories {
        let n = (trajectory.samples.len() - 1) * 9;
        let values = &r[offset..offset + n];
        experiments.push(ExperimentError {
            id: trajectory.id.clone(),
            kind: "trajectory".into(),
            position_rmse_m: Some(rms(values, 0, 9, options.position_sigma)),
            velocity_rmse_m_s: rms(values, 3, 9, options.velocity_sigma),
            spin_rmse_rad_s: rms(values, 6, 9, options.spin_sigma),
        });
        offset += n;
    }
    for (index, contact) in data.contacts.iter().enumerate() {
        let values = &r[offset..offset + 6];
        experiments.push(ExperimentError {
            id: format!(
                "contact-{}-{}",
                index,
                contact.rubber.as_deref().unwrap_or("table")
            ),
            kind: contact.kind.clone(),
            position_rmse_m: None,
            velocity_rmse_m_s: rms(values, 0, 6, options.velocity_sigma),
            spin_rmse_rad_s: rms(values, 3, 6, options.spin_sigma),
        });
        offset += 6;
    }
    Evaluation {
        robust_objective: loss(r, options.huber_delta),
        normalized_rms: (r.iter().map(|v| v * v).sum::<f64>() / r.len() as f64).sqrt(),
        outlier_residual_count: r.iter().filter(|v| v.abs() > options.huber_delta).count(),
        residual_count: r.len(),
        experiments,
    }
}

#[derive(Clone, Debug, Serialize)]
pub struct Diagnostics {
    pub initial_objective: f64,
    pub final_objective: f64,
    pub iterations: usize,
    pub converged: bool,
    pub residual_count: usize,
    pub parameter_count: usize,
    pub weighted_rms: f64,
    pub outlier_residual_count: usize,
    pub parameters: Vec<ParameterDiagnostic>,
    pub warnings: Vec<String>,
    pub evaluation: Evaluation,
}
#[derive(Clone)]
struct Parameter {
    name: String,
    path: Vec<String>,
    lo: f64,
    hi: f64,
}
fn scalar(name: &str, lo: f64, hi: f64) -> Parameter {
    Parameter {
        name: name.into(),
        path: vec![name.into()],
        lo,
        hi,
    }
}
fn get(v: &Value, path: &[String]) -> f64 {
    let mut a = v;
    for k in path {
        a = if a.is_array() {
            &a[k.parse::<usize>().unwrap()]
        } else {
            &a[k]
        };
    }
    a.as_f64().unwrap()
}
fn set(v: &mut Value, path: &[String], x: f64) {
    if path.len() == 1 {
        if v.is_array() {
            v[path[0].parse::<usize>().unwrap()] = json!(x);
        } else {
            v[&path[0]] = json!(x);
        }
    } else {
        let a = if v.is_array() {
            &mut v[path[0].parse::<usize>().unwrap()]
        } else {
            &mut v[&path[0]]
        };
        set(a, &path[1..], x);
    }
}
fn parameters(base: &Value, data: &Measurements, o: &FitOptions) -> Result<Vec<Parameter>> {
    if base.get("aero_tables").is_some()
        && o.groups.iter().any(|group| group == "drag" || group == "magnus")
    {
        return Err(
            "aero_tables profiles evaluate CD/CM directly; fit drag/magnus on a legacy profile or select --fit table,rubber"
                .into(),
        );
    }
    let mut p = Vec::new();
    let mut groups_seen = std::collections::BTreeSet::new();
    for group in &o.groups {
        if !groups_seen.insert(group) {
            return Err(format!("duplicate fit group {}", group));
        }
        match group.as_str() {
            "drag" | "magnus" if !data.trajectories.is_empty() => {
                let key = format!("{}_speed_values", group);
                let n = base[&key]
                    .as_array()
                    .ok_or("missing profile speed curve")?
                    .len();
                // Fix the first Magnus ordinate: coefficient * speed curve has a scale ambiguity.
                for i in if group == "magnus" { 1 } else { 0 }..n {
                    p.push(Parameter {
                        name: format!("{}[{}]", key, i),
                        path: vec![key.clone(), i.to_string()],
                        lo: if group == "drag" { 0.001 } else { 0.05 },
                        hi: if group == "drag" { 0.5 } else { 3.0 },
                    });
                }
                if group == "magnus" {
                    p.extend([
                        scalar("magnus_coeff", 0.00001, 0.02),
                        scalar("magnus_spin_ratio_knee", 0.01, 2.0),
                        scalar("magnus_saturation_floor", 0.05, 1.0),
                    ]);
                }
            }
            "spin" if !data.trajectories.is_empty() => p.push(scalar("spin_decay", 0.0, 5.0)),
            "table" if data.contacts.iter().any(|c| c.kind == "table") => {
                let knots = base["table_speed_points"].as_array().map_or(0, Vec::len);
                if knots == 0 {
                    p.extend([
                        scalar("table_restitution", 0.1, 1.0),
                        scalar("table_friction", 0.0, 2.0),
                    ]);
                } else {
                    for (key, lower, upper) in [
                        ("table_restitution_values", 0.1, 1.0),
                        ("table_friction_values", 0.0, 2.0),
                    ] {
                        for i in 0..knots {
                            p.push(Parameter {
                                name: format!("{}[{}]", key, i),
                                path: vec![key.into(), i.to_string()],
                                lo: lower,
                                hi: upper,
                            });
                        }
                    }
                }
            }
            "rubber" if data.contacts.iter().any(|c| c.kind == "rubber") => {
                p.push(scalar("rubber_speed_decay", 0.1, 80.0));
                let names: std::collections::BTreeSet<_> = data
                    .contacts
                    .iter()
                    .filter(|c| c.kind == "rubber")
                    .filter_map(|c| c.rubber.clone())
                    .collect();
                for name in names {
                    let rubber = &base["rubber_presets"][&name];
                    if !rubber.is_object() {
                        return Err(format!("unknown rubber preset {}", name));
                    }
                    let linear = rubber.get("restitution_slope_per_m_s").is_some();
                    for (key, lo, hi) in [
                        ("restitution_at_rest", 0.55, 0.95),
                        ("restitution_at_speed", 0.50, 0.92),
                        ("friction", 0.40, 1.20),
                        ("lateral_restitution", 0.30, 0.90),
                        ("throw_coefficient", 1.0, 1.35),
                    ] {
                        if linear && key == "restitution_at_speed" {
                            continue;
                        }
                        p.push(Parameter {
                            name: format!("rubber_presets.{}.{}", name, key),
                            path: vec!["rubber_presets".into(), name.clone(), key.into()],
                            lo,
                            hi,
                        });
                    }
                    if linear {
                        p.push(Parameter {
                            name: format!("rubber_presets.{}.restitution_slope_per_m_s", name),
                            path: vec![
                                "rubber_presets".into(),
                                name.clone(),
                                "restitution_slope_per_m_s".into(),
                            ],
                            lo: -0.05,
                            hi: 0.0,
                        });
                    }
                }
            }
            "drag" | "magnus" | "spin" | "table" | "rubber" => {}
            _ => return Err(format!("unknown fit group {}", group)),
        }
    }
    if p.is_empty() {
        return Err("no selected parameters have observations".into());
    }
    Ok(p)
}
fn profile_at(base: &Value, params: &[Parameter], x: &[f64]) -> Result<PhysicsProfile> {
    let mut v = base.clone();
    for (p, x) in params.iter().zip(x) {
        set(&mut v, &p.path, p.lo + x * (p.hi - p.lo));
    }
    let mut profile: PhysicsProfile = serde_json::from_value(v).map_err(|e| e.to_string())?;
    // Project the coupled rubber inequality as well as the scalar box bounds.
    for rubber in profile.rubber_presets.values_mut() {
        rubber.restitution_at_speed = rubber.restitution_at_speed.min(rubber.restitution_at_rest);
    }
    profile.validate()?;
    Ok(profile)
}
/// RK4 at <= 1/720 s; air_acceleration already includes gravity.
pub fn advance(
    position: DVec3,
    velocity: DVec3,
    spin: DVec3,
    dt: f64,
    p: &PhysicsProfile,
) -> (DVec3, DVec3, DVec3) {
    let steps = (dt / (1.0 / 720.0)).ceil().max(1.0) as usize;
    let h = dt / steps as f64;
    let (mut pos, mut v, mut w) = (position, velocity, spin);
    for _ in 0..steps {
        let w_mid = w * (-p.spin_decay * h * 0.5).exp();
        let w_end = w * (-p.spin_decay * h).exp();
        let a = air_acceleration(v, w, p);
        let v2 = v + a * (h * 0.5);
        let b = air_acceleration(v2, w_mid, p);
        let v3 = v + b * (h * 0.5);
        let c = air_acceleration(v3, w_mid, p);
        let v4 = v + c * h;
        let d = air_acceleration(v4, w_end, p);
        pos += (v + 2.0 * v2 + 2.0 * v3 + v4) * (h / 6.0);
        v += (a + 2.0 * b + 2.0 * c + d) * (h / 6.0);
        w = w_end;
    }
    (pos, v, w)
}
fn push3(r: &mut Vec<f64>, pred: DVec3, actual: [f64; 3], sigma: f64) {
    r.extend(((pred - DVec3::from_array(actual)) / sigma).to_array());
}
fn residuals(p: &PhysicsProfile, data: &Measurements, o: &FitOptions) -> Result<Vec<f64>> {
    let mut r = Vec::new();
    for tr in &data.trajectories {
        let first = &tr.samples[0];
        let (mut pos, mut v, mut w) = (
            DVec3::from_array(first.position),
            DVec3::from_array(first.velocity),
            DVec3::from_array(first.spin),
        );
        let mut t = first.t;
        for s in &tr.samples[1..] {
            (pos, v, w) = advance(pos, v, w, s.t - t, p);
            t = s.t;
            push3(&mut r, pos, s.position, o.position_sigma);
            push3(&mut r, v, s.velocity, o.velocity_sigma);
            push3(&mut r, w, s.spin, o.spin_sigma);
        }
    }
    for c in &data.contacts {
        let vin = DVec3::from_array(c.velocity_in);
        let win = DVec3::from_array(c.spin_in);
        let (v, w) = if c.kind == "table" {
            table_bounce(vin, win, p)
        } else {
            let name = c.rubber.as_ref().unwrap();
            let rubber = p
                .rubber_presets
                .get(name)
                .ok_or_else(|| format!("unknown rubber preset {}", name))?;
            rubber_contact(
                DVec3::from_array(c.normal),
                vin,
                win,
                DVec3::from_array(c.paddle_velocity),
                rubber,
                p,
            )
        };
        push3(&mut r, v, c.velocity_out, o.velocity_sigma);
        push3(&mut r, w, c.spin_out, o.spin_sigma);
    }
    if r.iter().any(|v| !v.is_finite()) {
        return Err("nonfinite physics residual".into());
    }
    Ok(r)
}
fn loss(r: &[f64], delta: f64) -> f64 {
    r.iter()
        .map(|x| {
            if x.abs() <= delta {
                0.5 * x * x
            } else {
                delta * (x.abs() - 0.5 * delta)
            }
        })
        .sum()
}
fn solve(mut a: Vec<Vec<f64>>, mut b: Vec<f64>) -> Option<Vec<f64>> {
    let n = b.len();
    for i in 0..n {
        let pivot = (i..n).max_by(|&a1, &b1| a[a1][i].abs().total_cmp(&a[b1][i].abs()))?;
        if a[pivot][i].abs() < 1e-18 {
            return None;
        }
        a.swap(i, pivot);
        b.swap(i, pivot);
        for j in i + 1..n {
            let f = a[j][i] / a[i][i];
            for k in i..n {
                a[j][k] -= f * a[i][k];
            }
            b[j] -= f * b[i];
        }
    }
    let mut x = vec![0.0; n];
    for i in (0..n).rev() {
        x[i] = (b[i] - (i + 1..n).map(|j| a[i][j] * x[j]).sum::<f64>()) / a[i][i];
    }
    Some(x)
}
fn jacobian(
    base: &Value,
    params: &[Parameter],
    x: &[f64],
    r: &[f64],
    data: &Measurements,
    o: &FitOptions,
) -> Result<Vec<Vec<f64>>> {
    let _ = r;
    let mut columns = Vec::new();
    for i in 0..x.len() {
        let mut plus = x.to_vec();
        let mut minus = x.to_vec();
        plus[i] = (x[i] + 1e-5).min(1.0);
        minus[i] = (x[i] - 1e-5).max(0.0);
        let denominator = plus[i] - minus[i];
        let high = residuals(&profile_at(base, params, &plus)?, data, o)?;
        let low = residuals(&profile_at(base, params, &minus)?, data, o)?;
        columns.push(
            high.iter()
                .zip(&low)
                .map(|(a, b)| (a - b) / denominator)
                .collect(),
        );
    }
    Ok(columns)
}
fn validate_options(o: &FitOptions) -> Result<()> {
    if o.max_iterations == 0
        || o.max_iterations > 10000
        || !o.huber_delta.is_finite()
        || o.huber_delta <= 0.0
        || [o.position_sigma, o.velocity_sigma, o.spin_sigma]
            .iter()
            .any(|s| !s.is_finite() || *s <= 0.0)
    {
        return Err("invalid optimizer options".into());
    }
    Ok(())
}
pub fn fit(
    initial: &PhysicsProfile,
    data: &Measurements,
    o: &FitOptions,
) -> Result<(PhysicsProfile, Diagnostics)> {
    initial.validate()?;
    data.validate()?;
    validate_options(o)?;
    let base = serde_json::to_value(initial).map_err(|e| e.to_string())?;
    let params = parameters(&base, data, o)?;
    let mut x: Vec<_> = params
        .iter()
        .map(|p| ((get(&base, &p.path) - p.lo) / (p.hi - p.lo)).clamp(0.0, 1.0))
        .collect();
    let mut r = residuals(&profile_at(&base, &params, &x)?, data, o)?;
    let initial_objective = loss(&r, o.huber_delta);
    let mut objective = initial_objective;
    let mut lambda = 1e-3;
    let mut iterations = 0;
    let mut converged = objective < 1e-12;
    for iteration in 0..o.max_iterations {
        if converged {
            break;
        }
        iterations = iteration + 1;
        let j = jacobian(&base, &params, &x, &r, data, o)?;
        let n = x.len();
        let mut a = vec![vec![0.0; n]; n];
        let mut b = vec![0.0; n];
        for k in 0..r.len() {
            let weight = if r[k].abs() > o.huber_delta {
                o.huber_delta / r[k].abs()
            } else {
                1.0
            };
            for i in 0..n {
                b[i] -= j[i][k] * weight * r[k];
                for l in 0..=i {
                    a[i][l] += j[i][k] * weight * j[l][k];
                }
            }
        }
        for i in 0..n {
            for l in 0..i {
                a[l][i] = a[i][l];
            }
            a[i][i] += lambda * (a[i][i] + 1.0);
        }
        let step = solve(a, b).ok_or("singular optimizer matrix")?;
        let trial: Vec<_> = x
            .iter()
            .zip(&step)
            .map(|(x, s)| (x + s).clamp(0.0, 1.0))
            .collect();
        let rr = residuals(&profile_at(&base, &params, &trial)?, data, o)?;
        let candidate = loss(&rr, o.huber_delta);
        if candidate < objective {
            let improvement = objective - candidate;
            let move_size = x
                .iter()
                .zip(&trial)
                .map(|(a, b)| (a - b).abs())
                .fold(0.0, f64::max);
            x = trial;
            r = rr;
            objective = candidate;
            lambda = (lambda * 0.3).max(1e-12);
            if objective < 1e-12 || (improvement < 1e-9 * (1.0 + objective) && move_size < 1e-6) {
                converged = true;
                break;
            }
        } else {
            lambda *= 10.0;
            if lambda > 1e14 {
                converged = objective < 1e-9;
                break;
            }
        }
    }
    let profile = profile_at(&base, &params, &x)?;
    let columns = jacobian(&base, &params, &x, &r, data, o)?;
    let mut warnings = Vec::new();
    let final_value = serde_json::to_value(&profile).map_err(|e| e.to_string())?;
    let diagnostics = params
        .iter()
        .zip(&x)
        .zip(&columns)
        .map(|((p, x), j)| {
            let sensitivity = j.iter().map(|v| v * v).sum::<f64>().sqrt();
            if sensitivity < 1e-4 {
                warnings.push(format!(
                    "{} has no measurable sensitivity; collect more diverse measurements",
                    p.name
                ));
            }
            ParameterDiagnostic {
                name: p.name.clone(),
                value: get(&final_value, &p.path),
                lower: p.lo,
                upper: p.hi,
                sensitivity,
                at_bound: *x < 1e-5 || *x > 1.0 - 1e-5,
            }
        })
        .collect();
    for i in 0..columns.len() {
        for j in i + 1..columns.len() {
            let dot = columns[i]
                .iter()
                .zip(&columns[j])
                .map(|(a, b)| a * b)
                .sum::<f64>();
            let norm = (columns[i].iter().map(|v| v * v).sum::<f64>()
                * columns[j].iter().map(|v| v * v).sum::<f64>())
            .sqrt();
            if norm > 1e-8 && (dot / norm).abs() > 0.9999 {
                warnings.push(format!(
                    "{} and {} are nearly collinear; do not interpret these values independently",
                    params[i].name, params[j].name
                ));
            }
        }
    }
    if !converged {
        warnings
            .push("iteration/stall limit reached; inspect diagnostics before using profile".into());
    }
    warnings.push("Magnus first curve ordinate and all curve speed knots are fixed to remove scale ambiguity; endpoints outside observed speeds remain extrapolation".into());
    let d = Diagnostics {
        initial_objective,
        final_objective: objective,
        iterations,
        converged,
        residual_count: r.len(),
        parameter_count: params.len(),
        weighted_rms: (r.iter().map(|v| v * v).sum::<f64>() / r.len() as f64).sqrt(),
        outlier_residual_count: r.iter().filter(|v| v.abs() > o.huber_delta).count(),
        parameters: diagnostics,
        warnings,
        evaluation: evaluation_from_residuals(&r, data, o),
    };
    Ok((profile, d))
}

/// Deterministic model-generated observations; never a physical validation dataset.
pub fn synthetic(profile: &PhysicsProfile) -> Measurements {
    let mut trajectories = Vec::new();
    for (index, speed) in [0.4, 2.0, 5.0, 9.0, 17.0, 28.0, 40.0, 50.0]
        .iter()
        .enumerate()
    {
        for (j, ratio) in [0.0, 0.15, 0.36, 0.43, 0.8, 1.4].iter().enumerate() {
            let (mut pos, mut v, mut w) = (
                DVec3::new(0.0, 1.0, 0.0),
                DVec3::new(*speed, 0.8, 0.3),
                DVec3::new(0.0, ratio * speed / 0.02, ratio * speed / 0.035),
            );
            let mut samples = vec![Sample {
                t: 0.0,
                position: pos.to_array(),
                velocity: v.to_array(),
                spin: w.to_array(),
            }];
            for k in 1..=6 {
                let t = k as f64 * 0.025;
                let dt = t - samples.last().unwrap().t;
                (pos, v, w) = advance(pos, v, w, dt, profile);
                samples.push(Sample {
                    t,
                    position: pos.to_array(),
                    velocity: v.to_array(),
                    spin: w.to_array(),
                });
            }
            trajectories.push(Trajectory {
                id: format!("synthetic-{}-{}", index, j),
                samples,
            });
        }
    }
    let mut contacts = Vec::new();
    for down in [0.3, 1.0, 3.0, 8.0] {
        for lateral in [0.1, 2.0, 15.0] {
            let v = DVec3::new(lateral, -down, 0.8);
            let w = DVec3::new(40.0, 12.0, -60.0);
            let (out, spin) = table_bounce(v, w, profile);
            contacts.push(Contact {
                kind: "table".into(),
                rubber: None,
                velocity_in: v.to_array(),
                spin_in: w.to_array(),
                velocity_out: out.to_array(),
                spin_out: spin.to_array(),
                normal: up(),
                paddle_velocity: [0.0; 3],
            });
        }
    }
    for (name, rubber) in &profile.rubber_presets {
        for down in [0.2, 1.0, 4.0, 12.0, 24.0, 40.0] {
            for lateral in [0.1, 3.0, 20.0, 90.0] {
                let v = DVec3::new(lateral, -down, 0.8);
                let w = DVec3::new(40.0, 12.0, -60.0);
                let pv = DVec3::new(0.4, 0.1, 0.0);
                let (out, spin) = rubber_contact(DVec3::Y, v, w, pv, rubber, profile);
                contacts.push(Contact {
                    kind: "rubber".into(),
                    rubber: Some(name.clone()),
                    velocity_in: v.to_array(),
                    spin_in: w.to_array(),
                    velocity_out: out.to_array(),
                    spin_out: spin.to_array(),
                    normal: up(),
                    paddle_velocity: pv.to_array(),
                });
            }
        }
    }
    Measurements {
        schema_version: 1,
        provenance:
            "SYNTHETIC: exact pingpong_core model outputs; no real device or physical measurements"
                .into(),
        trajectories,
        contacts,
    }
}

pub fn strict_profile(text: &str) -> Result<PhysicsProfile> {
    let v: Value = serde_json::from_str(text).map_err(|e| e.to_string())?;
    for field in [
        "schema_version",
        "profile_id",
        "drag_speed_points",
        "drag_speed_values",
        "magnus_speed_points",
        "magnus_speed_values",
        "magnus_coeff",
        "magnus_spin_ratio_knee",
        "magnus_saturation_floor",
        "spin_decay",
        "table_restitution",
        "table_friction",
        "rubber_speed_decay",
    ] {
        if v.get(field).is_none() {
            return Err(format!("strict profile missing {}", field));
        }
    }
    let allowed = [
        "schema_version",
        "profile_id",
        "drag_speed_points",
        "drag_speed_values",
        "magnus_speed_points",
        "magnus_speed_values",
        "magnus_coeff",
        "magnus_spin_ratio_knee",
        "magnus_saturation_floor",
        "spin_decay",
        "table_restitution",
        "table_friction",
        "table_speed_points",
        "table_restitution_values",
        "table_friction_values",
        "rubber_speed_decay",
        "rubber_presets",
        "aero_tables",
        "calibration",
    ];
    for key in v.as_object().ok_or("profile must be an object")?.keys() {
        if !allowed.contains(&key.as_str()) {
            return Err(format!("unknown profile field {}", key));
        }
    }
    if v.get("calibration")
        .is_some_and(|metadata| !metadata.is_object())
    {
        return Err("calibration metadata must be an object".into());
    }
    if let Some(rubbers) = v.get("rubber_presets") {
        for (name, rubber) in rubbers
            .as_object()
            .ok_or("rubber_presets must be an object")?
        {
            let required = [
                "name",
                "restitution_at_rest",
                "restitution_at_speed",
                "friction",
                "lateral_restitution",
                "throw_coefficient",
            ];
            let optional = ["restitution_slope_per_m_s", "spin_damping"];
            let object = rubber.as_object().ok_or("rubber preset must be object")?;
            for key in required {
                if !object.contains_key(key) {
                    return Err(format!("rubber preset {} missing {}", name, key));
                }
            }
            for key in object.keys() {
                if !required.contains(&key.as_str()) && !optional.contains(&key.as_str()) {
                    return Err(format!("unknown rubber field {}", key));
                }
            }
        }
    }
    let p: PhysicsProfile = serde_json::from_value(v).map_err(|e| e.to_string())?;
    p.validate()?;
    Ok(p)
}
