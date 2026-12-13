//! Text rendering for overlays on video frames
//!
//! Handles rendering text with various fonts, sizes, colors, positions,
//! and animation effects onto video frame data.

use serde::{Deserialize, Serialize};

/// Stable resource IDs shared with Flutter. Every advertised face has embedded bytes.
pub const SUPPORTED_TEXT_FONTS: &[(&str, &str, &str)] = &[
    ("Inter Regular", "Inter", "Regular"),
    ("Inter SemiBold", "Inter-SemiBold", "SemiBold"),
    ("Inter Bold", "Inter-Bold", "Bold"),
    ("DejaVu Sans Regular", "sans-serif", "Regular"),
];

/// Legacy UI builds wrote these names without supplying a corresponding font.
pub fn canonical_font_family(family: &str) -> Option<&'static str> {
    match family {
        "Inter" | "Inter-Regular" | "Inter-Medium" | "Inter-Italic" => Some("Inter"),
        "Inter-SemiBold" => Some("Inter-SemiBold"),
        "Inter-Bold" | "Inter-Bold-Italic" => Some("Inter-Bold"),
        "sans-serif"
        | "sans-serif-Bold"
        | "sans-serif-Italic"
        | "sans-serif-Bold-Italic"
        | "serif"
        | "serif-Bold"
        | "monospace"
        | "DejaVu Sans" => Some("sans-serif"),
        _ => None,
    }
}

pub fn validate_text_values(
    content: &str,
    family: &str,
    size: f32,
    color: &str,
    x: f32,
    y: f32,
) -> Result<(), String> {
    if content.len() > 65_536 || content.contains('\0') {
        return Err("Text must be at most 65536 UTF-8 bytes and contain no NUL characters".into());
    }
    if canonical_font_family(family).is_none() {
        return Err(format!("Font '{}' is not installed for rendering", family));
    }
    if !size.is_finite() || !(8.0..=512.0).contains(&size) {
        return Err("Font size must be between 8 and 512 project pixels".into());
    }
    if color.len() != 7
        || !color.starts_with('#')
        || !color.as_bytes()[1..].iter().all(u8::is_ascii_hexdigit)
    {
        return Err("Text color must be #RRGGBB".into());
    }
    if !x.is_finite() || !y.is_finite() || !(0.0..=1.0).contains(&x) || !(0.0..=1.0).contains(&y) {
        return Err("Text positions must be finite values between 0 and 1".into());
    }
    Ok(())
}

/// A text overlay that can be placed on the timeline
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TextOverlay {
    pub id: String,
    pub content: String,
    pub font_family: String,
    pub font_size: f32,
    pub color: TextColor,
    pub background: Option<TextBackground>,
    pub position: TextPosition,
    pub anchor: TextAnchor,
    pub animation: TextAnimation,
    pub outline: Option<TextOutline>,
    pub shadow: Option<TextShadow>,
}

