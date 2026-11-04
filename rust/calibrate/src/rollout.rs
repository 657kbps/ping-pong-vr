//! Bounded offline access to the exact runtime flight integrator.
use pingpong_core::{integrate_flight, DVec3, PhysicsProfile};
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;

const MAX_FLIGHTS: usize = 10_000;
const MAX_TIMES: usize = 2_000;
const MAX_SAMPLES: usize = 1_000_000;
const MAX_TIME: f64 = 5.0;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Request {
    schema_version: u32,
    flights: Vec<Flight>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Flight {
    id: String,
    initial: State,
    times: Vec<f64>,
}
#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct State {
    position: [f64; 3],
    velocity: [f64; 3],
    spin: [f64; 3],
}
impl State {
    fn is_finite(&self) -> bool {
        self.position
            .iter()
            .chain(&self.velocity)
            .chain(&self.spin)
            .all(|value| value.is_finite())
    }
}
#[derive(Serialize)]
pub(crate) struct Response {
    schema_version: u32,
    profile_id: String,
    flights: Vec<FlightResult>,
}
#[derive(Serialize)]
struct FlightResult {
    id: String,
    states: Vec<State>,
}

pub(crate) fn run(text: &str, profile: &PhysicsProfile) -> Result<Response, String> {
    let request: Request = serde_json::from_str(text).map_err(|error| error.to_string())?;
    if request.schema_version != 1 {
        return Err("rollout schema_version must be 1".into());
    }
    if request.flights.is_empty() || request.flights.len() > MAX_FLIGHTS {
        return Err(format!("rollout needs 1..={MAX_FLIGHTS} flights"));
    }
    let mut ids = BTreeSet::new();
    let mut total_samples = 0;
    // Validate the entire batch before computing or writing any result.
    for flight in &request.flights {
        if flight.id.trim().is_empty() || flight.id.len() > 256 || !ids.insert(&flight.id) {
            return Err("flight ids must be unique, nonempty, and at most 256 bytes".into());
        }
        if !flight.initial.is_finite() {
            return Err(format!("flight {} initial state must be finite", flight.id));
        }
        if flight.times.is_empty() || flight.times.len() > MAX_TIMES {
            return Err(format!("each flight needs 1..={MAX_TIMES} times"));
        }
        total_samples += flight.times.len();
        if total_samples > MAX_SAMPLES {
            return Err(format!("rollout exceeds {MAX_SAMPLES} total samples"));
        }
        let mut previous = None;
        for &time in &flight.times {
            if !time.is_finite() || !(0.0..=MAX_TIME).contains(&time) {
                return Err(format!("rollout times must be finite and within 0..={MAX_TIME} seconds"));
            }
            if previous.is_some_and(|last| time <= last) {
                return Err("rollout times must be strictly increasing".into());
            }
            previous = Some(time);
        }
    }
    let mut results = Vec::with_capacity(request.flights.len());
    for flight in request.flights {
        let mut position = DVec3::from_array(flight.initial.position);
        let mut velocity = DVec3::from_array(flight.initial.velocity);
        let mut spin = DVec3::from_array(flight.initial.spin);
        let mut previous_time = 0.0;
        let mut states = Vec::with_capacity(flight.times.len());
        for time in flight.times {
            (position, velocity, spin) =
                integrate_flight(position, velocity, spin, time - previous_time, profile);
            previous_time = time;
            let state = State {
                position: position.to_array(),
                velocity: velocity.to_array(),
                spin: spin.to_array(),
            };
            if !state.is_finite() {
                return Err(format!("flight {} produced a nonfinite state", flight.id));
            }
            states.push(state);
        }
        results.push(FlightResult { id: flight.id, states });
    }
    Ok(Response {
        schema_version: 1,
        profile_id: profile.profile_id.clone(),
        flights: results,
    })
}
