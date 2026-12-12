import 'dart:typed_data';

import 'package:editors_pro/features/photo_lab/data/photo_histogram.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List solidFrame(int r, int g, int b, {int pixels = 400}) {
  final bytes = Uint8List(pixels * 4);
  for (var i = 0; i < pixels; i++) {
    bytes[i * 4] = r;
    bytes[i * 4 + 1] = g;
    bytes[i * 4 + 2] = b;
    bytes[i * 4 + 3] = 255;
  }
  return bytes;
}

int peakBin(Int32List bins) {
  var best = 0;
  var bestCount = -1;
  for (var i = 0; i < bins.length; i++) {
    if (bins[i] > bestCount) {
      bestCount = bins[i];
      best = i;
    }
  }
  return best;
}

void main() {
  test('black frame peaks in bin 0 on every channel', () {
    final histogram =
        computePhotoHistogram(solidFrame(0, 0, 0), width: 20, height: 20);
    for (final series in [
      histogram.luma,
      histogram.red,
      histogram.green,
      histogram.blue,
    ]) {
      expect(series.length, photoHistogramBins);
      expect(peakBin(series), 0);
      expect(series[0], 400);
    }
    expect(histogram.sampledCount, 400);
    expect(histogram.peak, 400);
  });

  test('white frame peaks in the last bin', () {
    final histogram =
        computePhotoHistogram(solidFrame(255, 255, 255), width: 20, height: 20);
    const last = photoHistogramBins - 1;
    for (final series in [
      histogram.luma,
      histogram.red,
      histogram.green,
      histogram.blue,
    ]) {
      expect(peakBin(series), last);
      expect(series[last], 400);
    }
  });

  test('mid-grey peaks in the middle bin', () {
    final histogram =
        computePhotoHistogram(solidFrame(128, 128, 128), width: 20, height: 20);
    // 128 >> 1 = 64, the centre of 128 bins.
    for (final series in [
      histogram.luma,
      histogram.red,
      histogram.green,
      histogram.blue,
    ]) {
      expect(peakBin(series), 64);
      expect(series[64], 400);
    }
  });

  test('pure red peaks only in the red channel', () {
    final histogram =
        computePhotoHistogram(solidFrame(255, 0, 0), width: 20, height: 20);
    expect(peakBin(histogram.red), photoHistogramBins - 1);
    expect(histogram.red[photoHistogramBins - 1], 400);
    expect(peakBin(histogram.green), 0);
    expect(peakBin(histogram.blue), 0);
    // Rec.601 luma of pure red is 76 -> bin 38.
    expect(peakBin(histogram.luma), 38);
  });

  test('large frames are stride-sampled to the cap', () {
    // 512x512 = 262144 pixels sampled down to <= 65536.
    final histogram = computePhotoHistogram(
      solidFrame(90, 90, 90, pixels: 512 * 512),
      width: 512,
      height: 512,
    );
    expect(histogram.sampledCount, lessThanOrEqualTo(photoHistogramMaxSamples));
    expect(histogram.sampledCount, greaterThan(photoHistogramMaxSamples ~/ 2));
  });

  test('malformed input yields an honest empty histogram', () {
    final histogram =
        computePhotoHistogram(Uint8List(8), width: 20, height: 20);
    expect(histogram.sampledCount, 0);
    expect(histogram.peak, 0);
    final zero = computePhotoHistogram(Uint8List(0), width: 0, height: 0);
    expect(zero.sampledCount, 0);
  });
}
