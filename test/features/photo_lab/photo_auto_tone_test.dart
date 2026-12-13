import 'dart:typed_data';

import 'package:editors_pro/features/photo_lab/data/photo_auto_tone.dart';
import 'package:editors_pro/features/photo_lab/data/photo_histogram.dart';
import 'package:editors_pro/features/photo_lab/data/photo_recipe.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds a histogram around one luma series; the RGB channels are unused
/// by auto-tone and stay zeroed.
PhotoHistogram histogramOf(Int32List luma, {int? sampledCount}) {
  final zeros = Int32List(luma.length);
  return PhotoHistogram(
    luma: luma,
    red: zeros,
    green: zeros,
    blue: zeros,
    sampledCount:
        sampledCount ?? luma.fold<int>(0, (sum, count) => sum + count),
  );
}

/// Sparse 128-bin luma histogram from `bin -> count` entries.
PhotoHistogram histogramFromBins(Map<int, int> bins) {
  final luma = Int32List(photoHistogramBins);
  bins.forEach((bin, count) => luma[bin] = count);
  return histogramOf(luma);
}

/// [PhotoAutoTone] has no `==`, so compare every field explicitly.
void expectSameTone(PhotoAutoTone actual, PhotoAutoTone expected) {
  expect(actual.exposure, expected.exposure);
  expect(actual.contrast, expected.contrast);
  expect(actual.highlights, expected.highlights);
  expect(actual.shadows, expected.shadows);
  expect(actual.whites, expected.whites);
  expect(actual.blacks, expected.blacks);
}

