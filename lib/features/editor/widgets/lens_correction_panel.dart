import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';

/// Built-in lens profile, mirroring `engine/src/effects/lens_correction.rs`
/// (`builtin_profiles`). Selecting one writes its K1/K2/K3/P1/P2, chromatic
/// aberration offsets and vignette values onto the effect's parameters.
@immutable
class LensProfilePreset {
  const LensProfilePreset({
    required this.id,
    required this.label,
    required this.values,
  });

  final String id;
  final String label;
  final LensCorrectionValues values;
}

const lensProfilePresets = <LensProfilePreset>[
  LensProfilePreset(
    id: 'gopro_hero_11',
    label: 'GoPro Hero 11 Wide',
    values: LensCorrectionValues(
      k1: -0.268,
      k2: 0.085,
      k3: -0.012,
      caRedOffset: 0.5,
      caBlueOffset: -0.5,
      vignetteAmount: 0.4,
      vignetteMidpoint: 0.3,
    ),
  ),
  LensProfilePreset(
    id: 'iphone_15_main',
    label: 'iPhone 15 Main',
    values: LensCorrectionValues(
      k1: -0.045,
      k2: 0.012,
      p1: 0.001,
      caRedOffset: 0.2,
      caBlueOffset: -0.2,
      vignetteAmount: 0.15,
      vignetteMidpoint: 0.5,
    ),
  ),
  LensProfilePreset(
    id: 'samsung_s24_ultra',
    label: 'Samsung S24 Ultra',
    values: LensCorrectionValues(
      k1: -0.052,
      k2: 0.018,
      p2: 0.001,
      caRedOffset: 0.3,
      caBlueOffset: -0.3,
      vignetteAmount: 0.2,
      vignetteMidpoint: 0.45,
    ),
  ),
  LensProfilePreset(
    id: 'sony_24_70_gm',
    label: 'Sony 24-70mm f/2.8 GM',
    values: LensCorrectionValues(
      k1: -0.028,
      k2: 0.008,
      p1: 0.002,
      p2: -0.001,
      caRedOffset: 0.1,
      caBlueOffset: -0.1,
      vignetteAmount: 0.3,
      vignetteMidpoint: 0.4,
    ),
  ),
  LensProfilePreset(
    id: 'canon_rf_50',
    label: 'Canon RF 50mm f/1.2',
    values: LensCorrectionValues(
      k1: -0.008,
      k2: 0.003,
      caRedOffset: 0.15,
      caBlueOffset: -0.15,
      vignetteAmount: 0.35,
      vignetteMidpoint: 0.35,
    ),
  ),
  LensProfilePreset(
    id: 'dji_mavic_3',
    label: 'DJI Mavic 3 Wide',
    values: LensCorrectionValues(
      k1: -0.18,
      k2: 0.045,
      k3: -0.008,
      caRedOffset: 0.4,
      caBlueOffset: -0.4,
      vignetteAmount: 0.25,
      vignetteMidpoint: 0.35,
    ),
  ),
  LensProfilePreset(
    id: 'pixel_8_pro_main',
    label: 'Pixel 8 Pro Main',
    values: LensCorrectionValues(
      k1: -0.038,
      k2: 0.01,
      p2: 0.001,
      caRedOffset: 0.2,
      caBlueOffset: -0.2,
      vignetteAmount: 0.18,
      vignetteMidpoint: 0.5,
    ),
  ),
  LensProfilePreset(
    id: 'sigma_35_art',
    label: 'Sigma 35mm f/1.4 Art',
    values: LensCorrectionValues(
      k1: -0.015,
      k2: 0.005,
      p1: 0.001,
      p2: -0.001,
      caRedOffset: 0.12,
      caBlueOffset: -0.12,
      vignetteAmount: 0.28,
      vignetteMidpoint: 0.4,
    ),
  ),
];

/// Lens Correction controls for the inspector.
///
/// Wired to the applied `Lens Correction` effect: profile picks and manual
/// sliders write the effect's parameters, hydrated from its saved values.
/// Applied by `lens_correction::apply_lens_correction` in the shared
/// preview/export pipeline.
class LensCorrectionPanel extends StatefulWidget {
  const LensCorrectionPanel({
    required this.onChanged,
    super.key,
    this.initialValues = LensCorrectionValues.neutral,
  });

  /// Called when any parameter changes. The parent persists the values
  /// onto the effect via `setEffectParameter`.
  final void Function(LensCorrectionValues values) onChanged;
  final LensCorrectionValues initialValues;

  @override
  State<LensCorrectionPanel> createState() => _LensCorrectionPanelState();
}

class _LensCorrectionPanelState extends State<LensCorrectionPanel> {
  late LensCorrectionValues _v;

