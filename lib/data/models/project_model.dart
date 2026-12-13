// Phase 1: Using plain Dart classes instead of freezed-generated code.
// When the build pipeline is set up, we'll switch to freezed with:
//   import 'package:freezed_annotation/freezed_annotation.dart';
//   part 'project_model.freezed.dart';
//   part 'project_model.g.dart';
import 'package:flutter/foundation.dart';

/// Project data model matching the Rust engine's Project struct
class ProjectModel {
  const ProjectModel({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    required this.width,
    required this.height,
    required this.fps,
    this.durationMs = 0,
    this.tracks = const [],
    this.mediaAssets = const [],
    this.thumbnailPath,
    this.eppFilePath,
  });
  final String id;
  final String name;
  final int createdAt;
  final int updatedAt;
  final int width;
  final int height;
  final double fps;
  final int durationMs;
  final List<TrackModel> tracks;
  final List<MediaAssetModel> mediaAssets;
  final String? thumbnailPath;
  final String? eppFilePath;

  ProjectModel copyWith({
    String? id,
    String? name,
    int? createdAt,
    int? updatedAt,
    int? width,
    int? height,
    double? fps,
    int? durationMs,
    List<TrackModel>? tracks,
    List<MediaAssetModel>? mediaAssets,
    String? thumbnailPath,
    String? eppFilePath,
  }) {
    return ProjectModel(
      id: id ?? this.id,
      name: name ?? this.name,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      width: width ?? this.width,
      height: height ?? this.height,
      fps: fps ?? this.fps,
      durationMs: durationMs ?? this.durationMs,
      tracks: tracks ?? this.tracks,
      mediaAssets: mediaAssets ?? this.mediaAssets,
      thumbnailPath: thumbnailPath ?? this.thumbnailPath,
      eppFilePath: eppFilePath ?? this.eppFilePath,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ProjectModel &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          name == other.name &&
          createdAt == other.createdAt &&
          updatedAt == other.updatedAt &&
          width == other.width &&
          height == other.height &&
          fps == other.fps &&
          durationMs == other.durationMs &&
          listEquals(tracks, other.tracks) &&
          listEquals(mediaAssets, other.mediaAssets) &&
          thumbnailPath == other.thumbnailPath &&
          eppFilePath == other.eppFilePath;

  @override
  int get hashCode => Object.hash(
        id,
        name,
        createdAt,
        updatedAt,
        width,
        height,
        fps,
        durationMs,
        Object.hashAll(tracks),
        Object.hashAll(mediaAssets),
        thumbnailPath,
        eppFilePath,
      );
}

/// Track data model
class TrackModel {
  const TrackModel({
    required this.id,
    required this.name,
    required this.trackType,
    this.clips = const [],
    this.locked = false,
    this.visible = true,
    this.muted = false,
    this.volume = 1.0,
    this.orderIndex = 0,
    this.isOverlay = false,
  });
  final String id;
  final String name;
  final TrackType trackType;
  final List<ClipModel> clips;
  final bool locked;

  final bool visible;

  /// Mixer mute, independent of [visible] (eye toggle stays separate).
  final bool muted;
  final double volume;
  final int orderIndex;
  final bool isOverlay;

  TrackModel copyWith({
    String? id,
    String? name,
    TrackType? trackType,
    List<ClipModel>? clips,
    bool? locked,
    bool? visible,
    bool? muted,
    double? volume,
    int? orderIndex,
  }) {
    return TrackModel(
      id: id ?? this.id,
      name: name ?? this.name,
      trackType: trackType ?? this.trackType,
      clips: clips ?? this.clips,
      locked: locked ?? this.locked,
      visible: visible ?? this.visible,
      muted: muted ?? this.muted,
      volume: volume ?? this.volume,
      orderIndex: orderIndex ?? this.orderIndex,
      isOverlay: isOverlay,
    );
  }
}

/// Text size is measured in project canvas pixels; positions are center anchors.
///
/// Style extras beyond font/size/color/position (background box, outline,
/// shadow, entrance animation) are only carried when the engine rasterizer
/// actually renders them — it does render all four (`text_rasterizer.rs`),
/// so presets may use them. There is no glow primitive and no bundled serif
/// or monospace face, so no preset claims either.
class TextClipProperties {
  const TextClipProperties({
    this.content = '',
    this.fontFamily = 'sans-serif',
    this.fontSize = 36,
    this.colorHex = '#FFFFFF',
    this.positionX = 0.5,
    this.positionY = 0.5,
    this.backgroundColorHex,
    this.backgroundOpacity = 0.7,
    this.backgroundPadding = 8,
    this.outlineColorHex,
    this.outlineWidth = 0,
    this.shadowColorHex,
    this.shadowOffsetX = 2,
    this.shadowOffsetY = 2,
    this.animation = 'none',
    this.animationDurationMs = 500,
    this.animationCharsPerSecond = 24,
  });

  static const supportedFonts = [
    {'name': 'Inter Regular', 'family': 'Inter', 'style': 'Regular'},
    {'name': 'Inter SemiBold', 'family': 'Inter-SemiBold', 'style': 'SemiBold'},
    {'name': 'Inter Bold', 'family': 'Inter-Bold', 'style': 'Bold'},
    {'name': 'DejaVu Sans Regular', 'family': 'sans-serif', 'style': 'Regular'},
  ];

  /// Animations the Dart contract exposes. The engine also parses
  /// `slide_in`/`bounce`, but its rasterizer only fades those in (no
  /// positional motion), so presets never claim them.
  static const supportedAnimations = [
    'none',
    'fade_in',
    'fade_out',
    'typewriter',
    'pop_in',
  ];

  final String content;
  final String fontFamily;
  final double fontSize;
  final String colorHex;
  final double positionX;
  final double positionY;

  /// Background box behind the glyphs, or null for no box.
  final String? backgroundColorHex;
  final double backgroundOpacity;
  final double backgroundPadding;

  /// Glyph outline, or null for none. Width is in project pixels.
  final String? outlineColorHex;
  final double outlineWidth;

  /// Offset shadow copy of the glyphs, or null for none.
  final String? shadowColorHex;
  final double shadowOffsetX;
  final double shadowOffsetY;

  /// Entrance animation id (see [supportedAnimations]).
  final String animation;
  final int animationDurationMs;
  final double animationCharsPerSecond;

  /// Flat engine property map for the style extras, containing only the
  /// groups this style actually sets. Empty for a plain style.
  Map<String, dynamic> get styleExtras {
    final extras = <String, dynamic>{};
    if (backgroundColorHex != null) {
      extras['background_color'] = backgroundColorHex;
      extras['background_opacity'] = backgroundOpacity;
      extras['background_padding'] = backgroundPadding;
    }
    if (outlineColorHex != null && outlineWidth > 0) {
      extras['outline_color'] = outlineColorHex;
      extras['outline_width'] = outlineWidth;
    }
    if (shadowColorHex != null) {
      extras['shadow_color'] = shadowColorHex;
      extras['shadow_offset_x'] = shadowOffsetX;
      extras['shadow_offset_y'] = shadowOffsetY;
    }
    if (animation != 'none') {
      extras['animation'] = animation;
      extras['animation_duration_ms'] = animationDurationMs;
      if (animation == 'typewriter') {
        extras['animation_chars_per_second'] = animationCharsPerSecond;
      }
    }
    return extras;
  }

  static String canonicalFont(String family) => switch (family) {
        'Inter' ||
        'Inter-Regular' ||
        'Inter-Medium' ||
        'Inter-Italic' =>
          'Inter',
        'Inter-SemiBold' => 'Inter-SemiBold',
        'Inter-Bold' || 'Inter-Bold-Italic' => 'Inter-Bold',
        _ => 'sans-serif',
      };

  factory TextClipProperties.fromMap(Map<String, dynamic> map) {
    double number(String key, double fallback) {
      final value = map[key];
      return value is num && value.isFinite ? value.toDouble() : fallback;
    }

    String? hex(String key) {
      final value = map[key];
      return value is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)
          ? value.toUpperCase()
          : null;
    }

    final animation = map['animation'];
    return TextClipProperties(
      content: map['content'] is String ? map['content'] as String : '',
      fontFamily: canonicalFont(map['font_family'] is String
          ? map['font_family'] as String
          : 'sans-serif'),
      fontSize: number('font_size', 36).clamp(8, 512),
      colorHex: hex('color_hex') ?? '#FFFFFF',
      positionX: number('position_x', 0.5).clamp(0, 1),
      positionY: number('position_y', 0.5).clamp(0, 1),
      backgroundColorHex: hex('background_color'),
      backgroundOpacity: number('background_opacity', 0.7).clamp(0, 1),
      backgroundPadding: number('background_padding', 8).clamp(0, 64),
      outlineColorHex: hex('outline_color'),
      outlineWidth: number('outline_width', 0).clamp(0, 16),
      shadowColorHex: hex('shadow_color'),
      shadowOffsetX: number('shadow_offset_x', 2).clamp(-64, 64),
      shadowOffsetY: number('shadow_offset_y', 2).clamp(-64, 64),
      animation: animation is String &&
              supportedAnimations.contains(animation)
          ? animation
          : 'none',
      animationDurationMs:
          number('animation_duration_ms', 500).clamp(0, 60000).round(),
      animationCharsPerSecond:
          number('animation_chars_per_second', 24).clamp(0.1, 1000),
    );
  }
}

/// A named text style: every property is one the engine renderer honours,
/// and [properties] carries no text content of its own.
class TextStylePreset {
  const TextStylePreset({
    required this.id,
    required this.name,
    required this.description,
    required this.properties,
  });

