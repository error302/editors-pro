import 'package:editors_pro/features/editor/audio/biquad_response.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const sampleRate = 48000.0;

  test('peaking filter has its gain at the center frequency', () {
    final boost =
        BiquadCoefficients.peaking(1000, sampleRate, 6.0, 1.0);
    expect(boost.magnitudeDbAt(1000, sampleRate), closeTo(6.0, 0.05));

    final cut = BiquadCoefficients.peaking(1000, sampleRate, -6.0, 1.0);
    expect(cut.magnitudeDbAt(1000, sampleRate), closeTo(-6.0, 0.05));
  });

  test('peaking filter is close to unity far from the center', () {
    final filter = BiquadCoefficients.peaking(1000, sampleRate, 9.0, 1.0);
    expect(filter.magnitudeDbAt(50, sampleRate), closeTo(0, 0.05));
    expect(filter.magnitudeDbAt(16000, sampleRate), closeTo(0, 0.05));
  });

  test('high-pass is -3 dB at cutoff and steeper below', () {
    final filter =
        BiquadCoefficients.highPass(200, sampleRate, 0.707);
    expect(filter.magnitudeDbAt(200, sampleRate), closeTo(-3.01, 0.1));
    expect(filter.magnitudeDbAt(50, sampleRate), lessThan(-12));
    expect(filter.magnitudeDbAt(8000, sampleRate), closeTo(0, 0.2));
  });

  test('low-pass is -3 dB at cutoff and steeper above', () {
    final filter = BiquadCoefficients.lowPass(8000, sampleRate, 0.707);
    expect(filter.magnitudeDbAt(8000, sampleRate), closeTo(-3.01, 0.1));
    expect(filter.magnitudeDbAt(20000, sampleRate), lessThan(-8));
    expect(filter.magnitudeDbAt(100, sampleRate), closeTo(0, 0.2));
  });

  test('cascade sums the individual responses in dB', () {
    final a = BiquadCoefficients.peaking(1000, sampleRate, 6.0, 1.0);
    final b = BiquadCoefficients.peaking(2000, sampleRate, 6.0, 1.0);
    final combined = cascadeResponseDb([a, b], 1000, sampleRate);
    final expected = a.magnitudeDbAt(1000, sampleRate) +
        b.magnitudeDbAt(1000, sampleRate);
    expect(combined, closeTo(expected, 1e-9));
  });
}