  @override
  void initState() {
    super.initState();
    _v = widget.initialValues;
  }

  @override
  void didUpdateWidget(covariant LensCorrectionPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialValues != oldWidget.initialValues &&
        _v == oldWidget.initialValues) {
      _v = widget.initialValues;
    }
  }

  void _update(LensCorrectionValues newV) {
    final detected =
        newV.copyWith(profileId: LensCorrectionValues.profileFor(newV));
    setState(() => _v = detected);
    widget.onChanged(detected);
  }

  void _pickProfile(String id) {
    LensProfilePreset? preset;
    for (final candidate in lensProfilePresets) {
      if (candidate.id == id) preset = candidate;
    }
    if (preset == null) {
      _update(_v.copyWith(profileId: 'custom'));
      return;
    }
    _update(preset.values.copyWith(profileId: preset.id));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Lens Correction',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: AppTheme.spacing4),
        Text(
          'Profile: pick from 8 built-in, or dial manually until straight '
          'lines are straight.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.textSecondary,
              ),
        ),
        const SizedBox(height: AppTheme.spacing16),
        DropdownButton<String>(
          key: const ValueKey('lens-profile'),
          value: _v.profileId,
          isExpanded: true,
          items: [
            const DropdownMenuItem(value: 'custom', child: Text('Custom')),
            for (final preset in lensProfilePresets)
              DropdownMenuItem(value: preset.id, child: Text(preset.label)),
          ],
          onChanged: (v) {
            if (v != null) _pickProfile(v);
          },
        ),
        const SizedBox(height: AppTheme.spacing8),
        _SliderRow(
          sliderKey: const ValueKey('lens-k1'),
          label: 'K1 (radial)',
          value: _v.k1,
          min: -1.0,
          max: 1.0,
          onChanged: (v) => _update(_v.copyWith(k1: v)),
        ),
        _SliderRow(
          sliderKey: const ValueKey('lens-k2'),
          label: 'K2',
          value: _v.k2,
          min: -1.0,
          max: 1.0,
          onChanged: (v) => _update(_v.copyWith(k2: v)),
        ),
        _SliderRow(
          sliderKey: const ValueKey('lens-k3'),
          label: 'K3',
          value: _v.k3,
          min: -1.0,
          max: 1.0,
          onChanged: (v) => _update(_v.copyWith(k3: v)),
        ),
        _SliderRow(
          sliderKey: const ValueKey('lens-p1'),
          label: 'P1 (tangential)',
          value: _v.p1,
          min: -0.5,
          max: 0.5,
          onChanged: (v) => _update(_v.copyWith(p1: v)),
        ),
        _SliderRow(
          sliderKey: const ValueKey('lens-p2'),
          label: 'P2',
          value: _v.p2,
          min: -0.5,
          max: 0.5,
          onChanged: (v) => _update(_v.copyWith(p2: v)),
        ),
        const Divider(),
        Text(
          'Chromatic Aberration',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        _SliderRow(
          sliderKey: const ValueKey('lens-ca-red'),
          label: 'Red offset',
          value: _v.caRedOffset,
          min: -10.0,
          max: 10.0,
          onChanged: (v) => _update(_v.copyWith(caRedOffset: v)),
        ),
        _SliderRow(
          sliderKey: const ValueKey('lens-ca-blue'),
          label: 'Blue offset',
          value: _v.caBlueOffset,
          min: -10.0,
          max: 10.0,
          onChanged: (v) => _update(_v.copyWith(caBlueOffset: v)),
        ),
        const Divider(),
        Text('Vignette', style: Theme.of(context).textTheme.bodyMedium),
        _SliderRow(
          sliderKey: const ValueKey('lens-vignette'),
          label: 'Amount',
          value: _v.vignetteAmount,
          min: 0.0,
          max: 1.0,
          onChanged: (v) => _update(_v.copyWith(vignetteAmount: v)),
        ),
        _SliderRow(
          sliderKey: const ValueKey('lens-vignette-midpoint'),
          label: 'Midpoint',
          value: _v.vignetteMidpoint,
          min: 0.0,
          max: 0.95,
          onChanged: (v) => _update(_v.copyWith(vignetteMidpoint: v)),
        ),
      ],
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.sliderKey,
  });
  final String label;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final Key? sliderKey;

  @override
  Widget build(BuildContext context) {
    final clamped = value.clamp(min, max).toDouble();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTheme.spacing4),
      child: Row(
        children: [
          SizedBox(width: 120, child: Text(label)),
          Expanded(
            child: Slider(
              key: sliderKey,
              value: clamped,
              min: min,
              max: max,
              divisions: 100,
              label: clamped.toStringAsFixed(3),
              onChanged: onChanged,
            ),
          ),
          SizedBox(
            width: 60,
            child: Text(
              clamped.toStringAsFixed(3),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

@immutable
class LensCorrectionValues {
  const LensCorrectionValues({
    this.k1 = 0.0,
    this.k2 = 0.0,
    this.k3 = 0.0,
    this.p1 = 0.0,
    this.p2 = 0.0,
    this.caRedOffset = 0.0,
    this.caBlueOffset = 0.0,
    this.vignetteAmount = 0.0,
    this.vignetteMidpoint = 0.5,
    this.profileId = 'custom',
  });
  final double k1, k2, k3;
  final double p1, p2;
  final double caRedOffset, caBlueOffset;
  final double vignetteAmount, vignetteMidpoint;

  /// Built-in profile id, or `'custom'` when dialed in manually.
  final String profileId;

  static const neutral = LensCorrectionValues();

  /// The profile whose values match [values], or `'custom'`.
  static String profileFor(LensCorrectionValues values) {
    for (final preset in lensProfilePresets) {
      if (preset.values._sameCoefficients(values)) return preset.id;
    }
    return 'custom';
  }

  bool _sameCoefficients(LensCorrectionValues other) {
    bool close(double a, double b) => (a - b).abs() < 1e-3;
    return close(k1, other.k1) &&
        close(k2, other.k2) &&
        close(k3, other.k3) &&
        close(p1, other.p1) &&
        close(p2, other.p2) &&
        close(caRedOffset, other.caRedOffset) &&
        close(caBlueOffset, other.caBlueOffset) &&
        close(vignetteAmount, other.vignetteAmount) &&
        close(vignetteMidpoint, other.vignetteMidpoint);
  }

  /// Hydrate from a saved effect's parameters (engine parameter names).
  factory LensCorrectionValues.fromParameters(Map<String, double> parameters) {
    double pick(String name, double fallback, double min, double max) =>
        (parameters[name] ?? fallback).clamp(min, max).toDouble();
    final values = LensCorrectionValues(
      k1: pick('k1', 0.0, -1.0, 1.0),
      k2: pick('k2', 0.0, -1.0, 1.0),
      k3: pick('k3', 0.0, -1.0, 1.0),
      p1: pick('p1', 0.0, -0.5, 0.5),
      p2: pick('p2', 0.0, -0.5, 0.5),
      caRedOffset: pick('ca_red_offset', 0.0, -10.0, 10.0),
      caBlueOffset: pick('ca_blue_offset', 0.0, -10.0, 10.0),
      vignetteAmount: pick('vignette_amount', 0.0, 0.0, 1.0),
      vignetteMidpoint: pick('vignette_midpoint', 0.5, 0.0, 0.95),
    );
    return values.copyWith(profileId: profileFor(values));
  }

  /// Parameters to persist on the effect, keyed by engine parameter name.
  Map<String, double> toParameters() => {
        'k1': k1,
        'k2': k2,
        'k3': k3,
        'p1': p1,
        'p2': p2,
        'ca_red_offset': caRedOffset,
        'ca_blue_offset': caBlueOffset,
        'vignette_amount': vignetteAmount,
        'vignette_midpoint': vignetteMidpoint,
      };

  LensCorrectionValues copyWith({
    double? k1,
    double? k2,
    double? k3,
    double? p1,
    double? p2,
    double? caRedOffset,
    double? caBlueOffset,
    double? vignetteAmount,
    double? vignetteMidpoint,
    String? profileId,
  }) {
    return LensCorrectionValues(
      k1: k1 ?? this.k1,
      k2: k2 ?? this.k2,
      k3: k3 ?? this.k3,
      p1: p1 ?? this.p1,
      p2: p2 ?? this.p2,
      caRedOffset: caRedOffset ?? this.caRedOffset,
      caBlueOffset: caBlueOffset ?? this.caBlueOffset,
      vignetteAmount: vignetteAmount ?? this.vignetteAmount,
      vignetteMidpoint: vignetteMidpoint ?? this.vignetteMidpoint,
      profileId: profileId ?? this.profileId,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LensCorrectionValues &&
      other.k1 == k1 &&
      other.k2 == k2 &&
      other.k3 == k3 &&
      other.p1 == p1 &&
      other.p2 == p2 &&
      other.caRedOffset == caRedOffset &&
      other.caBlueOffset == caBlueOffset &&
      other.vignetteAmount == vignetteAmount &&
      other.vignetteMidpoint == vignetteMidpoint &&
      other.profileId == profileId;

  @override
  int get hashCode => Object.hash(k1, k2, k3, p1, p2, caRedOffset, caBlueOffset,
      vignetteAmount, vignetteMidpoint, profileId);
}
