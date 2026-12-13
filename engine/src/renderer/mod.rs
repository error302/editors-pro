//! Renderer module - Composites timeline tracks into displayable frames
//!
//! The renderer takes a timeline state and a timestamp, then composites
//! all visible tracks (video, text, effects) into a single frame for display.
//! Clip effects are applied per-clip before compositing. Keyframe animations
//! (position, scale, rotation, opacity) are applied via affine transforms.
//!
//! Effects use a canonical ordered CPU path so preview and export share
//! parameter semantics. GPU availability alone does not establish parity.

pub mod gpu;
pub mod shader;
pub mod shaders;

#[cfg(test)]
mod shader_bench;

use crate::decoder::FrameData;
use crate::effects::EffectsPipeline;
use crate::effects::text_rasterizer::TextRasterizer;
use crate::effects::text_render::TextOverlay;
use crate::effects::transitions::{Transition, TransitionType};
use crate::renderer::gpu::GpuRenderer;
use crate::timeline::clip::Clip;
use crate::timeline::keyframe::InterpolatedValues;
use crate::timeline::Timeline;
use crate::timeline::track::TrackType;

pub(crate) struct CompositedLayer {
    frame: FrameData,
    opacity: f32,
}

impl CompositedLayer {
    pub(crate) fn transition_to(mut self, mut incoming: Self, transition: &Transition, progress: f32) -> Self {
        if transition.transition_type.uses_frame_transform() {
            Self::scale_alpha(&mut self.frame.data, self.opacity);
            Self::scale_alpha(&mut incoming.frame.data, incoming.opacity);
            self.frame.data = transition.blend_frames(&self.frame.data, &incoming.frame.data,
                self.frame.width, self.frame.height, progress);
            self.opacity = 1.0;
            return self;
        }
        let amount = transition.blend_at_progress(progress);
        match transition.transition_type {
            TransitionType::SlideLeft => return self.slide(incoming, amount, true),
            TransitionType::SlideRight => return self.slide(incoming, amount, false),
            _ => {}
        }
        let width = self.frame.width as usize;
        let height = self.frame.height as usize;
        // Spatial-mask transitions (circle/diagonal/clock) reveal the
        // incoming layer through the same predicate blend_frames uses, so
        // the timeline path and the standalone blend agree per pixel.
        if matches!(transition.transition_type,
            TransitionType::CircleWipe | TransitionType::DiagonalWipe | TransitionType::ClockWipe
            | TransitionType::BarnDoors | TransitionType::Letterbox | TransitionType::Diamond | TransitionType::Blinds | TransitionType::Checkerboard | TransitionType::CrossIris)
        {
            for (index, (from, to)) in self.frame.data.chunks_exact_mut(4)
                .zip(incoming.frame.data.chunks_exact(4)).enumerate()
            {
                let x = index % width;
                let y = index / width;
                if transition.transition_type.incoming_at(x, y, width, height, amount) {
                    from.copy_from_slice(to);
                    Self::scale_alpha(from, incoming.opacity);
                } else {
                    Self::scale_alpha(from, self.opacity);
                }
            }
            self.opacity = 1.0;
            return self;
        }
        let Some((columns, rows)) = transition.transition_type.wipe_region(width, height, amount) else {
            return self.dissolve(incoming, amount);
        };

        let stride = width * 4;
        let selected = columns.start * 4..columns.end * 4;
        for (y, (from, to)) in self.frame.data.chunks_exact_mut(stride)
            .zip(incoming.frame.data.chunks_exact(stride)).enumerate()
        {
            if rows.contains(&y) {
                from[selected.clone()].copy_from_slice(&to[selected.clone()]);
                Self::scale_alpha(&mut from[..selected.start], self.opacity);
                Self::scale_alpha(&mut from[selected.clone()], incoming.opacity);
                Self::scale_alpha(&mut from[selected.end..], self.opacity);
            } else {
                Self::scale_alpha(from, self.opacity);
            }
        }
        self.opacity = 1.0;
        self
    }

    fn slide(mut self, incoming: Self, amount: f32, moves_left: bool) -> Self {
        let width = self.frame.width as usize;
        let stride = width * 4;
        let shifted = ((width as f32 * amount) as usize).min(width) * 4;
        let remaining = stride - shifted;
        for (from, to) in self.frame.data.chunks_exact_mut(stride)
            .zip(incoming.frame.data.chunks_exact(stride))
        {
            // Move the outgoing pixels before copying over the vacated edge.
            let (outgoing_pixels, incoming_pixels) = if moves_left {
                from.copy_within(shifted.., 0);
                let (outgoing_pixels, incoming_pixels) = from.split_at_mut(remaining);
                incoming_pixels.copy_from_slice(&to[..shifted]);
                (outgoing_pixels, incoming_pixels)
            } else {
                from.copy_within(..remaining, shifted);
                let (incoming_pixels, outgoing_pixels) = from.split_at_mut(shifted);
                incoming_pixels.copy_from_slice(&to[remaining..]);
                (outgoing_pixels, incoming_pixels)
            };
            Self::scale_alpha(outgoing_pixels, self.opacity);
            Self::scale_alpha(incoming_pixels, incoming.opacity);
        }
        self.opacity = 1.0;
        self
    }