impl TextOverlay {
    /// Read the persisted native contract. Missing legacy values have deterministic defaults.
    pub fn from_properties(
        properties: &std::collections::HashMap<String, serde_json::Value>,
    ) -> Self {
        let string = |key: &str| properties.get(key).and_then(|value| value.as_str());
        let number = |key: &str, fallback: f32| {
            properties
                .get(key)
                .and_then(|value| value.as_f64())
                .map(|value| value as f32)
                .filter(|value| value.is_finite())
                .unwrap_or(fallback)
        };
        let mut overlay = Self::simple(string("content").unwrap_or(""));
        overlay.font_family = canonical_font_family(string("font_family").unwrap_or("sans-serif"))
            .unwrap_or("sans-serif")
            .into();
        overlay.font_size = number("font_size", 36.0).clamp(8.0, 512.0);
        overlay.color = TextColor::with_hex(string("color_hex").unwrap_or("#FFFFFF"));
        overlay.position = TextPosition::at(
            number("position_x", 0.5).clamp(0.0, 1.0),
            number("position_y", 0.5).clamp(0.0, 1.0),
        );
        // Optional style extras (background box, outline, shadow, animation).
        // Absent or invalid values keep the simple-overlay defaults, matching
        // the forgiving reader used for the base fields above; the write path
        // (`apply_text_extras`) is strict instead.
        overlay.background = string("background_color")
            .filter(|color| is_hex_color(color))
            .map(|color| TextBackground {
                color: color.to_ascii_uppercase(),
                opacity: number("background_opacity", 0.7).clamp(0.0, 1.0),
                padding: number("background_padding", 8.0).clamp(0.0, 64.0),
                corner_radius: number("background_corner_radius", 4.0).clamp(0.0, 64.0),
            });
        let outline_width = number("outline_width", 0.0).clamp(0.0, 16.0);
        overlay.outline = match string("outline_color").filter(|color| is_hex_color(color)) {
            Some(color) if outline_width > 0.0 => Some(TextOutline {
                color: color.to_ascii_uppercase(),
                width: outline_width,
            }),
            _ => None,
        };
        overlay.shadow = string("shadow_color")
            .filter(|color| is_hex_color(color))
            .map(|color| TextShadow {
                color: color.to_ascii_uppercase(),
                offset_x: number("shadow_offset_x", 2.0).clamp(-64.0, 64.0),
                offset_y: number("shadow_offset_y", 2.0).clamp(-64.0, 64.0),
                blur: number("shadow_blur", 4.0).clamp(0.0, 64.0),
            });
        overlay.animation = match string("animation") {
            Some("fade_in") => TextAnimation::FadeIn {
                duration_ms: number("animation_duration_ms", 500.0).clamp(0.0, 60_000.0) as u64,
            },
            Some("fade_out") => TextAnimation::FadeOut {
                duration_ms: number("animation_duration_ms", 500.0).clamp(0.0, 60_000.0) as u64,
            },
            Some("typewriter") => TextAnimation::Typewriter {
                chars_per_second: number("animation_chars_per_second", 20.0).clamp(0.1, 1_000.0),
            },
            Some("pop_in") => TextAnimation::PopIn {
                duration_ms: number("animation_duration_ms", 400.0).clamp(0.0, 60_000.0) as u64,
            },
            Some("slide_in") => TextAnimation::SlideIn {
                direction: match string("animation_direction") {
                    Some("right") => SlideDirection::Right,
                    Some("top") => SlideDirection::Top,
                    Some("bottom") => SlideDirection::Bottom,
                    _ => SlideDirection::Left,
                },
                duration_ms: number("animation_duration_ms", 300.0).clamp(0.0, 60_000.0) as u64,
            },
            Some("bounce") => TextAnimation::Bounce {
                height: number("animation_height", 12.0).clamp(0.0, 256.0),
                duration_ms: number("animation_duration_ms", 500.0).clamp(0.0, 60_000.0) as u64,
            },
            _ => TextAnimation::None,
        };
        overlay
    }

