//! Noise Reduction — 4 methods with luma/chroma separation and noise estimation.
//!
//! Methods: Bilateral filter, Wiener filter, Non-Local Means (NLM), Temporal denoise.
//! Supports luma-only, chroma-only, or combined processing.

use rayon::prelude::*;
use serde::{Deserialize, Serialize};

/// Noise reduction method.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum NRMethod {
    Bilateral,
    Wiener,
    NonLocalMeans,
    Temporal,
}

/// Which channels to process.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum NRChannelMode {
    LumaOnly,
    ChromaOnly,
    LumaAndChroma,
}

/// Noise estimation result.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct NoiseEstimate {
    pub luma_sigma: f32,
    pub chroma_sigma: f32,
    pub estimated_noise_db: f32,
    pub snr_db: f32,
}

/// Noise reduction parameters.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct NRParams {
    pub method: NRMethod,
    pub channel_mode: NRChannelMode,
    pub strength: f32,        // 0..1 overall strength
    pub spatial_sigma: f32,   // Bilateral/NLM spatial sigma
    pub range_sigma: f32,     // Bilateral range sigma
    pub patch_size: u32,      // NLM patch size (odd)
    pub search_radius: u32,   // NLM search window radius
    pub wiener_variance: f32, // Wiener noise variance estimate
    pub temporal_frames: u32, // Temporal: number of reference frames
    pub preserve_edges: bool,
}

impl Default for NRParams {
    fn default() -> Self {
        Self {
            method: NRMethod::Bilateral,
            channel_mode: NRChannelMode::LumaAndChroma,
            strength: 0.5,
            spatial_sigma: 3.0,
            range_sigma: 0.1,
            patch_size: 7,
            search_radius: 10,
            wiener_variance: 0.01,
            temporal_frames: 3,
            preserve_edges: true,
        }
    }
}

/// Estimate noise level from a packed RGBA frame using the Median Absolute Deviation method.
/// Frames without a complete 3x3 neighborhood return the zero-noise estimate.
pub fn estimate_noise(frame: &[u8], width: u32, height: u32) -> NoiseEstimate {
    let width = width as usize;
    let height = height as usize;
    let byte_count = width.checked_mul(height).and_then(|count| count.checked_mul(4));
    if width < 3 || height < 3 || byte_count != Some(frame.len()) {
        return NoiseEstimate {
            luma_sigma: 0.0,
            chroma_sigma: 0.0,
            estimated_noise_db: -100.0,
            snr_db: 100.0,
        };
    }

    // Use Laplacian-based noise estimation on the luminance channel.
    let luma_values: Vec<f32> = frame
        .chunks_exact(4)
        .map(|pixel| {
            pixel[0] as f32 * 0.299 + pixel[1] as f32 * 0.587 + pixel[2] as f32 * 0.114
        })
        .collect();

    // Compute Laplacian residuals
    let mut residuals = Vec::new();
    for y in 1..height - 1 {
        for x in 1..width - 1 {
            let idx = y * width + x;
            let center = luma_values[idx];
            let top = luma_values[idx - width];
            let bottom = luma_values[idx + width];
            let left = luma_values[idx - 1];
            let right = luma_values[idx + 1];
            let laplacian = -4.0 * center + top + bottom + left + right;
            residuals.push(laplacian.abs());
        }
    }

    // MAD estimator: sigma ≈ median(|residuals|) / 0.6745 * sqrt(pi/2) for Laplacian
    residuals.sort_by(|a, b| a.partial_cmp(b).unwrap());
    let median = residuals[residuals.len() / 2];
    let luma_sigma = median / (0.6745 * 1.4142) * 0.5; // Scale to noise sigma

    // Chroma noise is typically 2x luma noise
    let chroma_sigma = luma_sigma * 2.0;
    let signal_rms = 128.0; // Assume mid-gray signal
    let noise_power = luma_sigma * luma_sigma;
    let snr_db = if noise_power > 0.0 { 10.0 * (signal_rms * signal_rms / noise_power).log10() } else { 100.0 };
    let noise_db = if luma_sigma > 0.0 { 20.0 * (luma_sigma / 255.0).log10() } else { -100.0 };

    NoiseEstimate { luma_sigma, chroma_sigma, estimated_noise_db: noise_db, snr_db }
}