    fn scale_alpha(pixels: &mut [u8], opacity: f32) {
        if opacity != 1.0 {
            for pixel in pixels.chunks_exact_mut(4) {
                pixel[3] = (pixel[3] as f32 * opacity).round() as u8;
            }
        }
    }

    /// Mix two straight-alpha layers using premultiplied color weights.
    pub(crate) fn dissolve(mut self, incoming: Self, amount: f32) -> Self {
        let from_weight = self.opacity * (1.0 - amount);
        let to_weight = incoming.opacity * amount;
        for (from, to) in self.frame.data.chunks_exact_mut(4)
            .zip(incoming.frame.data.chunks_exact(4))
        {
            let a = (from[3] as f32 / 255.0) * from_weight;
            let b = (to[3] as f32 / 255.0) * to_weight;
            let alpha = a + b;
            if alpha > 0.0 {
                for channel in 0..3 {
                    from[channel] = ((from[channel] as f32 * a + to[channel] as f32 * b)
                        / alpha).round() as u8;
                }
            }
            from[3] = (alpha * 255.0).round() as u8;
        }
        self.opacity = 1.0;
        self
    }
}

/// Preview renderer for real-time frame composition
pub struct PreviewRenderer {
    width: u32,
    height: u32,
    text_rasterizer: TextRasterizer,
    gpu_renderer: GpuRenderer,
    /// Whether to attempt GPU-accelerated effects processing.
    /// Set to true after successful GPU init, false otherwise.
    gpu_available: bool,
}

impl PreviewRenderer {
    /// Create a new preview renderer at the specified resolution.
    ///
    /// GPU acceleration is lazily initialized on the first frame render.
    /// If GPU init fails, it silently falls back to CPU rendering.
    pub fn new(width: u32, height: u32) -> Self {
        Self {
            width,
            height,
            text_rasterizer: TextRasterizer::new(),
            gpu_renderer: GpuRenderer::new(),
            gpu_available: false,
        }
    }

    pub fn set_canvas_size(&mut self, width: u32, height: u32) {
        self.width = width.max(1);
        self.height = height.max(1);
    }

    /// Attempt to initialize the GPU renderer.
    ///
    /// Call this once during engine startup. If it fails, the renderer
    /// will use CPU-only effects processing. This method is non-blocking
    /// and safe to call from any thread.
    pub async fn init_gpu(&mut self) {
        self.gpu_renderer.init_or_fallback().await;
        self.gpu_available = self.gpu_renderer.is_available();
        if self.gpu_available {
            log::info!("Preview renderer: GPU acceleration ENABLED");
        } else {
            log::info!("Preview renderer: using CPU-only effects");
        }
    }

    /// Compose a single frame from the timeline at the given timestamp.
    ///
    /// This method:
    /// 1. Takes the decoded video frame (or a blank frame)
    /// 2. Applies per-clip effects through the canonical ordered CPU pipeline
    /// 3. Applies keyframe transforms (position, scale, rotation, opacity)
    /// 4. Applies opacity blending for non-opaque clips
    /// 5. Renders text overlays from text tracks
    pub fn compose_frame(
        &mut self,
        timeline: &Timeline,
        time_ms: u64,
        video_frame: Option<FrameData>,
    ) -> FrameData {
        let layers = video_frame.and_then(|frame| {
            timeline.tracks.iter()
                .filter(|track| track.visible && track.track_type == TrackType::Video)
                .flat_map(|track| &track.clips)
                .find(|clip| clip.contains_time(time_ms))
                .map(|clip| vec![(clip.id.clone(), frame)])
        }).unwrap_or_default();
        self.compose_video_layers(timeline, time_ms, layers)
    }

    /// Layers arrive in bottom-to-top track order. Each clip is processed
    /// independently before straight-alpha composition onto the project canvas.
    pub fn compose_video_layers(
        &mut self, timeline: &Timeline, time_ms: u64,
        layers: Vec<(String, FrameData)>,
    ) -> FrameData {
        let layers = layers.into_iter().filter_map(|(clip_id, source)| {
            let clip = timeline.tracks.iter()
                .filter(|track| track.visible && track.track_type == TrackType::Video)
                .flat_map(|track| &track.clips)
                .find(|clip| clip.id == clip_id && clip.contains_time(time_ms))?;
            Some(self.prepare_video_layer(clip, time_ms, source))
        }).collect();
        self.compose_canvas_layers(timeline, time_ms, layers)
    }

