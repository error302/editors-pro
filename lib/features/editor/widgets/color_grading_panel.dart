import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';

/// Phase E.16: Color grading panel with lift/gamma/gain wheels.
///
/// Professional color grading UI inspired by DaVinci Resolve:
/// - Three color wheels (Lift, Gamma, Gain) for shadows/midtones/highlights
/// - Each wheel adjusts hue (angle from center) and saturation (distance)
/// - Master slider for overall brightness per wheel
/// - Non-AI: pure CSS/canvas-based color math, no model inference
///
/// WIRED: applied by `color_grading::apply_color_grading` in the shared
/// preview/export pipeline as ASC CDL slope/offset/power per channel in
/// linear sRGB: `out = clamp((in * slope + offset) ^ power)` with
/// slope = 1 + gain, offset = lift, power = 1 / (1 + gamma) — all deltas
/// from neutral 0, matching the `preset.rs` parameter semantics. Wheel
/// masters/tints map onto the nine `lift_*`/`gamma_*`/`gain_*` engine
/// parameters with per-wheel scales (see `ColorGradeValues.toParameters`).
class ColorGradingPanel extends StatefulWidget {
  const ColorGradingPanel({
    required this.onChanged,
    super.key,
    this.initialValues = ColorGradeValues.neutral,
  });

  /// Called whenever any wheel value changes. See
  /// `ColorGradeValues.toParameters` for the exact engine ranges.
  final void Function(ColorGradeValues values) onChanged;

  /// Initial values for the three wheels. Defaults to neutral
  /// (no color shift, no brightness change).
  final ColorGradeValues initialValues;

  @override
  State<ColorGradingPanel> createState() => _ColorGradingPanelState();
}

class _ColorGradingPanelState extends State<ColorGradingPanel> {
  late ColorGradeValues _values;

  @override
  void initState() {
    super.initState();
    _values = widget.initialValues;
  }

  @override
  void didUpdateWidget(covariant ColorGradingPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialValues != oldWidget.initialValues &&
        _values == oldWidget.initialValues) {
      _values = widget.initialValues;
    }
  }

  void _update(ColorGradeValues newValues) {
    setState(() => _values = newValues);
    widget.onChanged(_values);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Color Grading',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: AppTheme.spacing4),
        Text(
          'Adjust shadows, midtones, and highlights independently.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.textSecondary,
              ),
        ),
        const SizedBox(height: AppTheme.spacing16),
        _ColorWheel(
          key: const ValueKey('grading-lift-wheel'),
          sliderKey: const ValueKey('grading-lift-master'),
          label: 'Lift',
          subtitle: 'Shadows',
          hue: _values.liftHue,
          saturation: _values.liftSaturation,
          master: _values.liftMaster,
          // Lift is an additive offset — the wheel color tints the
          // shadows. Hue 0 = red, 120 = green, 240 = blue.
          onHueChanged: (h) => _update(
            _values.copyWith(liftHue: h),
          ),
          onSaturationChanged: (s) => _update(
            _values.copyWith(liftSaturation: s),
          ),
          onMasterChanged: (m) => _update(
            _values.copyWith(liftMaster: m),
          ),
        ),
        const SizedBox(height: AppTheme.spacing16),
        _ColorWheel(
          key: const ValueKey('grading-gamma-wheel'),
          sliderKey: const ValueKey('grading-gamma-master'),
          label: 'Gamma',
          subtitle: 'Midtones',
          hue: _values.gammaHue,
          saturation: _values.gammaSaturation,
          master: _values.gammaMaster,
          onHueChanged: (h) => _update(
            _values.copyWith(gammaHue: h),
          ),
          onSaturationChanged: (s) => _update(
            _values.copyWith(gammaSaturation: s),
          ),
          onMasterChanged: (m) => _update(
            _values.copyWith(gammaMaster: m),
          ),
        ),
        const SizedBox(height: AppTheme.spacing16),
        _ColorWheel(
          key: const ValueKey('grading-gain-wheel'),
          sliderKey: const ValueKey('grading-gain-master'),
          label: 'Gain',
          subtitle: 'Highlights',
          hue: _values.gainHue,
          saturation: _values.gainSaturation,
          master: _values.gainMaster,
          onHueChanged: (h) => _update(
            _values.copyWith(gainHue: h),
          ),
          onSaturationChanged: (s) => _update(
            _values.copyWith(gainSaturation: s),
          ),
          onMasterChanged: (m) => _update(
            _values.copyWith(gainMaster: m),
          ),
        ),
        const SizedBox(height: AppTheme.spacing16),
        // Reset button
        Row(
          children: [
            TextButton.icon(
              onPressed: () => _update(ColorGradeValues.neutral),
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Reset'),
            ),
            const Spacer(),
            // Show a textual summary of the current values for debugging.
            Text(
              'L:${(_values.liftMaster * 100).round()}% '
              'G:${(_values.gammaMaster * 100).round()}% '
              'H:${(_values.gainMaster * 100).round()}%',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppTheme.textDisabled,
                    fontFamily: 'monospace',
                  ),
            ),
          ],
        ),
      ],
    );
  }
}