  final String id;
  final String name;
  final String description;
  final TextClipProperties properties;
}

/// Manual-text style presets offered in the Text panel. Fonts are limited
/// to the bundled faces (`Inter`, `Inter-SemiBold`, `Inter-Bold`,
/// DejaVu Sans); there is no bundled serif, so there is no serif preset.
const textStylePresets = <TextStylePreset>[
  TextStylePreset(
    id: 'bold_caption',
    name: 'Bold Caption',
    description: 'Large bold white text on a dark box, readable anywhere',
    properties: TextClipProperties(
      fontFamily: 'Inter-Bold',
      fontSize: 44,
      colorHex: '#FFFFFF',
      positionX: 0.5,
      positionY: 0.85,
      backgroundColorHex: '#000000',
      backgroundOpacity: 0.65,
      backgroundPadding: 10,
    ),
  ),
  TextStylePreset(
    id: 'outlined_caption',
    name: 'Outlined Caption',
    description: 'Semi-bold white text with a black outline',
    properties: TextClipProperties(
      fontFamily: 'Inter-SemiBold',
      fontSize: 36,
      colorHex: '#FFFFFF',
      positionX: 0.5,
      positionY: 0.85,
      outlineColorHex: '#000000',
      outlineWidth: 3,
    ),
  ),
  TextStylePreset(
    id: 'minimal_lower_third',
    name: 'Minimal Lower-Third',
    description: 'Quiet regular text near the bottom with a soft shadow',
    properties: TextClipProperties(
      fontFamily: 'Inter',
      fontSize: 28,
      colorHex: '#FFFFFF',
      positionX: 0.5,
      positionY: 0.8,
      shadowColorHex: '#000000',
      shadowOffsetX: 2,
      shadowOffsetY: 2,
    ),
  ),
  TextStylePreset(
    id: 'highlight_pop',
    name: 'Highlight Pop',
    description: 'Dark bold text on a yellow highlight box that pops in',
    properties: TextClipProperties(
      fontFamily: 'Inter-Bold',
      fontSize: 40,
      colorHex: '#111111',
      positionX: 0.5,
      positionY: 0.85,
      backgroundColorHex: '#FFFF00',
      backgroundOpacity: 0.92,
      backgroundPadding: 8,
      animation: 'pop_in',
      animationDurationMs: 350,
    ),
  ),
  TextStylePreset(
    id: 'typewriter',
    name: 'Typewriter',
    description: 'Text appears character by character',
    properties: TextClipProperties(
      fontFamily: 'Inter',
      fontSize: 36,
      colorHex: '#FFFFFF',
      positionX: 0.5,
      positionY: 0.62,
      outlineColorHex: '#000000',
      outlineWidth: 2,
      animation: 'typewriter',
      animationCharsPerSecond: 24,
    ),
  ),
  TextStylePreset(
    id: 'fade_title',
    name: 'Fade Title',
    description: 'Large bold title that fades in',
    properties: TextClipProperties(
      fontFamily: 'Inter-Bold',
      fontSize: 72,
      colorHex: '#FFFFFF',
      positionX: 0.5,
      positionY: 0.3,
      shadowColorHex: '#000000',
      shadowOffsetX: 2,
      shadowOffsetY: 2,
      animation: 'fade_in',
      animationDurationMs: 600,
    ),
  ),
  TextStylePreset(
    id: 'elegant_title',
    name: 'Elegant Title',
    description: 'Warm off-white title with a slow fade',
    properties: TextClipProperties(
      fontFamily: 'Inter',
      fontSize: 54,
      colorHex: '#FFF3E0',
      positionX: 0.5,
      positionY: 0.35,
      shadowColorHex: '#000000',
      shadowOffsetX: 2,
      shadowOffsetY: 3,
      animation: 'fade_in',
      animationDurationMs: 800,
    ),
  ),
];

/// Caption styles for imported SRT/VTT cues (bottom-center, readable sizes).
/// The first entry is the default applied to newly added caption clips.
const captionStylePresets = <TextStylePreset>[
  TextStylePreset(
    id: 'caption_box',
    name: 'Caption Box',
    description: 'White semi-bold text on a dark box',
    properties: TextClipProperties(
      fontFamily: 'Inter-SemiBold',
      fontSize: 36,
      colorHex: '#FFFFFF',
      positionX: 0.5,
      positionY: 0.85,
      backgroundColorHex: '#000000',
      backgroundOpacity: 0.65,
      backgroundPadding: 10,
    ),
  ),
  TextStylePreset(
    id: 'caption_outline',
    name: 'Caption Outline',
    description: 'White semi-bold text with a black outline',
    properties: TextClipProperties(
      fontFamily: 'Inter-SemiBold',
      fontSize: 36,
      colorHex: '#FFFFFF',
      positionX: 0.5,
      positionY: 0.85,
      outlineColorHex: '#000000',
      outlineWidth: 3,
    ),
  ),
  TextStylePreset(
    id: 'caption_clean',
    name: 'Caption Clean',
    description: 'Plain white text with a soft shadow',
    properties: TextClipProperties(
      fontFamily: 'Inter',
      fontSize: 34,
      colorHex: '#FFFFFF',
      positionX: 0.5,
      positionY: 0.85,
      shadowColorHex: '#000000',
      shadowOffsetX: 2,
      shadowOffsetY: 2,
    ),
  ),
];

/// Looks up a caption style by id, falling back to the default preset.
TextStylePreset captionStylePresetById(String id) => captionStylePresets
    .firstWhere((preset) => preset.id == id, orElse: () => captionStylePresets.first);

/// Track type enum
enum TrackType {
  video,
  audio,
  text,
  effect,
}

/// Clip data model
class ClipModel {
  const ClipModel({
    required this.id,
    required this.assetId,
    required this.startMs,
    required this.durationMs,
    this.trimStartMs = 0,
    this.trimEndMs = 0,
    this.speed = 1.0,
    this.frameBlendSlowmo = false,
    this.pitchLock = false,
    this.opacity = 1.0,
    this.volume = 1.0,
    this.muted = false,
    this.effects = const [],
    this.transitionIn,
    this.transitionOut,
    this.locked = false,
    this.properties = const {},
    this.interpretMatrix = 'auto',
    this.interpretRange = 'auto',
    this.interpretRotation = 'auto',
    this.interpretFps,
  });
  final String id;
  final String assetId;
  final int startMs;
  final int durationMs;
  final int trimStartMs;
  final int trimEndMs;
  final double speed;