    pub(crate) fn prepare_video_layer(
        &mut self, clip: &Clip, time_ms: u64, mut source: FrameData,
    ) -> CompositedLayer {
        // Stabilization first (geometric, at decoded resolution, before
        // clip transform keyframes): resample by the pre-analysis track's
        // correction for this source timestamp. Preview and export share
        // this path; a missing/stale track (trim/speed changed, analysis
        // not run yet) is identity — the API layer re-analyzes lazily
        // before calling us (see `decode_video_layer`).
        self.apply_stabilization(&mut source, clip, time_ms);
        self.apply_effects(&mut source, &clip.effects);
        let mut frame = self.fit_to_canvas(source);
        let mut transform = clip.interpolate_at(time_ms);
        let mut animate = clip.has_keyframes();
        let elapsed = time_ms.saturating_sub(clip.start_ms) as f32;
        let progress = (elapsed / clip.effective_duration().max(1) as f32).min(1.0);
        let eased = progress * progress * (3.0 - 2.0 * progress);
        let phase = elapsed * std::f32::consts::TAU / 1000.0;
        for effect in clip.enabled_effects() {
            let Some(param) = effect.parameters.first() else { continue };
            let amount = param.value.clamp(0.0, 1.0);
            if amount == 0.0 { continue; }
            let (zoom, x, y) = match param.name.as_str() {
                "slow_push" => (0.6 * eased, 0.0, 0.0),
                "pull_back" => (0.6 * (1.0 - eased), 0.0, 0.0),
                "drift_left" => (0.4, 0.19 - 0.38 * eased, 0.0),
                "drift_right" => (0.4, 0.38 * eased - 0.19, 0.0),
                "float" => (0.14, 0.0, 0.06 * (phase * 0.4).sin()),
                "heartbeat" => (0.24 * phase.sin().powi(6), 0.0, 0.0),
                "pop_in" => {
                    let t = (elapsed / 550.0).min(1.0);
                    (-0.95 * (1.0-t).powi(3) * (t*9.0).cos(), 0.0, 0.0)
                }
                "shake" => (0.12, 0.042 * (phase*6.4).sin(), 0.036 * (phase*9.3).sin()),
                _ => continue,
            };
            animate = true;
            transform.scale *= 1.0 + zoom * amount;
            transform.position_x += self.width as f32 * x * amount;
            transform.position_y += self.height as f32 * y * amount;
        }
        if animate {
            frame = apply_clip_transform(&frame, &transform, self.width, self.height);
        }
        CompositedLayer { frame, opacity: clip.opacity.clamp(0.0, 1.0) }
    }

    /// Apply every enabled Stabilization effect's motion-track correction
    /// to the decoded frame. Corrections are stored in analysis-frame
    /// pixels and scaled to this frame's resolution (preview proxies and
    /// export originals therefore stabilize identically); strength 0 is
    /// exact identity, and a track whose key no longer matches the clip's
    /// trim/speed/source is skipped.
    fn apply_stabilization(&self, source: &mut FrameData, clip: &Clip, time_ms: u64) {
        use crate::effects::stabilization::{apply_stabilization, StabilizationSettings};
        if source.width == 0 || source.height == 0 {
            return;
        }
        let Ok(speed) = clip.constant_speed_for_edit() else { return };
        let source_duration_ms = clip.source_duration_ms();
        let relative_ms = time_ms.saturating_sub(clip.start_ms);
        // Mirror `decode_asset_frame`'s source-time computation.
        let source_time_ms =
            clip.trim_start_ms + (relative_ms as f32 * clip.speed_at(relative_ms)) as u64;
        for effect in clip.enabled_effects() {
            if effect.effect_type != crate::effects::EffectType::Stabilization {
                continue;
            }
            let Some(track) = &effect.stabilization_track else { continue };
            if !track.key_matches(
                &clip.id,
                &clip.asset_id,
                clip.trim_start_ms,
                clip.trim_end_ms,
                speed,
                source_duration_ms,
            ) {
                continue;
            }
            let settings = StabilizationSettings::from_parameters(&effect.parameters);
            if settings.strength == 0.0 {
                continue;
            }
            let mut correction =
                track.correction_at(source_time_ms, settings.smoothing, settings.locked, settings.strength);
            if track.analysis_width > 0 && track.analysis_height > 0 {
                correction.dx *= source.width as f32 / track.analysis_width as f32;
                correction.dy *= source.height as f32 / track.analysis_height as f32;
            }
            apply_stabilization(
                &mut source.data,
                source.width as usize,
                source.height as usize,
                correction,
                settings.crop,
            );
        }
    }

