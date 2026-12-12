import 'package:editors_pro/features/projects/presentation/project_home_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Mirrors _projectResolutions in the create-project dialog.
  const tiers = {
    '720p': (1280, 720),
    '1080p': (1920, 1080),
    '4K': (3840, 2160),
  };

  ({int width, int height}) dimsFor(CanvasPreset preset, String tier) {
    final (tierWidth, tierHeight) = tiers[tier]!;
    return projectCanvasDimensions(
      preset: preset,
      tierWidth: tierWidth,
      tierHeight: tierHeight,
    );
  }

  group('projectCanvasDimensions', () {
    test('every preset x tier is even and within 0.5% of its ratio', () {
      for (final tier in tiers.keys) {
        for (final preset in CanvasPreset.values) {
          final dims = dimsFor(preset, tier);
          final reason = '${preset.label} at $tier: '
              '${dims.width}x${dims.height}';
          expect(dims.width, greaterThan(0), reason: reason);
          expect(dims.height, greaterThan(0), reason: reason);
          expect(dims.width % 2, 0, reason: reason);
          expect(dims.height % 2, 0, reason: reason);
          final actual = dims.width / dims.height;
          final relativeError =
              (actual - preset.aspectRatio).abs() / preset.aspectRatio;
          expect(relativeError, lessThanOrEqualTo(0.005), reason: reason);
          // No preset exceeds the tier long edge, so 4K ultrawide and
          // cinematic stay within the existing 3840px bound.
          final longEdge = dims.width > dims.height ? dims.width : dims.height;
          expect(longEdge, lessThanOrEqualTo(3840), reason: reason);
        }
      }
    });

    test('new presets match the hand-checked dimension table', () {
      expect(
          dimsFor(CanvasPreset.ultrawide, '720p'), (width: 1280, height: 548));
      expect(
          dimsFor(CanvasPreset.ultrawide, '1080p'), (width: 1920, height: 822));
      expect(
          dimsFor(CanvasPreset.ultrawide, '4K'), (width: 3840, height: 1646));
      expect(
          dimsFor(CanvasPreset.cinematic, '720p'), (width: 1280, height: 536));
      expect(
          dimsFor(CanvasPreset.cinematic, '1080p'), (width: 1920, height: 804));
      expect(
          dimsFor(CanvasPreset.cinematic, '4K'), (width: 3840, height: 1606));
      expect(
          dimsFor(CanvasPreset.portrait34, '720p'), (width: 960, height: 1280));
      expect(dimsFor(CanvasPreset.portrait34, '1080p'),
          (width: 1440, height: 1920));
      expect(
          dimsFor(CanvasPreset.portrait34, '4K'), (width: 2880, height: 3840));
    });

    test('pre-existing presets keep their dimensions', () {
      expect(
          dimsFor(CanvasPreset.landscape, '720p'), (width: 1280, height: 720));
      expect(dimsFor(CanvasPreset.landscape, '1080p'),
          (width: 1920, height: 1080));
      expect(
          dimsFor(CanvasPreset.landscape, '4K'), (width: 3840, height: 2160));
      expect(
          dimsFor(CanvasPreset.portrait, '1080p'), (width: 1080, height: 1920));
      expect(dimsFor(CanvasPreset.classic43, '1080p'),
          (width: 1920, height: 1440));
      expect(
          dimsFor(CanvasPreset.square, '1080p'), (width: 1080, height: 1080));
      // Square keeps the short edge even at 4K (2160, not 3840).
      expect(dimsFor(CanvasPreset.square, '4K'), (width: 2160, height: 2160));
    });

    test('4:5 derives from the long edge (was 864x1920 at 1080p)', () {
      expect(dimsFor(CanvasPreset.portrait45, '720p'),
          (width: 1024, height: 1280));
      expect(dimsFor(CanvasPreset.portrait45, '1080p'),
          (width: 1536, height: 1920));
      expect(
          dimsFor(CanvasPreset.portrait45, '4K'), (width: 3072, height: 3840));
    });

    test('labels are short unique picker chips', () {
      final labels = CanvasPreset.values.map((preset) => preset.label);
      expect(labels.toSet(), hasLength(CanvasPreset.values.length));
      for (final label in labels) {
        expect(label.length, lessThanOrEqualTo(6), reason: label);
      }
      expect(labels, containsAll(['21:9', '2.39:1', '3:4']));
    });
  });
}
