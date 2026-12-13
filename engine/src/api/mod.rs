//! Public API for the Flutter bridge
//!
//! This module defines the main entry point that Flutter calls into.
//! All methods are designed to be called via flutter_rust_bridge and
//! return serializable results.

pub mod bridge_api;
pub mod commands;
mod effect_recipe;
pub mod export_status;
pub mod ffi_dispatch;
pub mod managers;
pub mod project_preview;

#[cfg(test)]
mod bridge_api_tests;
#[cfg(test)]
mod commands_tests;
#[cfg(test)]
mod proxy_async_tests;
#[cfg(test)]
mod still_cache_tests;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

use crate::audio::decoder::AudioDecoder;
use crate::audio::ducking::DuckingConfig;
use crate::audio::mixer::{
    measure_audio_meters, AudioBuffer, AudioMixer, AudioMetersResult, TrackAudioSource,
    VolumeEnvelope,
};
use crate::audio::waveform::WaveformData;
use crate::decoder::hardware::HardwareDecoder;
use crate::decoder::VideoInfo;
use crate::effects::filters::FilterType;
use crate::effects::transitions::{Transition, TransitionEasing, TransitionType};
use crate::export_engine::{
    check_storage_space, ExportPipeline, ExportProgress, ExportResult, ExportSettings, ExportStage,
    MuxedEncoder,
};
use crate::project::format::EppFormat;
use crate::project::{MediaAsset, MediaType, Project, ProjectSettings};
use crate::proxy::{ProxyManager, ProxyQuality};
use crate::renderer::{CompositedLayer, PreviewRenderer};
use crate::system::SystemMetrics;
use crate::timeline::clip::Clip;
use crate::timeline::command::{
    AddClipCommand, AddEffectCommand, AddKeyframeCommand, AddOverlayCommand, Command,
    CommandHistory, MoveClipCommand, RemoveClipCommand, RemoveEffectCommand, RemoveKeyframeCommand,
    SetEffectParameterCommand, SetSpeedCurveCommand, SetTrackLockedCommand, SetTrackMutedCommand, SetTrackVolumeCommand, SetTransitionBoundary, SplitClipCommand,
    ToggleTrackVisibilityCommand, TrimClipCommand, UpdateKeyframeCommand,
};
use crate::timeline::edit::{
    ClipAudioCommand, ClipEditCommand, ClipEditOperation, ReplaceClipSourceCommand, RollCutCommand,
    SlideClipCommand,
};
use crate::timeline::keyframe::{Keyframe, KEYFRAME_PROPERTIES};
use crate::timeline::speed_curve::{EasingType, SpeedCurve, SpeedSegment};
use crate::timeline::track::TrackType;
use crate::timeline::Timeline;
use crate::EngineError;

static EXTERNAL_EXPORT_CANCEL_REQUESTED: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