    pub(crate) fn compose_canvas_layers(
        &mut self, timeline: &Timeline, time_ms: u64, layers: Vec<CompositedLayer>,
    ) -> FrameData {
        // Fast path: one canvas-sized layer at full opacity whose pixels
        // are all opaque. The blend below then computes, per pixel,
        // `src * 1.0 + blank * 0.0` rounded — exactly the source RGB —
        // and forces alpha 255, which the source already has. Reusing
        // the layer buffer skips the blank-canvas allocation, the
        // alpha-preset pass, and the per-pixel float blend entirely.
        // Any deviation (multiple layers, opacity != 1, a non-opaque
        // pixel, a size mismatch, a short buffer) falls back to the
        // general path unchanged. A transition never reaches here as
        // two layers: `transition_to` already merged them into one
        // layer (with opacity 1.0) whose alpha the scan re-checks, so
        // the shortcut is pixel-identical for transition output too.
        let canvas_bytes = self.width as usize * self.height as usize * 4;
        let mut layers = layers;
        let fast_layer = (layers.len() == 1 && {
            let layer = &layers[0];
            layer.opacity == 1.0
                && layer.frame.width == self.width
                && layer.frame.height == self.height
                && layer.frame.data.len() >= canvas_bytes
                && layer.frame.data[..canvas_bytes]
                    .chunks_exact(4)
                    .all(|pixel| pixel[3] == 255)
        })
        .then(|| layers.remove(0));
        let mut frame = match fast_layer {
            Some(mut layer) => {
                layer.frame.data.truncate(canvas_bytes);
                layer.frame.timestamp_ms = time_ms;
                // Match the general path's output struct exactly (the
                // blank canvas is created with is_keyframe = true).
                layer.frame.is_keyframe = true;
                layer.frame
            }
            None => {
                let mut frame = FrameData::blank(self.width, self.height);
                frame.timestamp_ms = time_ms;
                for pixel in frame.data.chunks_exact_mut(4) { pixel[3] = 255; }
                frame
            }
        };
        for CompositedLayer { frame: layer, opacity } in layers {
            for (destination, pixel) in frame.data.chunks_exact_mut(4).zip(layer.data.chunks_exact(4)) {
                let alpha = pixel[3] as f32 / 255.0 * opacity;
                for channel in 0..3 {
                    destination[channel] = (pixel[channel] as f32 * alpha
                        + destination[channel] as f32 * (1.0 - alpha)).round().clamp(0.0, 255.0) as u8;
                }
                destination[3] = 255;
            }
        }

        // Render text overlays from text tracks
        let text_tracks = timeline.tracks_of_type(TrackType::Text);
        for track in text_tracks {
            if !track.visible {
                continue;
            }
            for clip in &track.clips {
                if !clip.contains_time(time_ms) {
                    continue;
                }

                let progress = if clip.duration_ms > 0 {
                    (time_ms - clip.start_ms) as f32 / clip.duration_ms as f32
                } else {
                    0.0
                };

                let mut overlay = TextOverlay::from_properties(&clip.properties);
                overlay.color.opacity = clip.opacity.clamp(0.0, 1.0);
                self.text_rasterizer.render_text(
                    &overlay,
                    &mut frame.data,
                    frame.width,
                    frame.height,
                    progress,
                    clip.duration_ms,
                );
            }
        }

        frame
    }

    fn fit_to_canvas(&self, source: FrameData) -> FrameData {
        // Exact-size source (the common 1080p-source-on-1080p-canvas
        // export case): the centered copy below overwrites every pixel
        // of the blank canvas, so the decoded buffer can be reused
        // directly instead of clone + blank alloc + full-frame copy.
        if source.width == self.width && source.height == self.height {
            return source;
        }
        let mut canvas = FrameData::blank(self.width, self.height);
        if source.width == 0 || source.height == 0 { return canvas; }
        let scale = (self.width as f64 / source.width as f64)
            .min(self.height as f64 / source.height as f64);
        let width = ((source.width as f64 * scale).round() as u32).clamp(1, self.width);
        let height = ((source.height as f64 * scale).round() as u32).clamp(1, self.height);
        let resized = self.resize_frame(&source, width, height);
        let left = (self.width - width) / 2;
        let top = (self.height - height) / 2;
        let row_bytes = width as usize * 4;
        for row in 0..height {
            let destination = (((top + row) * self.width + left) * 4) as usize;
            let source_offset = row as usize * row_bytes;
            canvas.data[destination..destination + row_bytes]
                .copy_from_slice(&resized.data[source_offset..source_offset + row_bytes]);
        }
        canvas
    }

    /// Apply the same ordered effect chain used by export.
    fn apply_effects(&mut self, frame: &mut FrameData, effects: &[crate::effects::Effect]) {
        // One canonical ordered implementation for preview and export. GPU
        // descriptors currently disagree with native parameter names and units.
        let pipeline = EffectsPipeline::new(effects.to_vec());
        pipeline.apply(&mut frame.data, frame.width, frame.height);
    }

    /// Apply effects from a clip's effect chain to frame data.
    pub fn apply_clip_effects(&self, frame: &mut FrameData, effects: &[crate::effects::Effect]) {
        if effects.is_empty() { return; }
        let pipeline = EffectsPipeline::new(effects.to_vec());
        pipeline.apply(&mut frame.data, frame.width, frame.height);
    }

