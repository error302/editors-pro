use crate::analysis::beat_detect::{detect_beats, BeatDetectParams};
use crate::audio::decoder::AudioDecoder;
use serde::Serialize;

#[derive(Serialize)]
pub struct ClipAudioProposal {
    pub keep: Option<(u64, u64)>,
    pub cuts_ms: Vec<u64>,
}

pub fn analyze(path: &str, source_in: u64, duration: u64, beats: bool) -> Result<ClipAudioProposal, String> {
    static ANALYSIS: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _analysis = ANALYSIS.try_lock().map_err(|_| "An audio analysis is already running")?;
    const RATE: u32 = 8_000;
    let channels = if beats { 1 } else { 2 };
    let mut decoder = AudioDecoder::new();
    decoder.open(path)?;
    let limit = RATE as usize * channels as usize * 120;
    let audio = decoder.decode_with_limit(RATE, channels, Some(limit))?;
    let source_end = source_in.checked_add(duration).ok_or("Invalid clip range")?;
    // AAC and similar formats may be shorter than the video by a few samples.
    if audio.duration_ms.saturating_add(40) < source_end || audio.duration_ms <= source_in {
        return Err("Audio does not cover the selected clip".into());
    }
    let clip = audio.segment(source_in, source_end);
    let mut proposal = ClipAudioProposal { keep: None, cuts_ms: Vec::new() };
    if beats {
        let params = BeatDetectParams { sample_rate: RATE, window_size: 128, hop_size: 64, ..Default::default() };
        let mut candidates = detect_beats(&clip.samples, &params).beats;
        candidates.retain(|beat| beat.time_ms >= 100 && duration.saturating_sub(beat.time_ms) >= 100);
        candidates.sort_by(|a, b| b.strength.total_cmp(&a.strength));
        proposal.cuts_ms = candidates.iter().take(8).map(|beat| beat.time_ms).collect();
        proposal.cuts_ms.sort_unstable();
    } else {
        proposal.keep = silence_keep_range(&clip.samples, RATE, channels, duration);
    }
    Ok(proposal)
}

fn silence_keep_range(samples: &[f32], rate: u32, channels: u32, duration: u64) -> Option<(u64, u64)> {
    const WINDOW_MS: u64 = 20;
    const PADDING_MS: u64 = 100;
    const MIN_TRIM_MS: u64 = 250;
    // Check either channel's peak. A stereo downmix could cancel real signal.
    const SILENCE_PEAK: f32 = 0.01;
    let window = (rate as u64 * WINDOW_MS / 1000 * channels as u64) as usize;
    let audible = |samples: &[f32]| samples.iter().any(|sample| sample.abs() >= SILENCE_PEAK);
    let mut windows = samples.chunks(window);
    let first = windows.position(audible)? as u64;
    let last = windows.rposition(audible).map_or(first, |index| first + 1 + index as u64);
    let start = (first * WINDOW_MS).saturating_sub(PADDING_MS);
    let end = ((last + 1) * WINDOW_MS + PADDING_MS).min(duration);
    let start = if start >= MIN_TRIM_MS { start } else { 0 };
    let end = if duration - end >= MIN_TRIM_MS { end } else { duration };
    (start < end && (start > 0 || end < duration)).then_some((start, end))
}

#[cfg(test)]
mod tests {
    use super::silence_keep_range;

    #[test]
    fn retains_internal_silence_and_signal_on_either_channel() {
        let mut samples = vec![0.0; 4_000];
        for frame in (500..700).chain(1_200..1_500) {
            samples[frame * 2 + 1] = 0.25;
        }
        assert_eq!(silence_keep_range(&samples, 1_000, 2, 2_000), Some((400, 1_600)));
    }

    #[test]
    fn does_not_delete_an_entire_silent_clip() {
        assert_eq!(silence_keep_range(&[0.0; 1_000], 1_000, 1, 1_000), None);
    }
}