fn overlay_sample_time(clip: &Clip, time_ms: u64) -> u64 {
    let last = clip.start_ms.saturating_add(clip.duration_ms.saturating_sub(1));
    time_ms.clamp(clip.start_ms, last)
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OverlayLayout {
    pub position_x: f32,
    pub position_y: f32,
    pub scale: f32,
    pub rotation: f32,
    pub opacity: f32,
}

pub fn request_export_cancel() {
    EXTERNAL_EXPORT_CANCEL_REQUESTED.store(true, std::sync::atomic::Ordering::Release);
}

pub fn clear_export_cancel_request() {
    EXTERNAL_EXPORT_CANCEL_REQUESTED.store(false, std::sync::atomic::Ordering::Release);
}

struct VideoFrameRequest {
    clip: Clip,
    path: String,
    media_type: MediaType,
    time_ms: u64,
}

/// Completion message from a native proxy worker. The engine receives these
/// without holding the project/decoder lock while FFmpeg transcodes.
struct ProxyJobResult {
    asset_id: String,
    result: Result<crate::proxy::ProxyMetadata, String>,
}

struct ProxyJob {
    asset_id: String,
    source_path: String,
    quality: ProxyQuality,
    cache_dir: String,
}

/// The main engine API that Flutter interacts with
pub struct EditorsProEngine {
    project: Option<Project>,
    decoder: HardwareDecoder,
    renderer: PreviewRenderer,
    command_history: CommandHistory,
    audio_decoder: AudioDecoder,
    initialized: bool,
    /// The file path of the video currently loaded in the decoder.
    /// Used to detect clip-switching so the decoder is re-opened when
    /// the user scrubs to a different clip.
    current_file_path: Option<String>,
    /// Flag set by the Flutter side to cancel an in-progress export.
    /// The encoding loop checks this flag before each frame and will
    /// abort early if it is set.
    export_canceled: std::sync::atomic::AtomicBool,
    /// Cached audio data keyed by asset_id for quick access
    audio_cache: std::collections::HashMap<String, AudioBuffer>,
    /// Ducking configurations per track
    ducking_configs: std::collections::HashMap<String, DuckingConfig>,
    /// Proxy manager for tracking proxy files
    proxy_manager: ProxyManager,
    /// Cache directory for proxy files and other cached data
    cache_dir: String,
    /// Whether to automatically generate proxies when importing high-res media
    auto_proxy_enabled: bool,
    /// Proxy generation runs off the engine thread. Results are collected by
    /// preview calls only after the complete file exists.
    proxy_result_sender: std::sync::mpsc::Sender<ProxyJobResult>,
    proxy_result_receiver: std::sync::mpsc::Receiver<ProxyJobResult>,
    /// Lazily created single-worker queue. One engine therefore runs at most
    /// one background transcode at a time, regardless of selection size.
    proxy_job_sender: Option<std::sync::mpsc::Sender<ProxyJob>>,
    /// Prevents duplicate whole-file transcodes for the same asset.
    pending_proxy_assets: std::collections::HashSet<String>,
    /// Phase B.12: decoded-frame cache.
    ///
    /// Keyed by `"{asset_id}:{source_time_ms}"`. Stores the most recently
    /// decoded RGBA frames so scrubbing back to a frame we just rendered
    /// doesn't re-hit FFmpeg. Memory budget defaults to 256 MB; entries
    /// are evicted LRU when the budget is exceeded.
    frame_cache: crate::storage::lru_cache::LruCache<crate::decoder::FrameData>,
    /// Last decoded source time per asset+path. Sequential playback frames
    /// (≤100 ms after the previous one) skip the cache clone/put: they are
    /// never reused, and cloning multi-megabyte RGBA frames at 30–60 fps is
    /// pure overhead on the preview hot path.
    last_decode_source_time: std::collections::HashMap<String, u64>,
    /// Single-entry cache of the last decoded still image, keyed by file
    /// path. Export renders with `cache_frames = false`, so without this
    /// every exported frame of an image clip re-decodes the full-res photo
    /// from disk (tens of ms each) and closes/reopens the video decoder.
    /// One entry covers the common case (many consecutive frames of the
    /// same photo); alternating photos simply miss and re-decode as before.
    /// Cleared with the frame cache on timeline invalidation/project switch,
    /// matching the frame cache's existing staleness semantics.
    still_image_cache: Option<(String, crate::decoder::FrameData)>,
    /// Phase F.3: timeline markers. Persisted in-memory; future versions
    /// should serialize to the .epp project file alongside tracks + clips.
    /// See engine/src/effects/markers.rs and persona/skills/.../SKILL.md.
    marker_manager: crate::effects::markers::MarkerManager,
    /// Phase F.4: per-track mixer state (pan, solo) keyed by track ID.
    /// Volume + mute are already on TrackInfo; pan + solo live here because
    /// they're newer and adding them to TrackInfo would break the bridge DTO.
    /// video: pan + solo on a separate map, fold into TrackInfo when the
    /// bridge DTO is next regenerated by flutter_rust_bridge_codegen.
    track_mixer_state: std::collections::HashMap<String, TrackMixerState>,
    /// Phase F.4: per-track EQ settings keyed by track ID.
    track_eq_settings: std::collections::HashMap<String, crate::audio::effects::EqSettings>,
    /// Phase F.4: last computed loudness reading. Updated whenever the
    /// engine mixes audio (preview playback or export). Polled by the
    /// Flutter Audio Meter Bridge via `get_current_loudness` FFI.
    /// video: single last-reading field, upgrade to sliding-window
    /// short-term + momentary LUFS when the loudness analyzer supports
    /// windowed measurement.
    last_loudness: std::sync::Mutex<Option<LoudnessResult>>,
    /// Phase F.5: active LUT applied to every frame in get_frame.
    active_lut: Option<crate::effects::lut::Lut>,
    /// Phase F.5: LUT application intensity (0.0 = no LUT, 1.0 = full).
    active_lut_intensity: f32,
    /// Phase F.5: throttle loudness analysis to avoid computing it on
    /// every mix call during real-time playback. Stores the timestamp
    /// (in ms) of the last analysis.
    last_loudness_analysis_ms: std::sync::atomic::AtomicU64,
    /// Phase F.6: peak/RMS meters measured from the audio the mixer
    /// actually produced on the last `mix_audio` call. Polled by the
    /// Flutter Audio Mixer and Audio Meter Bridge via
    /// `get_current_meters`. Holds per-track plus master L/R readings.
    last_meters: std::sync::Mutex<Option<AudioMetersResult>>,
    /// Monotonic counter stamped onto each stored meter reading so the UI can
    /// tell a fresh measurement from a repeated one (e.g. playback paused).
    meters_sequence: std::sync::atomic::AtomicU64,
    /// Stabilization motion tracks keyed by
    /// `clip|asset|trim_start|trim_end|speed_bits|source_duration`.
    /// The persisted copy lives on the effect itself (see
    /// `Effect::stabilization_track`); this cache lets the render path
    /// reinstall a track after trim/speed changes without re-decoding,
    /// and is cleared with the frame cache on project activation.
    stabilization_cache: std::collections::HashMap<String, crate::effects::stabilization::StabilizationTrackData>,
}

/// Kept at the public API path for compatibility with existing native callers.
pub use crate::project::TrackMixerState;

impl EditorsProEngine {
    /// Create a new engine instance
    pub fn new() -> Self {
        let (proxy_result_sender, proxy_result_receiver) = std::sync::mpsc::channel();
        Self {
            project: None,
            decoder: HardwareDecoder::new(),
            renderer: PreviewRenderer::new(1920, 1080),
            command_history: CommandHistory::new(),
            audio_decoder: AudioDecoder::new(),
            initialized: false,
            current_file_path: None,
            export_canceled: std::sync::atomic::AtomicBool::new(false),
            audio_cache: std::collections::HashMap::new(),
            ducking_configs: std::collections::HashMap::new(),
            proxy_manager: ProxyManager::new(ProxyQuality::P480),
            cache_dir: String::new(),
            auto_proxy_enabled: true,
            proxy_result_sender,
            proxy_result_receiver,
            proxy_job_sender: None,
            pending_proxy_assets: std::collections::HashSet::new(),
            frame_cache: crate::storage::lru_cache::LruCache::with_budget_mb(256),
            last_decode_source_time: std::collections::HashMap::new(),
            still_image_cache: None,
            marker_manager: crate::effects::markers::MarkerManager::new(),
            track_mixer_state: std::collections::HashMap::new(),
            track_eq_settings: std::collections::HashMap::new(),
            last_loudness: std::sync::Mutex::new(None),
            active_lut: None,
            active_lut_intensity: 1.0,
            last_loudness_analysis_ms: std::sync::atomic::AtomicU64::new(0),
            last_meters: std::sync::Mutex::new(None),
            meters_sequence: std::sync::atomic::AtomicU64::new(0),
            stabilization_cache: std::collections::HashMap::new(),
        }
    }

    /// Phase B.12: invalidate the decoded-frame cache.
    ///
    /// Call this whenever the timeline is mutated (clip added, trimmed,
    /// moved, split, removed, transition added, etc.) so the next
    /// `get_frame` call re-decodes from source instead of returning a
    /// stale cached frame. The bridge layer's mutating methods call
    /// this automatically.
    pub fn invalidate_frame_cache(&mut self) {
        self.frame_cache.clear();
        self.still_image_cache = None;
    }

    /// Initialize the engine (must be called before any other operations)
    pub fn initialize(&mut self) -> Result<(), EngineError> {
        crate::init_engine()?;
        self.initialized = true;
        log::info!("EditorsProEngine initialized");
        Ok(())
    }

    /// Create a new project
    pub fn create_project(
        &mut self,
        name: &str,
        settings: Option<ProjectSettings>,
    ) -> Result<ProjectInfo, EngineError> {
        if !self.initialized {
            return Err(EngineError::InvalidState(
                "Engine not initialized".to_string(),
            ));
        }

        let mut project = match settings {
            Some(s) => Project::with_settings(name, s),
            None => Project::new(name),
        };

        project.settings.validate_for_rendering().map_err(EngineError::InvalidState)?;

        // Add default tracks
        project
            .timeline_mut()
            .add_track(TrackType::Video, Some("Video 1".to_string()));
        project
            .timeline_mut()
            .add_track(TrackType::Audio, Some("Audio 1".to_string()));
        project
            .timeline_mut()
            .add_track(TrackType::Text, Some("Text".to_string()));

        let info = self.activate_project_runtime(project);

        log::info!("Created project: {}", name);
        Ok(info)
    }

    /// Import a media file into the current project
    pub fn import_media(&mut self, file_path: &str) -> Result<MediaAssetInfo, String> {
        // Phase C.16: validate the file path before doing anything else.
        // This guards against path-traversal attempts, missing files,
        // unsupported extensions, and oversized files. Returns the
        // canonicalized path which we use for all subsequent operations.
        let canonical_path = crate::utils::validation::validate_media_path(file_path)?;
        let file_path = canonical_path.as_str();

        let project = self.project.as_mut().ok_or("No project open")?;

        // Determine media type from file extension
        let media_type = Self::detect_media_type(file_path);
        let mut asset = MediaAsset::new(file_path, media_type);

        match media_type {
            MediaType::Image => {
                let (width, height) = crate::decoder::still_image::dimensions(file_path)?;
                asset.width = Some(width);
                asset.height = Some(height);
            }
            MediaType::Video => {
                let mut decoder = HardwareDecoder::new();
                decoder.open(file_path)?;
                let info = decoder
                    .get_video_info()
                    .ok_or_else(|| "The selected video has no readable video stream".to_string())?;
                if info.duration_ms == 0 {
                    return Err("The selected video has no readable duration".to_string());
                }
                asset.width = Some(info.width);
                asset.height = Some(info.height);
                asset.duration_ms = Some(info.duration_ms);
                asset.codec = Some(info.codec_name.clone());
                asset.bitrate = Some(info.bitrate);
                decoder.close();
            }
            MediaType::Audio => {
                let mut decoder = AudioDecoder::new();
                decoder.open(file_path)?;
                let info = decoder.audio_info();
                decoder.close();
                if info.duration_ms == 0 {
                    return Err("The selected audio has no readable duration".to_string());
                }
                asset.duration_ms = Some(info.duration_ms);
                asset.codec = Some(info.codec_name);
            }
        }

        let asset_info = MediaAssetInfo::from_asset(&asset);
        let asset_id = asset.id.clone();
        project.add_media_asset(asset);

        // High-resolution proxy generation is deliberately not on the import
        // critical path. The old implementation transcoded the entire source
        // here before the clip could appear on the timeline.
        if self.auto_proxy_enabled {
            if let (Some(w), Some(h)) = (asset_info.width, asset_info.height) {
                if self.proxy_manager.should_generate_proxy(w, h) {
                    self.queue_proxy_generation(&asset_id, file_path);
                }
            }
        }

        log::info!("Imported media: {}", file_path);
        Ok(asset_info)
    }

    /// Restore a persisted media asset while preserving its stable ID.
    pub fn restore_media_asset(&mut self, info: MediaAssetInfo) -> Result<(), String> {
        let file_path = crate::utils::validation::validate_media_path(&info.file_path)?;
        let media_type = match info.media_type.to_lowercase().as_str() {
            "video" => MediaType::Video,
            "audio" => MediaType::Audio,
            "image" => MediaType::Image,
            other => return Err(format!("Unknown media type: {}", other)),
        };

        let restored_asset = MediaAsset {
            id: info.id,
            file_path,
            file_name: info.file_name,
            media_type,
            duration_ms: info.duration_ms,
            width: info.width,
            height: info.height,
            file_size_bytes: info.file_size_bytes,
            codec: info.codec,
            bitrate: info.bitrate,
            import_date: chrono::Utc::now().timestamp_millis(),
            thumbnail_path: None,
        };
        let project = self.project.as_mut().ok_or("No project open")?;

        if let Some(existing) = project
            .media_assets
            .iter_mut()
            .find(|asset| asset.id == restored_asset.id)
        {
            *existing = restored_asset;
        } else {
            project.add_media_asset(restored_asset);
        }

        Ok(())
    }

    /// Add a track to the timeline
    pub fn add_track(
        &mut self,
        track_type: TrackType,
        name: Option<String>,
    ) -> Result<TrackInfo, String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        project.timeline_mut().add_track(track_type, name);

        let tracks = &project.timeline().tracks;
        let track = tracks.last().unwrap();
        Ok(TrackInfo::from_track(track))
    }

    /// Add a clip to a track
    pub fn add_clip(
        &mut self,
        track_id: &str,
        asset_id: &str,
        start_ms: u64,
        duration_ms: u64,
    ) -> Result<ClipInfo, String> {
        // Verify asset exists and determine clip duration
        let clip_duration = {
            let project = self.project.as_ref().ok_or("No project open")?;
            let asset = project
                .find_media_asset(asset_id)
                .ok_or_else(|| format!("Asset {} not found", asset_id))?;
            if duration_ms > 0 {
                duration_ms
            } else {
                asset.duration_ms.unwrap_or(5000)
            }
        };

        let clip = Clip::new(asset_id, start_ms, clip_duration);
        let clip_info = ClipInfo::from_clip(&clip, track_id);

        let project = self.project.as_mut().ok_or("No project open")?;
        let command = AddClipCommand::new(track_id.to_string(), clip);
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;

        log::info!("Added clip on track {} at {}ms", track_id, start_ms);
        Ok(clip_info)
    }

    pub fn add_overlay(&mut self, asset_id: &str, start_ms: u64) -> Result<ClipInfo, String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        if start_ms > project.timeline().duration_ms {
            return Err("Move the playhead within the timeline before adding an overlay".into());
        }
        let asset = project.find_media_asset(asset_id).ok_or("Overlay media is missing")?;
        let duration = match asset.media_type {
            MediaType::Image => 5000,
            MediaType::Video => asset.duration_ms.filter(|&value| value > 0)
                .ok_or("Could not read the overlay video duration")?,
            MediaType::Audio => return Err("Choose a photo or video for an overlay".into()),
        };
        start_ms.checked_add(duration).ok_or("Overlay end time overflow")?;
        let mut clip = Clip::new(asset_id, start_ms, duration);
        let index = project.timeline().tracks.iter().filter(|track| track.is_overlay).count();
        let side = if index % 2 == 0 { 1.0 } else { -1.0 };
        let vertical = if index % 4 < 2 { 1.0 } else { -1.0 };
        clip.add_keyframe("scale", Keyframe::linear(start_ms, 0.4))?;
        clip.add_keyframe("position_x", Keyframe::linear(start_ms, side * 0.25 * project.settings.width as f32))?;
        clip.add_keyframe("position_y", Keyframe::linear(start_ms, vertical * 0.25 * project.settings.height as f32))?;

        let mut layer = 1;
        let name = loop {
            let name = format!("Overlay {layer}");
            if !project.timeline().tracks.iter().any(|track| track.name == name) {
                break name;
            }
            layer += 1;
        };
        let mut track = crate::timeline::track::Track::new(name, TrackType::Video, 0);
        track.is_overlay = true;
        let info = ClipInfo::from_clip(&clip, &track.id);
        track.add_clip(clip);
        self.command_history.execute(Box::new(AddOverlayCommand { track }), project.timeline_mut())?;
        Ok(info)
    }

    pub fn get_overlay_layout(&self, clip_id: &str, time_ms: u64) -> Result<OverlayLayout, String> {
        let project = self.project.as_ref().ok_or("No project open")?;
        let (track, clip) = project.timeline().find_clip(clip_id).ok_or("Overlay is missing")?;
        if !track.is_overlay { return Err("Choose an overlay clip".into()); }
        let values = clip.interpolate_at(overlay_sample_time(clip, time_ms));
        Ok(OverlayLayout {
            position_x: values.position_x / project.settings.width.max(1) as f32,
            position_y: values.position_y / project.settings.height.max(1) as f32,
            scale: values.scale,
            rotation: values.rotation,
            opacity: values.opacity,
        })
    }

    pub fn set_overlay_layout(
        &mut self, clip_id: &str, time_ms: u64, property: &str, value: f32,
    ) -> Result<(), String> {
        let project = self.project.as_ref().ok_or("No project open")?;
        let (track, clip) = project.timeline().find_clip(clip_id).ok_or("Overlay is missing")?;
        if !track.is_overlay || track.locked || clip.is_edit_locked() {
            return Err("Select an unlocked overlay clip".into());
        }
        let value = match property {
            "position_x" if (-1.0..=1.0).contains(&value) => value * project.settings.width.max(1) as f32,
            "position_y" if (-1.0..=1.0).contains(&value) => value * project.settings.height.max(1) as f32,
            "scale" if (0.05..=3.0).contains(&value) => value,
            "rotation" if (-180.0..=180.0).contains(&value) => value,
            "opacity" if (0.0..=1.0).contains(&value) => value,
            _ => return Err("Invalid overlay layout value".into()),
        };
        let property_track = clip.keyframe_track(property).ok_or("Invalid overlay layout property")?;
        let at = match property_track.keyframes.as_slice() {
            [] => clip.start_ms,
            [point] => point.time_ms,
            _ => overlay_sample_time(clip, time_ms),
        };
        if (property_track.interpolate(at) - value).abs() < 0.00001 {
            return Ok(());
        }
        let easing = property_track.keyframes.iter().find(|point| point.time_ms == at)
            .map_or(EasingType::Linear, |point| point.easing);
        self.add_keyframe(clip_id, property, at, value, easing)?;
        Ok(())
    }

    /// Trim a clip
    pub fn trim_clip(
        &mut self,
        clip_id: &str,
        trim_start_ms: u64,
        trim_end_ms: u64,
    ) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = TrimClipCommand::new(clip_id.to_string(), trim_start_ms, trim_end_ms);
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;
        Ok(())
    }

    /// Commit a single native timeline edit and return its resulting selection.
    pub fn edit_clip(
        &mut self,
        clip_id: &str,
        operation: ClipEditOperation,
    ) -> Result<Option<ClipInfo>, String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = ClipEditCommand::new(clip_id.to_owned(), operation);
        let result = self.command_history.execute(Box::new(command), project.timeline_mut())?;
        if matches!(operation, ClipEditOperation::RippleDelete) {
            return Ok(None);
        }
        let selected = result.affected_clip_ids.first().ok_or("Missing edited clip ID")?;
        let (track, clip) = project.timeline().find_clip(selected).ok_or("Edited clip is missing")?;
        Ok(Some(ClipInfo::from_clip(clip, &track.id)))
    }

    /// Swap to another project asset while preserving timeline placement and clip edits.
    pub fn replace_clip_source(&mut self, clip_id: &str, asset_id: &str) -> Result<(), String> {
        let project = self.project.as_ref().ok_or("No project open")?;
        let (track, clip) = project.timeline().find_clip(clip_id).ok_or("Clip not found")?;
        let current = project.find_media_asset(&clip.asset_id).ok_or("Source media is unavailable")?;
        let replacement = project.find_media_asset(asset_id).ok_or("Replacement media is unavailable")?;
        if !matches!(
            (track.track_type, current.media_type, replacement.media_type),
            (TrackType::Audio, MediaType::Audio, MediaType::Audio)
                | (TrackType::Video, MediaType::Video | MediaType::Image, MediaType::Video | MediaType::Image)
        ) {
            return Err("Choose replacement media compatible with this clip's track".into());
        }
        if clip.asset_id == asset_id {
            return Ok(());
        }
        if !std::path::Path::new(&replacement.file_path).is_file() {
            return Err("The replacement file is missing".into());
        }
        let source_duration_ms = if replacement.is_image() {
            None
        } else {
            Some(replacement.duration_ms.filter(|duration| *duration > 0)
                .ok_or("Replacement duration is unavailable")?)
        };
        let source_start_ms = if replacement.is_image() || current.is_image() {
            0
        } else {
            clip.trim_start_ms
        };
        let command = ReplaceClipSourceCommand {
            clip_id: clip_id.into(),
            asset_id: asset_id.into(),
            source_duration_ms,
            source_start_ms,
            previous: None,
        };
        let project = self.project.as_mut().ok_or("No project open")?;
        self.command_history.execute(Box::new(command), project.timeline_mut())?;
        Ok(())
    }

    /// Slide the selected source interval without changing the timeline interval.
    pub fn slip_clip(&mut self, clip_id: &str, source_start_ms: u64) -> Result<(), String> {
        let project = self.project.as_ref().ok_or("No project open")?;
        let (track, clip) = project.timeline().find_clip(clip_id).ok_or("Clip not found")?;
        if !matches!(track.track_type, TrackType::Video | TrackType::Audio) {
            return Err("Source slip requires a video or audio clip".into());
        }
        let source = project.find_media_asset(&clip.asset_id).ok_or("Source media is unavailable")?;
        if !matches!(source.media_type, MediaType::Video | MediaType::Audio) {
            return Err("Source slip requires timed media".into());
        }
        let source_duration_ms = source.duration_ms.filter(|duration| *duration > 0)
            .ok_or("Source duration is unavailable")?;
        self.edit_clip(clip_id, ClipEditOperation::Slip { source_start_ms, source_duration_ms }).map(|_| ())
    }

    pub fn roll_cut(&mut self, request: RollCutRequest) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = RollCutCommand::new(
            request.left_id, request.right_id, request.expected_cut_ms, request.new_cut_ms,
        );
        self.command_history.execute(Box::new(command), project.timeline_mut())?;
        Ok(())
    }

    pub fn slide_clip(&mut self, request: SlideClipRequest) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = SlideClipCommand::new(
            request.left_id, request.clip_id, request.right_id,
            request.expected_start_ms, request.expected_duration_ms, request.new_start_ms,
        );
        self.command_history.execute(Box::new(command), project.timeline_mut())?;
        Ok(())
    }

    /// Split a clip at the given timestamp
    pub fn split_clip(
        &mut self,
        clip_id: &str,
        time_ms: u64,
    ) -> Result<(ClipInfo, ClipInfo), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = SplitClipCommand::new(clip_id.to_string(), time_ms);
        let result = self.command_history
            .execute(Box::new(command), project.timeline_mut())?;

        let [left_id, right_id] = result.affected_clip_ids.as_slice() else {
            return Err("Split did not produce two clip IDs".into());
        };
        let clip_info = |id: &str| {
            project.timeline().find_clip(id)
                .map(|(track, clip)| ClipInfo::from_clip(clip, &track.id))
                .ok_or_else(|| format!("Split result {id} is missing"))
        };
        Ok((clip_info(left_id)?, clip_info(right_id)?))
    }

    /// Apply the reviewed boundaries to one unchanged clip in a single history entry.
    pub fn split_clip_batch(&mut self, request: SplitClipBatchRequest) -> Result<Vec<ClipInfo>, String> {
        if !(2..=8).contains(&request.times_ms.len()) {
            return Err("Review two to eight cuts for a batch split".into());
        }
        self.apply_reviewed_clip_edit(request, None)
    }

    pub fn edit_clip_range(&mut self, request: ClipRangeEditRequest) -> Result<Vec<ClipInfo>, String> {
        self.apply_reviewed_clip_edit(request.clip, Some((request.keep_start_ms, request.keep_end_ms)))
    }

    fn apply_reviewed_clip_edit(
        &mut self,
        request: SplitClipBatchRequest,
        keep: Option<(u64, u64)>,
    ) -> Result<Vec<ClipInfo>, String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let (track, clip) = project.timeline().find_clip(&request.clip_id)
            .ok_or("The reviewed clip is no longer available")?;
        if project.id != request.project_id || track.id != request.track_id
            || clip.asset_id != request.asset_id
            || clip.start_ms != request.start_ms || clip.duration_ms != request.duration_ms
            || clip.trim_start_ms != request.trim_start_ms || clip.trim_end_ms != request.trim_end_ms
            || clip.speed() != request.speed
        {
            return Err("The clip changed. Review the cuts again.".into());
        }
        if !matches!(track.track_type, TrackType::Video | TrackType::Audio) {
            return Err("Choose a video or audio clip for a batch split".into());
        }
        let command = match keep {
            Some((start, end)) => SplitClipCommand::within_range(request.clip_id, start, end, request.times_ms),
            None => SplitClipCommand::at_times(request.clip_id, request.times_ms),
        };
        let result = self.command_history.execute(Box::new(command), project.timeline_mut())?;
        result.affected_clip_ids.iter().map(|id| {
            project.timeline().find_clip(id)
                .map(|(track, clip)| ClipInfo::from_clip(clip, &track.id))
                .ok_or_else(|| format!("Split result {id} is missing"))
        }).collect()
    }

    /// Move a clip to a new position
    pub fn move_clip(
        &mut self,
        clip_id: &str,
        new_start_ms: u64,
        new_track_id: Option<String>,
    ) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = MoveClipCommand::new(clip_id.to_string(), new_start_ms, new_track_id);
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;
        Ok(())
    }

    /// Remove a clip
    pub fn remove_clip(&mut self, clip_id: &str) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = RemoveClipCommand::new(clip_id.to_string());
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;
        Ok(())
    }

    /// Get a rendered frame at the specified timestamp for preview.
    ///
    /// Returns the full [`FrameData`] including width, height, and raw
    /// RGBA pixel data. Callers that only need the bytes can destructure
    /// the result.
    pub fn get_frame(&mut self, time_ms: u64) -> Result<crate::decoder::FrameData, EngineError> {
        self.get_frame_internal(time_ms, true, true, None)
    }

    /// Render a frame with an explicit source policy. Preview may use a ready
    /// proxy; export must always pass `use_proxies = false` and
    /// `cache_frames = false` (sequential export frames are never reused, and
    /// caching them only clones/evicts multi-megabyte RGBA buffers).
    fn get_frame_internal(
        &mut self,
        time_ms: u64,
        use_proxies: bool,
        cache_frames: bool,
        bypass_clip: Option<&str>,
    ) -> Result<crate::decoder::FrameData, EngineError> {
        if !self.initialized {
            return Err(EngineError::InvalidState(
                "Engine not initialized".to_string(),
            ));
        }
        self.collect_finished_proxies();

        // First, gather the information we need from the project (immutable borrow)
        let frame_requests = {
            let project = self
                .project
                .as_ref()
                .ok_or_else(|| EngineError::InvalidState("No project open".to_string()))?;

            let mut tracks: Vec<_> = project.timeline().tracks.iter()
                .filter(|track| track.visible && track.track_type == TrackType::Video)
                .collect();
            tracks.sort_by_key(|track| std::cmp::Reverse(track.order_index));
            let request = |clip: &Clip, sample_time: u64| -> Result<VideoFrameRequest, EngineError> {
                let asset = project.find_media_asset(&clip.asset_id).ok_or_else(||
                    EngineError::DecoderError(format!("Missing media for clip {}", clip.id)))?;
                let mut clip = clip.clone();
                if bypass_clip == Some(clip.id.as_str()) {
                    clip.effects.clear();
                }
                Ok(VideoFrameRequest {
                    clip,
                    path: self.resolve_asset_path(asset, use_proxies),
                    media_type: asset.media_type,
                    time_ms: sample_time,
                })
            };
            let mut requests = Vec::new();
            for track in tracks {
                if let Some((outgoing, incoming, transition, progress)) = track.transition_at(time_ms) {
                    let from = request(outgoing, time_ms.min(outgoing.end_ms() - 1))?;
                    let to = request(incoming, time_ms.max(incoming.start_ms))?;
                    requests.push((from, Some((to, transition.clone(), progress))));
                    continue;
                }
                for clip in &track.clips {
                    if clip.contains_time(time_ms) {
                        requests.push((request(clip, time_ms)?, None));
                    }
                }
            }
            requests
        };

        let mut layers = Vec::with_capacity(frame_requests.len());
        for (primary, blend) in frame_requests {
            let layer = self.decode_video_layer(primary, cache_frames)?;
            layers.push(if let Some((incoming, transition, progress)) = blend {
                layer.transition_to(
                    self.decode_video_layer(incoming, cache_frames)?,
                    &transition,
                    progress,
                )
            } else {
                layer
            });
        }

        // Compose the frame with all layers
        let project = self
            .project
            .as_ref()
            .ok_or_else(|| EngineError::InvalidState("No project open".to_string()))?;
        let mut composed = self
            .renderer
            .compose_canvas_layers(project.timeline(), time_ms, layers);

        // Phase F.5: apply the active LUT if one is set.
        if let Some(lut) = &self.active_lut {
            lut.apply_rgba8(
                &mut composed.data,
                composed.width as usize,
                composed.height as usize,
                self.active_lut_intensity,
            );
        }

        Ok(composed)
    }

    fn resolve_asset_path(&self, asset: &MediaAsset, use_proxies: bool) -> String {
        if use_proxies && asset.media_type == MediaType::Video {
            self.proxy_manager
                .preview_path(&asset.id, &asset.file_path)
                .to_string()
        } else {
            asset.file_path.clone()
        }
    }

    fn decode_video_layer(
        &mut self,
        mut request: VideoFrameRequest,
        cache_frames: bool,
    ) -> Result<CompositedLayer, EngineError> {
        let decoded = self.decode_asset_frame(
            &request.clip,
            &request.path,
            request.media_type,
            request.time_ms,
            cache_frames,
        ).map_err(EngineError::DecoderError)?;
        // Clip-level stabilization pre-analysis: if the clip has an enabled
        // Stabilization effect whose motion track is missing/stale, analyze
        // now (once — subsequent frames hit the cache) and refresh the
        // request clip so `prepare_video_layer` sees the track. Analysis
        // failure (still image, locked clip, variable speed) renders
        // unstabilized rather than failing the frame; the explicit
        // `analyze_stabilization` call surfaces the same errors to the UI.
        // Export goes through this same path (`get_frame_internal`), so
        // preview and export stabilize identically.
        if request.clip.enabled_effects().iter().any(|e| {
            e.effect_type == crate::effects::EffectType::Stabilization
        }) {
            if let Err(error) = self.ensure_stabilization_track(&request.clip.id) {
                log::warn!("Stabilization analysis skipped for clip {}: {}", request.clip.id, error);
            } else if let Some(project) = self.project.as_ref() {
                if let Some((_, refreshed)) = project.timeline().find_clip(&request.clip.id) {
                    request.clip = refreshed.clone();
                }
            }
        }
        Ok(self.renderer.prepare_video_layer(&request.clip, request.time_ms, decoded))
    }

    fn stabilization_cache_key(
        clip_id: &str,
        asset_id: &str,
        trim_start_ms: u64,
        trim_end_ms: u64,
        speed: f64,
        source_duration_ms: u64,
    ) -> String {
        format!(
            "{}|{}|{}|{}|{}|{}",
            clip_id,
            asset_id,
            trim_start_ms,
            trim_end_ms,
            speed.to_bits(),
            source_duration_ms
        )
    }

    /// Make sure the clip's Stabilization effect carries a motion track for
    /// its current trim/speed/source range, analyzing/re-baking as needed.
    /// Returns `Ok(())` when the render path can proceed (possibly without
    /// a track after a logged skip is handled by the caller).
    fn ensure_stabilization_track(&mut self, clip_id: &str) -> Result<(), String> {
        use crate::effects::stabilization::StabilizationSettings;

        let (clip_snapshot, settings) = {
            let project = self.project.as_ref().ok_or("No project open")?;
            let (_, clip) = project
                .timeline()
                .find_clip(clip_id)
                .ok_or_else(|| format!("Clip {} not found", clip_id))?;
            let effect = clip
                .effects
                .iter()
                .find(|e| e.effect_type == crate::effects::EffectType::Stabilization)
                .ok_or("Clip has no Stabilization effect")?;
            (clip.clone(), StabilizationSettings::from_parameters(&effect.parameters))
        };
        let speed = clip_snapshot.constant_speed_for_edit()?;
        let source_duration_ms = clip_snapshot.source_duration_ms();
        let key = Self::stabilization_cache_key(
            &clip_snapshot.id,
            &clip_snapshot.asset_id,
            clip_snapshot.trim_start_ms,
            clip_snapshot.trim_end_ms,
            speed,
            source_duration_ms,
        );

        // Fast path: persisted track on the effect already matches. Re-bake
        // in place if only smoothing/mode changed (pure math, no decode).
        let needs_analysis = {
            let project = self.project.as_mut().ok_or("No project open")?;
            let Some(clip) = project.timeline_mut().find_clip_mut(clip_id) else {
                return Err(format!("Clip {} not found", clip_id));
            };
            let Some(effect) = clip
                .effects
                .iter_mut()
                .find(|e| e.effect_type == crate::effects::EffectType::Stabilization)
            else {
                return Err("Clip has no Stabilization effect".to_string());
            };
            match &mut effect.stabilization_track {
                Some(track) if track.key_matches(
                    &clip_snapshot.id,
                    &clip_snapshot.asset_id,
                    clip_snapshot.trim_start_ms,
                    clip_snapshot.trim_end_ms,
                    speed,
                    source_duration_ms,
                ) => {
                    if track.smoothing_bits != settings.smoothing.to_bits() || track.locked != settings.locked {
                        track.rebake(settings.smoothing, settings.locked);
                    }
                    self.stabilization_cache.insert(key.clone(), track.clone());
                    false
                }
                _ => true,
            }
        };
        if !needs_analysis {
            return Ok(());
        }

        // Cache path: a track analyzed for this exact key on another
        // effect instance (e.g. after split) can be reused without decode.
        if let Some(cached) = self.stabilization_cache.get(&key).cloned() {
            let mut cached = cached;
            if cached.smoothing_bits != settings.smoothing.to_bits() || cached.locked != settings.locked {
                cached.rebake(settings.smoothing, settings.locked);
            }
            let project = self.project.as_mut().ok_or("No project open")?;
            if let Some(clip) = project.timeline_mut().find_clip_mut(clip_id) {
                if let Some(effect) = clip
                    .effects
                    .iter_mut()
                    .find(|e| e.effect_type == crate::effects::EffectType::Stabilization)
                {
                    effect.stabilization_track = Some(cached);
                }
            }
            return Ok(());
        }

        self.run_stabilization_analysis(clip_id).map(|_| ())
    }

    /// Decode the clip's source range and estimate its motion track.
    ///
    /// Samples the trimmed source range at `STAB_ANALYSIS_STEP_MS` (coarsened
    /// to cap samples at `STAB_ANALYSIS_MAX_SAMPLES`), downsamples each
    /// frame to ≤320px on the long side, runs block matching between
    /// consecutive samples, and persists the raw deltas + baked cumulative
    /// corrections on the clip's Stabilization effect. This is the
    /// clip-level pre-analysis the stateless per-frame pipeline cannot do;
    /// `prepare_video_layer` only applies the resulting track.
    fn run_stabilization_analysis(
        &mut self,
        clip_id: &str,
    ) -> Result<StabilizationAnalysisInfo, String> {
        use crate::effects::stabilization::{
            downsample_factor, downsample_nearest, estimate_deltas, StabilizationSettings,
            StabilizationTrackData, STAB_ANALYSIS_MAX_SAMPLES, STAB_ANALYSIS_STEP_MS,
        };

        let (clip, asset_path, settings) = {
            let project = self.project.as_ref().ok_or("No project open")?;
            let (_, clip) = project
                .timeline()
                .find_clip(clip_id)
                .ok_or_else(|| format!("Clip {} not found", clip_id))?;
            if clip.is_edit_locked() {
                return Err("Clip is locked — unlock it to analyze stabilization".to_string());
            }
            let asset = project
                .find_media_asset(&clip.asset_id)
                .ok_or_else(|| format!("Missing media for clip {}", clip.id))?;
            if asset.media_type != MediaType::Video {
                return Err("Stabilization requires a video clip — still images have no motion to analyze".to_string());
            }
            let effect = clip
                .effects
                .iter()
                .find(|e| e.effect_type == crate::effects::EffectType::Stabilization)
                .ok_or("Clip has no Stabilization effect")?;
            (
                clip.clone(),
                asset.file_path.clone(),
                StabilizationSettings::from_parameters(&effect.parameters),
            )
        };
        let speed = clip.constant_speed_for_edit()?;
        let source_duration_ms = clip.source_duration_ms();
        if source_duration_ms == 0 {
            return Err("Clip has no source duration to analyze".to_string());
        }

        let step_ms = STAB_ANALYSIS_STEP_MS.max(
            (source_duration_ms + STAB_ANALYSIS_MAX_SAMPLES as u64 - 1) / STAB_ANALYSIS_MAX_SAMPLES as u64,
        );
        let sample_count = ((source_duration_ms + step_ms - 1) / step_ms).max(1);
        let mut small_frames: Vec<Vec<u8>> = Vec::with_capacity(sample_count as usize);
        let mut small_dims: Option<(usize, usize)> = None;
        let mut analysis_dims: Option<(u32, u32)> = None;
        let mut factor = 1usize;
        for index in 0..sample_count {
            let source_time = clip
                .trim_start_ms
                .saturating_add(index.saturating_mul(step_ms))
                .min(clip.trim_start_ms.saturating_add(source_duration_ms.saturating_sub(1)));
            let frame = self.decode_video_file(&asset_path, source_time)?;
            let dims = (frame.width as usize, frame.height as usize);
            match analysis_dims {
                None => {
                    factor = downsample_factor(frame.width, frame.height);
                    analysis_dims = Some((frame.width, frame.height));
                    small_dims = Some(((dims.0 + factor - 1) / factor, (dims.1 + factor - 1) / factor));
                }
                Some((aw, ah)) if aw as usize != dims.0 || ah as usize != dims.1 => continue,
                _ => {}
            }
            let (small, _, _) = downsample_nearest(&frame.data, dims.0, dims.1, factor);
            small_frames.push(small);
        }
        if small_frames.len() < 2 {
            return Err("Clip is too short to analyze for stabilization (need at least two sampled frames)".to_string());
        }
        let (small_width, small_height) = small_dims.unwrap_or((0, 0));
        let (analysis_width, analysis_height) = analysis_dims.unwrap_or((0, 0));
        if small_width < 4 || small_height < 4 || analysis_width == 0 || analysis_height == 0 {
            return Err("Clip frames are too small to analyze for stabilization".to_string());
        }
        let scale_x = analysis_width as f32 / small_width as f32;
        let scale_y = analysis_height as f32 / small_height as f32;
        let deltas = estimate_deltas(&small_frames, small_width, small_height, scale_x, scale_y);
        let track = StabilizationTrackData::new(
            clip.id.clone(),
            clip.asset_id.clone(),
            clip.trim_start_ms,
            clip.trim_end_ms,
            speed,
            source_duration_ms,
            step_ms,
            analysis_width,
            analysis_height,
            deltas,
            settings.smoothing,
            settings.locked,
        );
        let max_correction = track
            .cumulative
            .iter()
            .map(|c| c.dx.abs() + c.dy.abs())
            .fold(0.0f32, f32::max);
        let samples = track.cumulative.len() as u64;

        let key = Self::stabilization_cache_key(
            &clip.id,
            &clip.asset_id,
            clip.trim_start_ms,
            clip.trim_end_ms,
            speed,
            source_duration_ms,
        );
        self.stabilization_cache.insert(key, track.clone());

        let project = self.project.as_mut().ok_or("No project open")?;
        let clip_mut = project
            .timeline_mut()
            .find_clip_mut(clip_id)
            .ok_or_else(|| format!("Clip {} not found", clip_id))?;
        let effect = clip_mut
            .effects
            .iter_mut()
            .find(|e| e.effect_type == crate::effects::EffectType::Stabilization)
            .ok_or("Clip has no Stabilization effect")?;
        effect.stabilization_track = Some(track);

        Ok(StabilizationAnalysisInfo {
            clip_id: clip_id.to_string(),
            samples,
            step_ms,
            max_correction,
        })
    }

    /// Explicitly (re)analyze a clip's stabilization motion track.
    ///
    /// Called from the stabilization panel's Analyze action; the render
    /// path also ensures a track lazily via `ensure_stabilization_track`.
    /// Errors are surfaced verbatim so the panel can show them honestly
    /// (locked clip, still image, variable-speed clip, decode failure).
    pub fn analyze_stabilization(
        &mut self,
        clip_id: &str,
    ) -> Result<StabilizationAnalysisInfo, String> {
        self.run_stabilization_analysis(clip_id)
    }

    fn decode_asset_frame(
        &mut self,
        clip: &Clip,
        file_path: &str,
        media_type: MediaType,
        time_ms: u64,
        cache_frames: bool,
    ) -> Result<crate::decoder::FrameData, String> {
        let relative_time = time_ms.saturating_sub(clip.start_ms);
        let source_time = if media_type == MediaType::Image {
            0
        } else {
            clip.trim_start_ms + (relative_time as f32 * clip.speed_at(relative_time)) as u64
        };
        // Original and proxy frames must never share a cache entry.
        // Only build the key when caching is on: export passes
        // cache_frames=false and would otherwise allocate it per frame
        // only to drop it unused.
        let mut cache_key =
            cache_frames.then(|| format!("{}:{}:{}", clip.asset_id, source_time, file_path));

        if let Some(cache_key) = &cache_key {
            if let Some(cached) = self.frame_cache.get(cache_key) {
                log::trace!(
                    "frame_cache HIT for asset {} @ {}ms",
                    clip.asset_id,
                    source_time
                );
                return Ok(cached);
            }
        }

        let decoded = if media_type == MediaType::Image {
            // Export path (cache_frames=false): reuse the last decoded
            // still instead of re-decoding the photo for every frame.
            // A hit also leaves the video decoder open, avoiding a
            // close/reopen cycle per frame for image-over-video layouts.
            if !cache_frames {
                if let Some((cached_path, cached)) = &self.still_image_cache {
                    if cached_path == file_path {
                        return Ok(cached.clone());
                    }
                }
            }
            if self.current_file_path.take().is_some() {
                self.decoder.close();
            }
            let frame = crate::decoder::still_image::decode(file_path)?;
            if !cache_frames {
                self.still_image_cache = Some((file_path.to_string(), frame.clone()));
            }
            frame
        } else {
            match self.decode_video_file(file_path, source_time) {
                Ok(frame) => frame,
                Err(error) => {
                    // A registered proxy is only an optimization: reopen
                    // adopts any non-empty file at the deterministic proxy
                    // path, and a corrupt/stale proxy would otherwise fail
                    // every preview frame (the Dart retry re-asks the same
                    // proxy and fails again, stranding the placeholder).
                    // Unregister it and decode the original once instead.
                    let Some(original_path) =
                        self.proxy_fallback_path(&clip.asset_id, file_path)
                    else {
                        return Err(error);
                    };
                    log::warn!(
                        "Proxy decode failed for asset {} ({}); \
                         unregistering proxy and retrying with original {}",
                        clip.asset_id,
                        error,
                        original_path
                    );
                    self.proxy_manager.remove_proxy(&clip.asset_id);
                    if let Some(stale_key) = &cache_key {
                        self.frame_cache.remove(stale_key);
                    }
                    cache_key = cache_frames.then(|| {
                        format!("{}:{}:{}", clip.asset_id, source_time, original_path)
                    });
                    if let Some(cache_key) = &cache_key {
                        if let Some(cached) = self.frame_cache.get(cache_key) {
                            return Ok(cached);
                        }
                    }
                    // The failed attempt may have left the decoder
                    // half-open on the bad proxy; reset before retrying.
                    self.decoder.close();
                    self.current_file_path = None;
                    match self.decode_video_file(&original_path, source_time) {
                        Ok(frame) => frame,
                        Err(fallback_error) => {
                            return Err(format!(
                                "proxy decode failed: {error}; \
                                 original decode failed: {fallback_error}"
                            ));
                        }
                    }
                }
            }
        };

        if cache_frames {
            let sequential_key = format!("{}:{}", clip.asset_id, file_path);
            let sequential = self
                .last_decode_source_time
                .get(&sequential_key)
                .is_some_and(|previous| {
                    source_time >= *previous && source_time - *previous <= 100
                });
            self.last_decode_source_time
                .insert(sequential_key, source_time);
            if !sequential {
                let frame_size_bytes =
                    u64::from(decoded.width) * u64::from(decoded.height) * 4;
                if let Some(cache_key) = &cache_key {
                    self.frame_cache
                        .put(cache_key, decoded.clone(), frame_size_bytes);
                }
                log::trace!(
                    "frame_cache MISS for asset {} @ {}ms ({} bytes)",
                    clip.asset_id,
                    source_time,
                    frame_size_bytes
                );
            }
        }
        Ok(decoded)
    }

    /// Decode one video frame, opening the file first when the decoder is
    /// currently positioned on a different path.
    fn decode_video_file(
        &mut self,
        file_path: &str,
        source_time: u64,
    ) -> Result<crate::decoder::FrameData, String> {
        if self.current_file_path.as_deref() != Some(file_path) {
            self.decoder.close();
            self.current_file_path = None;
            self.decoder.open(file_path)?;
            self.current_file_path = Some(file_path.to_string());
        }
        self.decoder.decode_frame_at(source_time)
    }

    /// The asset's original path when `attempted_path` is its registered
    /// proxy; `None` for original-path decodes (export) and unknown assets,
    /// so those failures propagate unchanged.
    fn proxy_fallback_path(&self, asset_id: &str, attempted_path: &str) -> Option<String> {
        if self.proxy_manager.get_proxy_path(asset_id)? != attempted_path {
            return None;
        }
        let original = self
            .project
            .as_ref()?
            .find_media_asset(asset_id)?
            .file_path
            .clone();
        (original != attempted_path).then_some(original)
    }

    /// Export the project as a video file with real FFmpeg encoding.
    ///
    /// This method renders each frame from the timeline through the
    /// decoder → renderer → encoder pipeline and produces a valid MP4
    /// (or other container) file at `output_path`.
    ///
    /// Progress is reported via the `progress_callback`, which is called
    /// for every frame encoded. The callback receives an `ExportProgress`
    /// struct with the current state of the export.
    pub fn export_video(
        &mut self,
        output_path: &str,
        settings: ExportSettings,
        progress_callback: &dyn Fn(ExportProgress),
    ) -> Result<ExportResult, String> {
        self.export_video_internal(output_path, settings, None, true, progress_callback)
    }

    /// A saved-project preview owns its engine, cancellation and progress.
    /// It must never set or consume the foreground export's global signals.
    pub fn export_preview_video(
        &mut self, output_path: &str, settings: ExportSettings, max_duration_ms: u64,
        progress_callback: &dyn Fn(ExportProgress),
    ) -> Result<ExportResult, String> {
        self.export_video_internal(output_path, settings, Some(max_duration_ms), false, progress_callback)
    }

    fn export_video_internal(
        &mut self, output_path: &str, settings: ExportSettings, duration_limit: Option<u64>,
        report_global_status: bool, progress_callback: &dyn Fn(ExportProgress),
    ) -> Result<ExportResult, String> {
        let project = self.project.as_ref().ok_or("No project open")?;
        let duration_ms = project.timeline().duration_ms.min(duration_limit.unwrap_or(u64::MAX));

        if duration_ms == 0 {
            return Err("Timeline is empty — nothing to export".to_string());
        }

        let pipeline = ExportPipeline::new(settings.clone());
        let total_frames = pipeline.total_frames(duration_ms);
        let _status_guard = report_global_status.then(|| export_status::ExportStatusGuard::begin(total_frames));

        log::info!(
            "Starting export: {} frames ({}ms @ {}fps) → {}",
            total_frames,
            duration_ms,
            settings.fps,
            output_path
        );

        // ── Pre-flight checks ──────────────────────────────────────
        progress_callback(ExportProgress::preparing());

        let destination = std::path::Path::new(output_path);
        let file_name = destination.file_name().ok_or("Invalid export file path")?;
        let parent = destination
            .parent()
            .filter(|path| !path.as_os_str().is_empty())
            .unwrap_or_else(|| std::path::Path::new("."));
        std::fs::create_dir_all(parent)
            .map_err(|e| format!("Failed to create output directory: {e}"))?;

        let estimated_size = settings.estimated_file_size(duration_ms);
        let storage_path = parent.join(file_name);
        check_storage_space(&storage_path.to_string_lossy(), estimated_size)
            .map_err(|e| format!("Storage check failed: {e}"))?;

        // Keep the muxer's filename extension and publish on the same filesystem.
        let staging_prefix = format!(".editors-pro-export-{}-", std::process::id());
        let staging_dir = tempfile::Builder::new()
            .prefix(&staging_prefix)
            .rand_bytes(8)
            .tempdir_in(parent)
            .map_err(|e| format!("Failed to stage export: {e}"))?;
        let staged_path = staging_dir.path().join(file_name);
        let staged_output = staged_path.to_str().ok_or("Invalid staging path")?;

        // ── Encoding ───────────────────────────────────────────────
        self.export_canceled
            .store(false, std::sync::atomic::Ordering::Relaxed);
        let is_canceled = |engine: &Self| {
            engine
                .export_canceled
                .load(std::sync::atomic::Ordering::Relaxed)
                || (report_global_status
                    && EXTERNAL_EXPORT_CANCEL_REQUESTED.load(std::sync::atomic::Ordering::Acquire))
        };

        let mut encoder = MuxedEncoder::new(&settings)?;
        encoder.open(staged_output)?;

        let start_time = std::time::Instant::now();
        let mut audio_time_ms = 0;
        // Stage timing for export profiling (logged at finalize).
        let mut compose_time = std::time::Duration::ZERO;
        let mut video_encode_time = std::time::Duration::ZERO;
        let mut audio_time = std::time::Duration::ZERO;

        for frame_num in 0..total_frames {
            // Check for cancellation
            if is_canceled(self) {
                log::info!(
                    "Export canceled by user at frame {}/{}",
                    frame_num,
                    total_frames
                );
                return Err("Export canceled".to_string());
            }

            // Calculate the timestamp for this frame
            let time_ms = pipeline.time_at_frame(frame_num);

            // Render the frame using the engine's get_frame logic
            // (We need to do this without calling self.get_frame() because
            //  the encoder already borrows self mutably through the settings.)
            let compose_start = std::time::Instant::now();
            let rgba_frame = self.render_export_frame(time_ms)?;

            // Resize to output dimensions if needed. The common case (canvas
            // already at export size) encodes in place instead of cloning a
            // full RGBA frame through resize_frame.
            let resized;
            let frame_data: &[u8] =
                if rgba_frame.width == settings.width && rgba_frame.height == settings.height {
                    &rgba_frame.data
                } else {
                    resized = self
                        .renderer
                        .resize_frame(&rgba_frame, settings.width, settings.height);
                    &resized.data
                };
            compose_time += compose_start.elapsed();

            // Encode the frame
            let encode_start = std::time::Instant::now();
            if let Err(e) = encoder.encode_video_frame(frame_data, frame_num as i64) {
                return Err(format!("Encoding error at frame {}: {}", frame_num, e));
            }
            video_encode_time += encode_start.elapsed();

            // Mix and mux bounded audio chunks alongside video. The previous
            // video-only encoder silently discarded every audio track.
            let video_end_ms = pipeline.time_at_frame(frame_num + 1).min(duration_ms);
            let audio_start = std::time::Instant::now();
            while settings.include_audio && audio_time_ms < video_end_ms {
                let chunk_ms = (duration_ms - audio_time_ms).min(100);
                let audio_result = self
                    .mix_audio_at_format(
                        audio_time_ms,
                        chunk_ms,
                        settings.audio_sample_rate,
                        settings.audio_channels,
                    )
                    .and_then(|mixed| encoder.encode_audio_samples(&mixed.samples));
                if let Err(error) = audio_result {
                    return Err(format!(
                        "Audio encoding failed at {}ms: {}",
                        audio_time_ms, error
                    ));
                }
                audio_time_ms += chunk_ms;
            }
            audio_time += audio_start.elapsed();

            // Report progress (throttled to every 10 frames to avoid overhead)
            if frame_num % 10 == 0 || frame_num == total_frames - 1 {
                progress_callback(ExportProgress::encoding(
                    frame_num + 1,
                    total_frames,
                    start_time,
                ));
            }
        }

        // ── Finalize ───────────────────────────────────────────────
        progress_callback(ExportProgress::finalizing());

        if is_canceled(self) {
            return Err("Export canceled".to_string());
        }
        let mut result = encoder.finish(duration_ms)?;
        if is_canceled(self) {
            return Err("Export canceled".to_string());
        }
        std::fs::rename(&staged_path, destination)
            .map_err(|e| format!("Failed to publish export: {e}"))?;
        result.output_path = output_path.to_owned();

        progress_callback(ExportProgress::complete());

        log::info!(
            "Export complete: {} → {} ({} bytes) in {:.1}s \
             [compose {:.2}s, video-encode {:.2}s, audio {:.2}s]",
            output_path,
            result.file_size_human(),
            result.file_size_bytes,
            start_time.elapsed().as_secs_f64(),
            compose_time.as_secs_f64(),
            video_encode_time.as_secs_f64(),
            audio_time.as_secs_f64()
        );

        Ok(result)
    }

    /// Request cancellation of an in-progress export.
    ///
    /// The encoding loop checks this flag before each frame and will
    /// abort early if set. This is safe to call from any thread.
    pub fn cancel_export(&self) {
        self.export_canceled
            .store(true, std::sync::atomic::Ordering::Relaxed);
        request_export_cancel();
        log::info!("Export cancellation requested");
    }

    /// Render a single frame for export at the given timestamp.
    ///
    /// This is the same logic as `get_frame()` but returns only the
    /// RGBA data without PNG encoding, which is what the encoder needs.
    fn render_export_frame(&mut self, time_ms: u64) -> Result<crate::decoder::FrameData, String> {
        // Export always decodes originals, even when a preview proxy is ready.
        self.get_frame_internal(time_ms, false, false, None)
            .map_err(|error| error.to_string())
    }

    /// Undo the last action
    pub fn undo(&mut self) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        self.command_history.undo(project.timeline_mut())?;
        Ok(())
    }

    /// Redo the last undone action
    pub fn redo(&mut self) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        self.command_history.redo(project.timeline_mut())?;
        Ok(())
    }

    /// Capture edits that live outside the timeline without persisting decoded caches.
    fn snapshot_render_state(&self) -> crate::project::ProjectRenderState {
        crate::project::ProjectRenderState {
            active_lut: self.active_lut.clone(),
            active_lut_intensity: self.active_lut_intensity,
            track_mixer_state: self.track_mixer_state.clone(),
            track_eq_settings: self.track_eq_settings.clone(),
            ducking_configs: self.ducking_configs.clone(),
        }
    }

    /// Called only after validation, so failed loads leave the open project untouched.
    fn activate_project_runtime(&mut self, project: Project) -> ProjectInfo {
        let saved = project.render_state.clone().unwrap_or_default();
        self.decoder.close();
        self.audio_decoder.close();
        self.current_file_path = None;
        self.audio_cache.clear();
        self.stabilization_cache.clear();
        self.frame_cache.clear();
        self.last_decode_source_time.clear();
        self.still_image_cache = None;
        self.proxy_manager.clear();
        self.pending_proxy_assets.clear();
        // Completed workers are filtered against the newly active project in
        // collect_finished_proxies; stale source paths are never adopted.
        while self.proxy_result_receiver.try_recv().is_ok() {}
        if let Ok(mut reading) = self.last_loudness.lock() { *reading = None; }
        if let Ok(mut meters) = self.last_meters.lock() { *meters = None; }
        self.last_loudness_analysis_ms.store(0, std::sync::atomic::Ordering::Relaxed);
        self.export_canceled.store(false, std::sync::atomic::Ordering::Relaxed);
        self.active_lut = saved.active_lut;
        self.active_lut_intensity = saved.active_lut_intensity;
        self.track_mixer_state = saved.track_mixer_state;
        self.track_eq_settings = saved.track_eq_settings;
        self.ducking_configs = saved.ducking_configs;
        self.renderer.set_canvas_size(project.settings.width, project.settings.height);
        let info = ProjectInfo::from_project(&project);
        self.project = Some(project);
        self.command_history.clear();
        self.restore_cached_proxies();
        info
    }

    /// Save the complete current visual/audio editing state.
    pub fn save_project(&mut self, path: &str) -> Result<(), String> {
        self.project.as_ref().ok_or("No project open")?.settings.validate_for_rendering()?;
        let saved = self.snapshot_render_state();
        saved.validate()?;
        let project = self.project.as_mut().ok_or("No project open")?;
        project.render_state = Some(saved);
        project.save_as_epp(&PathBuf::from(path))
    }

    /// Load a project, restoring its own state or legacy defaults without cache leakage.
    pub fn load_project(&mut self, path: &str) -> Result<ProjectInfo, String> {
        let project = Project::load_from_epp(&PathBuf::from(path))?;
        project.settings.validate_for_rendering()?;
        if let Some(saved) = &project.render_state { saved.validate()?; }
        Ok(self.activate_project_runtime(project))
    }

    /// Get information about the current project
    pub fn get_project_info(&self) -> Option<ProjectInfo> {
        self.project.as_ref().map(ProjectInfo::from_project)
    }

    /// Get the timeline duration
    pub fn get_timeline_duration(&self) -> u64 {
        self.project
            .as_ref()
            .map(|p| p.timeline().duration_ms)
            .unwrap_or(0)
    }

    /// Check if undo is available
    pub fn can_undo(&self) -> bool {
        self.command_history.can_undo()
    }

    /// Check if redo is available
    pub fn can_redo(&self) -> bool {
        self.command_history.can_redo()
    }

    /// Detect media type from file extension
    fn detect_media_type(file_path: &str) -> MediaType {
        let ext = PathBuf::from(file_path)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_lowercase();

        match ext.as_str() {
            "mp4" | "m4v" | "avi" | "mov" | "mkv" | "webm" | "flv" | "wmv" | "3gp" | "mpg" | "mpeg" | "ts" => MediaType::Video,
            "mp3" | "wav" | "aac" | "flac" | "ogg" | "opus" | "m4a" | "wma" => MediaType::Audio,
            "jpg" | "jpeg" | "png" | "gif" | "bmp" | "webp" | "svg" => MediaType::Image,
            _ => MediaType::Video, // Default to video
        }
    }

    // ─── Effect Operations ──────────────────────────────────────────────

    /// Add a filter effect to a clip
    pub fn add_effect(
        &mut self,
        clip_id: &str,
        filter_type_name: &str,
    ) -> Result<EffectInfo, String> {
        self.add_effect_with_amount(clip_id, filter_type_name, None)
    }

    pub fn add_effect_with_amount(
        &mut self, clip_id: &str, filter_type_name: &str, amount: Option<f32>,
    ) -> Result<EffectInfo, String> {
        let project = self.project.as_mut().ok_or("No project open")?;

        // Create the effect based on the type name
        let mut effect = if filter_type_name.eq_ignore_ascii_case("Chroma Key") {
            // Special handling for Chroma Key effect
            let config = crate::effects::chroma_key::ChromaKeyConfig::default();
            crate::effects::chroma_key::create_chroma_key_effect(&config)
        } else if filter_type_name.eq_ignore_ascii_case("Lens Correction") {
            let config = crate::effects::lens_correction::LensCorrectionConfig::default();
            crate::effects::lens_correction::create_lens_correction_effect(&config)
        } else if filter_type_name.eq_ignore_ascii_case("Noise Reduction") {
            let params = crate::effects::noise_reduction::interactive_defaults();
            crate::effects::noise_reduction::create_noise_reduction_effect(&params)
        } else if filter_type_name.eq_ignore_ascii_case("Color Grading") {
            let params = crate::effects::color_grading::ColorGradingParams::default();
            crate::effects::color_grading::create_color_grading_effect(&params)
        } else if filter_type_name.eq_ignore_ascii_case("Stabilization") {
            // No motion track yet: the render path's lazy pre-analysis (or
            // the panel's explicit Analyze) populates it on first use.
            crate::effects::stabilization::create_stabilization_effect(
                &crate::effects::stabilization::StabilizationParams::default(),
                1.0,
                false,
            )
        } else {
            // Standard filter types
            let filter_type = crate::effects::filters::FilterType::all_filters()
                .iter()
                .find(|ft| ft.display_name().eq_ignore_ascii_case(filter_type_name))
                .ok_or_else(|| format!("Unknown filter type: {}", filter_type_name))?
                .clone();
            amount.map_or_else(|| filter_type.to_effect(), |t| filter_type.library_effect(t))
        };
        // Assign the next order number
        let (_, clip) = project
            .timeline()
            .find_clip(clip_id)
            .ok_or_else(|| format!("Clip {} not found", clip_id))?;
        effect.order = clip.effects.iter().map(|e| e.order).max().map_or(0, |v| v.saturating_add(1));

        let effect_info = EffectInfo::from_effect(&effect);

        let command = AddEffectCommand::new(clip_id.to_string(), effect);
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;

        log::info!("Added {} effect to clip {}", filter_type_name, clip_id);
        Ok(effect_info)
    }

    /// Remove an effect from a clip
    pub fn remove_effect(&mut self, clip_id: &str, effect_id: &str) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = RemoveEffectCommand::new(clip_id.to_string(), effect_id.to_string());
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;
        log::info!("Removed effect {} from clip {}", effect_id, clip_id);
        Ok(())
    }

    /// Set a parameter value for an effect on a clip
    pub fn set_effect_parameter(
        &mut self,
        clip_id: &str,
        effect_id: &str,
        param_name: &str,
        value: f32,
    ) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = SetEffectParameterCommand::new(
            clip_id.to_string(),
            effect_id.to_string(),
            param_name.to_string(),
            value,
        );
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;
        Ok(())
    }

    /// Get the effects applied to a clip
    pub fn get_clip_effects(&self, clip_id: &str) -> Result<Vec<EffectInfo>, String> {
        let project = self.project.as_ref().ok_or("No project open")?;
        let (_, clip) = project
            .timeline()
            .find_clip(clip_id)
            .ok_or_else(|| format!("Clip {} not found", clip_id))?;
        Ok(clip.effects.iter().map(EffectInfo::from_effect).collect())
    }

    /// Add a chroma key effect to a clip with the specified parameters.
    ///
    /// Creates a `ChromaKeyConfig` from the given parameters and adds it
    /// as a `ChromaKey` effect to the specified clip.
    pub fn add_chroma_key_effect(
        &mut self,
        clip_id: &str,
        target_hue: f32,
        hue_tolerance: f32,
        saturation_tolerance: f32,
        softness: f32,
        spill_suppression: f32,
    ) -> Result<EffectInfo, String> {
        let project = self.project.as_mut().ok_or("No project open")?;

        let config = crate::effects::chroma_key::ChromaKeyConfig {
            target_hue,
            hue_tolerance,
            saturation_tolerance,
            softness,
            spill_suppression,
        };
        let mut effect = crate::effects::chroma_key::create_chroma_key_effect(&config);

        // Assign the next order number
        let (_, clip) = project
            .timeline()
            .find_clip(clip_id)
            .ok_or_else(|| format!("Clip {} not found", clip_id))?;
        effect.order = clip.effects.len() as u32;

        let effect_info = EffectInfo::from_effect(&effect);

        let command = AddEffectCommand::new(clip_id.to_string(), effect);
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;

        log::info!(
            "Added chroma key effect to clip {} (hue={:.1}, tol={:.1}, sat_tol={:.2}, soft={:.2}, spill={:.2})",
            clip_id, target_hue, hue_tolerance, saturation_tolerance, softness, spill_suppression
        );
        Ok(effect_info)
    }

    /// Pick a color from the preview frame at the given coordinates.
    ///
    /// Decodes a frame at the specified time and samples the pixel at
    /// (x, y), returning the RGB values (0–255). This is used by the
    /// eyedropper tool in the chroma key UI to select the target color
    /// directly from the video frame.
    pub fn pick_color_from_frame(
        &mut self,
        time_ms: u64,
        x: u32,
        y: u32,
    ) -> Result<(f32, f32, f32), String> {
        // Decode the frame at the given time
        let frame_data = self
            .get_frame(time_ms)
            .map_err(|e| format!("Failed to decode frame at {}ms: {}", time_ms, e))?;

        // The frame data is RGBA, so we need to find the pixel at (x, y)
        let width = frame_data.width as usize;
        let height = frame_data.height as usize;

        if x as usize >= width || y as usize >= height {
            return Err(format!(
                "Coordinates ({}, {}) out of frame bounds ({}, {})",
                x, y, width, height
            ));
        }

        let pixel_index = (y as usize * width + x as usize) * 4;
        let r = frame_data.data[pixel_index] as f32;
        let g = frame_data.data[pixel_index + 1] as f32;
        let b = frame_data.data[pixel_index + 2] as f32;

        log::debug!(
            "Picked color at ({}, {}) time {}ms: RGB({:.0}, {:.0}, {:.0})",
            x,
            y,
            time_ms,
            r,
            g,
            b
        );

        Ok((r, g, b))
    }

    /// Reject requests until an actual speech recognizer is installed.
    pub fn transcribe_audio(
        &mut self,
        _asset_id: &str,
        _language: &str,
    ) -> Result<crate::audio::transcription::TranscriptionResult, String> {
        Err("Offline captions require a real speech model, which is unavailable in this build".into())
    }

    /// Toggle an effect with complete undo support.
    pub fn toggle_effect(&mut self, clip_id: &str, effect_id: &str) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let (_, clip) = project.timeline().find_clip(clip_id).ok_or("Clip not found")?;
        let mut effects = clip.effects.clone();
        effects.iter_mut().find(|e| e.id == effect_id).ok_or("Effect not found")?.toggle_enabled();
        self.command_history.execute(Box::new(crate::timeline::command::ReplaceClipEffectsCommand::new(clip_id.into(), effects)), project.timeline_mut())?;
        Ok(())
    }

    /// Get the available filter catalog
    pub fn get_filter_catalog(&self) -> Vec<FilterTypeInfo> {
        let mut catalog: Vec<FilterTypeInfo> = crate::effects::filters::FilterType::all_filters()
            .iter()
            .map(|ft| FilterTypeInfo {
                name: ft.display_name().to_string(),
                icon: ft.icon().to_string(),
                category: ft.category().to_string(),
                description: ft.description().to_string(),
                parameters: ft
                    .default_parameters()
                    .iter()
                    .map(|p| EffectParameterInfo {
                        name: p.name.clone(),
                        display_name: p.display_name.clone(),
                        value: p.value,
                        min_value: p.min_value,
                        max_value: p.max_value,
                        default_value: p.default_value,
                        step: p.step,
                    })
                    .collect(),
            })
            .collect();

        // Add chroma key to the effect catalog
        let chroma_key_config = crate::effects::chroma_key::ChromaKeyConfig::default();
        let chroma_key_effect =
            crate::effects::chroma_key::create_chroma_key_effect(&chroma_key_config);
        catalog.push(FilterTypeInfo {
            name: "Chroma Key".to_string(),
            icon: "chroma_key".to_string(),
            category: "Keying".to_string(),
            description: "Remove a background color and keep the subject."
                .to_string(),
            parameters: chroma_key_effect
                .parameters
                .iter()
                .map(|p| EffectParameterInfo {
                    name: p.name.clone(),
                    display_name: p.display_name.clone(),
                    value: p.value,
                    min_value: p.min_value,
                    max_value: p.max_value,
                    default_value: p.default_value,
                    step: p.step,
                })
                .collect(),
        });

        // Lens correction and noise reduction are dedicated effect types
        // (not FilterType variants); like Chroma Key above, they join the
        // catalog synthetically so the Effects library can add them.
        let lens_effect = crate::effects::lens_correction::create_lens_correction_effect(
            &crate::effects::lens_correction::LensCorrectionConfig::default(),
        );
        catalog.push(FilterTypeInfo {
            name: "Lens Correction".to_string(),
            icon: "lens_correction".to_string(),
            category: "Optics".to_string(),
            description: "Fix barrel/pincushion distortion, chromatic aberration and vignetting."
                .to_string(),
            parameters: lens_effect
                .parameters
                .iter()
                .map(|p| EffectParameterInfo {
                    name: p.name.clone(),
                    display_name: p.display_name.clone(),
                    value: p.value,
                    min_value: p.min_value,
                    max_value: p.max_value,
                    default_value: p.default_value,
                    step: p.step,
                })
                .collect(),
        });

        let noise_effect = crate::effects::noise_reduction::create_noise_reduction_effect(
            &crate::effects::noise_reduction::interactive_defaults(),
        );
        catalog.push(FilterTypeInfo {
            name: "Noise Reduction".to_string(),
            icon: "noise_reduction".to_string(),
            category: "Detail".to_string(),
            description: "Reduce sensor noise while preserving edges."
                .to_string(),
            parameters: noise_effect
                .parameters
                .iter()
                .map(|p| EffectParameterInfo {
                    name: p.name.clone(),
                    display_name: p.display_name.clone(),
                    value: p.value,
                    min_value: p.min_value,
                    max_value: p.max_value,
                    default_value: p.default_value,
                    step: p.step,
                })
                .collect(),
        });

        // Lift/gamma/gain color grading (ASC CDL slope/offset/power).
        let grading_effect = crate::effects::color_grading::create_color_grading_effect(
            &crate::effects::color_grading::ColorGradingParams::default(),
        );
        catalog.push(FilterTypeInfo {
            name: "Color Grading".to_string(),
            icon: "color_grading".to_string(),
            category: "Color".to_string(),
            description: "Lift shadows, bend midtones and scale highlights per channel."
                .to_string(),
            parameters: grading_effect
                .parameters
                .iter()
                .map(|p| EffectParameterInfo {
                    name: p.name.clone(),
                    display_name: p.display_name.clone(),
                    value: p.value,
                    min_value: p.min_value,
                    max_value: p.max_value,
                    default_value: p.default_value,
                    step: p.step,
                })
                .collect(),
        });

        // 2D deshake from a clip-level motion pre-analysis track.
        let stabilization_effect = crate::effects::stabilization::create_stabilization_effect(
            &crate::effects::stabilization::StabilizationParams::default(),
            1.0,
            false,
        );
        catalog.push(FilterTypeInfo {
            name: "Stabilization".to_string(),
            icon: "stabilization".to_string(),
            category: "Optics".to_string(),
            description: "Smooth handheld camera shake (2D translation). Analysis runs on the clip range."
                .to_string(),
            parameters: stabilization_effect
                .parameters
                .iter()
                .map(|p| EffectParameterInfo {
                    name: p.name.clone(),
                    display_name: p.display_name.clone(),
                    value: p.value,
                    min_value: p.min_value,
                    max_value: p.max_value,
                    default_value: p.default_value,
                    step: p.step,
                })
                .collect(),
        });

        catalog
    }

    /// Get the available filter presets
    pub fn get_filter_presets(&self) -> Vec<FilterPresetInfo> {
        crate::effects::filters::FilterPreset::built_in_presets()
            .iter()
            .map(|p| FilterPresetInfo {
                id: p.id.clone(),
                name: p.name.clone(),
                description: p.description.clone(),
            })
            .collect()
    }

    /// Compatibility entry point: replace only the look group at full strength.
    pub fn apply_filter_preset(&mut self, clip_id: &str, preset_id: &str) -> Result<(), String> {
        self.set_filter_look(clip_id, preset_id, 1.0, true)
    }

    /// Replace/reset a look as one undo operation, preserving all manual effects.
    pub fn set_filter_look(&mut self, clip_id: &str, preset_id: &str, intensity: f32, enabled: bool) -> Result<(), String> {
        if !intensity.is_finite() || !(0.0..=1.0).contains(&intensity) {
            return Err("Look intensity must be a finite number from 0 to 1".into());
        }
        let mut generated = if preset_id.is_empty() {
            Vec::new()
        } else {
            crate::effects::filters::FilterPreset::built_in_presets().into_iter()
                .find(|p| p.id == preset_id).ok_or_else(|| format!("Preset {} not found", preset_id))?
                .to_effects_with_intensity(intensity, enabled)?
        };
        let project = self.project.as_mut().ok_or("No project open")?;
        let (_, clip) = project.timeline().find_clip(clip_id).ok_or("Clip not found")?;
        let mut ordered = clip.effects.clone();
        ordered.sort_by_key(|e| e.order);
        let insertion = ordered.iter().position(crate::effects::filters::is_look_effect)
            .unwrap_or(ordered.len());
        let mut effects: Vec<_> = ordered.into_iter().filter(|e| !crate::effects::filters::is_look_effect(e)).collect();
        effects.splice(insertion.min(effects.len())..insertion.min(effects.len()), generated.drain(..));
        for (index, effect) in effects.iter_mut().enumerate() {
            effect.order = index as u32;
        }
        self.command_history.execute(Box::new(crate::timeline::command::ReplaceClipEffectsCommand::new(clip_id.into(), effects)), project.timeline_mut())?;
        Ok(())
    }

    /// Render a clip frame through a look or a single filter effect without
    /// touching the project or the undo stack.
    ///
    /// The Effects library artwork comes from this same pipeline, so the tile
    /// a user taps is the grade the canvas will show.
    pub fn render_effect_preview(
        &mut self,
        clip_id: &str,
        preset_id: &str,
        effect_name: &str,
        intensity: f32,
        time_ms: u64,
    ) -> Result<crate::decoder::FrameData, String> {
        let intensity = if intensity.is_finite() {
            intensity.clamp(0.0, 1.0)
        } else {
            1.0
        };
        let generated = if !preset_id.is_empty() {
            crate::effects::filters::FilterPreset::built_in_presets()
                .into_iter()
                .find(|p| p.id == preset_id)
                .ok_or_else(|| format!("Preset {} not found", preset_id))?
                .to_effects_with_intensity(intensity, true)?
        } else if !effect_name.is_empty() {
            let effect = if effect_name.eq_ignore_ascii_case("Chroma Key") {
                crate::effects::chroma_key::create_chroma_key_effect(
                    &crate::effects::chroma_key::ChromaKeyConfig::default(),
                )
            } else {
                crate::effects::filters::FilterType::all_filters()
                    .iter()
                    .find(|ft| ft.display_name().eq_ignore_ascii_case(effect_name))
                    .ok_or_else(|| format!("Unknown filter type: {}", effect_name))?
                    .clone()
                    .library_effect(intensity)
            };
            vec![effect]
        } else {
            return Err("A look preset or an effect name is required".into());
        };

        // Swap the clip's effects for the render, then put them back. Nothing
        // is recorded in the command history, and a failed render still
        // restores the real effects.
        let (start_ms, duration_ms, previous) = {
            let project = self.project.as_mut().ok_or("No project open")?;
            let clip = project
                .timeline_mut()
                .find_clip_mut(clip_id)
                .ok_or_else(|| format!("Clip {} not found", clip_id))?;
            let previous = clip.effects.clone();
            let mut effects: Vec<_> = if preset_id.is_empty() {
                previous.iter().cloned().collect()
            } else {
                previous
                    .iter()
                    .filter(|effect| !crate::effects::filters::is_look_effect(effect))
                    .cloned()
                    .collect()
            };
            let insertion = if preset_id.is_empty() { effects.len() } else { previous
                .iter()
                .position(crate::effects::filters::is_look_effect)
                .unwrap_or(effects.len())
                .min(effects.len()) };
            effects.splice(insertion..insertion, generated.into_iter());
            for (index, effect) in effects.iter_mut().enumerate() {
                effect.order = index as u32;
            }
            clip.effects = effects;
            (clip.start_ms, clip.duration_ms, previous)
        };

        let sample_time = time_ms.clamp(
            start_ms,
            start_ms.saturating_add(duration_ms.saturating_sub(1)),
        );
        let rendered = self.get_frame(sample_time);

        if let Some(project) = self.project.as_mut() {
            if let Some(clip) = project.timeline_mut().find_clip_mut(clip_id) {
                clip.effects = previous;
            }
        }

        rendered.map_err(|error| format!("{}", error))
    }

    /// Add a rendered transition between adjacent clips on one video track.
    pub fn add_transition(
        &mut self,
        clip_id: &str,
        transition_type: &str,
        duration_ms: u64,
        direction: &str,
    ) -> Result<TransitionInfo, String> {
        self.add_transition_with_easing(clip_id, transition_type, duration_ms, direction, TransitionEasing::Auto)
    }

    pub fn add_transition_with_easing(
        &mut self,
        clip_id: &str,
        transition_type: &str,
        duration_ms: u64,
        direction: &str,
        easing: TransitionEasing,
    ) -> Result<TransitionInfo, String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let kind = TransitionType::from_str_lossy(transition_type)
            .filter(TransitionType::is_rendered_on_timeline)
            .ok_or_else(|| format!("Transition is not available: {transition_type}"))?;

        let (track, _) = project.timeline().find_clip(clip_id)
            .ok_or_else(|| format!("Clip {clip_id} not found"))?;
        let (outgoing, incoming) = track.transition_boundary(clip_id, direction)
            .ok_or("Choose two touching clips on the same video track")?;
        if track.locked || outgoing.is_edit_locked() || incoming.is_edit_locked() {
            return Err("Unlock both clips and their track to edit the transition".into());
        }
        let mut transition = Transition::new(kind, duration_ms, &outgoing.id, &incoming.id);
        transition.easing = easing;
        transition.duration_ms = transition.duration_ms
            .min(outgoing.effective_duration())
            .min(incoming.effective_duration());
        if transition.duration_ms < 2 {
            return Err("The clips are too short for a transition".into());
        }
        let info = TransitionInfo::from_transition(&transition);
        let command = SetTransitionBoundary::new(
            outgoing.id.clone(), incoming.id.clone(), Some(transition),
        );
        self.command_history.execute(Box::new(command), project.timeline_mut())?;
        Ok(info)
    }

    /// Get the transition on a clip (in-point or out-point)
    pub fn get_clip_transition(&self, clip_id: &str, direction: &str) -> Option<TransitionInfo> {
        let project = self.project.as_ref()?;
        let (_, clip) = project.timeline().find_clip(clip_id)?;
        let transition = if direction == "in" {
            clip.transition_in.as_ref()
        } else {
            clip.transition_out.as_ref()
        };
        transition.map(TransitionInfo::from_transition)
    }

    /// Remove a transition from a clip
    pub fn remove_transition(&mut self, clip_id: &str, direction: &str) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let (track, clip) = project.timeline().find_clip(clip_id)
            .ok_or_else(|| format!("Clip {clip_id} not found"))?;
        if track.locked || clip.is_edit_locked() {
            return Err("Unlock the clip and its track to edit the transition".into());
        }
        if let Some((outgoing, incoming)) = track.transition_boundary(clip_id, direction) {
            if outgoing.is_edit_locked() || incoming.is_edit_locked() {
                return Err("Unlock both clips to edit the transition".into());
            }
            let command = SetTransitionBoundary::new(outgoing.id.clone(), incoming.id.clone(), None);
            self.command_history.execute(Box::new(command), project.timeline_mut())?;
        } else {
            // Permit removal of an old saved transition whose boundary no longer exists.
            let clip = project.timeline_mut().find_clip_mut(clip_id).ok_or("Clip not found")?;
            match direction {
                "in" => clip.transition_in = None,
                "out" => clip.transition_out = None,
                _ => return Err("Transition direction must be in or out".into()),
            }
        }
        Ok(())
    }

    /// Get the available transition types
    pub fn get_transition_catalog(&self) -> Vec<TransitionTypeInfo> {
        TransitionType::all_transitions()
            .iter()
            .filter(|kind| kind.is_rendered_on_timeline())
            .map(|tt| TransitionTypeInfo {
                name: tt.display_name().to_string(),
                icon: tt.icon().to_string(),
                default_duration_ms: tt.default_duration_ms(),
            })
            .collect()
    }

    // ─── Text Clip Operations ──────────────────────────────────────────

    /// Add text using the same persisted contract consumed by preview and export.
    pub fn add_text_clip(
        &mut self, track_id: &str, text: &str, font_family: &str, font_size: f32,
        color_hex: &str, position_x: f32, position_y: f32, start_ms: u64, duration_ms: u64,
    ) -> Result<ClipInfo, String> {
        use crate::effects::text_render::{canonical_font_family, validate_text_values};
        validate_text_values(text, font_family, font_size, color_hex, position_x, position_y)?;
        if duration_ms == 0 || start_ms.checked_add(duration_ms).is_none() {
            return Err("Text clip must have a valid positive duration".into());
        }
        let project = self.project.as_mut().ok_or("No project open")?;
        let track = project.timeline().find_track(track_id).ok_or_else(|| format!("Track {} not found", track_id))?;
        if track.track_type != TrackType::Text {
            return Err(format!("Track {} is not a text track", track_id));
        }
        let mut clip = Clip::new("__text__", start_ms, duration_ms);
        for (key, value) in [
            ("text_type", serde_json::json!("text_overlay")),
            ("content", serde_json::json!(text)),
            ("font_family", serde_json::json!(canonical_font_family(font_family).unwrap())),
            ("font_size", serde_json::json!(font_size)),
            ("color_hex", serde_json::json!(color_hex.to_ascii_uppercase())),
            ("position_x", serde_json::json!(position_x)),
            ("position_y", serde_json::json!(position_y)),
        ] { clip.set_property(key, value); }
        let info = ClipInfo::from_clip(&clip, track_id);
        self.command_history.execute(Box::new(AddClipCommand::new(track_id.into(), clip)), project.timeline_mut())?;
        Ok(info)
    }

    /// Partial text updates are validated before mutation and form one undo step.
    pub fn update_text_overlay(
        &mut self, clip_id: &str, content: Option<&str>, font_family: Option<&str>,
        font_size: Option<f32>, color_hex: Option<&str>, position_x: Option<f32>, position_y: Option<f32>,
    ) -> Result<(), String> {
        use crate::effects::text_render::{canonical_font_family, validate_text_values, TextOverlay};
        use crate::timeline::command::CommandResult;
        use crate::timeline::Timeline;
        use std::collections::HashMap;
        #[derive(Debug)]
        struct UpdateTextCommand {
            id: String,
            before: HashMap<String, serde_json::Value>,
            after: HashMap<String, serde_json::Value>,
        }
        impl Command for UpdateTextCommand {
            fn execute(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
                timeline.find_clip_mut(&self.id).ok_or("Text clip no longer exists")?.properties = self.after.clone();
                Ok(CommandResult { success: true, message: "Text updated".into(), affected_clip_ids: vec![self.id.clone()] })
            }
            fn undo(&mut self, timeline: &mut Timeline) -> Result<CommandResult, String> {
                timeline.find_clip_mut(&self.id).ok_or("Text clip no longer exists")?.properties = self.before.clone();
                Ok(CommandResult { success: true, message: "Text update undone".into(), affected_clip_ids: vec![self.id.clone()] })
            }
            fn description(&self) -> String { "Update text overlay".into() }
        }
        let project = self.project.as_mut().ok_or("No project open")?;
        let (_, clip) = project.timeline().find_clip(clip_id).ok_or_else(|| format!("Clip {} not found", clip_id))?;
        if clip.get_property("text_type").and_then(|value| value.as_str()) != Some("text_overlay") {
            return Err(format!("Clip {} is not a text clip", clip_id));
        }
        let current = TextOverlay::from_properties(&clip.properties);
        validate_text_values(content.unwrap_or(&current.content), font_family.unwrap_or(&current.font_family),
            font_size.unwrap_or(current.font_size), color_hex.unwrap_or(&current.color.hex),
            position_x.unwrap_or(current.position.x), position_y.unwrap_or(current.position.y))?;
        let mut after = clip.properties.clone();
        if let Some(value) = content { after.insert("content".into(), serde_json::json!(value)); }
        if let Some(value) = font_family { after.insert("font_family".into(), serde_json::json!(canonical_font_family(value).unwrap())); }
        if let Some(value) = font_size { after.insert("font_size".into(), serde_json::json!(value)); }
        if let Some(value) = color_hex { after.insert("color_hex".into(), serde_json::json!(value.to_ascii_uppercase())); }
        if let Some(value) = position_x { after.insert("position_x".into(), serde_json::json!(value)); }
        if let Some(value) = position_y { after.insert("position_y".into(), serde_json::json!(value)); }
        if after != clip.properties {
            let command = UpdateTextCommand { id: clip_id.into(), before: clip.properties.clone(), after };
            self.command_history.execute(Box::new(command), project.timeline_mut())?;
        }
        Ok(())
    }

    pub fn set_text_position(&mut self, clip_id: &str, position_x: f32, position_y: f32) -> Result<(), String> {
        self.update_text_overlay(clip_id, None, None, None, None, Some(position_x), Some(position_y))
    }

    pub fn set_text_style(&mut self, clip_id: &str, font_family: &str, font_size: f32, color_hex: &str) -> Result<(), String> {
        self.update_text_overlay(clip_id, None, Some(font_family), Some(font_size), Some(color_hex), None, None)
    }

    pub fn get_available_fonts(&self) -> Vec<FontInfo> {
        crate::effects::text_render::SUPPORTED_TEXT_FONTS.iter().map(|(name, family, style)| FontInfo {
            name: (*name).into(), family: (*family).into(), style: (*style).into(), is_builtin: true,
        }).collect()
    }

    /// Import subtitles from an SRT file
    pub fn import_subtitles(&self, file_path: &str) -> Result<Vec<SubtitleEntry>, String> {
        let entries = crate::subtitle::parser::parse_srt_file(file_path)?;
        Ok(entries
            .into_iter()
            .map(|e| SubtitleEntry {
                index: e.index,
                start_ms: e.start_ms,
                end_ms: e.end_ms,
                text: e.text,
            })
            .collect())
    }

    // ─── Audio Operations ─────────────────────────────────────────────

    /// Set the mixer master fader gain (0.0–1.0).
    ///
    /// Persisted in `ProjectSettings`, so it survives save/reopen like the
    /// per-track gains. Like ducking/pan/solo this is a plain setter rather
    /// than a timeline `Command`: the undo stack operates on the timeline
    /// only, and the master gain lives on the project settings.
    pub fn set_master_volume(&mut self, volume: f32) -> Result<(), String> {
        if !volume.is_finite() {
            return Err("Master volume must be finite".into());
        }
        let project = self.project.as_mut().ok_or("No project open")?;
        project.settings.master_volume = volume.clamp(0.0, 1.0);
        log::info!("Set master volume to {:.2}", project.settings.master_volume);
        Ok(())
    }

    /// Current mixer master fader gain (0.0–1.0, sanitized).
    pub fn get_master_volume(&self) -> f32 {
        self.project
            .as_ref()
            .map(|project| project.settings.sanitized_master_volume())
            .unwrap_or(1.0)
    }

    /// Set the volume level for a track
    pub fn set_track_volume(&mut self, track_id: &str, volume: f32) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = SetTrackVolumeCommand::new(track_id.to_string(), volume);
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;
        log::info!("Set track {} volume to {:.2}", track_id, volume);
        Ok(())
    }

    /// Set a track's muted flag. Independent of visibility: muting
    /// silences the track in the mix while it stays visible/editable.
    pub fn set_track_muted(&mut self, track_id: &str, muted: bool) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = SetTrackMutedCommand::new(track_id.to_string(), muted);
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;
        log::info!("Set track {} muted={}", track_id, muted);
        Ok(())
    }

    /// Set a track's locked flag (persisted; locked tracks reject edits).
    pub fn set_track_locked(&mut self, track_id: &str, locked: bool) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = SetTrackLockedCommand::new(track_id.to_string(), locked);
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;
        log::info!("Set track {} locked={}", track_id, locked);
        Ok(())
    }

    /// Toggle track visibility (mute/unmute for audio tracks)
    pub fn toggle_track_visibility(&mut self, track_id: &str) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = ToggleTrackVisibilityCommand::new(track_id.to_string());
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;
        Ok(())
    }

    /// Change clip gain and mute without affecting picture or sibling clips.
    pub fn set_clip_audio(
        &mut self,
        clip_id: &str,
        volume: Option<f32>,
        muted: Option<bool>,
    ) -> Result<(), String> {
        if volume.is_some_and(|value| !(0.0..=2.0).contains(&value)) {
            return Err("Clip audio volume must be between 0% and 200%".into());
        }
        let project = self.project.as_mut().ok_or("No project open")?;
        let (track, clip) = project.timeline().find_clip(clip_id).ok_or("Clip not found")?;
        if track.locked || clip.is_edit_locked() {
            return Err("Unlock the clip and its track to edit clip audio".into());
        }
        let asset = project.find_media_asset(&clip.asset_id).ok_or("Clip media is unavailable")?;
        if !matches!(
            (track.track_type, asset.media_type),
            (TrackType::Audio, MediaType::Audio | MediaType::Video)
                | (TrackType::Video, MediaType::Video)
        ) {
            return Err("Select a video or audio clip".into());
        }
        let before = (clip.volume, clip.muted);
        let after = (volume.unwrap_or(clip.volume), muted.unwrap_or(clip.muted));
        if before != after {
            let command = ClipAudioCommand { clip_id: clip_id.into(), before, after };
            self.command_history.execute(Box::new(command), project.timeline_mut())?;
        }
        Ok(())
    }

    /// Decode audio samples from a media asset
    ///
    /// Returns the decoded audio as interleaved f32 samples at the
    /// project's sample rate (44100Hz stereo by default). Results
    /// are cached for quick access.
    pub fn get_audio_samples(&mut self, asset_id: &str) -> Result<AudioBuffer, String> {
        self.cached_audio_samples(asset_id).cloned()
    }

    fn cached_audio_samples(&mut self, asset_id: &str) -> Result<&AudioBuffer, String> {
        if !self.audio_cache.contains_key(asset_id) {
            let project = self.project.as_ref().ok_or("No project open")?;
            let asset = project
                .find_media_asset(asset_id)
                .ok_or_else(|| format!("Asset {asset_id} not found"))?;
            if asset.is_image() {
                return Err("Still images have no audio stream".to_string());
            }

            self.audio_decoder.open(&asset.file_path)?;
            let decoded = self.audio_decoder.decode_all(project.settings.sample_rate, 2);
            self.audio_decoder.close();
            let audio: AudioBuffer = decoded?.into();
            log::info!(
                "Decoded audio for asset {}: {} samples ({}ms)",
                asset_id,
                audio.samples.len(),
                audio.duration_ms
            );
            self.audio_cache.insert(asset_id.to_string(), audio);
        }

        self.audio_cache.get(asset_id).ok_or_else(|| format!("Asset {asset_id} has no cached audio"))
    }

    /// Get audio samples for a specific time range
    pub fn get_audio_samples_range(
        &mut self,
        asset_id: &str,
        start_ms: u64,
        duration_ms: u64,
    ) -> Result<Vec<f32>, String> {
        let audio = self.cached_audio_samples(asset_id)?;
        let segment = audio.segment(start_ms, start_ms.saturating_add(duration_ms));
        Ok(segment.samples)
    }

    /// Mix all audio tracks at a given timeline position
    ///
    /// Returns mixed audio samples for the given time range, taking
    /// into account each track's volume, visibility, and ducking settings.
    pub fn mix_audio_at_time(
        &mut self,
        start_ms: u64,
        duration_ms: u64,
    ) -> Result<AudioBuffer, String> {
        self.mix_audio_at_format(start_ms, duration_ms, 44100, 2)
    }

    fn mix_audio_at_format(
        &mut self,
        start_ms: u64,
        duration_ms: u64,
        sample_rate: u32,
        channels: u32,
    ) -> Result<AudioBuffer, String> {
        if channels != 2 {
            return Err("Timeline audio export currently requires stereo output".to_string());
        }
        let end_ms = start_ms.checked_add(duration_ms).ok_or("Invalid audio mix range")?;
        let (clips, master_volume) = {
            let project = self.project.as_ref().ok_or("No project open")?;
            let master_volume = project.settings.sanitized_master_volume();
            let mut clips = Vec::new();
            for track in &project.timeline().tracks {
                if !matches!(track.track_type, TrackType::Audio | TrackType::Video)
                    || (track.track_type == TrackType::Audio && !track.visible)
                {
                    continue;
                }
                for clip in &track.clips {
                    if clip.start_ms >= end_ms || clip.end_ms() <= start_ms {
                        continue;
                    }
                    if track.track_type == TrackType::Video
                        && project.find_media_asset(&clip.asset_id).is_some_and(|asset| asset.is_image())
                    {
                        continue;
                    }
                    clips.push((
                        track.id.clone(),
                        track.volume,
                        // Audible = visible AND not muted. Mute is its
                        // own flag now; visibility alone no longer
                        // doubles as the mixer mute switch.
                        track.visible && !track.muted,
                        track.track_type == TrackType::Audio,
                        clip.clone(),
                    ));
                }
            }
            (clips, master_volume)
        };

        let mixer = AudioMixer::new(sample_rate, channels);
        let mut source_tracks = Vec::new();
        let mut sources = Vec::new();
        for (track_id, volume, audible, is_audio, clip) in clips {
            match self.timeline_audio_source(&track_id, volume, audible, &clip, start_ms, end_ms) {
                Ok(mut source) => {
                    if source.buffer.sample_rate != sample_rate {
                        source.buffer = mixer.resample(&source.buffer, sample_rate);
                    }
                    sources.push(source);
                    source_tracks.push(track_id);
                }
                Err(error) if is_audio => return Err(error),
                Err(_) => {} // A video clip can have no embedded audio.
            }
        }

        self.duck_background_audio(start_ms, end_ms, sample_rate, &source_tracks, &mut sources)?;
        let (mut mixed, gain_reductions) = if sources.is_empty() {
            (
                AudioBuffer::new(sample_rate, channels, duration_ms),
                Vec::new(),
            )
        } else {
            mixer.mix_sources_measured(&sources, duration_ms)
        };

        // Mixer master fader: one linear gain on the finished mix bus.
        // This is the single mix path shared by preview playback
        // (`mix_audio_at_time`) and export (`export_video_internal`), and
        // it runs after ducking and the mixer's soft-clip stage, so the
        // exported file and the preview meters/loudness below all hear
        // exactly the fader setting — once, never per-track.
        if master_volume != 1.0 {
            for sample in &mut mixed.samples {
                *sample *= master_volume;
            }
        }

        // Phase F.6: measure real per-track and master meters from the audio
        // just rendered. Kept un-throttled because the measurement runs in the
        // same pass as mixing and needs to stay in sync with what is playing.
        let mut meters = measure_audio_meters(&source_tracks, &sources, &mixed);
        // Attach the dynamics stage's measured reduction so the compressor UI
        // can show what actually happened instead of a static estimate.
        for track in &mut meters.tracks {
            track.gain_reduction_db = source_tracks
                .iter()
                .zip(gain_reductions.iter())
                .filter(|(track_id, _)| track_id.as_str() == track.track_id.as_str())
                .map(|(_, reduction)| f64::from(*reduction))
                .fold(0.0, f64::max);
        }
        meters.sequence = self
            .meters_sequence
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed)
            + 1;
        if let Ok(mut guard) = self.last_meters.lock() {
            *guard = Some(meters);
        }

        // Phase F.5: update the cached loudness reading
        let now_ms = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as u64;
        let last_ms = self
            .last_loudness_analysis_ms
            .load(std::sync::atomic::Ordering::Relaxed);
        if now_ms.saturating_sub(last_ms) >= 500 {
            self.last_loudness_analysis_ms
                .store(now_ms, std::sync::atomic::Ordering::Relaxed);
            let _ =
                self.analyze_samples_loudness(&mixed.samples, mixed.sample_rate, mixed.channels);
        }

        Ok(mixed)
    }

    fn timeline_audio_source(
        &mut self,
        track_id: &str,
        volume: f32,
        audible: bool,
        clip: &Clip,
        start_ms: u64,
        end_ms: u64,
    ) -> Result<TrackAudioSource, String> {
        let overlap_start = start_ms.max(clip.start_ms);
        let overlap_end = end_ms.min(clip.end_ms());
        let volume = volume * clip.volume;
        let muted = !audible || clip.muted;
        let mut buffer = if muted || volume <= 0.0 {
            AudioBuffer::new(44_100, 2, 0)
        } else {
            let source_start = clip.trim_start_ms + (overlap_start - clip.start_ms);
            let audio = self.cached_audio_samples(&clip.asset_id)?;
            audio.segment(source_start, source_start + (overlap_end - overlap_start))
        };
        if !muted && volume > 0.0 {
            // 30ms fades only where this segment truly starts/ends the
            // clip — window edges from chunked mixing stay untouched.
            buffer.apply_cut_edge_fades(
                overlap_start == clip.start_ms,
                overlap_end == clip.end_ms(),
            );
        }
        let track_state = self.track_mixer_state.get(track_id);
        Ok(TrackAudioSource {
            buffer,
            volume,
            offset_ms: overlap_start - start_ms,
            envelope: VolumeEnvelope::default(),
            muted,
            pan: track_state.map_or(0.0, |state| state.pan),
            solo: track_state.is_some_and(|state| state.solo),
            eq_settings: self.track_eq_settings.get(track_id).cloned(),
        })
    }

    fn duck_background_audio(
        &mut self,
        start_ms: u64,
        end_ms: u64,
        sample_rate: u32,
        track_ids: &[String],
        sources: &mut [TrackAudioSource],
    ) -> Result<(), String> {
        let is_trigger = |id: &str| self.ducking_configs.get(id).is_some_and(|config| config.enabled);
        let any_soloed = sources.iter().any(|source| source.solo);
        if !self.ducking_configs.values().any(|config| config.enabled)
            || !track_ids.iter().any(|id| !is_trigger(id))
        {
            return Ok(());
        }

        let configs: Vec<_> = self.ducking_configs.iter()
            .filter(|(_, config)| config.enabled)
            .map(|(id, config)| (id.clone(), config.clone()))
            .collect();
        let mixer = AudioMixer::new(sample_rate, 2);
        let frame_at = |ms: u64| (u128::from(ms) * u128::from(sample_rate) / 1000) as usize;
        let mut gains = vec![1.0; frame_at(end_ms - start_ms)];
        for (id, config) in configs {
            if any_soloed && !self.track_mixer_state.get(&id).is_some_and(|state| state.solo) {
                continue;
            }

            // Align each analysis window to project time and include enough
            // history for attack and release after a seek or export chunk.
            let window = config.window_ms.clamp(1, 1000);
            let history = config.attack_ms.min(5000) + config.release_ms.min(5000) + window;
            let analysis_start = start_ms.saturating_sub(history) / window * window;
            let analysis_end = end_ms.saturating_add(window - 1) / window * window;
            let (volume, clips) = {
                let project = self.project.as_ref().ok_or("No project open")?;
                let Some(track) = project.timeline().find_track(&id) else { continue };
                if !track.visible || track.muted || track.volume <= 0.0 {
                    continue;
                }
                let clips: Vec<_> = track.clips.iter()
                    .filter(|clip| clip.start_ms < analysis_end && clip.end_ms() > analysis_start)
                    .filter(|clip| !project.find_media_asset(&clip.asset_id).is_some_and(|asset| asset.is_image()))
                    .cloned()
                    .collect();
                (track.volume, clips)
            };

            let mut trigger_sources = Vec::new();
            for clip in &clips {
                if let Ok(mut source) = self.timeline_audio_source(
                    &id, volume, true, clip, analysis_start, analysis_end,
                ) {
                    if source.buffer.sample_rate != sample_rate {
                        source.buffer = mixer.resample(&source.buffer, sample_rate);
                    }
                    trigger_sources.push(source);
                }
            }
            if trigger_sources.is_empty() {
                continue;
            }
            let trigger = mixer.mix_sources(&trigger_sources, analysis_end - analysis_start);
            crate::audio::ducking::merge_ducking_gain(
                &mut gains, &trigger, start_ms - analysis_start, &config,
            );
        }

        for (id, source) in track_ids.iter().zip(sources) {
            if self.ducking_configs.get(id).is_some_and(|config| config.enabled) {
                continue;
            }
            let offset = frame_at(source.offset_ms);
            for (frame, gain) in source.buffer.samples.chunks_exact_mut(2)
                .zip(gains.iter().skip(offset))
            {
                for sample in frame {
                    *sample *= gain;
                }
            }
        }
        Ok(())
    }

    /// Get waveform data for an audio asset
    ///
    /// Returns peak values for visualization. The `num_bins` parameter
    /// controls how many data points are returned (typically matches
    /// the pixel width of the waveform display).
    pub fn get_waveform(&mut self, asset_id: &str, num_bins: u32) -> Result<WaveformData, String> {
        let audio = self.cached_audio_samples(asset_id)?;
        let waveform =
            WaveformData::from_samples(&audio.samples, audio.sample_rate, audio.channels, num_bins);
        Ok(waveform)
    }

    /// Configure ducking for a track
    ///
    /// When ducking is enabled, other audio tracks will have their
    /// volume reduced when this track's audio is active.
    pub fn set_ducking(
        &mut self,
        track_id: String,
        enabled: bool,
        duck_level: f32,
    ) -> Result<(), String> {
        let project = self.project.as_ref().ok_or("No project open")?;

        if !duck_level.is_finite() {
            return Err("Ducking level must be finite".into());
        }
        project
            .timeline()
            .find_track(&track_id)
            .ok_or_else(|| format!("Track {} not found", track_id))?;

        let config = self
            .ducking_configs
            .entry(track_id.clone())
            .or_insert_with(DuckingConfig::default);
        config.enabled = enabled;
        config.duck_level = duck_level.clamp(0.0, 1.0);

        log::info!(
            "Set ducking for track {}: enabled={}, level={:.2}",
            track_id,
            enabled,
            duck_level
        );
        Ok(())
    }

    /// Get the ducking configuration for a track
    pub fn get_ducking_config(&self, track_id: &str) -> DuckingConfig {
        self.ducking_configs
            .get(track_id)
            .cloned()
            .unwrap_or_default()
    }

    /// Get the full timeline state as a DTO for Flutter
    ///
    /// Returns all tracks and clips in a serializable format that
    /// Flutter can use to render the timeline.
    pub fn get_timeline_state(&self) -> Option<TimelineState> {
        let project = self.project.as_ref()?;

        let tracks: Vec<TrackStateDto> = project
            .timeline()
            .tracks
            .iter()
            .map(|t| {
                let clips: Vec<ClipStateDto> = t
                    .clips
                    .iter()
                    .map(|c| ClipStateDto {
                        id: c.id.clone(),
                        asset_id: c.asset_id.clone(),
                        start_ms: c.start_ms,
                        duration_ms: c.effective_duration(),
                        trim_start_ms: c.trim_start_ms,
                        trim_end_ms: c.trim_end_ms,
                        speed: c.speed(),
                        opacity: c.opacity,
                        volume: c.volume,
                        muted: c.muted,
                        properties: c.properties.clone(),
                        effects: c.effects.iter().map(EffectInfo::from_effect).collect(),
                        transition_in: c
                            .transition_in
                            .as_ref()
                            .map(TransitionInfo::from_transition),
                        transition_out: c
                            .transition_out
                            .as_ref()
                            .map(TransitionInfo::from_transition),
                    })
                    .collect();

                TrackStateDto {
                    id: t.id.clone(),
                    name: t.name.clone(),
                    track_type: format!("{}", t.track_type),
                    is_overlay: t.is_overlay,
                    clips,
                    locked: t.locked,
                    visible: t.visible,
                    muted: t.muted,
                    volume: t.volume,
                }
            })
            .collect();

        Some(TimelineState {
            tracks,
            duration_ms: project.timeline().duration_ms,
        })
    }

    // ─── Speed Curve & Keyframe Operations ────────────────────────────

    /// Set the speed curve for a clip
    pub fn set_clip_speed_curve(&mut self, clip_id: &str, curve: SpeedCurve) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = SetSpeedCurveCommand::new(clip_id.to_string(), curve);
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;
        log::info!("Set speed curve for clip {}", clip_id);
        Ok(())
    }

    /// Add a keyframe to a clip's property track
    ///
    /// Returns the keyframe ID on success.
    pub fn add_keyframe(
        &mut self,
        clip_id: &str,
        property: &str,
        time_ms: u64,
        value: f32,
        easing: EasingType,
    ) -> Result<String, String> {
        // Validate property name
        if !KEYFRAME_PROPERTIES.contains(&property) {
            return Err(format!(
                "Invalid keyframe property '{}'. Must be one of: {:?}",
                property, KEYFRAME_PROPERTIES
            ));
        }

        let keyframe = Keyframe::new(time_ms, value, easing);
        let keyframe_id = keyframe.id.clone();

        let project = self.project.as_mut().ok_or("No project open")?;
        let command = AddKeyframeCommand::new(clip_id.to_string(), property.to_string(), keyframe);
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;

        log::info!(
            "Added keyframe to clip {} property {} at {}ms",
            clip_id,
            property,
            time_ms
        );
        Ok(keyframe_id)
    }

    /// Remove a keyframe from a clip's property track
    pub fn remove_keyframe(
        &mut self,
        clip_id: &str,
        property: &str,
        keyframe_id: &str,
    ) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = RemoveKeyframeCommand::new(
            clip_id.to_string(),
            property.to_string(),
            keyframe_id.to_string(),
        );
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;
        log::info!(
            "Removed keyframe {} from clip {} property {}",
            keyframe_id,
            clip_id,
            property
        );
        Ok(())
    }

    /// Update a keyframe's value and/or easing
    pub fn update_keyframe(
        &mut self,
        clip_id: &str,
        property: &str,
        keyframe_id: &str,
        value: Option<f32>,
        easing: Option<EasingType>,
    ) -> Result<(), String> {
        let project = self.project.as_mut().ok_or("No project open")?;
        let command = UpdateKeyframeCommand::new(
            clip_id.to_string(),
            property.to_string(),
            keyframe_id.to_string(),
            value,
            easing,
        );
        self.command_history
            .execute(Box::new(command), project.timeline_mut())?;
        log::info!(
            "Updated keyframe {} on clip {} property {}",
            keyframe_id,
            clip_id,
            property
        );
        Ok(())
    }

    /// Get all keyframes for a clip's property track
    pub fn get_keyframes(
        &self,
        clip_id: &str,
        property: &str,
    ) -> Result<Vec<KeyframeInfo>, String> {
        let project = self.project.as_ref().ok_or("No project open")?;
        let (_, clip) = project
            .timeline()
            .find_clip(clip_id)
            .ok_or_else(|| format!("Clip {} not found", clip_id))?;

        let track = clip
            .keyframe_track(property)
            .ok_or_else(|| format!("Unknown keyframe property: {}", property))?;

        Ok(track
            .keyframes
            .iter()
            .map(|kf| KeyframeInfo {
                id: kf.id.clone(),
                time_ms: kf.time_ms,
                value: kf.value,
                easing_name: kf.easing.display_name().to_string(),
            })
            .collect())
    }

    /// Get the speed curve for a clip
    pub fn get_clip_speed_curve(&self, clip_id: &str) -> Result<SpeedCurveInfo, String> {
        let project = self.project.as_ref().ok_or("No project open")?;
        let (_, clip) = project
            .timeline()
            .find_clip(clip_id)
            .ok_or_else(|| format!("Clip {} not found", clip_id))?;

        Ok(SpeedCurveInfo::from_curve(&clip.speed_curve))
    }

    /// Get current system metrics for memory monitoring
    pub fn get_system_metrics(&self) -> SystemMetrics {
        use crate::system::memory::MemoryMonitor;
        let mut monitor = MemoryMonitor::new();
        monitor.collect_metrics(0, self.audio_cache.len())
    }

    /// Check if the engine should reduce quality due to memory pressure
    pub fn is_memory_pressure(&self) -> bool {
        use crate::system::memory::MemoryMonitor;
        let monitor = MemoryMonitor::new();
        monitor.should_release_caches()
    }

    // ─── GPU Acceleration (Phase 8) ──────────────────────────────────

    /// Check if GPU rendering is available.
    ///
    /// Returns `true` when the preview renderer has successfully
    /// initialized its wgpu device and GPU effects pipelines.
    pub fn is_gpu_available(&self) -> bool {
        self.renderer.is_gpu_accelerated()
    }

    /// Get detailed GPU adapter information.
    ///
    /// Returns an `EngineGpuInfo` struct describing the available GPU
    /// adapter, backend type, VRAM, and which effects have GPU pipelines.
    pub fn get_gpu_info(&self) -> EngineGpuInfo {
        EngineGpuInfo {
            available: self.renderer.is_gpu_accelerated(),
            adapter_name: self.renderer.gpu_adapter_name().unwrap_or_default(),
            backend: self.renderer.gpu_backend_name().unwrap_or_default(),
            vram_bytes: 0, // VRAM query not yet implemented in wgpu
            supported_effects: self
                .renderer
                .gpu_accelerated_effects()
                .into_iter()
                .map(String::from)
                .collect(),
            is_hardware_encoder_available: false, // HW encoder detection not yet implemented
        }
    }

    /// Export the project using a hardware encoder when available.
    ///
    /// Currently falls back to the software encoder. Once hardware
    /// encoding (NVENC, VideoToolbox, etc.) is integrated, this will
    /// use the hardware path automatically.
    pub fn export_video_hardware(
        &mut self,
        output_path: &str,
        settings: ExportSettings,
        progress_callback: &dyn Fn(ExportProgress),
    ) -> Result<ExportResult, String> {
        // For now, delegate to the software encoder.
        // Phase 8+: will attempt HW encoder first and fall back.
        log::info!("export_video_hardware: using encoder (HW path pending)");
        self.export_video(output_path, settings, progress_callback)
    }

    /// Toggle GPU acceleration on or off.
    ///
    /// When `enabled` is `false`, the engine will use CPU-only rendering
    /// even if a GPU is available. When `true`, GPU rendering is used
    /// if available.
    pub fn set_gpu_acceleration(&mut self, enabled: bool) -> Result<(), String> {
        if enabled && !self.renderer.is_gpu_accelerated() {
            log::warn!("GPU acceleration requested but GPU is not available");
            return Err("GPU acceleration is not available on this device".to_string());
        }
        self.renderer.set_gpu_enabled(enabled);
        if enabled {
            log::info!("GPU acceleration ENABLED by user");
        } else {
            log::info!("GPU acceleration DISABLED by user (CPU-only mode)");
        }
        Ok(())
    }

    // ─── Proxy Workflow (Phase 10) ────────────────────────────────────

    fn effective_cache_dir(&mut self) -> String {
        if self.cache_dir.is_empty() {
            let dir = std::env::temp_dir().join("editors-pro").join("cache");
            let dir_str = dir.to_string_lossy().to_string();
            self.cache_dir = dir_str.clone();
            dir_str
        } else {
            self.cache_dir.clone()
        }
    }

    fn proxy_worker_sender(&mut self) -> std::sync::mpsc::Sender<ProxyJob> {
        if let Some(sender) = &self.proxy_job_sender {
            return sender.clone();
        }
        let (job_sender, job_receiver) = std::sync::mpsc::channel::<ProxyJob>();
        let result_sender = self.proxy_result_sender.clone();
        std::thread::spawn(move || {
            while let Ok(job) = job_receiver.recv() {
                let result = crate::proxy::generator::generate_proxy(
                    &job.source_path,
                    &job.asset_id,
                    job.quality,
                    &job.cache_dir,
                );
                if result_sender
                    .send(ProxyJobResult {
                        asset_id: job.asset_id,
                        result,
                    })
                    .is_err()
                {
                    break;
                }
            }
        });
        self.proxy_job_sender = Some(job_sender.clone());
        job_sender
    }

    /// Start queued native transcode work for an asset and return immediately.
    /// Preview continues with the original until a complete proxy is received.
    fn queue_proxy_generation(&mut self, asset_id: &str, source_path: &str) {
        if self.proxy_manager.has_proxy(asset_id) ||
            self.pending_proxy_assets.contains(asset_id)
        {
            return;
        }
        let job = ProxyJob {
            asset_id: asset_id.to_string(),
            source_path: source_path.to_string(),
            quality: self.proxy_manager.quality(),
            cache_dir: self.effective_cache_dir(),
        };
        self.pending_proxy_assets.insert(asset_id.to_string());
        log::info!("Queueing background proxy for asset {asset_id}");
        if self.proxy_worker_sender().send(job).is_err() {
            self.pending_proxy_assets.remove(asset_id);
            self.proxy_job_sender = None;
            log::warn!("Proxy worker is unavailable for asset {asset_id}");
        }
    }

    /// Adopt only completed proxies that still belong to the active project.
    /// Stale workers from a previously open project cannot replace its media.
    fn collect_finished_proxies(&mut self) {
        while let Ok(completed) = self.proxy_result_receiver.try_recv() {
            self.pending_proxy_assets.remove(&completed.asset_id);
            match completed.result {
                Ok(metadata) => {
                    let belongs_to_project = self.project.as_ref().is_some_and(|project| {
                        project.find_media_asset(&completed.asset_id).is_some_and(|asset| {
                            asset.file_path == metadata.original_path
                        })
                    });
                    if belongs_to_project && std::path::Path::new(&metadata.proxy_path).is_file() {
                        log::info!(
                            "Background proxy ready for asset {} at {}",
                            completed.asset_id,
                            metadata.proxy_path
                        );
                        self.proxy_manager.register_proxy(metadata);
                        // Original/proxy frames have different cache identities;
                        // clearing also releases the larger original RGBA frames.
                        self.frame_cache.clear();
                    } else {
                        log::warn!(
                            "Discarding stale proxy result for asset {}",
                            completed.asset_id
                        );
                    }
                }
                Err(error) => {
                    log::warn!(
                        "Background proxy failed for asset {}: {}",
                        completed.asset_id,
                        error
                    );
                }
            }
        }
    }

    /// Reuse completed app-owned proxies after project reopen. Missing files
    /// are ignored; export never depends on this cache.
    fn restore_cached_proxies(&mut self) {
        let cache_dir = self.effective_cache_dir();
        let quality = self.proxy_manager.quality();
        let assets = self.project.as_ref().map(|project| {
            project.media_assets.iter()
                .filter(|asset| asset.media_type == MediaType::Video)
                .map(|asset| (
                    asset.id.clone(),
                    asset.file_path.clone(),
                    asset.width.unwrap_or(0),
                    asset.height.unwrap_or(0),
                ))
                .collect::<Vec<_>>()
        }).unwrap_or_default();
        for (asset_id, source_path, width, height) in assets {
            if width == 0 || height == 0 || self.proxy_manager.has_proxy(&asset_id) {
                continue;
            }
            if let Some(metadata) = crate::proxy::generator::cached_proxy_metadata(
                &asset_id,
                &source_path,
                width,
                height,
                quality,
                &cache_dir,
            ) {
                self.proxy_manager.register_proxy(metadata);
            }
        }
    }

    /// Generate a proxy for the given asset.
    ///
    /// Creates a lower-resolution copy of the source video for smooth
    /// editing. The proxy is stored in the cache directory.
    /// Returns the path to the generated proxy file.
    pub fn generate_proxy(&mut self, asset_id: &str, source_path: &str) -> Result<String, String> {
        let cache_dir = self.effective_cache_dir();
        let quality = self.proxy_manager.quality();
        let metadata =
            crate::proxy::generator::generate_proxy(source_path, asset_id, quality, &cache_dir)?;

        let proxy_path = metadata.proxy_path.clone();
        self.proxy_manager.register_proxy(metadata);

        log::info!("Generated proxy for asset {} at {}", asset_id, proxy_path);
        Ok(proxy_path)
    }

    /// Get the proxy path for an asset, if one has been generated.
    ///
    /// Returns `None` if no proxy exists for this asset.
    pub fn get_proxy_path(&self, asset_id: &str) -> Option<String> {
        self.proxy_manager
            .get_proxy_path(asset_id)
            .map(String::from)
    }

    /// Number of proxy jobs queued/running on the background worker.
    /// Collecting finished results first keeps this count current for the UI.
    pub fn pending_proxy_count(&mut self) -> usize {
        self.collect_finished_proxies();
        self.pending_proxy_assets.len()
    }

    /// Set the proxy quality setting.
    ///
    /// Valid values: "off", "360p", "480p", "720p".
    pub fn set_proxy_quality(&mut self, quality: &str) -> Result<(), String> {
        let pq = crate::proxy::ProxyQuality::from_str_lossy(quality)
            .ok_or_else(|| format!("Unknown proxy quality: {}", quality))?;
        self.proxy_manager.set_quality(pq);
        log::info!("Proxy quality set to {}", pq.display_name());
        Ok(())
    }

    /// Get the current proxy quality setting.
    pub fn get_proxy_quality(&self) -> String {
        self.proxy_manager.quality().display_name().to_string()
    }

    /// Set the cache directory for proxy files.
    pub fn set_cache_dir(&mut self, path: &str) {
        self.cache_dir = path.to_string();
    }

    /// Clear all proxy files from the cache directory.
    ///
    /// Returns the total bytes freed.
    pub fn clear_proxy_cache(&mut self) -> Result<u64, String> {
        let cache_dir = if self.cache_dir.is_empty() {
            let dir = std::env::temp_dir().join("editors-pro").join("cache");
            dir.to_string_lossy().to_string()
        } else {
            self.cache_dir.clone()
        };

        let bytes_freed = crate::proxy::generator::clear_proxy_cache(&cache_dir)?;
        self.proxy_manager.clear();
        log::info!("Cleared proxy cache: {} bytes freed", bytes_freed);
        Ok(bytes_freed)
    }

    /// Get the total size of all proxy files in the cache.
    pub fn get_proxy_cache_size(&self) -> Result<u64, String> {
        let cache_dir = if self.cache_dir.is_empty() {
            let dir = std::env::temp_dir().join("editors-pro").join("cache");
            dir.to_string_lossy().to_string()
        } else {
            self.cache_dir.clone()
        };

        crate::proxy::generator::get_total_proxy_cache_size(&cache_dir)
    }

    /// Get the number of active proxies.
    pub fn proxy_count(&self) -> usize {
        self.proxy_manager.active_proxy_count()
    }

    /// Get the preview path for an asset (proxy if available, original otherwise).
    pub fn preview_path(&self, asset_id: &str, original_path: &str) -> String {
        self.proxy_manager
            .preview_path(asset_id, original_path)
            .to_string()
    }

    /// Enable or disable automatic proxy generation on media import.
    pub fn set_auto_proxy(&mut self, enabled: bool) {
        self.auto_proxy_enabled = enabled;
        log::info!(
            "Auto-proxy {}",
            if enabled { "enabled" } else { "disabled" }
        );
    }

    /// Check whether automatic proxy generation is enabled.
    pub fn is_auto_proxy_enabled(&self) -> bool {
        self.auto_proxy_enabled
    }

    /// Get proxy information for all assets that have proxies.
    ///
    /// Returns a list of (asset_id, proxy_path, original_path, quality) tuples.
    pub fn get_all_proxy_info(&self) -> Vec<(String, String, String, String)> {
        self.proxy_manager
            .proxies_iter()
            .map(|(asset_id, meta)| {
                (
                    asset_id.clone(),
                    meta.proxy_path.clone(),
                    meta.original_path.clone(),
                    meta.quality.display_name().to_string(),
                )
            })
            .collect()
    }

    /// Get the proxy metadata for a specific asset.
    pub fn get_proxy_metadata(&self, asset_id: &str) -> Option<&crate::proxy::ProxyMetadata> {
        self.proxy_manager.get_proxy_metadata(asset_id)
    }

    /// Get a reference to the proxy manager.
    pub fn proxy_manager_ref(&self) -> &ProxyManager {
        &self.proxy_manager
    }

    /// Get a mutable reference to the proxy manager.
    pub fn proxy_manager_mut(&mut self) -> &mut ProxyManager {
        &mut self.proxy_manager
    }

    // ─── Phase F.3: Marker CRUD (engine/src/effects/markers.rs) ────────

    /// Add a marker at the given position (ms) with the given color + type + note.
    pub fn add_marker(
        &mut self,
        name: String,
        position_ms: f64,
        color: crate::effects::markers::MarkerColor,
        marker_type: crate::effects::markers::MarkerType,
        comment: String,
    ) -> crate::effects::markers::Marker {
        let mut marker = crate::effects::markers::Marker::new(&name, position_ms, color);
        marker.marker_type = marker_type;
        marker.comment = comment;
        let cloned = marker.clone();
        self.marker_manager.add(marker);
        cloned
    }

    /// Get all markers, sorted by position.
    pub fn get_markers(&self) -> Vec<crate::effects::markers::Marker> {
        // MarkerManager stores markers in a Vec; expose a sorted snapshot.
        self.marker_manager.markers.clone()
    }

    /// Remove a marker by ID.
    pub fn remove_marker(&mut self, id: &str) -> Option<crate::effects::markers::Marker> {
        self.marker_manager.remove(id)
    }

    // ─── Phase F.3: Loudness analysis (engine/src/analysis/loudness.rs) ──

    /// Analyze loudness of the currently-cached audio for a given asset.
    /// Returns integrated LUFS, RMS dB, peak dB, and true-peak.
    /// Returns None if no audio is cached for the asset.
    pub fn analyze_asset_loudness(
        &self,
        asset_id: &str,
        sample_rate: u32,
    ) -> Option<LoudnessResult> {
        let buffer = self.audio_cache.get(asset_id)?;
        // Sum to mono if stereo
        let mono: Vec<f32> = if buffer.channels == 1 {
            buffer.samples.clone()
        } else {
            buffer
                .samples
                .chunks(buffer.channels.try_into().unwrap())
                .map(|frame| frame.iter().sum::<f32>() / buffer.channels as f32)
                .collect()
        };
        let stats = crate::analysis::loudness::analyze_loudness_extended(&mono, sample_rate);
        Some(LoudnessResult {
            integrated_lufs: stats.integrated_lufs,
            short_term_lufs: stats.short_term_lufs,
            momentary_lufs: stats.momentary_lufs,
            rms_db: stats.rms_db,
            peak_db: stats.peak_db,
            true_peak_dbtp: stats.true_peak,
        })
    }

    /// Phase F.3: analyze arbitrary f32 samples (mono or interleaved stereo).
    /// Used by the audio meter bridge when the caller has raw PCM samples
    /// (e.g., from get_audio_samples) but no asset_id.
    pub fn analyze_samples_loudness(
        &self,
        samples: &[f32],
        sample_rate: u32,
        channels: u32,
    ) -> LoudnessResult {
        let mono: Vec<f32> = if channels <= 1 {
            samples.to_vec()
        } else {
            samples
                .chunks(channels as usize)
                .map(|frame| frame.iter().sum::<f32>() / channels as f32)
                .collect()
        };
        let stats = crate::analysis::loudness::analyze_loudness_extended(&mono, sample_rate);
        let result = LoudnessResult {
            integrated_lufs: stats.integrated_lufs,
            short_term_lufs: stats.short_term_lufs,
            momentary_lufs: stats.momentary_lufs,
            rms_db: stats.rms_db,
            peak_db: stats.peak_db,
            true_peak_dbtp: stats.true_peak,
        };
        // Cache as the "current" reading for the audio meter bridge.
        if let Ok(mut guard) = self.last_loudness.lock() {
            *guard = Some(result.clone());
        }
        result
    }

    // ─── Phase F.4: Per-track mixer state (pan, solo) ──────────────────

    /// Set the pan for a track. -1.0 = full left, 0.0 = center, +1.0 = full right.
    pub fn set_track_pan(&mut self, track_id: &str, pan: f32) {
        let state = self
            .track_mixer_state
            .entry(track_id.to_string())
            .or_default();
        state.pan = pan.clamp(-1.0, 1.0);
    }

    /// Get the pan for a track. Returns 0.0 (center) if not set.
    pub fn get_track_pan(&self, track_id: &str) -> f32 {
        self.track_mixer_state
            .get(track_id)
            .map(|s| s.pan)
            .unwrap_or(0.0)
    }

    /// Set the solo flag for a track. When any track is soloed, all
    /// non-soloed tracks are muted during mixing.
    pub fn set_track_solo(&mut self, track_id: &str, solo: bool) {
        let state = self
            .track_mixer_state
            .entry(track_id.to_string())
            .or_default();
        state.solo = solo;
    }

    /// Get the solo flag for a track. Returns false if not set.
    pub fn get_track_solo(&self, track_id: &str) -> bool {
        self.track_mixer_state
            .get(track_id)
            .map(|s| s.solo)
            .unwrap_or(false)
    }

    /// Returns true if any track is soloed. Used by the mixer to decide
    /// whether to mute non-soloed tracks.
    pub fn any_track_soloed(&self) -> bool {
        self.track_mixer_state.values().any(|s| s.solo)
    }

    // ─── Phase F.4: Per-track EQ settings ──────────────────────────────

    /// Set the EQ settings for a track. Stored per-track; applied during
    /// mixing when the track is rendered.
    pub fn set_track_eq_settings(
        &mut self,
        track_id: &str,
        settings: crate::audio::effects::EqSettings,
    ) {
        self.track_eq_settings
            .insert(track_id.to_string(), settings);
    }

    /// Get the EQ settings for a track. Returns None if no EQ is configured.
    pub fn get_track_eq_settings(
        &self,
        track_id: &str,
    ) -> Option<&crate::audio::effects::EqSettings> {
        self.track_eq_settings.get(track_id)
    }

    // ─── Phase F.4: Audio cache write-back + current loudness ──────────

    /// Write processed audio samples back to the engine's audio cache.
    /// Used by the EQ panel after applying effects: fetch → EQ → write back.
    pub fn set_audio_samples(
        &mut self,
        asset_id: &str,
        samples: Vec<f32>,
        sample_rate: u32,
        channels: u32,
    ) {
        if let Some(buffer) = self.audio_cache.get_mut(asset_id) {
            buffer.samples = samples;
            buffer.sample_rate = sample_rate;
            buffer.channels = channels;
        } else {
            // Insert a new buffer if the asset isn't cached yet.
            let duration_ms =
                (samples.len() as f64 / channels as f64 / sample_rate as f64 * 1000.0) as u64;
            let mut buffer =
                crate::audio::mixer::AudioBuffer::new(sample_rate, channels, duration_ms);
            buffer.samples = samples;
            self.audio_cache.insert(asset_id.to_string(), buffer);
        }
    }

    /// Get the last computed loudness reading. Returns None if no audio
    /// has been analyzed yet. Polled by the Flutter Audio Meter Bridge.
    pub fn get_current_loudness(&self) -> Option<LoudnessResult> {
        self.last_loudness.lock().ok().and_then(|g| g.clone())
    }

    /// Phase F.6: peak/RMS meters from the last rendered audio chunk.
    ///
    /// Returns `None` until the mixer has produced audio at least once for
    /// the open project (e.g. before playback starts or after opening a new
    /// project). The Flutter Audio Mixer and Audio Meter Bridge poll this.
    pub fn get_current_meters(&self) -> Option<AudioMetersResult> {
        self.last_meters.lock().ok().and_then(|g| g.clone())
    }

    // ─── Phase F.5: Active LUT (applied in get_frame) ──────────────────

    pub fn set_active_lut(&mut self, lut: crate::effects::lut::Lut, intensity: f32) {
        self.active_lut = Some(lut);
        self.active_lut_intensity = intensity.clamp(0.0, 1.0);
        self.invalidate_frame_cache();
    }

    pub fn clear_active_lut(&mut self) {
        self.active_lut = None;
        self.active_lut_intensity = 1.0;
        self.invalidate_frame_cache();
    }

    pub fn get_active_lut(&self) -> Option<(&crate::effects::lut::Lut, f32)> {
        self.active_lut
            .as_ref()
            .map(|lut| (lut, self.active_lut_intensity))
    }
}