    /// Resize a frame to the target dimensions.
    ///
    /// Downscaling (either dimension) uses the anti-aliased
    /// box-prefilter + bilinear resize
    /// ([`crate::utils::math::resize_rgba_antialiased`]): point-bilinear
    /// sampling aliases badly when a 4K source is fitted to a 1080p
    /// canvas or a canvas is exported at a smaller size, moiréing on
    /// fine detail in both preview and export (same shared path, so
    /// the two stay identical). Pure upscaling keeps the original
    /// point-bilinear sampling, where area averaging degenerates to
    /// near-neighbour and bilinear is the smoother choice.
    pub fn resize_frame(&self, frame: &FrameData, target_width: u32, target_height: u32) -> FrameData {
        if frame.width == target_width && frame.height == target_height {
            return frame.clone();
        }
        if target_width == 0 || target_height == 0 || frame.width == 0 || frame.height == 0 {
            return frame.clone();
        }
        if target_width <= frame.width || target_height <= frame.height {
            return FrameData {
                width: target_width,
                height: target_height,
                data: crate::utils::math::resize_rgba_antialiased(
                    &frame.data,
                    frame.width,
                    frame.height,
                    target_width,
                    target_height,
                ),
                timestamp_ms: frame.timestamp_ms,
                is_keyframe: frame.is_keyframe,
                pooled: false,
            };
        }

        let mut data = vec![0u8; (target_width * target_height * 4) as usize];
        let x_ratio = frame.width as f32 / target_width as f32;
        let y_ratio = frame.height as f32 / target_height as f32;

        // Column sampling is identical for every row; compute it once
        // instead of flooring/multiplying per pixel (the export hot loop).
        let columns: Vec<(u32, u32, f32)> = (0..target_width)
            .map(|x| {
                let src_x = x as f32 * x_ratio;
                let x0 = src_x.floor() as u32;
                (x0, (x0 + 1).min(frame.width - 1), src_x - x0 as f32)
            })
            .collect();

        // Bilinear interpolation for better quality during export
        for y in 0..target_height {
            let src_y = y as f32 * y_ratio;
            let y0 = src_y.floor() as u32;
            let y1 = (y0 + 1).min(frame.height - 1);
            let fy = src_y - y0 as f32;
            let top_row = (y0 * frame.width) as usize * 4;
            let bottom_row = (y1 * frame.width) as usize * 4;

            for x in 0..target_width {
                let (x0, x1, fx) = columns[x as usize];
                let dst_idx = ((y * target_width + x) * 4) as usize;
                let left = (x0 * 4) as usize;
                let right = (x1 * 4) as usize;

                for ch in 0..4 {
                    let v00 = frame.data[top_row + left + ch as usize] as f32;
                    let v10 = frame.data[top_row + right + ch as usize] as f32;
                    let v01 = frame.data[bottom_row + left + ch as usize] as f32;
                    let v11 = frame.data[bottom_row + right + ch as usize] as f32;

                    let top = v00 * (1.0 - fx) + v10 * fx;
                    let bottom = v01 * (1.0 - fx) + v11 * fx;
                    let value = top * (1.0 - fy) + bottom * fy;

                    data[dst_idx + ch as usize] = value.clamp(0.0, 255.0) as u8;
                }
            }
        }

        FrameData {
            width: target_width,
            height: target_height,
            data,
            timestamp_ms: frame.timestamp_ms,
            is_keyframe: frame.is_keyframe,
            pooled: false,
        }
    }

    /// Check if GPU acceleration is currently active.
    pub fn is_gpu_accelerated(&self) -> bool {
        self.gpu_available
    }

    /// Get the name of the GPU adapter, if available.
    pub fn gpu_adapter_name(&self) -> Option<String> {
        self.gpu_renderer.adapter_name()
    }

    /// Get the name of the GPU backend (e.g., "Vulkan", "Metal"), if available.
    pub fn gpu_backend_name(&self) -> Option<String> {
        self.gpu_renderer.backend_name()
    }

    /// Get the list of effects that have GPU shader pipelines.
    pub fn gpu_accelerated_effects(&self) -> Vec<&str> {
        self.gpu_renderer.gpu_accelerated_effects()
    }

    /// Enable or disable GPU acceleration at runtime.
    ///
    /// When `enabled` is `false`, the renderer will use CPU-only effects
    /// even if a GPU is available. This is useful for debugging.
    pub fn set_gpu_enabled(&mut self, enabled: bool) {
        if !enabled {
            self.gpu_available = false;
        } else {
            // Only re-enable if the GPU was actually initialized
            self.gpu_available = self.gpu_renderer.is_available();
        }
    }

    /// Get the rendering resolution.
    pub fn resolution(&self) -> (u32, u32) {
        (self.width, self.height)
    }
}

#[cfg(test)]
mod resize_frame_tests {
    use super::*;

    fn frame(w: u32, h: u32, pixel: impl Fn(u32, u32) -> [u8; 4]) -> FrameData {
        let mut data = Vec::with_capacity(w as usize * h as usize * 4);
        for y in 0..h {
            for x in 0..w {
                data.extend_from_slice(&pixel(x, y));
            }
        }
        FrameData {
            width: w,
            height: h,
            data,
            timestamp_ms: 7,
            is_keyframe: false,
            pooled: false,
        }
    }

    #[test]
    fn downscale_averages_checkerboard_instead_of_aliasing() {
        let renderer = PreviewRenderer::new(2, 2);
        let src = frame(4, 4, |x, y| {
            let v = if (x + y) % 2 == 0 { 0 } else { 255 };
            [v, v, v, 255]
        });
        let out = renderer.resize_frame(&src, 2, 2);
        assert_eq!((out.width, out.height), (2, 2));
        for px in out.data.chunks_exact(4) {
            assert!((px[0] as i32 - 128).abs() <= 1, "got {px:?}");
            assert_eq!(px[3], 255);
        }
        assert_eq!(out.timestamp_ms, 7);
    }