    /// Create a simple text overlay with default styling
    pub fn simple(content: &str) -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            content: content.to_string(),
            font_family: "sans-serif".to_string(),
            font_size: 48.0,
            color: TextColor::white(),
            background: None,
            position: TextPosition::bottom_center(),
            anchor: TextAnchor::Center,
            animation: TextAnimation::None,
            outline: None,
            shadow: Some(TextShadow::default()),
        }
    }

    /// Create a subtitle-style text overlay
    pub fn subtitle(content: &str) -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            content: content.to_string(),
            font_family: "sans-serif".to_string(),
            font_size: 36.0,
            color: TextColor::white(),
            background: Some(TextBackground {
                color: "#000000".to_string(),
                opacity: 0.7,
                padding: 8.0,
                corner_radius: 4.0,
            }),
            position: TextPosition::bottom_center(),
            anchor: TextAnchor::Center,
            animation: TextAnimation::None,
            outline: None,
            shadow: None,
        }
    }

    /// Create a title text overlay
    pub fn title(content: &str) -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            content: content.to_string(),
            font_family: "sans-serif".to_string(),
            font_size: 72.0,
            color: TextColor::white(),
            background: None,
            position: TextPosition { x: 0.5, y: 0.3 },
            anchor: TextAnchor::Center,
            animation: TextAnimation::FadeIn { duration_ms: 500 },
            outline: Some(TextOutline {
                color: "#000000".to_string(),
                width: 3.0,
            }),
            shadow: Some(TextShadow::default()),
        }
    }

    /// Get the opacity at a given progress through the clip, considering animation
    pub fn opacity_at_progress(&self, progress: f32, clip_duration_ms: u64) -> f32 {
        match &self.animation {
            TextAnimation::None => 1.0,
            TextAnimation::FadeIn { duration_ms } => {
                let anim_progress = (clip_duration_ms as f32 * progress) / *duration_ms as f32;
                anim_progress.clamp(0.0, 1.0)
            }
            TextAnimation::FadeOut { duration_ms } => {
                let time_from_end = clip_duration_ms as f32 * (1.0 - progress);
                let anim_progress = time_from_end / *duration_ms as f32;
                anim_progress.clamp(0.0, 1.0)
            }
            TextAnimation::Typewriter { .. } => 1.0,
            TextAnimation::SlideIn { .. } => {
                let anim_progress = (clip_duration_ms as f32 * progress / 300.0).clamp(0.0, 1.0);
                smooth_step(anim_progress)
            }
            TextAnimation::Bounce { .. } => 1.0,
            TextAnimation::PopIn { duration_ms } => {
                let anim_progress =
                    (clip_duration_ms as f32 * progress / *duration_ms as f32).clamp(0.0, 1.0);
                if anim_progress < 0.5 {
                    let t = anim_progress * 2.0;
                    t * t // Ease in
                } else {
                    let t = (anim_progress - 0.5) * 2.0;
                    1.0 - (1.0 - t) * (1.0 - t) * 0.2 // Overshoot and settle
                }
            }
        }
    }

    /// Get the visible text content at a given progress (for typewriter effect)
    pub fn visible_text_at_progress(&self, progress: f32) -> &str {
        match &self.animation {
            TextAnimation::Typewriter { chars_per_second } => {
                // Calculate how many characters should be visible
                // This is a simplified version - the actual implementation
                // would need the clip duration to calculate properly
                let visible_chars =
                    (progress.clamp(0.0, 1.0) * self.content.chars().count() as f32) as usize;
                let end = self
                    .content
                    .char_indices()
                    .nth(visible_chars)
                    .map(|(index, _)| index)
                    .unwrap_or(self.content.len());
                &self.content[..end]
            }
            _ => &self.content,
        }
    }
}

fn smooth_step(t: f32) -> f32 {
    t * t * (3.0 - 2.0 * t)
}

/// Text color definition
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TextColor {
    pub hex: String,
    pub opacity: f32,
}

impl TextColor {
    pub fn white() -> Self {
        Self {
            hex: "#FFFFFF".to_string(),
            opacity: 1.0,
        }
    }
    pub fn black() -> Self {
        Self {
            hex: "#000000".to_string(),
            opacity: 1.0,
        }
    }
    pub fn with_hex(hex: &str) -> Self {
        Self {
            hex: hex.to_string(),
            opacity: 1.0,
        }
    }
}

/// Text background
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TextBackground {
    pub color: String,
    pub opacity: f32,
    pub padding: f32,
    pub corner_radius: f32,
}

/// Position as normalized coordinates (0.0-1.0 relative to frame)
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TextPosition {
    pub x: f32,
    pub y: f32,
}

impl TextPosition {
    pub fn center() -> Self {
        Self { x: 0.5, y: 0.5 }
    }
    pub fn bottom_center() -> Self {
        Self { x: 0.5, y: 0.9 }
    }
    pub fn top_center() -> Self {
        Self { x: 0.5, y: 0.1 }
    }
    pub fn at(x: f32, y: f32) -> Self {
        Self { x, y }
    }
}

/// Text anchor point
#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
pub enum TextAnchor {
    TopLeft,
    TopCenter,
    TopRight,
    CenterLeft,
    Center,
    CenterRight,
    BottomLeft,
    BottomCenter,
    BottomRight,
}

/// Text animation types
#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum TextAnimation {
    None,
    FadeIn {
        duration_ms: u64,
    },
    FadeOut {
        duration_ms: u64,
    },
    Typewriter {
        chars_per_second: f32,
    },
    SlideIn {
        direction: SlideDirection,
        duration_ms: u64,
    },
    Bounce {
        height: f32,
        duration_ms: u64,
    },
    PopIn {
        duration_ms: u64,
    },
}

/// Slide direction for text animations
#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
pub enum SlideDirection {
    Left,
    Right,
    Top,
    Bottom,
}

/// Text outline
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TextOutline {
    pub color: String,
    pub width: f32,
}

/// Text shadow
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TextShadow {
    pub color: String,
    pub offset_x: f32,
    pub offset_y: f32,
    pub blur: f32,
}