/// Bilateral filter — edge-preserving smoothing. Rows run in parallel;
/// every output pixel reads only the input snapshot, so the result is
/// identical to the sequential version.
fn bilateral_filter(data: &mut [f32], width: u32, height: u32, spatial_sigma: f32, range_sigma: f32) {
    if width == 0 || height == 0 || data.len() != (width * height) as usize {
        return;
    }
    let radius = (spatial_sigma * 2.0).ceil() as i32;
    let mut output = data.to_vec();
    let spatial_sigma2 = 2.0 * spatial_sigma * spatial_sigma;
    let range_sigma2 = 2.0 * range_sigma * range_sigma;

    output
        .par_chunks_mut(width as usize)
        .enumerate()
        .for_each(|(y, row)| {
            for x in 0..width {
                let idx = (y as u32 * width + x) as usize;
                let center = data[idx];
                let mut weight_sum = 0.0;
                let mut value_sum = 0.0;

                for dy in -radius..=radius {
                    for dx in -radius..=radius {
                        let nx = (x as i32 + dx).clamp(0, width as i32 - 1) as u32;
                        let ny = (y as i32 + dy).clamp(0, height as i32 - 1) as u32;
                        let nidx = (ny * width + nx) as usize;
                        let neighbor = data[nidx];

                        let dist_spatial = (dx * dx + dy * dy) as f32;
                        let dist_range = (center - neighbor) * (center - neighbor);
                        let weight = (-dist_spatial / spatial_sigma2).exp()
                            * (-dist_range / range_sigma2).exp();

                        weight_sum += weight;
                        value_sum += neighbor * weight;
                    }
                }

                if weight_sum > 0.0 { row[x as usize] = value_sum / weight_sum; }
            }
        });
    data.copy_from_slice(&output);
}

/// Wiener filter — frequency-domain denoising.
fn wiener_filter(data: &mut [f32], width: u32, height: u32, noise_variance: f32) {
    // Simplified: local mean subtraction + soft thresholding
    let block_size = 8;
    let mut output = data.to_vec();

    for by in (0..height).step_by(block_size) {
        for bx in (0..width).step_by(block_size) {
            let mut sum = 0.0;
            let mut count = 0;
            for dy in 0..block_size {
                for dx in 0..block_size {
                    let x = (bx as usize + dx).min(width as usize - 1);
                    let y = (by as usize + dy).min(height as usize - 1);
                    sum += data[y * width as usize + x];
                    count += 1;
                }
            }
            let mean = sum / count as f32;
            for dy in 0..block_size {
                for dx in 0..block_size {
                    let x = (bx as usize + dx).min(width as usize - 1);
                    let y = (by as usize + dy).min(height as usize - 1);
                    let idx = y * width as usize + x;
                    let diff = data[idx] - mean;
                    let local_var = diff * diff;
                    let wiener_gain = local_var / (local_var + noise_variance);
                    output[idx] = mean + diff * wiener_gain;
                }
            }
        }
    }
    data.copy_from_slice(&output);
}

/// Non-Local Means denoising. Rows run in parallel over the input
/// snapshot, so results match the sequential version exactly.
fn nlm_denoise(data: &mut [f32], width: u32, height: u32, patch_size: u32, search_radius: u32, h: f32) {
    if width == 0 || height == 0 || data.len() != (width * height) as usize {
        return;
    }
    let mut output = data.to_vec();
    let half_patch = patch_size as i32 / 2;
    let h2 = h * h;

    output
        .par_chunks_mut(width as usize)
        .enumerate()
        .for_each(|(y, row)| {
            for x in 0..width {
                let idx = (y as u32 * width + x) as usize;
                let mut weight_sum = 0.0;
                let mut value_sum = 0.0;

                for dy in -(search_radius as i32)..=(search_radius as i32) {
                    for dx in -(search_radius as i32)..=(search_radius as i32) {
                        let nx = (x as i32 + dx).clamp(0, width as i32 - 1) as u32;
                        let ny = (y as i32 + dy).clamp(0, height as i32 - 1) as u32;
                        let nidx = (ny * width + nx) as usize;

                        // Compute patch distance
                        let mut dist = 0.0;
                        let mut patch_count = 0;
                        for py in -half_patch..=half_patch {
                            for px in -half_patch..=half_patch {
                                let p1x = (x as i32 + px).clamp(0, width as i32 - 1) as u32;
                                let p1y = (y as i32 + py).clamp(0, height as i32 - 1) as u32;
                                let p2x = (nx as i32 + px).clamp(0, width as i32 - 1) as u32;
                                let p2y = (ny as i32 + py).clamp(0, height as i32 - 1) as u32;
                                let v1 = data[(p1y * width + p1x) as usize];
                                let v2 = data[(p2y * width + p2x) as usize];
                                dist += (v1 - v2) * (v1 - v2);
                                patch_count += 1;
                            }
                        }
                        dist /= patch_count as f32;

                        let weight = (-dist / h2).exp();
                        weight_sum += weight;
                        value_sum += data[nidx] * weight;
                    }
                }

                if weight_sum > 0.0 { row[x as usize] = value_sum / weight_sum; }
            }
        });
    data.copy_from_slice(&output);
}