void main() {
  group('PhotoRecipe.hasEdits', () {
    test('a default recipe has no edits', () {
      expect(const PhotoRecipe().hasEdits, isFalse);
    });

    test('each single adjustment marks the recipe edited', () {
      final edited = <String, PhotoRecipe>{
        'exposure': const PhotoRecipe().copyWith(exposure: 0.2),
        'crop': const PhotoRecipe().copyWith(crop: const PhotoCrop(left: 0.1)),
        'quarter turns': const PhotoRecipe().copyWith(quarterTurns: 1),
        'mono': const PhotoRecipe().copyWith(monoEnabled: true),
        'sharpen': const PhotoRecipe().copyWith(sharpenAmount: 0.4),
        'temp': const PhotoRecipe().copyWith(temp: 0.3),
        'mask': const PhotoRecipe().copyWith(
          masks: [const PhotoMask(shape: PhotoMaskShape.radial)],
        ),
        'grading': const PhotoRecipe().copyWith(gradingShadows: [0.1, 0, 0]),
      };
      edited.forEach((label, recipe) {
        expect(recipe.hasEdits, isTrue, reason: label);
      });
    });

    test('copying the default values leaves the recipe unedited', () {
      final copy = const PhotoRecipe().copyWith(
        exposure: 0,
        quarterTurns: 0,
        monoEnabled: false,
        masks: const [],
      );
      expect(copy.hasEdits, isFalse);
    });

    test('JSON round-trip preserves the edited state', () {
      final edited = const PhotoRecipe().copyWith(
        exposure: 0.2,
        crop: const PhotoCrop(left: 0.1, width: 0.9),
        masks: [const PhotoMask(shape: PhotoMaskShape.linear)],
      );
      final restored = PhotoRecipe.fromJson(edited.toJson());
      expect(restored.hasEdits, isTrue);
    });
  });

  group('computePhotoAutoTone', () {
    test('dark low-contrast histogram lifts exposure and contrast', () {
      final bins = <int, int>{
        20: 100,
        21: 100,
        22: 100,
        23: 100,
        24: 100,
      };
      final tone = computePhotoAutoTone(histogramFromBins(bins));

      expect(tone.exposure, greaterThan(0));
      expect(tone.exposure, inInclusiveRange(-1.2, 1.2));
      expect(tone.contrast, greaterThan(0));
      expect(tone.contrast, inInclusiveRange(-1, 1));
      for (final value in [tone.highlights, tone.shadows, tone.blacks]) {
        expect(value.isFinite, isTrue);
        expect(value, inInclusiveRange(-1, 1));
      }
      expect(tone.whites.isFinite, isTrue);
      expect(tone.whites, greaterThanOrEqualTo(0));
      expect(tone.whites, inInclusiveRange(0, 1));
    });

    test('well-spread histogram keeps exposure modest and contrast off', () {
      final bins = <int, int>{};
      for (var bin = 0; bin < photoHistogramBins; bin++) {
        final nearEdge = bin < 2 || bin >= photoHistogramBins - 2;
        bins[bin] = nearEdge ? 40 : 100;
      }

      final tone = computePhotoAutoTone(histogramFromBins(bins));

      expect(tone.exposure.abs(), lessThanOrEqualTo(0.4));
      expect(tone.contrast, 0);
    });

    test('clipped highlights pull the highlight control down', () {
      final bins = <int, int>{
        for (var bin = 100; bin < 120; bin++) bin: 50,
        126: 400,
        127: 600,
      };
      final tone = computePhotoAutoTone(histogramFromBins(bins));

      expect(tone.highlights, lessThan(0));
      expect(tone.highlights, greaterThanOrEqualTo(-1));
    });

    test('empty and all-zero histograms are neutral', () {
      expect(
        computePhotoAutoTone(histogramOf(Int32List(0))).isNeutral,
        isTrue,
      );
      expect(
        computePhotoAutoTone(
          histogramOf(Int32List(photoHistogramBins), sampledCount: 0),
        ).isNeutral,
        isTrue,
      );
      expect(
        computePhotoAutoTone(
          histogramOf(Int32List(photoHistogramBins), sampledCount: 500),
        ).isNeutral,
        isTrue,
      );
    });

    test('applyTo changes only the six tone fields', () {
      const base = PhotoRecipe(
        crop: PhotoCrop(left: 0.1, top: 0.05, width: 0.8, height: 0.9),
        quarterTurns: 1,
        masks: [PhotoMask(shape: PhotoMaskShape.radial)],
        curves: PhotoCurves(
          master: [
            PhotoCurvePoint(0, 0),
            PhotoCurvePoint(0.5, 0.7),
            PhotoCurvePoint(1, 1),
          ],
        ),
        hsl: PhotoHsl(hue: [30, 0, 0, 0, 0, 0, 0, 0]),
        sharpenAmount: 0.4,
        monoEnabled: true,
        exposure: 0.1,
        contrast: 0.2,
      );
      const tone = PhotoAutoTone(
        exposure: 0.3,
        contrast: -0.1,
        highlights: 0.2,
        shadows: -0.2,
        whites: 0.25,
        blacks: -0.3,
      );

      final result = tone.applyTo(base);

      expect(result.exposure, tone.exposure);
      expect(result.contrast, tone.contrast);
      expect(result.highlights, tone.highlights);
      expect(result.shadows, tone.shadows);
      expect(result.whites, tone.whites);
      expect(result.blacks, tone.blacks);
      expect(result.crop.toJson(), base.crop.toJson());
      expect(result.quarterTurns, base.quarterTurns);
      expect(result.masks.single.toJson(), base.masks.single.toJson());
      expect(result.curves.toJson(), base.curves.toJson());
      expect(result.hsl.toJson(), base.hsl.toJson());
      expect(result.sharpenAmount, base.sharpenAmount);
      expect(result.monoEnabled, base.monoEnabled);
    });

    test('repeated runs produce identical values', () {
      final histogram = histogramFromBins({10: 30, 60: 200, 127: 70});

      final first = computePhotoAutoTone(histogram);
      final second = computePhotoAutoTone(histogram);

      expectSameTone(first, second);
    });
  });

  group('computePhotoAutoToneFromLuma', () {
    test('zero sampled count is neutral', () {
      final luma = Int32List(photoHistogramBins)..[60] = 100;

      expect(computePhotoAutoToneFromLuma(luma, 0).isNeutral, isTrue);
    });

    test('matches computePhotoAutoTone for the equivalent histogram', () {
      final luma = Int32List(photoHistogramBins)
        ..[30] = 80
        ..[40] = 120
        ..[100] = 60
        ..[127] = 20;

      final fromLuma = computePhotoAutoToneFromLuma(luma, 280);
      final fromHistogram = computePhotoAutoTone(histogramOf(luma));

      expectSameTone(fromLuma, fromHistogram);
    });
  });
}