/// Phase F.3: loudness analysis result returned to Flutter.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LoudnessResult {
    pub integrated_lufs: f64,
    pub short_term_lufs: f64,
    pub momentary_lufs: f64,
    pub rms_db: f64,
    pub peak_db: f64,
    pub true_peak_dbtp: f32,
}

// Helper trait to access timeline on Project
trait ProjectTimeline {
    fn timeline(&self) -> &Timeline;
    fn timeline_mut(&mut self) -> &mut Timeline;
}

impl ProjectTimeline for Project {
    fn timeline(&self) -> &Timeline {
        &self.timeline
    }

    fn timeline_mut(&mut self) -> &mut Timeline {
        &mut self.timeline
    }
}

// ============ Bridge-friendly data transfer objects ============

fn default_project_master_volume() -> f32 {
    1.0
}

/// Serializable project info for the bridge
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProjectInfo {
    pub id: String,
    pub name: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub width: u32,
    pub height: u32,
    pub fps: f32,
    pub duration_ms: u64,
    pub track_count: usize,
    pub clip_count: usize,
    pub asset_count: usize,
    /// Persisted mixer master fader gain (0.0–1.0); defaults to full gain
    /// for JSON produced before the fader was exposed here.
    #[serde(default = "default_project_master_volume")]
    pub master_volume: f32,
}

