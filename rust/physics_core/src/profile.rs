use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct RubberProfile {
    pub name: String,
    pub restitution_at_rest: f64,
    pub restitution_at_speed: f64,
    pub friction: f64,
    pub lateral_restitution: f64,
    pub throw_coefficient: f64,
    /// Optional linear normal-restitution model, e = at_rest + slope * speed.
    /// When absent the legacy exponential decay model is used.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub restitution_slope_per_m_s: Option<f64>,
    /// Optional retained fraction of the ball spin component normal to the
    /// impact surface. Sony AI fit 0.805 for their racket/ball combination.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub spin_damping: Option<f64>,
}
impl Default for RubberProfile {
    fn default() -> Self {
        Self {
            name: "BALANCED".into(),
            restitution_at_rest: 0.82,
            restitution_at_speed: 0.74,
            friction: 0.82,
            lateral_restitution: 0.6773,
            throw_coefficient: 1.0,
            restitution_slope_per_m_s: None,
            spin_damping: None,
        }
    }
}
impl RubberProfile {
    pub fn normalized(&self) -> Self {
        let mut r = self.clone();
        r.name = r.name.to_uppercase();
        r.restitution_at_rest = r.restitution_at_rest.clamp(0.55, 0.95);
        r.restitution_at_speed = r
            .restitution_at_speed
            .clamp(0.50, 0.92)
            .min(r.restitution_at_rest);
        r.friction = r.friction.clamp(0.40, 1.20);
        r.lateral_restitution = r.lateral_restitution.clamp(0.30, 0.90);
        r.throw_coefficient = r.throw_coefficient.clamp(1.0, 1.35);
        r.restitution_slope_per_m_s = r.restitution_slope_per_m_s.map(|v| v.clamp(-0.05, 0.0));
        r.spin_damping = r.spin_damping.map(|v| v.clamp(0.50, 1.0));
        r
    }
    pub fn validate(&self) -> Result<(), String> {
        if [
            Some(self.restitution_at_rest),
            Some(self.restitution_at_speed),
            Some(self.friction),
            Some(self.lateral_restitution),
            Some(self.throw_coefficient),
            self.restitution_slope_per_m_s,
            self.spin_damping,
        ]
        .iter()
        .flatten()
        .any(|x| !x.is_finite())
        {
            return Err("rubber parameters must be finite".into());
        }
        if self.normalized() != *self {
            return Err(
                "rubber parameters outside supported limits (name must be uppercase)".into(),
            );
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct DragRow {
    pub speed: f64,
    pub spin_points: Vec<f64>,
    pub cd_values: Vec<f64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct MagnusRow {
    pub speed: f64,
    pub m1: f64,
    pub s: f64,
    pub omega_b: f64,
    pub a: f64,
    pub b: f64,
    pub c: f64,
}

/// Optional measured aerodynamic tables. When present the runtime evaluates
/// CD(Re, spin-ratio) and CM(speed, |omega|) directly instead of the legacy
/// one-dimensional speed curves above.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct AeroTables {
    pub drag_rows: Vec<DragRow>,
    pub magnus_rows: Vec<MagnusRow>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct PhysicsProfile {
    pub schema_version: u32,
    pub profile_id: String,
    pub drag_speed_points: Vec<f64>,
    pub drag_speed_values: Vec<f64>,
    pub magnus_speed_points: Vec<f64>,
    pub magnus_speed_values: Vec<f64>,
    pub magnus_coeff: f64,
    pub magnus_spin_ratio_knee: f64,
    pub magnus_saturation_floor: f64,
    pub spin_decay: f64,
    pub table_restitution: f64,
    pub table_friction: f64,
    /// Empty curves preserve the scalar coefficients above.
    pub table_speed_points: Vec<f64>,
    pub table_restitution_values: Vec<f64>,
    pub table_friction_values: Vec<f64>,
    pub rubber_speed_decay: f64,
    pub rubber_presets: BTreeMap<String, RubberProfile>,
    /// Optional Sony AI measured CD/CM tables. `None` keeps the legacy curves.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub aero_tables: Option<AeroTables>,
}
impl Default for PhysicsProfile {
    fn default() -> Self {
        let balanced = RubberProfile::default();
        let soft = RubberProfile {
            name: "SOFT".into(),
            restitution_at_rest: 0.78,
            restitution_at_speed: 0.70,
            friction: 0.75,
            lateral_restitution: 0.6012,
            ..balanced.clone()
        };
        let hard = RubberProfile {
            name: "HARD".into(),
            restitution_at_rest: 0.86,
            restitution_at_speed: 0.78,
            friction: 0.93,
            lateral_restitution: 0.7500,
            ..balanced.clone()
        };
        Self {
            schema_version: 1,
            profile_id: "default".into(),
            drag_speed_points: vec![0.0, 6.0, 15.0, 28.0, 42.0],
            drag_speed_values: vec![0.134, 0.128, 0.126, 0.123, 0.120],
            magnus_speed_points: vec![0.0, 6.0, 15.0, 28.0, 42.0],
            magnus_speed_values: vec![1.04, 1.00, 0.98, 0.95, 0.93],
            magnus_coeff: 0.0022,
            magnus_spin_ratio_knee: 0.35,
            magnus_saturation_floor: 0.82,
            spin_decay: 0.12,
            table_restitution: 0.915,
            table_friction: 0.25,
            rubber_speed_decay: 12.0,
            table_speed_points: vec![],
            table_restitution_values: vec![],
            table_friction_values: vec![],
            rubber_presets: BTreeMap::from([
                ("soft".into(), soft),
                ("balanced".into(), balanced),
                ("hard".into(), hard),
            ]),
            aero_tables: None,
        }
    }
}
impl AeroTables {
    pub fn validate(&self) -> Result<(), String> {
        if self.drag_rows.len() < 2 || self.magnus_rows.len() < 2 {
            return Err("aero tables need at least two speed rows".into());
        }
        let mut previous = 0.0;
        for (index, row) in self.drag_rows.iter().enumerate() {
            if !row.speed.is_finite() || row.speed <= 0.0 || (index > 0 && row.speed <= previous) {
                return Err("drag row speeds must be finite, positive and increasing".into());
            }
            previous = row.speed;
            if row.spin_points.len() < 2
                || row.spin_points.len() != row.cd_values.len()
                || row
                    .spin_points
                    .iter()
                    .chain(&row.cd_values)
                    .any(|v| !v.is_finite() || *v < 0.0)
                || row.spin_points.windows(2).any(|v| v[1] <= v[0])
            {
                return Err("drag row spin points and CD values must be valid curves".into());
            }
        }
        previous = 0.0;
        for (index, row) in self.magnus_rows.iter().enumerate() {
            if !row.speed.is_finite() || row.speed <= 0.0 || (index > 0 && row.speed <= previous) {
                return Err("Magnus row speeds must be finite, positive and increasing".into());
            }
            previous = row.speed;
            if [row.m1, row.s, row.omega_b, row.a, row.b, row.c]
                .iter()
                .any(|v| !v.is_finite())
                || row.omega_b <= 0.0
            {
                return Err("Magnus row coefficients must be finite with omega_b > 0".into());
            }
        }
        Ok(())
    }
}

impl PhysicsProfile {
    pub fn validate(&self) -> Result<(), String> {
        if self.schema_version != 1 {
            return Err("unsupported schema_version (expected 1)".into());
        }
        if self.profile_id.trim().is_empty() {
            return Err("profile_id must not be empty".into());
        }
        for (name, points, values) in [
            ("drag", &self.drag_speed_points, &self.drag_speed_values),
            (
                "magnus",
                &self.magnus_speed_points,
                &self.magnus_speed_values,
            ),
        ] {
            if points.is_empty() || points.len() != values.len() {
                return Err(format!("{name} curve lengths must match and not be empty"));
            }
            if points
                .iter()
                .chain(values)
                .any(|v| !v.is_finite() || *v < 0.0)
                || points.windows(2).any(|p| p[1] <= p[0])
            {
                return Err(format!(
                    "{name} curve must be finite, nonnegative and strictly increasing in speed"
                ));
            }
        }
        if [
            self.magnus_coeff,
            self.magnus_spin_ratio_knee,
            self.spin_decay,
            self.table_friction,
        ]
        .iter()
        .any(|v| !v.is_finite() || *v < 0.0)
            || !self.table_restitution.is_finite()
            || !(0.0..=1.0).contains(&self.table_restitution)
            || !self.magnus_saturation_floor.is_finite()
            || !(0.0..=1.0).contains(&self.magnus_saturation_floor)
            || !self.rubber_speed_decay.is_finite()
            || self.rubber_speed_decay <= 0.0
        {
            return Err("invalid physical coefficient".into());
        }
        if self.table_speed_points.len() != self.table_restitution_values.len()
            || self.table_speed_points.len() != self.table_friction_values.len()
            || self
                .table_speed_points
                .iter()
                .chain(&self.table_friction_values)
                .any(|v| !v.is_finite() || *v < 0.0)
            || self.table_speed_points.windows(2).any(|v| v[1] <= v[0])
            || self
                .table_restitution_values
                .iter()
                .any(|v| !v.is_finite() || !(0.0..=1.0).contains(v))
        {
            return Err("invalid table impact-speed curves".into());
        }
        if let Some(tables) = &self.aero_tables {
            tables.validate()?;
        }
        for rubber in self.rubber_presets.values() {
            rubber.validate()?;
        }
        Ok(())
    }
    pub fn from_json(text: &str) -> Result<Self, String> {
        let p: Self = serde_json::from_str(text).map_err(|e| e.to_string())?;
        p.validate()?;
        Ok(p)
    }
}
pub fn sample_curve(points: &[f64], values: &[f64], x: f64) -> f64 {
    let n = points.len().min(values.len());
    if n == 0 {
        return 0.0;
    }
    if n == 1 || x <= points[0] {
        return values[0];
    }
    for i in 1..n {
        if x <= points[i] {
            let t =
                ((x - points[i - 1]) / (points[i] - points[i - 1]).max(0.000001)).clamp(0.0, 1.0);
            return values[i - 1] + (values[i] - values[i - 1]) * t;
        }
    }
    values[n - 1]
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn default_and_partial_roundtrip() {
        let p = PhysicsProfile::default();
        p.validate().unwrap();
        assert_eq!(
            PhysicsProfile::from_json(&serde_json::to_string(&p).unwrap()).unwrap(),
            p
        );
        assert_eq!(PhysicsProfile::from_json("{}").unwrap(), p);
    }
    #[test]
    fn partial_rubber_profiles_keep_legacy_options_explicit() {
        let missing = PhysicsProfile::from_json(r#"{"profile_id":"legacy"}"#).unwrap();
        assert_eq!(
            missing.rubber_presets,
            PhysicsProfile::default().rubber_presets
        );
        let partial = PhysicsProfile::from_json(
            r#"{"rubber_presets":{"hard":{"name":"HARD","friction":0.9}}}"#,
        )
        .unwrap();
        let hard = &partial.rubber_presets["hard"];
        assert_eq!(hard.friction, 0.9);
        assert_eq!(
            hard.restitution_at_rest,
            RubberProfile::default().restitution_at_rest
        );
        assert_eq!(
            hard.restitution_at_speed,
            RubberProfile::default().restitution_at_speed
        );
        assert_eq!(hard.restitution_slope_per_m_s, None);
        assert_eq!(hard.spin_damping, None);
        let explicit = PhysicsProfile::from_json(
            r#"{"rubber_presets":{"balanced":{"restitution_slope_per_m_s":-0.02},"hard":{"spin_damping":0.8}}}"#,
        )
        .unwrap();
        assert_eq!(
            explicit.rubber_presets["balanced"].restitution_slope_per_m_s,
            Some(-0.02)
        );
        assert_eq!(explicit.rubber_presets["balanced"].spin_damping, None);
        assert_eq!(
            explicit.rubber_presets["hard"].restitution_slope_per_m_s,
            None
        );
        assert_eq!(explicit.rubber_presets["hard"].spin_damping, Some(0.8));
        let canonical = serde_json::to_string(&explicit).unwrap();
        assert_eq!(PhysicsProfile::from_json(&canonical).unwrap(), explicit);
    }

    #[test]
    fn rejects_invalid_profile() {
        assert!(PhysicsProfile::from_json(r#"{"drag_speed_points":[1,1]}"#).is_err());
        assert!(PhysicsProfile::from_json(r#"{"schema_version":2}"#).is_err());
    }
}
