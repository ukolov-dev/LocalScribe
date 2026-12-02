use serde::{Deserialize, Serialize};

pub const CHUNK_SECONDS: usize = 20;
pub const OVERLAP_SECONDS: usize = 2;

#[derive(Deserialize, Serialize)]
pub struct ChunkResult {
    pub text: String,
    pub tokens: Vec<String>,
    pub timestamps: Option<Vec<f32>>,
}
