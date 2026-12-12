//! Color scopes — waveform monitor, vectorscope, RGB parade, histogram.
//!
//! All scopes operate on a packed RGBA8 frame and return a small data
//! structure suitable for UI rendering.
//!
//! ## Colour transform (single, shared definition)
//!
//! Every scope in this module uses the **same full-range BT.709**
//! transform of the 8-bit RGBA input:
//!
//! - Luma `Y = 0.2126·R + 0.7152·G + 0.0722·B`, in **full range 0–255**
//!   (integer coefficients 54/183/19 ×256, rounded). This is *not*
//!   studio-swing/studio-range encoding: a legal-range check therefore
//!   compares these full-range codes against the 16–235 band, exactly
//!   as [`count_out_of_range_pixels`] and the UI captions/graticules do.
//!   Pure black is Y=0, pure white Y=255, grey `v` is Y=v.
//! - Chroma, full-range BT.709 with 128 offset:
//!   `Cb = 128 − 0.1146·R − 0.3854·G + 0.5·B`
//!   `Cr = 128 + 0.5·R − 0.4542·G − 0.0458·B`
//!   (integer coefficients ×256: Cb −29/−99/+128, Cr +128/−116/−12,
//!   rounded). Using 709 for chroma as well as luma keeps the
//!   vectorscope consistent with the waveform/histogram; the previous
//!   BT.601 chroma coefficients disagreed with the 709 luma.
//! - Alpha is ignored: the composed canvas is opaque (alpha 255), and
//!   a gap with no clips is a measured black frame, not missing data.
//!
//! ## Scopes
//!
//! - **Waveform (Y)**: luma distribution per column. X = horizontal
//!   position, Y = luma value (0 at bottom, 255 at top for 8-bit).
//! - **Vectorscope**: chroma distribution. Angle = hue, distance from
//!   centre = saturation. Grid x = Cb (0 left = −128 … 255 right =
//!   +127), grid y = Cr with **row 0 = Cr −128** in the data. The Dart
//!   painter mirrors the grid vertically to the broadcast convention
//!   (+Cr/red up), so on screen the skin-tone "I-line" direction is
//!   `atan2(−Cr, Cb)` for a reference skin tone — for RGB(220,170,140)
//!   the offsets are (Cb−128, Cr−128) = (−21, +26), i.e. the canvas
//!   direction (−21, −26) ≈ −128.9°.
//! - **RGB Parade**: three separate waveforms for R, G, B (raw channel
//!   codes 0–255, same full-range scale as Y above).
//! - **Histogram**: distribution of luma values across the whole
//!   frame. 256 bins for 8-bit, luma only (not per-channel).

use serde::{Deserialize, Serialize};

/// Waveform monitor data — per-column luma histogram.
///
/// `columns[x]` is a `Vec<u32>` of length 256 (8-bit luma), where
/// `columns[x][y]` is the count of pixels in column `x` with luma `y`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Waveform {
    pub width: usize,
    pub height: usize, // = 256
    pub columns: Vec<Vec<u32>>,
}

/// Vectorscope data — 2D histogram on the chroma plane.
///
/// `grid[y][x]` is the count of pixels at chroma position (x, y).
/// Grid is square, `size × size`. The center is (size/2, size/2).
/// X axis = Cb (blue-yellow), Y axis = Cr (red-cyan); row 0 is
/// Cr = −128 in the data (the Dart painter mirrors vertically so
/// +Cr/red plots up, per broadcast convention).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Vectorscope {
    pub size: usize,
    pub grid: Vec<u32>, // size * size, row-major
}

/// RGB parade — three separate waveforms (R, G, B).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RgbParade {
    pub width: usize,
    pub height: usize, // = 256
    pub red: Vec<Vec<u32>>,
    pub green: Vec<Vec<u32>>,
    pub blue: Vec<Vec<u32>>,
}

/// Histogram — 256-bin distribution of luma values across the whole frame.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Histogram {
    pub bins: Vec<u32>, // length 256
}