  /// Frame-blend slow motion: when true (constant speed < 1.0 only),
  /// the engine crossfades the two source frames bracketing the
  /// exact source position instead of repeating the nearest frame.
  /// A plain blend, not optical flow (fast motion may ghost).
  final bool frameBlendSlowmo;

  /// Pitch-locked speed audio: when true (constant speed != 1.0 only),
  /// the engine time-stretches this clip's audio so pitch/formants stay
  /// put while duration follows the speed. Variable curves fall back
  /// to tape pitch shift. No effect at 1.0x.
  final bool pitchLock;
  final double opacity;
  final double volume;
  final bool muted;
  final List<EffectModel> effects;
  final TransitionModel? transitionIn;
  final TransitionModel? transitionOut;

  /// Phase E.14: whether this clip is locked (cannot be moved, trimmed,
  /// split, or deleted). A small lock icon appears on locked clips in
  /// the timeline. Useful for protecting key clips (e.g., the opening
  /// title or the closing logo) from accidental edits.
  final bool locked;

  /// Native clip metadata, including authoritative text overlay settings.
  final Map<String, dynamic> properties;

  /// Per-clip "interpret footage" overrides (engine Clip.interpret).
  /// Matrix: 'auto'|'bt709'|'bt601'|'bt2020'; range:
  /// 'auto'|'limited'|'full'; rotation: 'auto'|'0'|'90'|'180'|'270'
  /// (clockwise degrees). Forced values win over stream/container
  /// metadata; Auto defers to the detected tags (see the asset's
  /// detected* fields). [interpretFps] null = Auto (detected fps).
  final String interpretMatrix;
  final String interpretRange;
  final String interpretRotation;
  final double? interpretFps;

