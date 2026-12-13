//! Project management - Save/load project files
//!
//! Handles the serialization and persistence of project data,
//! including timeline state, media references, and settings.

pub mod archive;
pub mod format;
pub mod interop;
pub mod otio_export;

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::Path;

use crate::timeline::Timeline;

/// A complete editing project
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Project {
    pub id: String,
    pub name: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub settings: ProjectSettings,
    pub timeline: Timeline,
    pub media_assets: Vec<MediaAsset>,
    pub thumbnail_path: Option<String>,
    /// Optional for older files; contains edits that previously lived only in the engine.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub render_state: Option<ProjectRenderState>,
    /// Timeline markers. These previously lived only in engine memory, so
    /// they were lost on every restart and leaked across project switches.
    /// `#[serde(default, skip_serializing_if = ...)]` keeps pre-marker
    /// .epp files loading with an empty list and marker-free projects
    /// byte-identical to before.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub markers: Vec<crate::effects::markers::Marker>,
}

impl Project {
    /// Create a new empty project
    pub fn new(name: &str) -> Self {
        let now = chrono::Utc::now().timestamp_millis();
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            name: name.to_string(),
            created_at: now,
            updated_at: now,
            settings: ProjectSettings::default(),
            timeline: Timeline::new(),
            media_assets: Vec::new(),
            thumbnail_path: None,
            render_state: None,
            markers: Vec::new(),
        }
    }

    /// Create a project with custom settings
    pub fn with_settings(name: &str, settings: ProjectSettings) -> Self {
        let now = chrono::Utc::now().timestamp_millis();
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            name: name.to_string(),
            created_at: now,
            updated_at: now,
            settings,
            timeline: Timeline::new(),
            media_assets: Vec::new(),
            thumbnail_path: None,
            render_state: None,
            markers: Vec::new(),
        }
    }

    /// Add a media asset to the project
    pub fn add_media_asset(&mut self, asset: MediaAsset) {
        self.updated_at = chrono::Utc::now().timestamp_millis();
        self.media_assets.push(asset);
    }

    /// Remove a media asset by ID
    pub fn remove_media_asset(&mut self, asset_id: &str) -> Option<MediaAsset> {
        if let Some(pos) = self.media_assets.iter().position(|a| a.id == asset_id) {
            Some(self.media_assets.remove(pos))
        } else {
            None
        }
    }

    /// Find a media asset by ID
    pub fn find_media_asset(&self, asset_id: &str) -> Option<&MediaAsset> {
        self.media_assets.iter().find(|a| a.id == asset_id)
    }

    /// Save the project to a JSON file
    pub fn save_to_file(&self, path: &Path) -> Result<(), String> {
        let json = serde_json::to_string_pretty(self)
            .map_err(|e| format!("Serialization failed: {}", e))?;

        std::fs::write(path, json).map_err(|e| format!("Failed to write file: {}", e))?;

        log::info!("Project saved to {:?}", path);
        Ok(())
    }

    /// Load a project from a JSON file
    pub fn load_from_file(path: &Path) -> Result<Self, String> {
        let json =
            std::fs::read_to_string(path).map_err(|e| format!("Failed to read file: {}", e))?;

        let project: Project =
            serde_json::from_str(&json).map_err(|e| format!("Deserialization failed: {}", e))?;

        log::info!("Project loaded from {:?}", path);
        Ok(project)
    }

    /// Save to the custom .epp format (JSON wrapped in a zip)
    pub fn save_as_epp(&self, path: &Path) -> Result<(), String> {
        let save_data = format::EppFormat::from_project(self);
        save_data.save(path)
    }

    /// Load from .epp format
    pub fn load_from_epp(path: &Path) -> Result<Self, String> {
        let save_data = format::EppFormat::load(path)?;
        Ok(save_data.to_project())
    }

    /// Update the modification timestamp
    pub fn touch(&mut self) {
        self.updated_at = chrono::Utc::now().timestamp_millis();
    }
}

/// Per-track mixer edits use the same typed values during editing and persistence.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct TrackMixerState {
    pub pan: f32,
    pub solo: bool,
}

