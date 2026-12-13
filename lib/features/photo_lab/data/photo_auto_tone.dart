import 'dart:math' as math;
import 'dart:typed_data';

import 'photo_histogram.dart';
import 'photo_recipe.dart';

/// A measured tone correction for the current photo: exposure in stops
/// (-1.2..1.2) plus the same -1..1 highlight/shadow/white/black controls
/// the Adjust panel exposes.
///
/// This is deliberately *not* a generative or cloud suggestion. It reads
/// the original photo's luma histogram, finds robust black/mid/white
/// points (0.5%, 50%, 99.5% percentiles) and proposes the smallest
/// correction that uses the available range. Applying it preserves the
/// photo's crop, geometry, masks, retouching, colour grade and detail
/// settings; only the six tone fields change, and the result goes
/// through the normal undo history.
class PhotoAutoTone {
  const PhotoAutoTone({
    this.exposure = 0,
    this.contrast = 0,
    this.highlights = 0,
    this.shadows = 0,
    this.whites = 0,
    this.blacks = 0,
  });

  final double exposure;
  final double contrast;
  final double highlights;
  final double shadows;
  final double whites;
  final double blacks;

  bool get isNeutral =>
      exposure.abs() < 0.0005 &&
      contrast.abs() < 0.0005 &&
      highlights.abs() < 0.0005 &&
      shadows.abs() < 0.0005 &&
      whites.abs() < 0.0005 &&
      blacks.abs() < 0.0005;

  /// Applies the tone correction to [base] and leaves every image-specific
  /// field (crop, geometry, masks, clone spots, curves, HSL, detail,
  /// B&W and grading) untouched.
  PhotoRecipe applyTo(PhotoRecipe base) => base.copyWith(
        exposure: exposure,
        contrast: contrast,
        highlights: highlights,
        shadows: shadows,
        whites: whites,
        blacks: blacks,
      );
}

/// Computes the auto-tone correction from a luma histogram.
///
/// Empty or unreadable histograms return a neutral correction instead of
/// guessing. The thresholds come from conventional display-referred
/// targets: mid-grey at 0.46, a 0.03..0.96 usable range, and clipping
/// fractions above 0.1% treated as real highlight/shadow loss.
PhotoAutoTone computePhotoAutoTone(PhotoHistogram histogram) {
  final counts = histogram.luma;
  if (counts.isEmpty) return const PhotoAutoTone();
  var total = 0;
  for (final count in counts) {
    total += count;
  }
  if (total <= 0) return const PhotoAutoTone();

  double percentile(double fraction) {
    final target = (fraction * (total - 1)).round();
    var seen = 0;
    for (var bin = 0; bin < counts.length; bin++) {
      seen += counts[bin];
      if (seen > target) return (bin + 0.5) / counts.length;
    }
    return (counts.length - 0.5) / counts.length;
  }

  double clippedFraction({required bool shadows}) {
    var clipped = 0;
    if (shadows) {
      for (var bin = 0; bin < 2 && bin < counts.length; bin++) {
        clipped += counts[bin];
      }
    } else {
      for (var bin = math.max(0, counts.length - 2);
          bin < counts.length;
          bin++) {
        clipped += counts[bin];
      }
    }
    return clipped / total;
  }

  final median = percentile(0.5);
  final blackPoint = percentile(0.005);
  final whitePoint = percentile(0.995);
  final range = (whitePoint - blackPoint).clamp(0.0, 1.0);
  final shadowClip = clippedFraction(shadows: true);
  final highlightClip = clippedFraction(shadows: false);

  // Expo: bring mid-grey toward 0.46, limited to 1.2 stops so a badly
  // exposed frame is improved rather than exploded.
  final exposure =
      (math.log(0.46 / math.max(median, 0.02)) / math.ln2).clamp(-1.2, 1.2);

  // Contrast: only lift a genuinely flat histogram; never flatten a
  // photograph that already uses its range.
  final contrast = range < 0.62 ? ((0.62 - range) * 0.9).clamp(0.0, 0.28) : 0.0;

  // Clipped highlights are pulled back; otherwise open a dark white
  // point. The engine's +whites pushes near-whites up, -blacks crushes
  // near-blacks, so these expand contrast at the ends.
  final highlights = highlightClip > 0.001
      ? -(highlightClip * 10).clamp(0.0, 0.5)
      : (whitePoint < 0.8 ? (0.9 - whitePoint) * 0.5 : 0.0);
  final whites =
      whitePoint < 0.9 ? ((0.95 - whitePoint) * 1.2).clamp(0.0, 0.4) : 0.0;
  final shadows = shadowClip > 0.001
      ? (shadowClip * 10).clamp(0.0, 0.5)
      : (blackPoint > 0.2 ? -((blackPoint - 0.2) * 1.0).clamp(0.0, 0.2) : 0.0);
  final blacks =
      blackPoint > 0.04 ? -((blackPoint - 0.04) * 1.5).clamp(0.0, 0.4) : 0.0;

  return PhotoAutoTone(
    exposure: _clean(exposure),
    contrast: _clean(contrast),
    highlights: _clean(highlights),
    shadows: _clean(shadows),
    whites: _clean(whites),
    blacks: _clean(blacks),
  );
}

double _clean(double value) => (value * 1000).roundToDouble() / 1000;

/// Convenience for callers that only have raw luma counts (e.g. a
/// histogram decoded from an older saved preview).
PhotoAutoTone computePhotoAutoToneFromLuma(Int32List luma, int sampledCount) {
  if (sampledCount <= 0) return const PhotoAutoTone();
  return computePhotoAutoTone(PhotoHistogram(
    luma: luma,
    red: Int32List(luma.length),
    green: Int32List(luma.length),
    blue: Int32List(luma.length),
    sampledCount: sampledCount,
  ));
}