    #[test]
    fn downscale_fractional_ratio_uses_partial_pixel_weights() {
        let renderer = PreviewRenderer::new(2, 1);
        let src = frame(3, 1, |x, _| [(x * 100) as u8, 0, 0, 255]);
        let out = renderer.resize_frame(&src, 2, 1);
        // Staged kernel (no box stage at 1.5x in one dim only):
        // centre-aligned bilinear at src 0.25 / 1.75.
        assert_eq!(out.data[0], 25, "0*0.75 + 100*0.25");
        assert_eq!(out.data[4], 175, "100*0.25 + 200*0.75");
    }

    #[test]
    fn same_size_is_clone_and_upscale_stays_bilinear_smooth() {
        let renderer = PreviewRenderer::new(4, 1);
        let src = frame(2, 1, |x, _| if x == 0 { [0, 0, 0, 255] } else { [255, 255, 255, 255] });
        assert_eq!(renderer.resize_frame(&src, 2, 1).data, src.data);
        let out = renderer.resize_frame(&src, 4, 1);
        // Point-bilinear between the two pixels: intermediate values
        // strictly between the endpoints (area/NN would not produce
        // the middle ramp the same way, but must remain monotonic).
        let ramp: Vec<u8> = out.data.chunks_exact(4).map(|p| p[0]).collect();
        assert_eq!(ramp[0], 0);
        assert_eq!(*ramp.last().unwrap(), 255);
        assert!(ramp.windows(2).all(|w| w[0] <= w[1]), "ramp {ramp:?}");
    }
}

/// Apply affine transforms (translation, scaling, rotation) to a frame
/// based on keyframe-interpolated values.
///
/// This creates a new frame with the transforms applied. The transform
/// pipeline is:
/// 1. Scale the frame by the scale factor
/// 2. Rotate the frame by the rotation angle (degrees)
/// 3. Translate (offset) the frame by position_x and position_y pixels
/// 4. Apply opacity from the interpolated values
///
/// The output frame has the same dimensions as the input. Pixels that
/// are transformed outside the frame boundary are clipped.
fn apply_clip_transform(
    frame: &FrameData,
    values: &InterpolatedValues,
    _output_width: u32,
    _output_height: u32,
) -> FrameData {
    let w = frame.width as usize;
    let h = frame.height as usize;
    let mut output = vec![0u8; w * h * 4];

    // Convert rotation from degrees to radians
    let angle_rad = values.rotation.to_radians();
    let cos_a = angle_rad.cos();
    let sin_a = angle_rad.sin();

    // Scale factor
    let scale = values.scale;
    if scale <= 0.0 {
        // Fully scaled down — nothing visible
        return FrameData {
            width: frame.width,
            height: frame.height,
            data: output,
            timestamp_ms: frame.timestamp_ms,
            is_keyframe: frame.is_keyframe,
            pooled: false,
        };
    }

    // Center of the frame
    let cx = w as f32 / 2.0;
    let cy = h as f32 / 2.0;

    // Translation offsets (in pixels)
    let tx = values.position_x;
    let ty = values.position_y;

    // Opacity multiplier
    let opacity = values.opacity.clamp(0.0, 1.0);

    // Inverse transform: for each output pixel, find the source pixel
    let inv_scale = 1.0 / scale;

    for dst_y in 0..h {
        for dst_x in 0..w {
            // Translate destination pixel to center-origin
            let dx = dst_x as f32 - cx - tx;
            let dy = dst_y as f32 - cy - ty;

            // Inverse rotate
            let rot_x = dx * cos_a + dy * sin_a;
            let rot_y = -dx * sin_a + dy * cos_a;

            // Inverse scale
            let src_x = rot_x * inv_scale + cx;
            let src_y = rot_y * inv_scale + cy;

            // Nearest-neighbor sampling for speed
            let sx = src_x.round() as isize;
            let sy = src_y.round() as isize;

            let dst_idx = (dst_y * w + dst_x) * 4;

            if sx >= 0 && sx < w as isize && sy >= 0 && sy < h as isize {
                let src_idx = (sy as usize * w + sx as usize) * 4;
                output[dst_idx] = frame.data[src_idx];
                output[dst_idx + 1] = frame.data[src_idx + 1];
                output[dst_idx + 2] = frame.data[src_idx + 2];
                output[dst_idx + 3] = (frame.data[src_idx + 3] as f32 * opacity) as u8;
            }
            // else: leave as 0 (transparent black)
        }
    }

    FrameData {
        width: frame.width,
        height: frame.height,
        data: output,
        timestamp_ms: frame.timestamp_ms,
        is_keyframe: frame.is_keyframe,
        pooled: false,
    }
}

/// Render quality settings for preview vs export
#[derive(Debug, Clone, Copy, serde::Serialize, serde::Deserialize)]
pub enum RenderQuality {
    /// Low quality for smooth preview on weak devices
    PreviewLow,
    /// Medium quality for standard preview
    PreviewMedium,
    /// High quality for final export
    ExportHigh,
    /// Maximum quality for 4K export
    ExportUltra,
}

