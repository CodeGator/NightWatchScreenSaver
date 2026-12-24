//! The night is all worked out in the shader, so there is nothing to move on here.

use crate::options::Options;

pub struct Model;

impl Model {
    pub fn new(_options: &Options, _aspect: f32, _seed: u64) -> Self {
        Model
    }

    pub fn step(&mut self, _dt: f32) {}

    /// The shader reads nothing from here, but the buffer cannot be empty.
    pub fn data(&self) -> &[f32] {
        &[0.0]
    }
}
