pub const SAMPLE_RATE_HZ: usize = 16_000;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MultilingualChunk {
    pub decode_start: usize,
    pub decode_end: usize,
    pub output_start: usize,
    pub output_end: usize,
}

pub fn build_multilingual_chunk_plan(
    total_samples: usize,
    chunk_seconds: usize,
    overlap_seconds: usize,
) -> Vec<MultilingualChunk> {
    if total_samples == 0 {
        return Vec::new();
    }

    let chunk_size = SAMPLE_RATE_HZ * chunk_seconds.max(1);
    let overlap_size = (SAMPLE_RATE_HZ * overlap_seconds).min(chunk_size / 2);
    let chunk_count = ((total_samples + chunk_size - 1) / chunk_size).max(1);
    let mut chunks = Vec::with_capacity(chunk_count);

    for chunk_index in 0..chunk_count {
        let output_start = chunk_index * chunk_size;
        let output_end = ((chunk_index + 1) * chunk_size).min(total_samples);
        if output_start >= output_end {
            continue;
        }

        chunks.push(MultilingualChunk {
            decode_start: output_start.saturating_sub(overlap_size),
            decode_end: output_end.saturating_add(overlap_size).min(total_samples),
            output_start,
            output_end,
        });
    }

    chunks
}
