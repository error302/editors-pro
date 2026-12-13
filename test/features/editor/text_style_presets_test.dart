import 'package:editors_pro/data/models/project_model.dart';
import 'package:flutter_test/flutter_test.dart';

/// The engine extras contract (engine/src/effects/text_render.rs):
/// background box, outline, shadow and entrance animation are rendered;
/// glow and slide/bounce motion are not, so no preset may claim them.
const _engineExtraKeys = {
  'background_color',
  'background_opacity',
  'background_padding',
  'background_corner_radius',
  'outline_color',
  'outline_width',
  'shadow_color',
  'shadow_offset_x',
  'shadow_offset_y',
  'shadow_blur',
  'animation',
  'animation_duration_ms',
  'animation_chars_per_second',
  'animation_direction',
  'animation_height',
};

void main() {
  final bundledFamilies = {
    for (final font in TextClipProperties.supportedFonts) font['family']!,
  };
  final allPresets = [...textStylePresets, ...captionStylePresets];
  final hexPattern = RegExp(r'^#[0-9a-fA-F]{6}$');

  test('preset ids are unique across text and caption styles', () {
    final ids = allPresets.map((preset) => preset.id).toList();
    expect(ids.toSet(), hasLength(ids.length));
  });

  test('every preset uses only bundled fonts and in-range values', () {
    for (final preset in allPresets) {
      final style = preset.properties;
      expect(bundledFamilies, contains(style.fontFamily),
          reason: '${preset.id} font must be bundled');
      expect(style.fontSize, inInclusiveRange(8, 512), reason: preset.id);
      expect(style.colorHex, matches(hexPattern), reason: preset.id);
      expect(style.positionX, inInclusiveRange(0.0, 1.0), reason: preset.id);
      expect(style.positionY, inInclusiveRange(0.0, 1.0), reason: preset.id);
      expect(TextClipProperties.supportedAnimations, contains(style.animation),
          reason: '${preset.id} animation must be one the UI may claim');
      if (style.backgroundColorHex != null) {
        expect(style.backgroundColorHex, matches(hexPattern),
            reason: preset.id);
        expect(style.backgroundOpacity, inInclusiveRange(0.0, 1.0),
            reason: preset.id);
        expect(style.backgroundPadding, inInclusiveRange(0.0, 64.0),
            reason: preset.id);
      }
      if (style.outlineColorHex != null) {
        expect(style.outlineColorHex, matches(hexPattern), reason: preset.id);
        expect(style.outlineWidth, inInclusiveRange(0.0, 16.0),
            reason: preset.id);
      }
      if (style.shadowColorHex != null) {
        expect(style.shadowColorHex, matches(hexPattern), reason: preset.id);
        expect(style.shadowOffsetX, inInclusiveRange(-64.0, 64.0),
            reason: preset.id);
        expect(style.shadowOffsetY, inInclusiveRange(-64.0, 64.0),
            reason: preset.id);
      }
    }
  });

  test('styleExtras only ever emits engine-rendered keys', () {
    for (final preset in allPresets) {
      expect(
        preset.properties.styleExtras.keys.toSet().difference(_engineExtraKeys),
        isEmpty,
        reason: '${preset.id} extras must stay inside the engine contract',
      );
    }
    // A plain style emits nothing, so addTextClip sends no extras at all.
    expect(const TextClipProperties().styleExtras, isEmpty);
  });

  test('presets round-trip through the persisted property map', () {
    for (final preset in allPresets) {
      final style = preset.properties;
      final restored = TextClipProperties.fromMap({
        'font_family': style.fontFamily,
        'font_size': style.fontSize,
        'color_hex': style.colorHex,
        'position_x': style.positionX,
        'position_y': style.positionY,
        ...style.styleExtras,
      });
      expect(restored.fontFamily, style.fontFamily, reason: preset.id);
      expect(restored.fontSize, style.fontSize, reason: preset.id);
      expect(restored.colorHex, style.colorHex, reason: preset.id);
      expect(restored.positionX, style.positionX, reason: preset.id);
      expect(restored.positionY, style.positionY, reason: preset.id);
      expect(restored.backgroundColorHex, style.backgroundColorHex,
          reason: preset.id);
      expect(restored.outlineColorHex, style.outlineColorHex,
          reason: preset.id);
      expect(restored.shadowColorHex, style.shadowColorHex, reason: preset.id);
      expect(restored.animation, style.animation, reason: preset.id);
      expect(restored.styleExtras, style.styleExtras, reason: preset.id);
    }
  });

  test('caption style lookup falls back to the default preset', () {
    expect(captionStylePresetById('caption_box').id, 'caption_box');
    expect(captionStylePresetById('caption_outline').id, 'caption_outline');
    expect(captionStylePresetById('does-not-exist').id, 'caption_box');
    // Captions are bottom-centre in every style.
    for (final preset in captionStylePresets) {
      expect(preset.properties.positionX, 0.5, reason: preset.id);
      expect(preset.properties.positionY, greaterThanOrEqualTo(0.8),
          reason: preset.id);
    }
  });

  test('invalid persisted extras are dropped, not trusted', () {
    final restored = TextClipProperties.fromMap({
      'content': 'Hi',
      'background_color': 'not-a-color',
      'outline_color': '#FF0000',
      'outline_width': 99,
      'shadow_color': '#00FF00',
      'animation': 'slide_in',
      'animation_duration_ms': -5,
    });
    expect(restored.backgroundColorHex, isNull);
    expect(restored.outlineColorHex, '#FF0000');
    expect(restored.outlineWidth, 16);
    expect(restored.shadowColorHex, '#00FF00');
    // slide_in is parsed by the engine but never claimed by the UI.
    expect(restored.animation, 'none');
    expect(restored.animationDurationMs, 0);
  });
}
