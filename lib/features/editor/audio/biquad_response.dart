import 'dart:math' as math;

/// Biquad coefficients and their magnitude response.
///
/// The formulas mirror the engine's `BiquadCoeffs` (RBJ Audio EQ Cookbook) in
/// `engine/src/audio/effects.rs`, so the EQ graph shows the same response the
/// audio path actually applies instead of a decorative approximation.
class BiquadCoefficients {
  const BiquadCoefficients({
    required this.b0,
    required this.b1,
    required this.b2,
    required this.a1,
    required this.a2,
  });

  final double b0;
  final double b1;
  final double b2;
  final double a1;
  final double a2;

  /// Peaking EQ filter (boost or cut at center frequency).
  factory BiquadCoefficients.peaking(
    double frequency,
    double sampleRate,
    double gainDb,
    double q,
  ) {
    final a = math.pow(10.0, gainDb / 40.0).toDouble();
    final w0 = 2.0 * math.pi * frequency / sampleRate;
    final cosW0 = math.cos(w0);
    final sinW0 = math.sin(w0);
    final alpha = sinW0 / (2.0 * q);

    final b0 = 1.0 + alpha * a;
    final b1 = -2.0 * cosW0;
    final b2 = 1.0 - alpha * a;
    final a0 = 1.0 + alpha / a;
    final a1 = -2.0 * cosW0;
    final a2 = 1.0 - alpha / a;
    return BiquadCoefficients(
      b0: b0 / a0,
      b1: b1 / a0,
      b2: b2 / a0,
      a1: a1 / a0,
      a2: a2 / a0,
    );
  }

  /// High-pass filter (Butterworth default: Q = 0.707).
  factory BiquadCoefficients.highPass(
    double frequency,
    double sampleRate,
    double q,
  ) {
    final w0 = 2.0 * math.pi * frequency / sampleRate;
    final cosW0 = math.cos(w0);
    final sinW0 = math.sin(w0);
    final alpha = sinW0 / (2.0 * q);

    final b0 = (1.0 + cosW0) / 2.0;
    final b1 = -(1.0 + cosW0);
    final b2 = (1.0 + cosW0) / 2.0;
    final a0 = 1.0 + alpha;
    final a1 = -2.0 * cosW0;
    final a2 = 1.0 - alpha;
    return BiquadCoefficients(
      b0: b0 / a0,
      b1: b1 / a0,
      b2: b2 / a0,
      a1: a1 / a0,
      a2: a2 / a0,
    );
  }

  /// Low-pass filter (Butterworth default: Q = 0.707).
  factory BiquadCoefficients.lowPass(
    double frequency,
    double sampleRate,
    double q,
  ) {
    final w0 = 2.0 * math.pi * frequency / sampleRate;
    final cosW0 = math.cos(w0);
    final sinW0 = math.sin(w0);
    final alpha = sinW0 / (2.0 * q);

    final b0 = (1.0 - cosW0) / 2.0;
    final b1 = 1.0 - cosW0;
    final b2 = (1.0 - cosW0) / 2.0;
    final a0 = 1.0 + alpha;
    final a1 = -2.0 * cosW0;
    final a2 = 1.0 - alpha;
    return BiquadCoefficients(
      b0: b0 / a0,
      b1: b1 / a0,
      b2: b2 / a0,
      a1: a1 / a0,
      a2: a2 / a0,
    );
  }

  /// |H(e^{jω})| in dB at [frequency].
  double magnitudeDbAt(double frequency, double sampleRate) {
    final w = 2.0 * math.pi * frequency / sampleRate;
    final cosW = math.cos(w);
    final sinW = math.sin(w);
    final cos2W = math.cos(2 * w);
    final sin2W = math.sin(2 * w);

    final numeratorReal = b0 + b1 * cosW + b2 * cos2W;
    final numeratorImag = -(b1 * sinW + b2 * sin2W);
    final denominatorReal = 1.0 + a1 * cosW + a2 * cos2W;
    final denominatorImag = -(a1 * sinW + a2 * sin2W);

    final numerator =
        math.sqrt(numeratorReal * numeratorReal + numeratorImag * numeratorImag);
    final denominator = math
        .sqrt(denominatorReal * denominatorReal + denominatorImag * denominatorImag);
    if (denominator == 0 || numerator == 0) return -120;
    return 20.0 * math.log(numerator / denominator) / math.ln10;
  }
}

/// Combined response (dB) of a cascade of biquads at [frequency].
double cascadeResponseDb(
  List<BiquadCoefficients> cascade,
  double frequency,
  double sampleRate,
) {
  var total = 0.0;
  for (final filter in cascade) {
    total += filter.magnitudeDbAt(frequency, sampleRate);
  }
  return total;
}
