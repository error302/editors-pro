import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';

/// Noise reduction method. Indexes match the engine's `nr_method`
/// parameter (0 bilateral, 1 wiener, 2 non-local means).
///
/// There is deliberately no Temporal option: the single-frame pipeline
/// has no reference frames, so the engine can only fall back to bilateral
/// for it — offering it would silently mislabel the result.
enum NoiseReductionMethod { bilateral, wiener, nlm }

/// Which channels to denoise. Indexes match the engine's
/// `nr_channel_mode` parameter (0 luma, 1 chroma, 2 luma + chroma).
enum NoiseChannelMode { luma, chroma, lumaChroma }

/// Noise Reduction controls for the inspector.
///
/// Wired to the applied `Noise Reduction` effect: method/channel/strength
/// and grain-back write the effect's parameters, hydrated from its saved
/// values. Applied by `noise_reduction::apply_noise_reduction` in the
/// shared preview/export pipeline.
class NoiseReductionPanel extends StatefulWidget {
  const NoiseReductionPanel({
    required this.onChanged,
    super.key,
    this.initialValues = NoiseReductionValues.neutral,
  });
  final void Function(NoiseReductionValues values) onChanged;
  final NoiseReductionValues initialValues;

  @override
  State<NoiseReductionPanel> createState() => _NoiseReductionPanelState();
}

class _NoiseReductionPanelState extends State<NoiseReductionPanel> {
  late NoiseReductionValues _v;

  @override
  void initState() {
    super.initState();
    _v = widget.initialValues;
  }

  @override
  void didUpdateWidget(covariant NoiseReductionPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialValues != oldWidget.initialValues &&
        _v == oldWidget.initialValues) {
      _v = widget.initialValues;
    }
  }

  void _update(NoiseReductionValues newV) {
    setState(() => _v = newV);
    widget.onChanged(_v);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Noise Reduction',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: AppTheme.spacing4),
        Text(
          'Method by shot type. 30–50% is enough. Add a tiny bit of grain '
          'back to break up the plasticity.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.textSecondary,
              ),
        ),
        const SizedBox(height: AppTheme.spacing16),
        SegmentedButton<NoiseReductionMethod>(
          key: const ValueKey('nr-method'),
          segments: const [
            ButtonSegment(
              value: NoiseReductionMethod.bilateral,
              label: Text('Bilateral'),
              tooltip: 'Edge-preserving, fast. Good for motion shots.',
            ),
            ButtonSegment(
              value: NoiseReductionMethod.wiener,
              label: Text('Wiener'),
              tooltip: 'Frequency-domain. Good for fine noise.',
            ),
            ButtonSegment(
              value: NoiseReductionMethod.nlm,
              label: Text('NLM'),
              tooltip: 'Non-local means. Best quality, slow.',
            ),
          ],
          selected: {_v.method},
          onSelectionChanged: (s) => _update(_v.copyWith(method: s.first)),
        ),
        const SizedBox(height: AppTheme.spacing16),
        SegmentedButton<NoiseChannelMode>(
          key: const ValueKey('nr-channels'),
          segments: const [
            ButtonSegment(
              value: NoiseChannelMode.luma,
              label: Text('Luma'),
              tooltip: 'Denoise brightness only.',
            ),
            ButtonSegment(
              value: NoiseChannelMode.chroma,
              label: Text('Chroma'),
              tooltip: 'Denoise color only (keeps luma detail).',
            ),
            ButtonSegment(
              value: NoiseChannelMode.lumaChroma,
              label: Text('Both'),
              tooltip: 'Denoise luma and chroma.',
            ),
          ],
          selected: {_v.channelMode},
          onSelectionChanged: (s) => _update(_v.copyWith(channelMode: s.first)),
        ),
        const SizedBox(height: AppTheme.spacing16),
        Text('Strength', style: Theme.of(context).textTheme.bodyMedium),
        Slider(
          key: const ValueKey('nr-strength'),
          value: _v.strength.clamp(0.0, 1.0).toDouble(),
          min: 0.0,
          max: 1.0,
          divisions: 100,
          label: '${(_v.strength * 100).round()}%',
          onChanged: (v) => _update(_v.copyWith(strength: v)),
        ),
        Text(
          '30–50% is the pro range. 100% = wax-figure skin. Don\'t.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.textSecondary,
              ),
        ),
        const SizedBox(height: AppTheme.spacing16),
        SwitchListTile(
          key: const ValueKey('nr-grain-back-toggle'),
          title: const Text('Add grain back (anti-plasticity)'),
          subtitle: const Text('Subtle film grain to break up NR plasticity'),
          value: _v.addGrainBack,
          onChanged: (b) => _update(_v.copyWith(addGrainBack: b)),
        ),
        if (_v.addGrainBack) ...[
          Text(
            'Grain intensity',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          Slider(
            key: const ValueKey('nr-grain-back'),
            value: _v.grainIntensity.clamp(0.0, 0.3).toDouble(),
            min: 0.0,
            max: 0.3,
            divisions: 30,
            label: '${(_v.grainIntensity * 100).round()}%',
            onChanged: (v) => _update(_v.copyWith(grainIntensity: v)),
          ),
        ],
      ],
    );
  }
}