/// A single color wheel with hue/saturation dial and master slider.
class _ColorWheel extends StatelessWidget {
  const _ColorWheel({
    required this.label,
    required this.subtitle,
    required this.hue,
    required this.saturation,
    required this.master,
    required this.onHueChanged,
    required this.onSaturationChanged,
    required this.onMasterChanged,
    super.key,
    this.sliderKey,
  });
  final String label;
  final String subtitle;
  final double hue; // 0-360 degrees
  final double saturation; // 0.0-1.0
  final double master; // -1.0 to 1.0 (0 = neutral)
  final Key? sliderKey;
  final ValueChanged<double> onHueChanged;
  final ValueChanged<double> onSaturationChanged;
  final ValueChanged<double> onMasterChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        // Color wheel dial
        SizedBox(
          width: 80,
          height: 80,
          child: GestureDetector(
            onPanUpdate: (details) {
              // Convert the drag delta into hue/saturation changes.
              // Hue rotates around the center; saturation is the
              // distance from center.
              final dx = details.localPosition.dx - 40;
              final dy = details.localPosition.dy - 40;
              final distance = math.sqrt(dx * dx + dy * dy);
              final newSat = (distance / 40).clamp(0.0, 1.0);
              final newHue = (math.atan2(dy, dx) * 180 / math.pi + 360) % 360;
              onHueChanged(newHue);
              onSaturationChanged(newSat);
            },
            child: CustomPaint(
              painter: _ColorWheelPainter(
                hue: hue,
                saturation: saturation,
              ),
            ),
          ),
        ),
        const SizedBox(width: AppTheme.spacing16),
        // Label + master slider
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'Master',
                style: TextStyle(
                  fontSize: 11,
                  color: AppTheme.textDisabled,
                ),
              ),
              Slider(
                key: sliderKey,
                value: master,
                min: -1.0,
                max: 1.0,
                divisions: 200,
                label: '${(master * 100).round()}%',
                onChanged: onMasterChanged,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Paints a circular color wheel with a draggable indicator at the
/// current hue/saturation position.
class _ColorWheelPainter extends CustomPainter {
  _ColorWheelPainter({required this.hue, required this.saturation});
  final double hue;
  final double saturation;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    // Draw the hue ring as 360 segments.
    for (var i = 0; i < 360; i++) {
      final paint = Paint()
        ..color = HSLColor.fromAHSL(1.0, i.toDouble(), 1.0, 0.5).toColor()
        ..style = PaintingStyle.fill;
      final startAngle = (i - 90) * math.pi / 180;
      const sweepAngle = math.pi / 180;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweepAngle,
        true,
        paint,
      );
    }

    // Draw a darker center for the saturation gradient.
    canvas.drawCircle(
      center,
      radius * 0.7,
      Paint()..color = Colors.black.withValues(alpha: 0.6),
    );

    // Draw the position indicator (small circle at hue/saturation).
    final angle = (hue - 90) * math.pi / 180;
    final distance = saturation * radius;
    final indicatorPos = Offset(
      center.dx + distance * math.cos(angle),
      center.dy + distance * math.sin(angle),
    );
    canvas.drawCircle(
      indicatorPos,
      6,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill
        ..strokeWidth = 2,
    );
    canvas.drawCircle(
      indicatorPos,
      6,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant _ColorWheelPainter oldDelegate) {
    return oldDelegate.hue != hue || oldDelegate.saturation != saturation;
  }
}

/// Phase E.16: color grading values for the three wheels.
///
/// Each wheel has:
/// - `hue` (0-360 degrees): the color tint direction.
/// - `saturation` (0.0-1.0): how strong the tint is (0 = no tint).
/// - `master` (-1.0 to 1.0): overall brightness adjustment for this
///   tonal range (0 = neutral, +1 = +1 stop, -1 = -1 stop).
@immutable
class ColorGradeValues {
  const ColorGradeValues({
    this.liftHue = 0,
    this.liftSaturation = 0,
    this.liftMaster = 0,
    this.gammaHue = 0,
    this.gammaSaturation = 0,
    this.gammaMaster = 0,
    this.gainHue = 0,
    this.gainSaturation = 0,
    this.gainMaster = 0,
  });
  final double liftHue;
  final double liftSaturation;
  final double liftMaster;
  final double gammaHue;
  final double gammaSaturation;
  final double gammaMaster;
  final double gainHue;
  final double gainSaturation;
  final double gainMaster;