/// Saved visual/audio edits, excluding decoded buffers and other disposable caches.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct ProjectRenderState {
    pub active_lut: Option<crate::effects::lut::Lut>,
    pub active_lut_intensity: f32,
    pub track_mixer_state: HashMap<String, TrackMixerState>,
    pub track_eq_settings: HashMap<String, crate::audio::effects::EqSettings>,
    pub ducking_configs: HashMap<String, crate::audio::ducking::DuckingConfig>,
}

impl Default for ProjectRenderState {
    fn default() -> Self {
        Self {
            active_lut: None,
            active_lut_intensity: 1.0,
            track_mixer_state: HashMap::new(),
            track_eq_settings: HashMap::new(),
            ducking_configs: HashMap::new(),
        }
    }
}

impl ProjectRenderState {
    /// Reject corrupt tables before they can index a frame or partially replace the open project.
    pub fn validate(&self) -> Result<(), String> {
        if !self.active_lut_intensity.is_finite()
            || !(0.0..=1.0).contains(&self.active_lut_intensity)
        {
            return Err("Saved LUT intensity must be finite and between 0 and 1".into());
        }
        if let Some(lut) = &self.active_lut {
            let valid = match lut {
                crate::effects::lut::Lut::Lut1D(lut) => {
                    lut.size > 0
                        && lut.table.iter().all(|channel| {
                            channel.len() == lut.size
                                && channel.iter().all(|value| value.is_finite())
                        })
                }
                crate::effects::lut::Lut::Lut3D(lut) => {
                    lut.size > 0
                        && lut
                            .size
                            .checked_pow(3)
                            .and_then(|count| count.checked_mul(3))
                            == Some(lut.table.len())
                        && lut.table.iter().all(|value| value.is_finite())
                }
            };
            if !valid {
                return Err("Saved LUT table is incomplete or invalid".into());
            }
        }
        if self
            .track_mixer_state
            .values()
            .any(|state| !state.pan.is_finite())
            || self.track_eq_settings.values().any(|eq| {
                !eq.high_pass_hz.is_finite()
                    || !eq.low_pass_hz.is_finite()
                    || eq.bands.iter().any(|band| {
                        !band.frequency.is_finite()
                            || !band.gain_db.is_finite()
                            || !band.q.is_finite()
                    })
            })
            || self
                .ducking_configs
                .values()
                .any(|duck| !duck.duck_level.is_finite() || !duck.threshold.is_finite())
        {
            return Err("Saved audio settings must contain finite values".into());
        }
        Ok(())
    }
}

/// Default for `ProjectSettings::master_volume`; used for .epp files
/// saved before the mixer master fader was persisted.
fn default_master_volume() -> f32 {
    1.0
}

/// Project-level settings
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProjectSettings {
    pub width: u32,
    pub height: u32,
    pub fps: f32,
    pub sample_rate: u32,
    pub background_color: String,
    pub auto_save_interval_ms: u64,
    pub proxy_enabled: bool,
    pub proxy_quality: ProxyQuality,
    /// Mixer master fader gain (0.0–1.0), applied once to the final
    /// timeline mix in preview and export. Missing in older .epp files,
    /// where it defaults to full gain.
    #[serde(default = "default_master_volume")]
    pub master_volume: f32,
    /// Export loudness-normalization target in LUFS (e.g. −14
    /// streaming, −16 podcast, −23 broadcast EBU R128). `None` (Off)
    /// is the default for projects saved before this setting existed:
    /// the shared mix then applies no loudness gain at all. Saved
    /// alongside the other settings in .epp files.
    #[serde(default)]
    pub loudness_target_lufs: Option<f32>,
}

impl ProjectSettings {
    /// Master fader gain safe to apply to a mix: finite values clamp to
    /// 0.0–1.0, anything else (corrupt/hand-edited files) reads as full gain
    /// instead of poisoning every sample with NaN.
    pub fn sanitized_master_volume(&self) -> f32 {
        if self.master_volume.is_finite() {
            self.master_volume.clamp(0.0, 1.0)
        } else {
            1.0
        }
    }