impl ProjectInfo {
    fn from_project(project: &Project) -> Self {
        let clip_count: usize = project.timeline.tracks.iter().map(|t| t.clips.len()).sum();
        Self {
            id: project.id.clone(),
            name: project.name.clone(),
            created_at: project.created_at,
            updated_at: project.updated_at,
            width: project.settings.width,
            height: project.settings.height,
            fps: project.settings.fps,
            duration_ms: project.timeline.duration_ms,
            track_count: project.timeline.tracks.len(),
            clip_count,
            asset_count: project.media_assets.len(),
            master_volume: project.settings.sanitized_master_volume(),
        }
    }
}

/// Serializable media asset info for the bridge
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MediaAssetInfo {
    pub id: String,
    pub file_path: String,
    pub file_name: String,
    pub media_type: String,
    pub duration_ms: Option<u64>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub file_size_bytes: u64,
    pub codec: Option<String>,
    pub bitrate: Option<u64>,
}

impl MediaAssetInfo {
    fn from_asset(asset: &MediaAsset) -> Self {
        Self {
            id: asset.id.clone(),
            file_path: asset.file_path.clone(),
            file_name: asset.file_name.clone(),
            media_type: format!("{:?}", asset.media_type),
            duration_ms: asset.duration_ms,
            width: asset.width,
            height: asset.height,
            file_size_bytes: asset.file_size_bytes,
            codec: asset.codec.clone(),
            bitrate: asset.bitrate,
        }
    }
}

