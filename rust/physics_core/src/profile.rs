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
        r
    }
    pub fn validate(&self) -> Result<(), String> {
        if [
            self.restitution_at_rest,
            self.restitution_at_speed,
            self.friction,
            self.lateral_restitution,
            self.throw_coefficient,
        ]
        .iter()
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
        }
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
    fn rejects_invalid_profile() {
        assert!(PhysicsProfile::from_json(r#"{"drag_speed_points":[1,1]}"#).is_err());
        assert!(PhysicsProfile::from_json(r#"{"schema_version":2}"#).is_err());
    }
}