impl Default for TextShadow {
    fn default() -> Self {
        Self {
            color: "#000000".to_string(),
            offset_x: 2.0,
            offset_y: 2.0,
            blur: 4.0,
        }
    }
}

/// `#RRGGBB` check shared by the forgiving reader and the strict writer.
pub fn is_hex_color(value: &str) -> bool {
    value.len() == 7
        && value.starts_with('#')
        && value.as_bytes()[1..].iter().all(u8::is_ascii_hexdigit)
}

/// Property keys written by one style-preset group; a null group leader
/// (`background_color`, `outline_color`, `shadow_color`, `animation`)
/// removes every key of its group.
const BACKGROUND_KEYS: &[&str] = &[
    "background_color",
    "background_opacity",
    "background_padding",
    "background_corner_radius",
];
const OUTLINE_KEYS: &[&str] = &["outline_color", "outline_width"];
const SHADOW_KEYS: &[&str] = &["shadow_color", "shadow_offset_x", "shadow_offset_y", "shadow_blur"];
const ANIMATION_KEYS: &[&str] = &[
    "animation",
    "animation_duration_ms",
    "animation_chars_per_second",
    "animation_direction",
    "animation_height",
];

/// Inclusive numeric ranges for the flat style-extra keys.
const EXTRA_NUMERIC_RANGES: &[(&str, f64, f64)] = &[
    ("background_opacity", 0.0, 1.0),
    ("background_padding", 0.0, 64.0),
    ("background_corner_radius", 0.0, 64.0),
    ("outline_width", 0.0, 16.0),
    ("shadow_offset_x", -64.0, 64.0),
    ("shadow_offset_y", -64.0, 64.0),
    ("shadow_blur", 0.0, 64.0),
    ("animation_duration_ms", 0.0, 60_000.0),
    ("animation_chars_per_second", 0.1, 1_000.0),
    ("animation_height", 0.0, 256.0),
];

const EXTRA_COLOR_KEYS: &[&str] = &["background_color", "outline_color", "shadow_color"];
const EXTRA_ANIMATIONS: &[&str] = &[
    "none", "fade_in", "fade_out", "typewriter", "pop_in", "slide_in", "bounce",
];
const EXTRA_DIRECTIONS: &[&str] = &["left", "right", "top", "bottom"];

/// Validate a style-extras object and return normalized `(key, value)`
/// entries (`None` marks a group removal). Unknown keys, malformed colors,
/// unknown animation/direction names and out-of-range numbers are rejected
/// before anything is mutated, mirroring `validate_text_values`.
pub fn validate_text_extras(
    extras: &serde_json::Value,
) -> Result<Vec<(String, Option<serde_json::Value>)>, String> {
    let object = extras
        .as_object()
        .ok_or("Text style extras must be a JSON object")?;
    let mut normalized = Vec::with_capacity(object.len());
    for (key, value) in object {
        if EXTRA_COLOR_KEYS.contains(&key.as_str()) {
            match value.as_str() {
                Some(color) if is_hex_color(color) => {
                    normalized.push((key.clone(), Some(serde_json::json!(color.to_ascii_uppercase()))));
                }
                Some(_) => return Err(format!("'{key}' must be a #RRGGBB color")),
                None if value.is_null() => normalized.push((key.clone(), None)),
                _ => return Err(format!("'{key}' must be a #RRGGBB color or null")),
            }
        } else if key == "animation" {
            match value.as_str() {
                Some(name) if EXTRA_ANIMATIONS.contains(&name) => {
                    normalized.push((key.clone(), Some(serde_json::json!(name))));
                }
                Some(_) => return Err(format!("Unknown text animation '{value}'")),
                None if value.is_null() => normalized.push((key.clone(), None)),
                _ => return Err("'animation' must be a string or null".into()),
            }
        } else if key == "animation_direction" {
            match value.as_str() {
                Some(name) if EXTRA_DIRECTIONS.contains(&name) => {
                    normalized.push((key.clone(), Some(serde_json::json!(name))));
                }
                _ => return Err(format!("Unknown animation direction '{value}'")),
            }
        } else if let Some(&(_, min, max)) =
            EXTRA_NUMERIC_RANGES.iter().find(|(name, _, _)| *name == key.as_str())
        {
            match value.as_f64() {
                Some(number) if number.is_finite() && (min..=max).contains(&number) => {
                    normalized.push((key.clone(), Some(serde_json::json!(number))));
                }
                _ => {
                    return Err(format!(
                        "'{key}' must be a finite number from {min} to {max}"
                    ))
                }
            }
        } else {
            return Err(format!("Unknown text style key '{key}'"));
        }
    }
    Ok(normalized)
}