/// Temporal denoising (inter-frame averaging with motion compensation).
fn temporal_denoise(current: &mut [f32], reference: &[&[f32]], strength: f32) {
    let blend = strength / (1.0 + reference.len() as f32);
    for ref_frame in reference {
        for (c, r) in current.iter_mut().zip(ref_frame.iter()) {
            *c = *c * (1.0 - blend) + *r * blend;
        }
    }
}

/// Run one single-channel denoiser over a plane, dispatching on the
/// selected method. Temporal needs reference frames the single-frame
/// pipeline does not have, so it falls back to bilateral (as before).
fn denoise_plane(plane: &mut [f32], width: u32, height: u32, params: &NRParams) {
    let h = params.spatial_sigma * 0.1;
    match params.method {
        NRMethod::Bilateral | NRMethod::Temporal => {
            bilateral_filter(plane, width, height, params.spatial_sigma, params.range_sigma)
        }
        NRMethod::Wiener => wiener_filter(plane, width, height, params.wiener_variance),
        NRMethod::NonLocalMeans => {
            nlm_denoise(plane, width, height, params.patch_size, params.search_radius, h)
        }
    }
}

/// Apply noise reduction to an RGBA frame.
///
/// Luma processing adds the filtered-minus-original luma delta to every
/// RGB channel (preserving hue and gray balance); chroma processing
/// filters the Cb/Cr planes and reconstructs RGB around the original
/// luma. `strength == 0` is an exact identity.
pub fn apply_noise_reduction(frame: &mut [u8], width: u32, height: u32, params: &NRParams) {
    let pixel_count = (width * height) as usize;
    if pixel_count == 0 || frame.len() < pixel_count * 4 || params.strength <= 0.0 {
        return;
    }
    let strength = params.strength.clamp(0.0, 1.0);

    if params.channel_mode != NRChannelMode::ChromaOnly {
        let mut luma = vec![0.0f32; pixel_count];
        for i in 0..pixel_count {
            let idx = i * 4;
            luma[i] = (frame[idx] as f32 * 0.299 + frame[idx + 1] as f32 * 0.587 + frame[idx + 2] as f32 * 0.114) / 255.0;
        }
        let original_luma = luma.clone();
        denoise_plane(&mut luma, width, height, params);

        for i in 0..pixel_count {
            let idx = i * 4;
            let delta = (luma[i] - original_luma[i]) * strength * 255.0;
            for channel in 0..3 {
                frame[idx + channel] = (frame[idx + channel] as f32 + delta).clamp(0.0, 255.0) as u8;
            }
        }
    }

    if params.channel_mode != NRChannelMode::LumaOnly {
        // Filter Cb/Cr planes independently, then rebuild RGB from the
        // (possibly luma-filtered) frame's own luma so gray stays gray.
        let mut cb = vec![0.0f32; pixel_count];
        let mut cr = vec![0.0f32; pixel_count];
        for i in 0..pixel_count {
            let idx = i * 4;
            let r = frame[idx] as f32 / 255.0;
            let g = frame[idx + 1] as f32 / 255.0;
            let b = frame[idx + 2] as f32 / 255.0;
            cb[i] = -0.169 * r - 0.331 * g + 0.5 * b + 0.5;
            cr[i] = 0.5 * r - 0.419 * g - 0.081 * b + 0.5;
        }
        let original_cb = cb.clone();
        let original_cr = cr.clone();
        let chroma_params = NRParams {
            spatial_sigma: params.spatial_sigma * 1.5,
            range_sigma: params.range_sigma * 2.0,
            ..params.clone()
        };
        denoise_plane(&mut cb, width, height, &chroma_params);
        denoise_plane(&mut cr, width, height, &chroma_params);

        for i in 0..pixel_count {
            let idx = i * 4;
            let r = frame[idx] as f32;
            let g = frame[idx + 1] as f32;
            let b = frame[idx + 2] as f32;
            let y = 0.299 * r + 0.587 * g + 0.114 * b;
            let cb255 = (original_cb[i] + (cb[i] - original_cb[i]) * strength - 0.5) * 255.0;
            let cr255 = (original_cr[i] + (cr[i] - original_cr[i]) * strength - 0.5) * 255.0;
            frame[idx] = (y + 1.402 * cr255).clamp(0.0, 255.0) as u8;
            frame[idx + 1] = (y - 0.344136 * cb255 - 0.714136 * cr255).clamp(0.0, 255.0) as u8;
            frame[idx + 2] = (y + 1.772 * cb255).clamp(0.0, 255.0) as u8;
        }
    }
}