/// All four scopes computed for a single frame.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Scopes {
    pub waveform: Waveform,
    pub vectorscope: Vectorscope,
    pub rgb_parade: RgbParade,
    pub histogram: Histogram,
}

/// Max sampled width for scope analysis at the FFI boundary
/// ([`downsample_for_scopes`]). Bounds the waveform/parade JSON the UI
/// must parse (width × 256 × 4 integer lists) on 4K canvases.
pub const SCOPES_MAX_WIDTH: usize = 640;

/// Full-range BT.709 luma of one pixel, 0–255, rounded to nearest.
/// Integer form of `(54·R + 183·G + 19·B) / 256` (0.2126/0.7152/0.0722).
fn luma709(r: i32, g: i32, b: i32) -> i32 {
    (54 * r + 183 * g + 19 * b + 128) >> 8
}

/// Full-range BT.709 chroma offsets (128 = neutral), **unclamped**.
/// Integer ×256 forms, rounded:
/// Cb = (−29·R − 99·G + 128·B)/256 + 128
/// Cr = (+128·R − 116·G − 12·B)/256 + 128
fn chroma709(r: i32, g: i32, b: i32) -> (i32, i32) {
    let cb = (-29 * r - 99 * g + 128 * b + 128 * 256 + 128) >> 8;
    let cr = (128 * r - 116 * g - 12 * b + 128 * 256 + 128) >> 8;
    (cb, cr)
}

/// Stride-sample a frame so its width is at most `max_width`.
///
/// Pixels are *sampled* (one pixel per stride×stride block, at the
/// block centre), not averaged: flat areas and solid colours are
/// measured exactly, fine detail is approximated, and the per-column
/// pixel counts scale down by the sampling stride. This keeps a 4K
/// canvas from producing an unbounded scope payload / decode stall
/// on a manual scope refresh. Frames already within the limit are
/// returned borrowed, untouched.
pub fn downsample_for_scopes<'a>(
    pixels: &'a [u8],
    width: usize,
    height: usize,
    max_width: usize,
) -> (std::borrow::Cow<'a, [u8]>, usize, usize) {
    if width == 0 || height == 0 || max_width == 0 || width <= max_width {
        return (std::borrow::Cow::Borrowed(pixels), width, height);
    }
    if pixels.len() < width.saturating_mul(height).saturating_mul(4) {
        return (std::borrow::Cow::Borrowed(pixels), width, height);
    }
    let stride = width.div_ceil(max_width).max(1);
    let new_width = width.div_ceil(stride);
    let new_height = height.div_ceil(stride);
    let mut out = Vec::with_capacity(new_width * new_height * 4);
    for dy in 0..new_height {
        let sy = (dy * stride + stride / 2).min(height - 1);
        for dx in 0..new_width {
            let sx = (dx * stride + stride / 2).min(width - 1);
            let i = (sy * width + sx) * 4;
            out.extend_from_slice(&pixels[i..i + 4]);
        }
    }
    (std::borrow::Cow::Owned(out), new_width, new_height)
}

/// True when `pixels` can actually hold `width × height` RGBA pixels.
fn frame_is_complete(pixels: &[u8], width: usize, height: usize) -> bool {
    match width.checked_mul(height).and_then(|n| n.checked_mul(4)) {
        Some(expected) => pixels.len() >= expected,
        None => false,
    }
}

/// Compute all four scopes from a packed RGBA8 frame.
///
/// `pixels.len()` must equal `width * height * 4`. An incomplete or
/// zero-size frame returns honest empty scopes (zeroed histogram /
/// vectorscope, no waveform columns) instead of panicking.
pub fn compute_scopes(pixels: &[u8], width: usize, height: usize) -> Scopes {
    Scopes {
        waveform: compute_waveform(pixels, width, height),
        vectorscope: compute_vectorscope(pixels, width, height),
        rgb_parade: compute_rgb_parade(pixels, width, height),
        histogram: compute_histogram(pixels, width, height),
    }
}