impl RenderQuality {
    /// Get the resolution scale factor for this quality level
    pub fn scale_factor(&self) -> f32 {
        match self {
            RenderQuality::PreviewLow => 0.25,
            RenderQuality::PreviewMedium => 0.5,
            RenderQuality::ExportHigh => 1.0,
            RenderQuality::ExportUltra => 1.0,
        }
    }

    /// Whether GPU effects should be used at this quality level.
    pub fn use_gpu(&self) -> bool {
        match self {
            RenderQuality::PreviewLow => false, // CPU is fast enough for small frames
            RenderQuality::PreviewMedium => true,
            RenderQuality::ExportHigh => true,
            RenderQuality::ExportUltra => true,
        }
    }
}

#[cfg(test)]
mod compose_fast_path_tests {
    use super::*;

    /// The pre-fast-path blend, replicated verbatim as the oracle.
    fn reference_blend(
        width: u32,
        height: u32,
        layers: &[(Vec<u8>, f32)],
    ) -> Vec<u8> {
        let mut frame = vec![0u8; width as usize * height as usize * 4];
        for pixel in frame.chunks_exact_mut(4) {
            pixel[3] = 255;
        }
        for (data, opacity) in layers {
            for (destination, pixel) in frame
                .chunks_exact_mut(4)
                .zip(data.chunks_exact(4))
            {
                let alpha = pixel[3] as f32 / 255.0 * opacity;
                for channel in 0..3 {
                    destination[channel] = (pixel[channel] as f32 * alpha
                        + destination[channel] as f32 * (1.0 - alpha))
                        .round()
                        .clamp(0.0, 255.0) as u8;
                }
                destination[3] = 255;
            }
        }
        frame
    }

    fn frame_with(w: u32, h: u32, pixels: &[[u8; 4]]) -> FrameData {
        let mut data = Vec::with_capacity(pixels.len() * 4);
        for pixel in pixels {
            data.extend_from_slice(pixel);
        }
        FrameData {
            width: w,
            height: h,
            data,
            timestamp_ms: 999,
            is_keyframe: false,
            pooled: false,
        }
    }

    fn compose(
        width: u32,
        height: u32,
        layers: Vec<CompositedLayer>,
    ) -> FrameData {
        let mut renderer = PreviewRenderer::new(width, height);
        renderer.compose_canvas_layers(&Timeline::new(), 42, layers)
    }

    #[test]
    fn single_opaque_layer_matches_blended_path() {
        let pixels: Vec<[u8; 4]> = (0..12)
            .map(|i| [(i * 37 % 256) as u8, (i * 91 % 256) as u8, (i * 53 % 256) as u8, 255])
            .collect();
        let out = compose(
            4,
            3,
            vec![CompositedLayer {
                frame: frame_with(4, 3, &pixels),
                opacity: 1.0,
            }],
        );
        let mut expected = Vec::new();
        for pixel in &pixels {
            expected.extend_from_slice(pixel);
        }
        assert_eq!(out.data, expected);
        assert_eq!(out.data, reference_blend(4, 3, &[(
            pixels.iter().flat_map(|p| p.iter().copied()).collect::<Vec<u8>>(),
            1.0,
        )]));
        assert_eq!((out.width, out.height), (4, 3));
        assert_eq!(out.timestamp_ms, 42);
        assert!(out.is_keyframe);
    }

    #[test]
    fn single_layer_with_transparent_pixel_falls_back() {
        let pixels: Vec<[u8; 4]> = vec![
            [255, 0, 0, 255],
            [0, 255, 0, 128],
            [0, 0, 255, 0],
            [10, 20, 30, 64],
        ];
        let data: Vec<u8> = pixels.iter().flat_map(|p| p.iter().copied()).collect();
        let out = compose(
            2,
            2,
            vec![CompositedLayer {
                frame: frame_with(2, 2, &pixels),
                opacity: 1.0,
            }],
        );
        assert_eq!(out.data, reference_blend(2, 2, &[(data, 1.0)]));
        // Semi-transparent green over black, fully transparent stays black.
        assert_eq!(&out.data[4..8], &[0, 128, 0, 255]);
        assert_eq!(&out.data[8..12], &[0, 0, 0, 255]);
    }

    #[test]
    fn single_opaque_layer_below_full_opacity_falls_back() {
        let pixels: Vec<[u8; 4]> = vec![[200, 100, 50, 255], [40, 80, 120, 255]];
        let data: Vec<u8> = pixels.iter().flat_map(|p| p.iter().copied()).collect();
        let out = compose(
            2,
            1,
            vec![CompositedLayer {
                frame: frame_with(2, 1, &pixels),
                opacity: 0.5,
            }],
        );
        assert_eq!(out.data, reference_blend(2, 1, &[(data, 0.5)]));
        assert_eq!(&out.data[..4], &[100, 50, 25, 255]);
    }