    /// Loudness target safe to apply to a mix: `None` (Off) stays Off;
    /// a finite stored value clamps to the supported −40…−8 LUFS
    /// window; a non-finite stored value (corrupt/hand-edited files)
    /// reads as Off instead of poisoning every sample with NaN.
    pub fn sanitized_loudness_target_lufs(&self) -> Option<f32> {
        self.loudness_target_lufs
            .filter(|v| v.is_finite())
            .map(|v| v.clamp(-40.0, -8.0))
    }

    /// Project canvases can be smaller than encoded video, but allocation must stay bounded.
    pub fn validate_for_rendering(&self) -> Result<(), String> {
        if self.width == 0
            || self.height == 0
            || self.width > 8192
            || self.height > 8192
            || u64::from(self.width) * u64::from(self.height) > 67_108_864
        {
            return Err(
                "Project canvas dimensions must be positive and at most 8192 pixels per axis"
                    .into(),
            );
        }
        if !self.fps.is_finite() || self.fps <= 0.0 || self.fps > 240.0 {
            return Err("Project FPS must be finite, positive, and at most 240".into());
        }
        Ok(())
    }
}

impl Default for ProjectSettings {
    fn default() -> Self {
        Self {
            width: 1920,
            height: 1080,
            fps: 30.0,
            sample_rate: 44100,
            background_color: "#000000".to_string(),
            auto_save_interval_ms: 30000, // 30 seconds
            proxy_enabled: true,
            proxy_quality: ProxyQuality::Half,
            master_volume: 1.0,
            loudness_target_lufs: None,
        }
    }
}

/// Proxy quality for smooth editing on weak devices
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum ProxyQuality {
    Quarter,
    ThreeQuarter,
    /// Unknown/newer quality strings deserialize as `Half` (the default)
    /// instead of failing the load. Must stay last for serde's `other`.
    #[serde(other)]
    Half,
}

/// A media asset imported into the project
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MediaAsset {
    pub id: String,
    pub file_path: String,
    pub file_name: String,
    pub media_type: MediaType,
    pub duration_ms: Option<u64>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub file_size_bytes: u64,
    pub codec: Option<String>,
    pub bitrate: Option<u64>,
    pub import_date: i64,
    pub thumbnail_path: Option<String>,
    /// Detected stream fps at import (probe); None when unknown.
    #[serde(default)]
    pub detected_fps: Option<f32>,
    /// Resolved colour-matrix label at import ("709"/"601"/"2020"),
    /// "" when unknown. What the clip inspector shows beside Auto.
    #[serde(default)]
    pub detected_color_matrix: String,
    /// Resolved colour-range label at import ("limited"/"full").
    #[serde(default)]
    pub detected_color_range: String,
    /// Detected display rotation (clockwise degrees) at import.
    #[serde(default)]
    pub detected_rotation_degrees: i32,
}

impl MediaAsset {
    /// Create a new media asset from a file path
    pub fn new(file_path: &str, media_type: MediaType) -> Self {
        let path = Path::new(file_path);
        let file_name = path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("unknown")
            .to_string();

        let file_size = std::fs::metadata(file_path).map(|m| m.len()).unwrap_or(0);

        Self {
            id: uuid::Uuid::new_v4().to_string(),
            file_path: file_path.to_string(),
            file_name,
            media_type,
            duration_ms: None,
            width: None,
            height: None,
            file_size_bytes: file_size,
            codec: None,
            bitrate: None,
            import_date: chrono::Utc::now().timestamp_millis(),
            thumbnail_path: None,
            detected_fps: None,
            detected_color_matrix: String::new(),
            detected_color_range: String::new(),
            detected_rotation_degrees: 0,
        }
    }

    /// Check if this asset is a video
    pub fn is_video(&self) -> bool {
        matches!(self.media_type, MediaType::Video)
    }

    /// Check if this asset is audio
    pub fn is_audio(&self) -> bool {
        matches!(self.media_type, MediaType::Audio)
    }

    /// Check if this asset is an image
    pub fn is_image(&self) -> bool {
        matches!(self.media_type, MediaType::Image)
    }
}

/// Type of media
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum MediaType {
    Audio,
    Image,
    /// Unknown/newer media types deserialize as `Video` instead of
    /// failing the load. Must stay last for serde's `other` fallback.
    #[serde(other)]
    Video,
}