/// Merge validated style extras into a clip's persisted properties. A null
/// group leader removes that whole group; `animation: "none"` removes the
/// animation group the same way. All-or-nothing: validation completes
/// before the map is touched.
pub fn apply_text_extras(
    properties: &mut serde_json::Map<String, serde_json::Value>,
    extras: &serde_json::Value,
) -> Result<(), String> {
    let entries = validate_text_extras(extras)?;
    for (key, value) in entries {
        let group: &[&str] = match key.as_str() {
            "background_color" => BACKGROUND_KEYS,
            "outline_color" => OUTLINE_KEYS,
            "shadow_color" => SHADOW_KEYS,
            "animation" => ANIMATION_KEYS,
            _ => &[],
        };
        let removes_group = value.is_none()
            || (key == "animation" && value.as_ref().and_then(|v| v.as_str()) == Some("none"));
        if removes_group && !group.is_empty() {
            for name in group {
                properties.remove(*name);
            }
        } else if let Some(value) = value {
            properties.insert(key, value);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::collections::HashMap;

    fn properties(value: serde_json::Value) -> HashMap<String, serde_json::Value> {
        value
            .as_object()
            .unwrap()
            .iter()
            .map(|(key, value)| (key.clone(), value.clone()))
            .collect()
    }

    #[test]
    fn from_properties_reads_style_extras_and_clamps_them() {
        let overlay = TextOverlay::from_properties(&properties(json!({
            "content": "Caption",
            "background_color": "#000000",
            "background_opacity": 2.0,
            "background_padding": -4.0,
            "outline_color": "#ff0000",
            "outline_width": 99.0,
            "shadow_color": "#00ff00",
            "shadow_offset_x": 3.0,
            "animation": "typewriter",
            "animation_chars_per_second": 30.0,
        })));
        let background = overlay.background.expect("background box");
        assert_eq!(background.color, "#000000");
        assert_eq!(background.opacity, 1.0);
        assert_eq!(background.padding, 0.0);
        let outline = overlay.outline.expect("outline");
        assert_eq!(outline.color, "#FF0000");
        assert_eq!(outline.width, 16.0);
        let shadow = overlay.shadow.expect("shadow");
        assert_eq!(shadow.color, "#00FF00");
        assert_eq!(shadow.offset_x, 3.0);
        assert!(matches!(overlay.animation, TextAnimation::Typewriter { chars_per_second } if chars_per_second == 30.0));
    }

    #[test]
    fn from_properties_without_extras_keeps_plain_defaults() {
        let overlay = TextOverlay::from_properties(&properties(json!({
            "content": "Plain",
            "outline_color": "#FF0000",
            "outline_width": 0.0,
            "background_color": "not-a-color",
        })));
        assert!(overlay.background.is_none());
        assert!(overlay.outline.is_none(), "zero-width outline renders nothing");
        assert!(overlay.shadow.is_none());
        assert!(matches!(overlay.animation, TextAnimation::None));
    }

    #[test]
    fn apply_text_extras_validates_before_mutating_and_removes_groups() {
        let mut map = serde_json::Map::new();
        apply_text_extras(
            &mut map,
            &json!({
                "background_color": "#000000",
                "background_opacity": 0.65,
                "animation": "pop_in",
                "animation_duration_ms": 350,
            }),
        )
        .unwrap();
        assert_eq!(map["background_color"], json!("#000000"));
        let before = map.clone();
        for invalid in [
            json!({"background_opacity": 2.0}),
            json!({"outline_color": "red"}),
            json!({"animation": "spin"}),
            json!({"made_up_key": 1}),
            json!(["not", "an", "object"]),
        ] {
            assert!(apply_text_extras(&mut map, &invalid).is_err(), "{invalid} must be rejected");
            assert_eq!(map, before, "rejection must not mutate");
        }
        apply_text_extras(&mut map, &json!({"background_color": null, "animation": "none"})).unwrap();
        assert!(map.is_empty(), "null leaders remove their groups, got {map:?}");
    }
}
