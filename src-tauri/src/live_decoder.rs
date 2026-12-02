use serde::Serialize;
use sherpa_onnx::{OnlineRecognizer, OnlineRecognizerConfig};
use std::io::{self, Read, Write};

pub const SAMPLE_RATE: i32 = 16_000;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Caption<'a> {
    microphone: bool,
    text: &'a str,
    is_final: bool,
}

pub fn recognizer(config: &mut OnlineRecognizerConfig) -> Option<OnlineRecognizer> {
    config.model_config.num_threads =
        std::thread::available_parallelism().map_or(1, |n| n.get().min(4)) as i32;
    config.model_config.provider = Some("cpu".into());
    config.decoding_method = Some("greedy_search".into());
    config.rule1_min_trailing_silence = 2.4;
    config.rule2_min_trailing_silence = 0.8;
    OnlineRecognizer::create(config)
}

pub fn stream(recognizer: &OnlineRecognizer) -> io::Result<()> {
    let streams = [recognizer.create_stream(), recognizer.create_stream()];
    let mut last = [String::new(), String::new()];
    let mut input = io::stdin().lock();
    let mut output = io::stdout().lock();
    loop {
        let Some((track, samples)) = read_packet(&mut input)? else {
            break;
        };
        let stream = &streams[track];
        stream.accept_waveform(SAMPLE_RATE, &samples);
        if !recognizer.is_ready(stream) {
            continue;
        }
        while recognizer.is_ready(stream) {
            recognizer.decode(stream);
        }
        let is_final = recognizer.is_endpoint(stream);
        let result = recognizer
            .get_result(stream)
            .ok_or_else(|| io::Error::other("Движок Live не вернул результат."))?;
        let text = result.text.trim();
        if last[track] != text || (is_final && !text.is_empty()) {
            serde_json::to_writer(
                &mut output,
                &Caption {
                    microphone: track == 1,
                    text,
                    is_final,
                },
            )?;
            writeln!(output)?;
            output.flush()?;
        }
        if is_final {
            last[track].clear();
            recognizer.reset(stream);
        } else {
            last[track] = text.to_owned();
        }
    }
    Ok(())
}

// The capture process sends a track byte, a little-endian sample count and mono float32 PCM.
fn read_packet(input: &mut impl Read) -> io::Result<Option<(usize, Vec<f32>)>> {
    let mut track = [0];
    if input.read(&mut track)? == 0 {
        return Ok(None);
    }
    let mut count = [0; 4];
    input.read_exact(&mut count)?;
    let count = u32::from_le_bytes(count) as usize;
    if track[0] > 1 || !(1..=16_000).contains(&count) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "Invalid Live audio packet.",
        ));
    }
    let mut bytes = vec![0; count * 4];
    input.read_exact(&mut bytes)?;
    let samples = bytes
        .chunks_exact(4)
        .map(|p| {
            let value = f32::from_le_bytes(p.try_into().expect("PCM frame"));
            if value.is_finite() {
                value.clamp(-1.0, 1.0)
            } else {
                0.0
            }
        })
        .collect();
    Ok(Some((track[0] as usize, samples)))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_invalid_packets_and_keeps_track_identity() {
        let mut bytes = vec![1, 1, 0, 0, 0];
        bytes.extend(0.25f32.to_le_bytes());
        assert_eq!(
            read_packet(&mut bytes.as_slice()).unwrap(),
            Some((1, vec![0.25]))
        );
        assert!(read_packet(&mut [3, 1, 0, 0, 0].as_slice()).is_err());
        assert!(read_packet(&mut [0, 1, 0, 0, 0].as_slice()).is_err());
        assert!(read_packet(&mut [].as_slice()).unwrap().is_none());
    }
}