@immutable
class NoiseReductionValues {
  const NoiseReductionValues({
    this.method = NoiseReductionMethod.bilateral,
    this.channelMode = NoiseChannelMode.lumaChroma,
    this.strength = 0.3,
    this.addGrainBack = true,
    this.grainIntensity = 0.05,
  });
  final NoiseReductionMethod method;
  final NoiseChannelMode channelMode;
  final double strength;
  final bool addGrainBack;
  final double grainIntensity;

  static const neutral = NoiseReductionValues();

  /// Hydrate from a saved effect's parameters (engine parameter names).
  /// Unknown/legacy method indexes (e.g. the old temporal index 3, which
  /// the single-frame pipeline cannot honor) fall back to bilateral.
  factory NoiseReductionValues.fromParameters(Map<String, double> parameters) {
    final methodIndex = (parameters['nr_method'] ?? 0).round();
    final channelIndex = (parameters['nr_channel_mode'] ?? 2).round();
    final grainBack = parameters['nr_grain_back'] ?? 0.05;
    return NoiseReductionValues(
      method: switch (methodIndex) {
        1 => NoiseReductionMethod.wiener,
        2 => NoiseReductionMethod.nlm,
        _ => NoiseReductionMethod.bilateral,
      },
      channelMode: switch (channelIndex) {
        0 => NoiseChannelMode.luma,
        1 => NoiseChannelMode.chroma,
        _ => NoiseChannelMode.lumaChroma,
      },
      strength: (parameters['nr_strength'] ?? neutral.strength)
          .clamp(0.0, 1.0)
          .toDouble(),
      addGrainBack: grainBack > 0,
      grainIntensity: grainBack.clamp(0.0, 0.3).toDouble(),
    );
  }

  /// Parameters to persist on the effect, keyed by engine parameter name.
  Map<String, double> toParameters() => {
        'nr_method': method.index.toDouble(),
        'nr_channel_mode': channelMode.index.toDouble(),
        'nr_strength': strength,
        'nr_grain_back': addGrainBack ? grainIntensity : 0.0,
      };

  NoiseReductionValues copyWith({
    NoiseReductionMethod? method,
    NoiseChannelMode? channelMode,
    double? strength,
    bool? addGrainBack,
    double? grainIntensity,
  }) {
    return NoiseReductionValues(
      method: method ?? this.method,
      channelMode: channelMode ?? this.channelMode,
      strength: strength ?? this.strength,
      addGrainBack: addGrainBack ?? this.addGrainBack,
      grainIntensity: grainIntensity ?? this.grainIntensity,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is NoiseReductionValues &&
      other.method == method &&
      other.channelMode == channelMode &&
      other.strength == strength &&
      other.addGrainBack == addGrainBack &&
      other.grainIntensity == grainIntensity;

  @override
  int get hashCode =>
      Object.hash(method, channelMode, strength, addGrainBack, grainIntensity);
}