    #[test]
    fn two_opaque_layers_are_unchanged() {
        let bottom: Vec<[u8; 4]> = vec![[255, 0, 0, 255], [0, 255, 0, 255]];
        let top: Vec<[u8; 4]> = vec![[0, 0, 255, 255], [255, 255, 0, 128]];
        let bottom_data: Vec<u8> =
            bottom.iter().flat_map(|p| p.iter().copied()).collect();
        let top_data: Vec<u8> = top.iter().flat_map(|p| p.iter().copied()).collect();
        let out = compose(
            2,
            1,
            vec![
                CompositedLayer {
                    frame: frame_with(2, 1, &bottom),
                    opacity: 1.0,
                },
                CompositedLayer {
                    frame: frame_with(2, 1, &top),
                    opacity: 1.0,
                },
            ],
        );
        assert_eq!(
            out.data,
            reference_blend(2, 1, &[(bottom_data, 1.0), (top_data, 1.0)])
        );
        assert_eq!(&out.data[..4], &[0, 0, 255, 255]);
    }

    #[test]
    fn short_or_mismatched_single_layer_falls_back() {
        // 2x1 layer on a 2x2 canvas: the zip blend only touches the
        // first row; the fast path must not claim it.
        let pixels: Vec<[u8; 4]> = vec![[9, 8, 7, 255], [6, 5, 4, 255]];
        let data: Vec<u8> = pixels.iter().flat_map(|p| p.iter().copied()).collect();
        let out = compose(
            2,
            2,
            vec![CompositedLayer {
                frame: frame_with(2, 1, &pixels),
                opacity: 1.0,
            }],
        );
        assert_eq!(out.data, reference_blend(2, 2, &[(data, 1.0)]));
        assert_eq!(&out.data[8..], &[0, 0, 0, 255, 0, 0, 0, 255]);
    }

    #[test]
    fn pooled_oversized_opaque_layer_is_truncated_and_identical() {
        // Pooled buffers round up to a size class; bytes past the
        // canvas must not leak into the output.
        let mut frame = FrameData::with_pool(2, 1);
        let exact = [200u8, 100, 50, 255, 1, 2, 3, 255];
        frame.data[..exact.len()].copy_from_slice(&exact);
        for byte in &mut frame.data[exact.len()..] {
            *byte = 77;
        }
        let out = compose(
            2,
            1,
            vec![CompositedLayer {
                frame,
                opacity: 1.0,
            }],
        );
        assert_eq!(out.data, exact.to_vec());
        assert_eq!(out.data.len(), 8);
    }

    #[test]
    fn empty_layers_still_produce_opaque_black() {
        let out = compose(2, 1, Vec::new());
        assert_eq!(out.data, vec![0, 0, 0, 255, 0, 0, 0, 255]);
        assert_eq!(out.timestamp_ms, 42);
    }

    /// Host timing: general blend path (replicated) vs the fast path
    /// through `compose_canvas_layers`. Prints only; no thresholds.
    /// Run: cargo test --release --no-default-features \
    ///          measure_compose -- --ignored --nocapture
    #[test]
    #[ignore = "perf measurement: cargo test --release --no-default-features measure_compose -- --ignored --nocapture"]
    fn measure_compose_blend_vs_fast_path() {
        use std::time::Instant;
        let (w, h) = (1920u32, 1080u32);
        let mut state: u32 = 0x2545_F491;
        let mut next = move || {
            state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (state >> 24) as u8
        };
        let mut data = vec![0u8; w as usize * h as usize * 4];
        for pixel in data.chunks_exact_mut(4) {
            pixel[0] = next();
            pixel[1] = next();
            pixel[2] = next();
            pixel[3] = 255;
        }
        let reps = 30;

        // Alpha scan alone (the fast path's only added work).
        let start = Instant::now();
        for _ in 0..reps {
            std::hint::black_box(
                data.chunks_exact(4).all(|pixel| pixel[3] == 255),
            );
        }
        eprintln!(
            "alpha scan 1080p: {:.3} ms/iter",
            start.elapsed().as_secs_f64() * 1e3 / reps as f64
        );

        // General path replica: blank alloc is inside reference_blend.
        let start = Instant::now();
        for _ in 0..reps {
            std::hint::black_box(reference_blend(w, h, &[(data.clone(), 1.0)]));
        }
        eprintln!(
            "general blend (blank+preset+float blend, incl. source clone): {:.3} ms/iter",
            start.elapsed().as_secs_f64() * 1e3 / reps as f64
        );

        // Fast path through the real function (fresh layer clone per
        // iter so the measurement includes buffer reuse honestly).
        let timeline = Timeline::new();
        let mut renderer = PreviewRenderer::new(w, h);
        let first = Instant::now();
        for _ in 0..reps {
            let layer = CompositedLayer {
                frame: FrameData {
                    width: w,
                    height: h,
                    data: data.clone(),
                    timestamp_ms: 0,
                    is_keyframe: false,
                    pooled: false,
                },
                opacity: 1.0,
            };
            std::hint::black_box(renderer.compose_canvas_layers(
                &timeline,
                0,
                vec![layer],
            ));
        }
        eprintln!(
            "fast path compose_canvas_layers (incl. source clone): {:.3} ms/iter",
            first.elapsed().as_secs_f64() * 1e3 / reps as f64
        );
    }
}