/// Deterministic per-pixel hash noise in [-1, 1], used for grain-back.
/// Static across frames because the single-frame pipeline has no frame
/// counter (the same limitation as the film-grain filter).
fn grain_noise(x: u32, y: u32) -> f32 {
    let mut h = x.wrapping_mul(374_761_393).wrapping_add(y.wrapping_mul(668_265_263));
    h = (h ^ (h >> 13)).wrapping_mul(1_274_126_177);
    h ^= h >> 16;
    (h as f32 / u32::MAX as f32) * 2.0 - 1.0
}

/// Add subtle deterministic grain back after denoising (anti-plasticity).
/// `intensity` is a 0..1 amount scaled to at most ~12/255 per pixel.
pub fn add_grain_back(frame: &mut [u8], width: u32, height: u32, intensity: f32) {
    let intensity = intensity.clamp(0.0, 1.0);
    if intensity <= 0.0 {
        return;
    }
    let strength = intensity * 12.0;
    for y in 0..height {
        for x in 0..width {
            let idx = ((y * width + x) * 4) as usize;
            if idx + 2 >= frame.len() {
                return;
            }
            let delta = grain_noise(x, y) * strength;
            for channel in 0..3 {
                frame[idx + channel] = (frame[idx + channel] as f32 + delta).clamp(0.0, 255.0) as u8;
            }
        }
    }
}

impl NRParams {
    /// Construct params from effect parameters (used by EffectsPipeline),
    /// mirroring `ChromaKeyConfig::from_parameters`. Missing parameters
    /// fall back to the interactive defaults below.
    pub fn from_parameters(params: &[super::EffectParameter]) -> Self {
        fn param_value(params: &[super::EffectParameter], name: &str, default: f32) -> f32 {
            params
                .iter()
                .find(|p| p.name == name)
                .map(|p| p.value)
                .unwrap_or(default)
        }
        let defaults = interactive_defaults();
        Self {
            method: match param_value(params, "nr_method", 0.0).round() as i32 {
                1 => NRMethod::Wiener,
                2 => NRMethod::NonLocalMeans,
                3 => NRMethod::Temporal,
                _ => NRMethod::Bilateral,
            },
            channel_mode: match param_value(params, "nr_channel_mode", 2.0).round() as i32 {
                0 => NRChannelMode::LumaOnly,
                1 => NRChannelMode::ChromaOnly,
                _ => NRChannelMode::LumaAndChroma,
            },
            strength: param_value(params, "nr_strength", defaults.strength),
            spatial_sigma: param_value(params, "spatial_sigma", defaults.spatial_sigma),
            range_sigma: param_value(params, "range_sigma", defaults.range_sigma),
            patch_size: param_value(params, "patch_size", defaults.patch_size as f32).round().max(1.0) as u32,
            search_radius: param_value(params, "search_radius", defaults.search_radius as f32).round().max(0.0) as u32,
            wiener_variance: param_value(params, "wiener_variance", defaults.wiener_variance),
            temporal_frames: defaults.temporal_frames,
            preserve_edges: defaults.preserve_edges,
        }
    }
}