/// Serializable track info for the bridge
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TrackInfo {
    pub id: String,
    pub name: String,
    pub track_type: String,
    #[serde(default)]
    pub is_overlay: bool,
    pub clip_count: usize,
    pub locked: bool,
    pub visible: bool,
    #[serde(default)]
    pub muted: bool,
    pub volume: f32,
}

impl TrackInfo {
    fn from_track(track: &crate::timeline::track::Track) -> Self {
        Self {
            id: track.id.clone(),
            name: track.name.clone(),
            track_type: format!("{}", track.track_type),
            is_overlay: track.is_overlay,
            clip_count: track.clips.len(),
            locked: track.locked,
            visible: track.visible,
            muted: track.muted,
            volume: track.volume,
        }
    }
}

/// Serializable clip info for the bridge
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ClipInfo {
    pub id: String,
    pub track_id: String,
    pub asset_id: String,
    pub start_ms: u64,
    pub duration_ms: u64,
    pub trim_start_ms: u64,
    pub trim_end_ms: u64,
    pub speed: f32,
    pub opacity: f32,
    pub effects_count: usize,
    pub has_transition_in: bool,
    pub has_transition_out: bool,
    #[serde(default)]
    pub properties: std::collections::HashMap<String, serde_json::Value>,
    #[serde(default)]
    pub effects: Vec<EffectInfo>,
}

