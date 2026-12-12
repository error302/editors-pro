import 'dart:typed_data';

/// Bins per histogram channel. 128 bins (one per two 8-bit values)
/// keeps the Lightroom-style RGB overlays readable at preview width
/// while halving the per-bin noise of a 256-bin plot.
const photoHistogramBins = 128;

/// Upper bound on pixels sampled per histogram. Preview frames are
/// already thumbnail-sized, but a full-resolution preview on a large
/// canvas must stay cheap: sampling strides to at most ~65k pixels
/// (a 256x256 area), which is plenty for a display histogram and
/// keeps the walk under a millisecond.
const photoHistogramMaxSamples = 65536;

/// Luma + per-channel counts over [sampledCount] stride-sampled
/// pixels, each list of length [photoHistogramBins].
class PhotoHistogram {
  const PhotoHistogram({
    required this.luma,
    required this.red,
    required this.green,
    required this.blue,
    required this.sampledCount,
  });

  final Int32List luma;
  final Int32List red;
  final Int32List green;
  final Int32List blue;
  final int sampledCount;

  /// Largest count in any bin across all four series; 0 for an empty
  /// histogram. Painters normalize against this so the channels
  /// share one scale (like Lightroom's overlapping RGB display).
  int get peak {
    var result = 0;
    for (final series in [luma, red, green, blue]) {
      for (final count in series) {
        if (count > result) result = count;
      }
    }
    return result;
  }
}

/// Computes a [PhotoHistogram] from raw RGBA bytes (the layout
/// `ui.Image.toByteData(format: ImageByteFormat.rawRgba)` returns):
/// 4 bytes per pixel, row-major, length `width * height * 4`.
///
/// Luma uses Rec.601 weights on the encoded values
/// (`(299R + 587G + 114B) / 1000`), matching how the preview looks
/// rather than linear light. Alpha is ignored. Malformed input
/// (wrong length, non-positive dimensions) yields an empty
/// histogram instead of throwing, so a decode glitch in the editor
/// degrades to "no histogram" rather than a crash.
PhotoHistogram computePhotoHistogram(
  Uint8List rgba, {
  required int width,
  required int height,
}) {
  final luma = Int32List(photoHistogramBins);
  final red = Int32List(photoHistogramBins);
  final green = Int32List(photoHistogramBins);
  final blue = Int32List(photoHistogramBins);
  if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
    return PhotoHistogram(
      luma: luma,
      red: red,
      green: green,
      blue: blue,
      sampledCount: 0,
    );
  }
  final total = width * height;
  final stride = (total / photoHistogramMaxSamples).ceil().clamp(1, total);
  var sampled = 0;
  for (var pixel = 0; pixel < total; pixel += stride) {
    final offset = pixel * 4;
    final r = rgba[offset];
    final g = rgba[offset + 1];
    final b = rgba[offset + 2];
    final lumaValue = (299 * r + 587 * g + 114 * b) ~/ 1000;
    luma[lumaValue >> 1]++;
    red[r >> 1]++;
    green[g >> 1]++;
    blue[b >> 1]++;
    sampled++;
  }
  return PhotoHistogram(
    luma: luma,
    red: red,
    green: green,
    blue: blue,
    sampledCount: sampled,
  );
}