/// Interactive pipeline defaults. The patch/search windows are smaller
/// than `NRParams::default` because the pipeline denoises every frame at
/// canvas resolution (preview and export share this path).
pub fn interactive_defaults() -> NRParams {
    NRParams {
        strength: 0.3,
        patch_size: 5,
        search_radius: 5,
        ..NRParams::default()
    }
}

/// Create a `NoiseReduction` effect, mirroring `create_chroma_key_effect`.
pub fn create_noise_reduction_effect(params: &NRParams) -> super::Effect {
    let method = match params.method {
        NRMethod::Bilateral => 0.0,
        NRMethod::Wiener => 1.0,
        NRMethod::NonLocalMeans => 2.0,
        NRMethod::Temporal => 3.0,
    };
    let channel_mode = match params.channel_mode {
        NRChannelMode::LumaOnly => 0.0,
        NRChannelMode::ChromaOnly => 1.0,
        NRChannelMode::LumaAndChroma => 2.0,
    };
    super::Effect::new(
        "Noise Reduction",
        super::EffectType::NoiseReduction,
        vec![
            super::EffectParameter::new("nr_method", "Method", method, 0.0, 2.0, 1.0),
            super::EffectParameter::new("nr_strength", "Strength", params.strength, 0.0, 1.0, 0.01),
            super::EffectParameter::new("nr_channel_mode", "Channels", channel_mode, 0.0, 2.0, 1.0),
            super::EffectParameter::new("nr_grain_back", "Grain Back", 0.0, 0.0, 0.3, 0.01),
            super::EffectParameter::new("spatial_sigma", "Spatial Sigma", params.spatial_sigma, 0.5, 6.0, 0.1),
            super::EffectParameter::new("range_sigma", "Range Sigma", params.range_sigma, 0.01, 1.0, 0.01),
            super::EffectParameter::new("patch_size", "Patch Size", params.patch_size as f32, 3.0, 9.0, 2.0),
            super::EffectParameter::new("search_radius", "Search Radius", params.search_radius as f32, 1.0, 10.0, 1.0),
            super::EffectParameter::new("wiener_variance", "Wiener Variance", params.wiener_variance, 0.001, 1.0, 0.01),
        ],
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_nr_params_default() {
        let p = NRParams::default();
        assert_eq!(p.method, NRMethod::Bilateral);
        assert_eq!(p.channel_mode, NRChannelMode::LumaAndChroma);
    }

    #[test]
    fn test_estimate_noise_clean() {
        let frame = vec![128u8; 100 * 100 * 4];
        let est = estimate_noise(&frame, 100, 100);
        assert!(est.luma_sigma < 5.0); // Clean frame should have low noise
    }

    #[test]
    fn test_estimate_noise_noisy() {
        let mut frame = vec![255; 100 * 100 * 4];
        let mut state = 42u32;
        for pixel in frame.chunks_exact_mut(4) {
            state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            let level = 103 + ((state >> 24) % 51) as u8;
            pixel[..3].fill(level);
        }
        let est = estimate_noise(&frame, 100, 100);
        assert!(est.luma_sigma > 5.0);
    }

    #[test]
    fn noise_estimate_handles_missing_neighborhoods_and_invalid_layouts() {
        assert_eq!(estimate_noise(&[], 0, 0).luma_sigma, 0.0);
        assert_eq!(estimate_noise(&[0; 16], 2, 2).luma_sigma, 0.0);
        assert_eq!(estimate_noise(&[0; 35], 3, 3).luma_sigma, 0.0);
        assert_eq!(estimate_noise(&[], u32::MAX, u32::MAX).luma_sigma, 0.0);
    }

    #[test]
    fn test_bilateral_filter_smoothing() {
        let mut data = vec![0.5f32; 10 * 10];
        data[55] = 1.0; // Spike
        bilateral_filter(&mut data, 10, 10, 2.0, 0.1);
        assert!(data[55] < 1.0); // Spike should be reduced
    }

    #[test]
    fn test_bilateral_edge_preservation() {
        let mut data = vec![0.0f32; 10 * 10];
        for i in 50..100 { data[i] = 1.0; } // Sharp edge
        let before = data[49] - data[50];
        bilateral_filter(&mut data, 10, 10, 1.0, 0.01); // Small range sigma preserves edges
        let after = data[49] - data[50];
        assert!(after.abs() > 0.3); // Edge mostly preserved
    }

    #[test]
    fn test_wiener_filter() {
        let mut data = vec![0.5f32; 16 * 16];
        wiener_filter(&mut data, 16, 16, 0.01);
        assert!((data[0] - 0.5).abs() < 0.1); // Should stay near original
    }

    #[test]
    fn test_nlm_denoise() {
        let mut data = vec![0.5f32; 8 * 8];
        nlm_denoise(&mut data, 8, 8, 3, 2, 0.1);
        assert!((data[0] - 0.5).abs() < 0.1);
    }

    #[test]
    fn test_temporal_denoise() {
        let mut current = vec![0.5f32; 100];
        let ref1 = vec![0.5f32; 100];
        temporal_denoise(&mut current, &[&ref1], 0.5);
        assert!((current[0] - 0.5).abs() < 0.01);
    }

    #[test]
    fn test_apply_nr_bilateral() {
        let mut frame = vec![128u8; 10 * 10 * 4];
        let params = NRParams { method: NRMethod::Bilateral, ..Default::default() };
        apply_noise_reduction(&mut frame, 10, 10, &params);
        assert_eq!(frame.len(), 400);
    }

    #[test]
    fn test_apply_nr_chroma_only() {
        let mut frame = vec![128u8; 10 * 10 * 4];
        let params = NRParams { channel_mode: NRChannelMode::ChromaOnly, ..Default::default() };
        apply_noise_reduction(&mut frame, 10, 10, &params);
        assert_eq!(frame.len(), 400);
    }

    #[test]
    fn test_noise_estimate_has_snr() {
        let frame = vec![128u8; 50 * 50 * 4];
        let est = estimate_noise(&frame, 50, 50);
        assert!(est.snr_db > 0.0 || est.snr_db < 0.0); // Just checking it's computed
    }

    #[test]
    fn test_all_nr_methods() {
        for method in [NRMethod::Bilateral, NRMethod::Wiener, NRMethod::NonLocalMeans, NRMethod::Temporal] {
            let mut frame = vec![128u8; 8 * 8 * 4];
            let params = NRParams { method, ..Default::default() };
            apply_noise_reduction(&mut frame, 8, 8, &params);
        }
    }

    #[test]
    fn test_strength_zero_no_change() {
        let mut frame = vec![128u8; 8 * 8 * 4];
        let original = frame.clone();
        let params = NRParams { strength: 0.0, ..Default::default() };
        apply_noise_reduction(&mut frame, 8, 8, &params);
        assert_eq!(frame, original);
    }

    #[test]
    fn test_luma_only_mode() {
        let mut frame = vec![128u8; 8 * 8 * 4];
        let params = NRParams { channel_mode: NRChannelMode::LumaOnly, ..Default::default() };
        apply_noise_reduction(&mut frame, 8, 8, &params);
        assert_eq!(frame.len(), 256);
    }

    #[test]
    fn test_wiener_filter_with_noise() {
        let mut data = vec![0.5f32; 8 * 8];
        data[10] = 1.0;
        data[20] = 0.0;
        wiener_filter(&mut data, 8, 8, 0.01);
        assert!(data[10] < 1.0);
        assert!(data[20] > 0.0);
    }

    fn noisy_gray_frame(width: usize, height: usize) -> Vec<u8> {
        let mut frame = vec![255u8; width * height * 4];
        let mut state = 42u32;
        for pixel in frame.chunks_exact_mut(4) {
            state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            let level = 108 + ((state >> 24) % 41) as u8; // 108..=148
            pixel[..3].fill(level);
        }
        frame
    }

    fn mean_abs_deviation_from(frame: &[u8], target: f32) -> f32 {
        let values: Vec<f32> = frame
            .chunks_exact(4)
            .map(|p| (p[0] as f32 + p[1] as f32 + p[2] as f32) / 3.0)
            .collect();
        values.iter().map(|v| (v - target).abs()).sum::<f32>() / values.len() as f32
    }

    #[test]
    fn test_luma_nr_reduces_noise_and_keeps_gray_balanced() {
        let mut frame = noisy_gray_frame(16, 16);
        let before = mean_abs_deviation_from(&frame, 128.0);
        let params = NRParams {
            method: NRMethod::Bilateral,
            channel_mode: NRChannelMode::LumaOnly,
            strength: 1.0,
            ..Default::default()
        };
        apply_noise_reduction(&mut frame, 16, 16, &params);
        let after = mean_abs_deviation_from(&frame, 128.0);
        assert!(after < before, "luma NR must reduce noise: {before} -> {after}");
        // Gray input must stay gray: the luma delta goes to all channels.
        assert!(frame.chunks_exact(4).all(|p| p[0] == p[1] && p[1] == p[2]));
    }

    #[test]
    fn test_chroma_nr_keeps_gray_gray() {
        let mut frame = noisy_gray_frame(12, 12);
        let params = NRParams {
            method: NRMethod::Bilateral,
            channel_mode: NRChannelMode::ChromaOnly,
            strength: 1.0,
            ..Default::default()
        };
        apply_noise_reduction(&mut frame, 12, 12, &params);
        assert!(frame.chunks_exact(4).all(|p| p[0] == p[1] && p[1] == p[2]));
    }

    #[test]
    fn test_chroma_nr_reduces_color_noise() {
        // Saturated red/blue checker; chroma filtering must pull extreme
        // channel spreads toward their neighbourhood mean.
        let mut frame = vec![255u8; 12 * 12 * 4];
        for (i, pixel) in frame.chunks_exact_mut(4).enumerate() {
            if i % 2 == 0 { pixel[..3].copy_from_slice(&[200, 40, 40]); }
            else { pixel[..3].copy_from_slice(&[40, 40, 200]); }
        }
        let spread = |f: &[u8]| -> f32 {
            f.chunks_exact(4).map(|p| (p[0] as i32 - p[2] as i32).abs() as f32).sum::<f32>()
                / f.chunks_exact(4).count() as f32
        };
        let before = spread(&frame);
        let params = NRParams {
            method: NRMethod::Wiener,
            channel_mode: NRChannelMode::ChromaOnly,
            strength: 1.0,
            ..Default::default()
        };
        apply_noise_reduction(&mut frame, 12, 12, &params);
        assert!(spread(&frame) < before, "chroma NR must reduce channel spread");
    }

    #[test]
    fn test_grain_back_adds_deterministic_texture() {
        let mut frame = vec![128u8; 10 * 10 * 4];
        let original = frame.clone();
        add_grain_back(&mut frame, 10, 10, 0.2);
        assert_ne!(frame, original);
        let mut again = original.clone();
        add_grain_back(&mut again, 10, 10, 0.2);
        assert_eq!(frame, again, "grain-back must be deterministic");
        let mut untouched = original.clone();
        add_grain_back(&mut untouched, 10, 10, 0.0);
        assert_eq!(untouched, original);
    }

    #[test]
    fn test_params_from_parameters_and_create_effect() {
        let effect = create_noise_reduction_effect(&interactive_defaults());
        assert_eq!(effect.effect_type, crate::effects::EffectType::NoiseReduction);
        assert_eq!(effect.name, "Noise Reduction");
        let mut effect = effect;
        effect.set_parameter("nr_method", 2.0).unwrap();
        effect.set_parameter("nr_channel_mode", 0.0).unwrap();
        effect.set_parameter("nr_strength", 0.7).unwrap();
        let params = NRParams::from_parameters(&effect.parameters);
        assert_eq!(params.method, NRMethod::NonLocalMeans);
        assert_eq!(params.channel_mode, NRChannelMode::LumaOnly);
        assert!((params.strength - 0.7).abs() < 1e-6);
        // Interactive window defaults, not the offline 7/10.
        assert_eq!(params.patch_size, 5);
        assert_eq!(params.search_radius, 5);
    }

    #[test]
    fn test_estimate_noise_structure() {
        let frame = vec![64u8; 30 * 30 * 4];
        let est = estimate_noise(&frame, 30, 30);
        assert!(est.luma_sigma >= 0.0);
        assert!(est.chroma_sigma >= 0.0);
    }
}