impl ClipInfo {
    fn from_clip(clip: &Clip, track_id: &str) -> Self {
        Self {
            id: clip.id.clone(),
            track_id: track_id.to_string(),
            asset_id: clip.asset_id.clone(),
            start_ms: clip.start_ms,
            duration_ms: clip.duration_ms,
            trim_start_ms: clip.trim_start_ms,
            trim_end_ms: clip.trim_end_ms,
            speed: clip.speed(),
            opacity: clip.opacity,
            effects_count: clip.effects.len(),
            has_transition_in: clip.transition_in.is_some(),
            has_transition_out: clip.transition_out.is_some(),
            properties: clip.properties.clone(),
            effects: clip.effects.iter().map(EffectInfo::from_effect).collect(),
        }
    }
}

/// Snapshot submitted with an approved SmartEdit split batch.
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SplitClipBatchRequest {
    pub project_id: String,
    pub track_id: String,
    pub clip_id: String,
    pub asset_id: String,
    pub start_ms: u64,
    pub duration_ms: u64,
    pub trim_start_ms: u64,
    pub trim_end_ms: u64,
    pub speed: f32,
    pub times_ms: Vec<u64>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RollCutRequest {
    pub left_id: String,
    pub right_id: String,
    pub expected_cut_ms: u64,
    pub new_cut_ms: u64,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SlideClipRequest {
    pub left_id: String,
    pub clip_id: String,
    pub right_id: String,
    pub expected_start_ms: u64,
    pub expected_duration_ms: u64,
    pub new_start_ms: u64,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ClipRangeEditRequest {
    pub clip: SplitClipBatchRequest,
    pub keep_start_ms: u64,
    pub keep_end_ms: u64,
}

/// Full timeline state DTO for Flutter synchronization
///
/// This DTO carries the complete timeline state (all tracks and clips)
/// from the Rust engine to Flutter, establishing Rust as the single
/// source of truth. Flutter reads this after every mutation.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TimelineState {
    pub tracks: Vec<TrackStateDto>,
    pub duration_ms: u64,
}

/// Track state DTO for timeline synchronization
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TrackStateDto {
    pub id: String,
    pub name: String,
    pub track_type: String,
    #[serde(default)]
    pub is_overlay: bool,
    pub clips: Vec<ClipStateDto>,
    pub locked: bool,
    pub visible: bool,
    #[serde(default)]
    pub muted: bool,
    pub volume: f32,
}

/// Clip state DTO for timeline synchronization
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ClipStateDto {
    pub id: String,
    pub asset_id: String,
    pub start_ms: u64,
    pub duration_ms: u64,
    pub trim_start_ms: u64,
    pub trim_end_ms: u64,
    pub speed: f32,
    pub opacity: f32,
    pub volume: f32,
    pub muted: bool,
    #[serde(default)]
    pub properties: std::collections::HashMap<String, serde_json::Value>,
    pub effects: Vec<EffectInfo>,
    pub transition_in: Option<TransitionInfo>,
    pub transition_out: Option<TransitionInfo>,
}

/// Effect info DTO for bridge transfer
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EffectInfo {
    pub id: String,
    pub name: String,
    pub effect_type: String,
    pub enabled: bool,
    pub order: u32,
    pub parameters: Vec<EffectParameterInfo>,
}

impl EffectInfo {
    fn from_effect(effect: &crate::effects::Effect) -> Self {
        Self {
            id: effect.id.clone(),
            name: effect.name.clone(),
            effect_type: format!("{:?}", effect.effect_type),
            enabled: effect.enabled,
            order: effect.order,
            parameters: effect
                .parameters
                .iter()
                .map(|p| EffectParameterInfo {
                    name: p.name.clone(),
                    display_name: p.display_name.clone(),
                    value: p.value,
                    min_value: p.min_value,
                    max_value: p.max_value,
                    default_value: p.default_value,
                    step: p.step,
                })
                .collect(),
        }
    }
}

/// Result of a stabilization clip pre-analysis (`analyze_stabilization`).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StabilizationAnalysisInfo {
    pub clip_id: String,
    /// Number of motion samples in the analyzed track.
    pub samples: u64,
    /// Source-millisecond spacing between analysis samples.
    pub step_ms: u64,
    /// Largest |dx|+|dy| correction (px, unit strength) over the track.
    /// Zero means no measurable camera motion was found.
    pub max_correction: f32,
}

/// Effect parameter info DTO
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EffectParameterInfo {
    pub name: String,
    pub display_name: String,
    pub value: f32,
    pub min_value: f32,
    pub max_value: f32,
    pub default_value: f32,
    pub step: f32,
}

/// Filter type info DTO for the filter catalog
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FilterTypeInfo {
    pub name: String,
    pub icon: String,
    /// Grouping used by the Effect Studio (Optics, Analog, Digital, ...).
    #[serde(default)]
    pub category: String,
    /// Short user-facing description of what the adjustment does.
    #[serde(default)]
    pub description: String,
    pub parameters: Vec<EffectParameterInfo>,
}

/// Filter preset info DTO
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FilterPresetInfo {
    pub id: String,
    pub name: String,
    pub description: String,
}

/// Transition info DTO for bridge transfer
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TransitionInfo {
    pub id: String,
    pub transition_type: String,
    pub duration_ms: u64,
    #[serde(default)]
    pub easing: TransitionEasing,
    pub from_clip_id: String,
    pub to_clip_id: String,
}

impl TransitionInfo {
    fn from_transition(transition: &crate::effects::Transition) -> Self {
        Self {
            id: transition.id.clone(),
            transition_type: format!("{:?}", transition.transition_type),
            duration_ms: transition.duration_ms,
            easing: transition.easing,
            from_clip_id: transition.from_clip_id.clone(),
            to_clip_id: transition.to_clip_id.clone(),
        }
    }
}

/// Transition type info DTO for the transition catalog
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TransitionTypeInfo {
    pub name: String,
    pub icon: String,
    pub default_duration_ms: u64,
}

/// Font info DTO for text overlay support
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FontInfo {
    pub name: String,
    pub family: String,
    pub style: String,
    pub is_builtin: bool,
}

/// Subtitle entry DTO for importing subtitle files
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SubtitleEntry {
    pub index: u32,
    pub start_ms: u64,
    pub end_ms: u64,
    pub text: String,
}

/// Speed segment info DTO for bridge transfer
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SpeedSegmentInfo {
    pub start_ms: u64,
    pub end_ms: u64,
    pub start_speed: f32,
    pub end_speed: f32,
    pub easing_name: String,
}

impl SpeedSegmentInfo {
    fn from_segment(seg: &SpeedSegment) -> Self {
        Self {
            start_ms: seg.start_ms,
            end_ms: seg.end_ms,
            start_speed: seg.start_speed,
            end_speed: seg.end_speed,
            easing_name: seg.easing.display_name().to_string(),
        }
    }
}

/// Speed curve info DTO for bridge transfer
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SpeedCurveInfo {
    pub segments: Vec<SpeedSegmentInfo>,
}

impl SpeedCurveInfo {
    /// Create from a SpeedCurve
    pub fn from_curve(curve: &SpeedCurve) -> Self {
        Self {
            segments: curve
                .segments
                .iter()
                .map(SpeedSegmentInfo::from_segment)
                .collect(),
        }
    }
}

/// Keyframe info DTO for bridge transfer
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KeyframeInfo {
    pub id: String,
    pub time_ms: u64,
    pub value: f32,
    pub easing_name: String,
}

/// Internal GPU info returned by the engine (before conversion to bridge DTO)
pub struct EngineGpuInfo {
    pub available: bool,
    pub adapter_name: String,
    pub backend: String,
    pub vram_bytes: u64,
    pub supported_effects: Vec<String>,
    pub is_hardware_encoder_available: bool,
}