  static const neutral = ColorGradeValues();

  ColorGradeValues copyWith({
    double? liftHue,
    double? liftSaturation,
    double? liftMaster,
    double? gammaHue,
    double? gammaSaturation,
    double? gammaMaster,
    double? gainHue,
    double? gainSaturation,
    double? gainMaster,
  }) {
    return ColorGradeValues(
      liftHue: liftHue ?? this.liftHue,
      liftSaturation: liftSaturation ?? this.liftSaturation,
      liftMaster: liftMaster ?? this.liftMaster,
      gammaHue: gammaHue ?? this.gammaHue,
      gammaSaturation: gammaSaturation ?? this.gammaSaturation,
      gammaMaster: gammaMaster ?? this.gammaMaster,
      gainHue: gainHue ?? this.gainHue,
      gainSaturation: gainSaturation ?? this.gainSaturation,
      gainMaster: gainMaster ?? this.gainMaster,
    );
  }

  // Per-wheel scales mapping the UI's unit master/tint space onto the
  // engine's delta ranges (lift ±0.375 of ±0.5, gamma ±0.675 of
  // [-0.9, 1.5], gain ±0.9 of [-0.9, 3.0]); see
  // `engine/src/effects/color_grading.rs`.
  static const _liftMasterScale = 0.25;
  static const _liftTintScale = 0.25;
  static const _gammaMasterScale = 0.45;
  static const _gammaTintScale = 0.45;
  static const _gainMasterScale = 0.6;
  static const _gainTintScale = 0.6;

  /// Convert the wheel values to per-channel engine deltas for each tonal
  /// range: `lift` offsets, `gamma` deltas, `gain` deltas.
  Map<String, List<double>> toRgbOffsets() {
    return {
      'lift': _wheelOffsets(
          liftHue, liftSaturation, liftMaster, _liftMasterScale, _liftTintScale),
      'gamma': _wheelOffsets(gammaHue, gammaSaturation, gammaMaster,
          _gammaMasterScale, _gammaTintScale),
      'gain': _wheelOffsets(
          gainHue, gainSaturation, gainMaster, _gainMasterScale, _gainTintScale),
    };
  }

  /// HSL (lightness fixed at 0.5) → RGB in unquantized doubles. Going
  /// through `Color` would round to 8-bit (128/255 ≠ 0.5) and break the
  /// neutral-is-exactly-zero invariant the engine relies on.
  static List<double> _hslToRgb(double hue, double saturation) {
    final h = ((hue % 360) + 360) % 360;
    final c = saturation; // (1 - |2*0.5 - 1|) * saturation
    final x = c * (1 - (((h / 60) % 2) - 1).abs());
    final m = 0.5 - c / 2;
    final (r, g, b) = switch (h) {
      < 60 => (c, x, 0.0),
      < 120 => (x, c, 0.0),
      < 180 => (0.0, c, x),
      < 240 => (0.0, x, c),
      < 300 => (x, 0.0, c),
      _ => (c, 0.0, x),
    };
    return [r + m, g + m, b + m];
  }

  /// RGB → (hue, saturation) in unquantized doubles (inverse of [_hslToRgb]
  /// for lightness-0.5 inputs).
  static ({double hue, double saturation}) _rgbToHsl(List<double> rgb) {
    final maxV = rgb.reduce(math.max);
    final minV = rgb.reduce(math.min);
    final delta = maxV - minV;
    if (delta == 0) return (hue: 0.0, saturation: 0.0);
    final lightness = (maxV + minV) / 2;
    final saturation = delta / (1 - (2 * lightness - 1).abs());
    final double hue;
    if (maxV == rgb[0]) {
      hue = 60 * (((rgb[1] - rgb[2]) / delta) % 6);
    } else if (maxV == rgb[1]) {
      hue = 60 * ((rgb[2] - rgb[0]) / delta + 2);
    } else {
      hue = 60 * ((rgb[0] - rgb[1]) / delta + 4);
    }
    return (hue: ((hue % 360) + 360) % 360, saturation: saturation.clamp(0.0, 1.0).toDouble());
  }