  /// True when every override is Auto (the pre-feature default).
  bool get interpretIsAuto =>
      interpretMatrix == 'auto' &&
      interpretRange == 'auto' &&
      interpretRotation == 'auto' &&
      interpretFps == null;

  TextClipProperties get textProperties =>
      TextClipProperties.fromMap(properties);

  ClipModel copyWith({
    String? id,
    String? assetId,
    int? startMs,
    int? durationMs,
    int? trimStartMs,
    int? trimEndMs,
    double? speed,
    bool? frameBlendSlowmo,
    bool? pitchLock,
    double? opacity,
    double? volume,
    bool? muted,
    List<EffectModel>? effects,
    TransitionModel? transitionIn,
    TransitionModel? transitionOut,
    bool? locked,
    Map<String, dynamic>? properties,
    String? interpretMatrix,
    String? interpretRange,
    String? interpretRotation,
    double? interpretFps,
    bool clearInterpretFps = false,
  }) {
    return ClipModel(
      id: id ?? this.id,
      assetId: assetId ?? this.assetId,
      startMs: startMs ?? this.startMs,
      durationMs: durationMs ?? this.durationMs,
      trimStartMs: trimStartMs ?? this.trimStartMs,
      trimEndMs: trimEndMs ?? this.trimEndMs,
      speed: speed ?? this.speed,
      frameBlendSlowmo: frameBlendSlowmo ?? this.frameBlendSlowmo,
      pitchLock: pitchLock ?? this.pitchLock,
      opacity: opacity ?? this.opacity,
      volume: volume ?? this.volume,
      muted: muted ?? this.muted,
      effects: effects ?? this.effects,
      transitionIn: transitionIn ?? this.transitionIn,
      transitionOut: transitionOut ?? this.transitionOut,
      locked: locked ?? this.locked,
      properties: properties ?? this.properties,
      interpretMatrix: interpretMatrix ?? this.interpretMatrix,
      interpretRange: interpretRange ?? this.interpretRange,
      interpretRotation: interpretRotation ?? this.interpretRotation,
      interpretFps:
          clearInterpretFps ? null : (interpretFps ?? this.interpretFps),
    );
  }
}

/// Effect model for clip effects
class EffectModel {
  const EffectModel({
    required this.id,
    required this.name,
    required this.effectType,
    this.enabled = true,
    this.order = 0,
    this.parameters = const [],
  });
  final String id;
  final String name;
  final String effectType;
  final bool enabled;
  final int order;
  final List<EffectParameterModel> parameters;
}

/// Effect parameter model
class EffectParameterModel {
  const EffectParameterModel({
    required this.name,
    required this.displayName,
    required this.value,
    required this.minValue,
    required this.maxValue,
    required this.defaultValue,
    required this.step,
  });
  final String name;
  final String displayName;
  final double value;
  final double minValue;
  final double maxValue;
  final double defaultValue;
  final double step;
}

/// Transition model for clip transitions
class TransitionModel {
  const TransitionModel({
    required this.id,
    required this.transitionType,
    required this.durationMs,
    required this.fromClipId,
    required this.toClipId,
    this.easing = 'auto',
  });
  final String id;
  final String transitionType;
  final int durationMs;
  final String fromClipId;
  final String toClipId;
  final String easing;
}

/// Media asset data model
class MediaAssetModel {
  const MediaAssetModel({
    required this.id,
    required this.filePath,
    required this.fileName,
    required this.mediaType,
    this.durationMs,
    this.width,
    this.height,
    this.fileSizeBytes = 0,
    this.codec,
    this.bitrate,
    this.thumbnailPath,
    this.detectedFps,
    this.detectedColorMatrix = '',
    this.detectedColorRange = '',
    this.detectedRotationDegrees = 0,
  });
  final String id;
  final String filePath;
  final String fileName;
  final MediaType mediaType;
  final int? durationMs;
  final int? width;
  final int? height;
  final int fileSizeBytes;
  final String? codec;
  final int? bitrate;
  final String? thumbnailPath;