/// Compute the waveform (luma distribution per column).
pub fn compute_waveform(pixels: &[u8], width: usize, height: usize) -> Waveform {
    if width == 0 || height == 0 || !frame_is_complete(pixels, width, height) {
        return Waveform {
            width: 0,
            height: 256,
            columns: Vec::new(),
        };
    }
    let mut columns = vec![vec![0u32; 256]; width];

    for y in 0..height {
        let row_offset = y * width * 4;
        for x in 0..width {
            let i = row_offset + x * 4;
            let y_val = luma709(
                pixels[i] as i32,
                pixels[i + 1] as i32,
                pixels[i + 2] as i32,
            );
            columns[x][y_val.clamp(0, 255) as usize] += 1;
        }
    }

    Waveform {
        width,
        height: 256,
        columns,
    }
}

/// Compute the vectorscope (Cb-Cr chroma plane histogram).
pub fn compute_vectorscope(pixels: &[u8], width: usize, height: usize) -> Vectorscope {
    let size = 256usize;
    let mut grid = vec![0u32; size * size];
    if width == 0 || height == 0 || !frame_is_complete(pixels, width, height) {
        return Vectorscope { size, grid };
    }

    for i in (0..width * height * 4).step_by(4) {
        let (cb, cr) = chroma709(
            pixels[i] as i32,
            pixels[i + 1] as i32,
            pixels[i + 2] as i32,
        );
        let cb_idx = cb.clamp(0, 255) as usize;
        let cr_idx = cr.clamp(0, 255) as usize;
        grid[cr_idx * size + cb_idx] += 1;
    }

    Vectorscope { size, grid }
}

/// Compute the RGB parade (three waveforms, one per channel).
pub fn compute_rgb_parade(pixels: &[u8], width: usize, height: usize) -> RgbParade {
    if width == 0 || height == 0 || !frame_is_complete(pixels, width, height) {
        return RgbParade {
            width: 0,
            height: 256,
            red: Vec::new(),
            green: Vec::new(),
            blue: Vec::new(),
        };
    }
    let mut red = vec![vec![0u32; 256]; width];
    let mut green = vec![vec![0u32; 256]; width];
    let mut blue = vec![vec![0u32; 256]; width];

    for y in 0..height {
        let row_offset = y * width * 4;
        for x in 0..width {
            let i = row_offset + x * 4;
            red[x][pixels[i] as usize] += 1;
            green[x][pixels[i + 1] as usize] += 1;
            blue[x][pixels[i + 2] as usize] += 1;
        }
    }

    RgbParade {
        width,
        height: 256,
        red,
        green,
        blue,
    }
}

/// Compute the luma histogram (256-bin distribution).
pub fn compute_histogram(pixels: &[u8], width: usize, height: usize) -> Histogram {
    let mut bins = vec![0u32; 256];
    if width == 0 || height == 0 || !frame_is_complete(pixels, width, height) {
        return Histogram { bins };
    }

    for i in (0..width * height * 4).step_by(4) {
        let y_val = luma709(
            pixels[i] as i32,
            pixels[i + 1] as i32,
            pixels[i + 2] as i32,
        );
        bins[y_val.clamp(0, 255) as usize] += 1;
    }

    Histogram { bins }
}