  static List<double> _wheelOffsets(
    double hue,
    double saturation,
    double master,
    double masterScale,
    double tintScale,
  ) {
    final rgb = _hslToRgb(hue, saturation);
    double channel(double v) => (v - 0.5) * tintScale + master * masterScale;
    return [channel(rgb[0]), channel(rgb[1]), channel(rgb[2])];
  }

  /// Inverse of [_wheelOffsets]: recover hue/saturation/master from
  /// per-channel deltas. The mean delta is the master (HSL tints at
  /// lightness 0.5 have zero-mean channel deviations); the deviations
  /// map back through RGB→HSL. Wheel-originated values round-trip
  /// exactly; arbitrary saved triples outside the lightness-0.5 wheel
  /// subspace are projected onto it (closest hue/saturation).
  static ({double hue, double saturation, double master}) _wheelFromOffsets(
    List<double> offsets,
    double masterScale,
    double tintScale,
  ) {
    final mean = (offsets[0] + offsets[1] + offsets[2]) / 3;
    final master = (mean / masterScale).clamp(-1.0, 1.0).toDouble();
    final tint = [
      for (final v in offsets) ((v - mean) / tintScale + 0.5).clamp(0.0, 1.0).toDouble(),
    ];
    if (tint.every((v) => (v - 0.5).abs() < 1e-9)) {
      return (hue: 0.0, saturation: 0.0, master: master);
    }
    final hsl = _rgbToHsl(tint);
    return (hue: hsl.hue, saturation: hsl.saturation, master: master);
  }

  /// Hydrate from a saved effect's parameters (engine parameter names).
  factory ColorGradeValues.fromParameters(Map<String, double> parameters) {
    double pick(String name, double min, double max) =>
        (parameters[name] ?? 0.0).clamp(min, max).toDouble();
    List<double> wheel(String prefix, double min, double max) => [
          pick('${prefix}_r', min, max),
          pick('${prefix}_g', min, max),
          pick('${prefix}_b', min, max),
        ];
    final lift = _wheelFromOffsets(
        wheel('lift', -0.5, 0.5), _liftMasterScale, _liftTintScale);
    final gamma = _wheelFromOffsets(
        wheel('gamma', -0.9, 1.5), _gammaMasterScale, _gammaTintScale);
    final gain = _wheelFromOffsets(
        wheel('gain', -0.9, 3.0), _gainMasterScale, _gainTintScale);
    return ColorGradeValues(
      liftHue: lift.hue,
      liftSaturation: lift.saturation,
      liftMaster: lift.master,
      gammaHue: gamma.hue,
      gammaSaturation: gamma.saturation,
      gammaMaster: gamma.master,
      gainHue: gain.hue,
      gainSaturation: gain.saturation,
      gainMaster: gain.master,
    );
  }

  /// Parameters to persist on the effect, keyed by engine parameter name.
  Map<String, double> toParameters() {
    final offsets = toRgbOffsets();
    double clamped(List<double> rgb, int channel, double min, double max) =>
        rgb[channel].clamp(min, max).toDouble();
    return {
      'lift_r': clamped(offsets['lift']!, 0, -0.5, 0.5),
      'lift_g': clamped(offsets['lift']!, 1, -0.5, 0.5),
      'lift_b': clamped(offsets['lift']!, 2, -0.5, 0.5),
      'gamma_r': clamped(offsets['gamma']!, 0, -0.9, 1.5),
      'gamma_g': clamped(offsets['gamma']!, 1, -0.9, 1.5),
      'gamma_b': clamped(offsets['gamma']!, 2, -0.9, 1.5),
      'gain_r': clamped(offsets['gain']!, 0, -0.9, 3.0),
      'gain_g': clamped(offsets['gain']!, 1, -0.9, 3.0),
      'gain_b': clamped(offsets['gain']!, 2, -0.9, 3.0),
    };
  }

  @override
  bool operator ==(Object other) =>
      other is ColorGradeValues &&
      other.liftHue == liftHue &&
      other.liftSaturation == liftSaturation &&
      other.liftMaster == liftMaster &&
      other.gammaHue == gammaHue &&
      other.gammaSaturation == gammaSaturation &&
      other.gammaMaster == gammaMaster &&
      other.gainHue == gainHue &&
      other.gainSaturation == gainSaturation &&
      other.gainMaster == gainMaster;

  @override
  int get hashCode => Object.hash(
        liftHue,
        liftSaturation,
        liftMaster,
        gammaHue,
        gammaSaturation,
        gammaMaster,
        gainHue,
        gainSaturation,
        gainMaster,
      );
}