  /// Detected stream tags from the engine probe at import: fps and
  /// the resolved colour matrix/range labels ('709'/'601'/'2020',
  /// 'limited'/'full', '' when unknown) plus display rotation.
  /// Shown beside the Auto choice in "Interpret footage".
  final double? detectedFps;
  final String detectedColorMatrix;
  final String detectedColorRange;
  final int detectedRotationDegrees;

  MediaAssetModel copyWith({
    String? filePath,
    String? fileName,
    String? thumbnailPath,
    bool clearThumbnail = false,
    double? detectedFps,
    String? detectedColorMatrix,
    String? detectedColorRange,
    int? detectedRotationDegrees,
  }) {
    return MediaAssetModel(
      id: id,
      filePath: filePath ?? this.filePath,
      fileName: fileName ?? this.fileName,
      mediaType: mediaType,
      durationMs: durationMs,
      width: width,
      height: height,
      fileSizeBytes: fileSizeBytes,
      codec: codec,
      bitrate: bitrate,
      thumbnailPath:
          clearThumbnail ? null : (thumbnailPath ?? this.thumbnailPath),
      detectedFps: detectedFps ?? this.detectedFps,
      detectedColorMatrix:
          detectedColorMatrix ?? this.detectedColorMatrix,
      detectedColorRange: detectedColorRange ?? this.detectedColorRange,
      detectedRotationDegrees:
          detectedRotationDegrees ?? this.detectedRotationDegrees,
    );
  }
}

/// Media type enum
enum MediaType {
  video,
  audio,
  image,
}