/// Check whether a frame is broadcast-legal (full-range BT.709 luma
/// 16–235, chroma codes 16–240, all under the same transform as the
/// scopes above).
///
/// Returns the count of out-of-range pixels. Zero = fully legal.
///
/// video: per-pixel scan, fine for QC pass — not intended for real-time preview
pub fn count_out_of_range_pixels(pixels: &[u8]) -> OutOfRangeCounts {
    let mut luma_low = 0u32;
    let mut luma_high = 0u32;
    let mut chroma_low = 0u32;
    let mut chroma_high = 0u32;

    for i in (0..pixels.len()).step_by(4) {
        if i + 2 >= pixels.len() {
            break;
        }
        let r = pixels[i] as i32;
        let g = pixels[i + 1] as i32;
        let b = pixels[i + 2] as i32;

        let y_val = luma709(r, g, b);
        let (cb, cr) = chroma709(r, g, b);

        if y_val < 16 {
            luma_low += 1;
        } else if y_val > 235 {
            luma_high += 1;
        }
        if cb < 16 || cr < 16 {
            chroma_low += 1;
        } else if cb > 240 || cr > 240 {
            chroma_high += 1;
        }
    }

    OutOfRangeCounts {
        luma_low,
        luma_high,
        chroma_low,
        chroma_high,
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OutOfRangeCounts {
    pub luma_low: u32,
    pub luma_high: u32,
    pub chroma_low: u32,
    pub chroma_high: u32,
}

impl OutOfRangeCounts {
    pub fn total(&self) -> u32 {
        self.luma_low + self.luma_high + self.chroma_low + self.chroma_high
    }

    pub fn is_legal(&self) -> bool {
        self.total() == 0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn solid(width: usize, height: usize, r: u8, g: u8, b: u8) -> Vec<u8> {
        let mut pixels = Vec::with_capacity(width * height * 4);
        for _ in 0..width * height {
            pixels.extend_from_slice(&[r, g, b, 255]);
        }
        pixels
    }

    fn vs_cell(scopes: &Scopes, cb: usize, cr: usize) -> u32 {
        scopes.vectorscope.grid[cr * scopes.vectorscope.size + cb]
    }

    #[test]
    fn compute_scopes_black_frame() {
        let pixels = solid(4, 4, 0, 0, 0);
        let scopes = compute_scopes(&pixels, 4, 4);
        // Full-range Y(0,0,0)=0: every pixel in bin 0, i.e. below the
        // 16–235 legal band (100% clipped-at-black side).
        assert_eq!(scopes.histogram.bins[0], 16);
        assert_eq!(scopes.histogram.bins[255], 0);
        assert_eq!(scopes.histogram.bins.iter().sum::<u32>(), 16);
        assert!(scopes.waveform.columns.iter().all(|c| c[0] == 4));
        for channel in [
            &scopes.rgb_parade.red,
            &scopes.rgb_parade.green,
            &scopes.rgb_parade.blue,
        ] {
            assert!(channel.iter().all(|c| c[0] == 4));
        }
        // Neutral chroma sits at the vectorscope centre (128,128).
        assert_eq!(vs_cell(&scopes, 128, 128), 16);
        let counts = count_out_of_range_pixels(&pixels);
        assert_eq!(counts.luma_low, 16);
        assert_eq!(counts.luma_high, 0);
    }

    #[test]
    fn compute_scopes_white_frame() {
        let pixels = solid(4, 4, 255, 255, 255);
        let scopes = compute_scopes(&pixels, 4, 4);
        // Full-range Y(255,255,255)=255: every pixel in bin 255, i.e.
        // above the 16–235 legal band (100% clipped-at-white side).
        assert_eq!(scopes.histogram.bins[255], 16);
        assert_eq!(scopes.histogram.bins[..255].iter().sum::<u32>(), 0);
        assert!(scopes.waveform.columns.iter().all(|c| c[255] == 4));
        for channel in [
            &scopes.rgb_parade.red,
            &scopes.rgb_parade.green,
            &scopes.rgb_parade.blue,
        ] {
            assert!(channel.iter().all(|c| c[255] == 4));
        }
        assert_eq!(vs_cell(&scopes, 128, 128), 16);
        let counts = count_out_of_range_pixels(&pixels);
        assert_eq!(counts.luma_high, 16);
        assert_eq!(counts.luma_low, 0);
    }

    #[test]
    fn compute_scopes_mid_gray_frame() {
        let pixels = solid(4, 4, 128, 128, 128);
        let scopes = compute_scopes(&pixels, 4, 4);
        // Grey v maps to Y=v exactly: one single histogram peak at 128,
        // parade centres aligned at 128, vectorscope centre.
        assert_eq!(scopes.histogram.bins[128], 16);
        assert_eq!(scopes.histogram.bins.iter().sum::<u32>(), 16);
        for channel in [
            &scopes.rgb_parade.red,
            &scopes.rgb_parade.green,
            &scopes.rgb_parade.blue,
        ] {
            assert!(channel.iter().all(|c| c[128] == 4));
        }
        assert!(scopes.waveform.columns.iter().all(|c| c[128] == 4));
        assert_eq!(vs_cell(&scopes, 128, 128), 16);
        assert!(count_out_of_range_pixels(&pixels).is_legal());
    }

    #[test]
    fn compute_scopes_pure_red_frame() {
        // BT.709 full range: Y(255,0,0)=54, Cb=99, Cr=255 (clamped).
        let pixels = solid(4, 4, 255, 0, 0);
        let scopes = compute_scopes(&pixels, 4, 4);
        assert_eq!(scopes.histogram.bins[54], 16);
        assert!(scopes.rgb_parade.red.iter().all(|c| c[255] == 4));
        assert!(scopes.rgb_parade.green.iter().all(|c| c[0] == 4));
        assert!(scopes.rgb_parade.blue.iter().all(|c| c[0] == 4));
        // Vectorscope quadrant: Cb offset −29 (left), Cr offset +127
        // (down in this grid orientation), radius ≈130.3.
        assert_eq!(vs_cell(&scopes, 99, 255), 16);
        assert_eq!(scopes.vectorscope.grid.iter().sum::<u32>(), 16);
        let counts = count_out_of_range_pixels(&pixels);
        assert_eq!(counts.chroma_high, 16); // Cr 255 > 240
        assert_eq!(counts.luma_low + counts.luma_high, 0); // Y 54 legal
    }

    #[test]
    fn compute_scopes_pure_green_frame() {
        // BT.709 full range: Y(0,255,0)=182, Cb=29, Cr=12.
        let pixels = solid(4, 4, 0, 255, 0);
        let scopes = compute_scopes(&pixels, 4, 4);
        assert_eq!(scopes.histogram.bins[182], 16);
        assert!(scopes.rgb_parade.green.iter().all(|c| c[255] == 4));
        assert!(scopes.rgb_parade.red.iter().all(|c| c[0] == 4));
        assert!(scopes.rgb_parade.blue.iter().all(|c| c[0] == 4));
        // Cb offset −99, Cr offset −116 (up-left), radius ≈152.5.
        assert_eq!(vs_cell(&scopes, 29, 12), 16);
        assert_eq!(scopes.vectorscope.grid.iter().sum::<u32>(), 16);
        // Cr 12 < 16 is out of legal chroma.
        assert_eq!(count_out_of_range_pixels(&pixels).chroma_low, 16);
    }

    #[test]
    fn compute_scopes_pure_blue_frame() {
        // BT.709 full range: Y(0,0,255)=19, Cb=255 (clamped), Cr=116.
        let pixels = solid(4, 4, 0, 0, 255);
        let scopes = compute_scopes(&pixels, 4, 4);
        assert_eq!(scopes.histogram.bins[19], 16);
        assert!(scopes.rgb_parade.blue.iter().all(|c| c[255] == 4));
        assert!(scopes.rgb_parade.red.iter().all(|c| c[0] == 4));
        assert!(scopes.rgb_parade.green.iter().all(|c| c[0] == 4));
        // Cb offset +127 (right), Cr offset −12, radius ≈127.6.
        assert_eq!(vs_cell(&scopes, 255, 116), 16);
        assert_eq!(scopes.vectorscope.grid.iter().sum::<u32>(), 16);
        // Cb 255 > 240 is out of legal chroma; Y 19 is inside 16–235.
        let counts = count_out_of_range_pixels(&pixels);
        assert_eq!(counts.chroma_high, 16);
        assert_eq!(counts.luma_low + counts.luma_high, 0);
    }

    #[test]
    fn compute_scopes_skin_tone_lands_on_i_line() {
        // Reference skin RGB(220,170,140) under the module transform:
        // Y=178, Cb=107 (offset −21), Cr=154 (offset +26). The I-line
        // direction atan2(+26, −21) ≈ 128.9° is what the Dart painter
        // draws; this test pins the engine end of that agreement.
        let pixels = solid(4, 4, 220, 170, 140);
        let scopes = compute_scopes(&pixels, 4, 4);
        assert_eq!(scopes.histogram.bins[178], 16);
        assert_eq!(vs_cell(&scopes, 107, 154), 16);
        assert_eq!(scopes.vectorscope.grid.iter().sum::<u32>(), 16);
    }

    #[test]
    fn compute_scopes_two_tone_frame() {
        // 4×2: left half black, right half white.
        let mut pixels = Vec::new();
        for _row in 0..2 {
            for x in 0..4 {
                if x < 2 {
                    pixels.extend_from_slice(&[0, 0, 0, 255]);
                } else {
                    pixels.extend_from_slice(&[255, 255, 255, 255]);
                }
            }
        }
        let scopes = compute_scopes(&pixels, 4, 2);
        // Histogram has exactly two equal peaks.
        assert_eq!(scopes.histogram.bins[0], 4);
        assert_eq!(scopes.histogram.bins[255], 4);
        assert_eq!(scopes.histogram.bins.iter().sum::<u32>(), 8);
        // Waveform columns differ by half of the frame.
        assert_eq!(scopes.waveform.columns[0][0], 2);
        assert_eq!(scopes.waveform.columns[1][0], 2);
        assert_eq!(scopes.waveform.columns[2][255], 2);
        assert_eq!(scopes.waveform.columns[3][255], 2);
        assert_eq!(scopes.waveform.columns[0][255], 0);
        assert_eq!(scopes.waveform.columns[2][0], 0);
        // Parade follows the same split on every channel.
        assert_eq!(scopes.rgb_parade.red[0][0], 2);
        assert_eq!(scopes.rgb_parade.red[3][255], 2);
        assert_eq!(scopes.rgb_parade.green[1][0], 2);
        assert_eq!(scopes.rgb_parade.blue[2][255], 2);
    }

    #[test]
    fn compute_scopes_empty_frame_is_honest_empty() {
        let scopes = compute_scopes(&[], 0, 0);
        assert_eq!(scopes.waveform.width, 0);
        assert!(scopes.waveform.columns.is_empty());
        assert_eq!(scopes.rgb_parade.width, 0);
        assert!(scopes.rgb_parade.red.is_empty());
        assert_eq!(scopes.histogram.bins.len(), 256);
        assert_eq!(scopes.histogram.bins.iter().sum::<u32>(), 0);
        assert_eq!(scopes.vectorscope.size, 256);
        assert_eq!(scopes.vectorscope.grid.iter().sum::<u32>(), 0);
    }

    #[test]
    fn downsample_for_scopes_strides_and_bounds_width() {
        // 4×1 row of distinct greys; max_width 2 → stride 2, centres
        // at source x=1 and x=3.
        let pixels: Vec<u8> = [10u8, 20, 30, 40]
            .iter()
            .flat_map(|v| [*v, *v, *v, 255])
            .collect();
        let (sampled, w, h) = downsample_for_scopes(&pixels, 4, 1, 2);
        assert_eq!((w, h), (2, 1));
        assert_eq!(sampled[0], 20);
        assert_eq!(sampled[4], 40);
        // Already within the limit: borrowed, unchanged.
        let (same, w2, h2) = downsample_for_scopes(&pixels, 4, 1, 640);
        assert_eq!((w2, h2), (4, 1));
        assert!(matches!(same, std::borrow::Cow::Borrowed(_)));
        assert_eq!(&*same, &pixels[..]);
    }

    #[test]
    fn count_out_of_range_legal_frame() {
        // All values at 128 — well inside legal range
        let pixels = vec![128u8; 4 * 4 * 4];
        let counts = count_out_of_range_pixels(&pixels);
        assert!(counts.is_legal(), "expected legal, got {:?}", counts);
    }

    #[test]
    fn count_out_of_range_illegal_frame() {
        // Pure black (0) and pure white (255) — both out of legal range
        let pixels = solid(4, 4, 255, 255, 255);
        let counts = count_out_of_range_pixels(&pixels);
        assert!(counts.luma_low > 0 || counts.luma_high > 0,
            "expected out-of-range luma, got {:?}", counts);
    }
}
