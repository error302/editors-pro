import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/material.dart';

import '../../../core/services/engine_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../src/rust/api/bridge_api.dart' show getCurrentMeters;

/// Source of the engine's current meter snapshot. Overridable in tests.
typedef GainReductionReader = Future<Map<String, dynamic>?> Function();

/// Phase F.2: Audio EQ panel.
///
/// 8-band parametric EQ for dialogue/music cleaning. Each band has
/// frequency, gain, and Q. Plus a high-pass filter for rumble removal
/// and a low-pass filter for hiss reduction.
///
/// The amateur move is to crank the highs for "clarity" and the lows
/// for "warmth" without listening on reference monitors. The pro move
/// is to cut before boosting, sweep the frequency to find the problem,
/// and use narrow Q for surgical fixes. See
/// persona/skills/dialogue-cleanup/SKILL.md.
class EqPanel extends StatefulWidget {
  const EqPanel({
    required this.onChanged,
    super.key,
    EqSettings? initialSettings,
    this.trackId,
    this.gainReductionReader,
  }) : initialSettings = initialSettings ?? EqSettings.flat;
  final void Function(EqSettings settings) onChanged;
  final EqSettings initialSettings;

  /// Track whose measured compressor reduction is shown. When null the
  /// readout stays at 0 dB and no meter polling happens.
  final String? trackId;

  /// Optional meter source. Defaults to the native engine bridge; tests
  /// inject a fake reader.
  final GainReductionReader? gainReductionReader;

  @override
  State<EqPanel> createState() => _EqPanelState();
}

class _EqPanelState extends State<EqPanel> {
  late EqSettings _settings;

  /// Polls the engine's meter snapshot for the measured gain reduction.
  Timer? _gainReductionTimer;

  /// Last meter sequence observed. A repeated sequence means no new audio was
  /// rendered, so the readout decays instead of freezing.
  int? _lastMeterSequence;

  /// Latest measured compressor gain reduction in dB (positive).
  double _gainReductionDb = 0.0;

  @override
  void initState() {
    super.initState();
    _settings = widget.initialSettings;
    if (widget.trackId != null) {
      _gainReductionTimer = Timer.periodic(
        const Duration(milliseconds: 150),
        (_) => _pollGainReduction(),
      );
    }
  }

  @override
  void dispose() {
    _gainReductionTimer?.cancel();
    super.dispose();
  }

  Future<void> _pollGainReduction() async {
    final reader = widget.gainReductionReader;
    if (reader == null && !EngineService.instance.isInitialized) return;
    try {
      final result = await (reader ?? getCurrentMeters)();
      if (!mounted || result == null) return;

      final sequence = result['sequence'];
      if (sequence is int && sequence == _lastMeterSequence) {
        _decayGainReduction();
        return;
      }
      if (sequence is int) _lastMeterSequence = sequence;

      var measured = 0.0;
      final tracks = result['tracks'];
      if (tracks is List) {
        for (final raw in tracks) {
          if (raw is! Map || raw['track_id'] != widget.trackId) continue;
          final value = raw['gain_reduction_db'];
          if (value is num) measured = value.toDouble().abs();
        }
      }
      if (!mounted) return;
      setState(() => _gainReductionDb = measured.clamp(0.0, 30.0).toDouble());
    } catch (e) {
      developer.log('Gain reduction poll failed: $e', name: 'EqPanel');
    }
  }

  void _decayGainReduction() {
    if (!mounted || _gainReductionDb <= 0.0) return;
    setState(() {
      _gainReductionDb = (_gainReductionDb - 1.5).clamp(0.0, 30.0);
    });
  }

  void _update(EqSettings newSettings) {
    setState(() => _settings = newSettings);
    widget.onChanged(newSettings);
  }

  @override
  Widget build(BuildContext context) {
    // Scrollable: 8 bands + compressor exceed the phone dock height
    // (device-verified 547px debug overflow; lower controls were clipped).
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Equalizer',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Spacer(),
              // Bypass switch
              Switch(
                value: _settings.enabled,
                onChanged: (v) => _update(_settings.copyWith(enabled: v)),
              ),
            ],
          ),
          const SizedBox(height: AppTheme.spacing4),
          Text(
            'Cut before boosting. Sweep the frequency to find the problem. '
            'Narrow Q for surgical fixes.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppTheme.textSecondary,
                ),
          ),
          const SizedBox(height: AppTheme.spacing16),
          // High-pass filter
          _FilterRow(
            label: 'High-pass',
            frequency: _settings.highPassHz,
            minHz: 20,
            maxHz: 500,
            unit: 'Hz',
            onChanged: (v) => _update(_settings.copyWith(highPassHz: v)),
          ),
          const Divider(),
          // 8 parametric bands
          Text(
            'Parametric Bands',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: AppTheme.spacing8),
          ...List.generate(8, (i) {
            final band = _settings.bands[i];
            return _BandEditor(
              bandIndex: i + 1,
              band: band,
              onChanged: (newBand) {
                final newBands = List<EqBand>.from(_settings.bands);
                newBands[i] = newBand;
                _update(_settings.copyWith(bands: newBands));
              },
            );
          }),
          const Divider(),
          // Low-pass filter
          _FilterRow(
            label: 'Low-pass',
            frequency: _settings.lowPassHz,
            minHz: 2000,
            maxHz: 20000,
            unit: 'Hz',
            onChanged: (v) => _update(_settings.copyWith(lowPassHz: v)),
          ),
          const Divider(),
          // Dynamics stage (applied after the EQ in the engine).
          Row(
            children: [
              Text(
                'Compressor',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const Spacer(),
              Switch(
                value: _settings.compressorEnabled,
                onChanged: (v) =>
                    _update(_settings.copyWith(compressorEnabled: v)),
              ),
            ],
          ),
          if (_settings.compressorEnabled) ...[
            const SizedBox(height: AppTheme.spacing4),
            Row(
              children: [
                Text(
                  'Reduction',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const Spacer(),
                Text(
                  'measured',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: AppTheme.textSecondary,
                      ),
                ),
              ],
            ),
            const SizedBox(height: AppTheme.spacing4),
            _GainReductionReadout(reductionDb: _gainReductionDb),
            const SizedBox(height: AppTheme.spacing12),
            _CompressorSlider(
              label: 'Threshold',
              value: _settings.thresholdDb,
              min: -60,
              max: 0,
              divisions: 60,
              unit: 'dB',
              onChanged: (v) => _update(_settings.copyWith(thresholdDb: v)),
            ),
            _CompressorSlider(
              label: 'Ratio',
              value: _settings.ratio,
              min: 1,
              max: 20,
              divisions: 19,
              unit: ':1',
              onChanged: (v) => _update(_settings.copyWith(ratio: v)),
            ),
            _CompressorSlider(
              label: 'Attack',
              value: _settings.attackMs,
              min: 0.1,
              max: 100,
              divisions: 100,
              unit: 'ms',
              onChanged: (v) => _update(_settings.copyWith(attackMs: v)),
            ),
            _CompressorSlider(
              label: 'Release',
              value: _settings.releaseMs,
              min: 10,
              max: 1000,
              divisions: 99,
              unit: 'ms',
              onChanged: (v) => _update(_settings.copyWith(releaseMs: v)),
            ),
            _CompressorSlider(
              label: 'Makeup',
              value: _settings.makeupGainDb,
              min: 0,
              max: 24,
              divisions: 24,
              unit: 'dB',
              onChanged: (v) => _update(_settings.copyWith(makeupGainDb: v)),
            ),
          ],
          const SizedBox(height: AppTheme.spacing16),
          // Reset button
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => _update(
                EqSettings.flat.copyWith(
                  enabled: _settings.enabled,
                ),
              ),
              icon: const Icon(Icons.refresh),
              label: const Text('Reset to flat'),
            ),
          ),
        ],
      ),
    );
  }
}

class _BandEditor extends StatelessWidget {
  const _BandEditor({
    required this.bandIndex,
    required this.band,
    required this.onChanged,
  });
  final int bandIndex;
  final EqBand band;
  final ValueChanged<EqBand> onChanged;

  String _frequencyLabel(double freq) {
    if (freq >= 1000) return '${(freq / 1000).toStringAsFixed(1)} kHz';
    return '${freq.round()} Hz';
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTheme.spacing4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 50,
                child: Text(
                  'Band $bandIndex',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              Expanded(
                child: Text(
                  _frequencyLabel(band.frequency),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                ),
              ),
              SizedBox(
                width: 60,
                child: Text(
                  band.enabled ? 'ON' : 'OFF',
                  style: TextStyle(
                    fontSize: 10,
                    color: band.enabled ? Colors.green : AppTheme.textDisabled,
                    fontWeight: FontWeight.bold,
                  ),
                  textAlign: TextAlign.right,
                ),
              ),
              Switch(
                value: band.enabled,
                onChanged: (v) => onChanged(band.copyWith(enabled: v)),
              ),
            ],
          ),
          if (band.enabled) ...[
            // Gain (-18 to +18 dB)
            Text(
              'Gain: ${band.gain.toStringAsFixed(1)} dB',
              style: const TextStyle(fontSize: 11),
            ),
            Slider(
              value: band.gain,
              min: -18,
              max: 18,
              divisions: 72,
              label: '${band.gain.toStringAsFixed(1)} dB',
              onChanged: (v) => onChanged(band.copyWith(gain: v)),
            ),
            // Frequency (logarithmic-feeling, linear slider)
            Text(
              'Frequency: ${_frequencyLabel(band.frequency)}',
              style: const TextStyle(fontSize: 11),
            ),
            Slider(
              value: band.frequency,
              min: 20,
              max: 20000,
              divisions: 200,
              label: _frequencyLabel(band.frequency),
              onChanged: (v) => onChanged(band.copyWith(frequency: v)),
            ),
            // Q (0.1 to 6.0)
            Text(
              'Q: ${band.q.toStringAsFixed(2)}',
              style: const TextStyle(fontSize: 11),
            ),
            Slider(
              value: band.q,
              min: 0.1,
              max: 6.0,
              divisions: 59,
              label: band.q.toStringAsFixed(2),
              onChanged: (v) => onChanged(band.copyWith(q: v)),
            ),
            const SizedBox(height: AppTheme.spacing4),
          ],
        ],
      ),
    );
  }
}

class _FilterRow extends StatelessWidget {
  const _FilterRow({
    required this.label,
    required this.frequency,
    required this.minHz,
    required this.maxHz,
    required this.unit,
    required this.onChanged,
  });
  final String label;
  final double frequency;
  final double minHz;
  final double maxHz;
  final String unit;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTheme.spacing4),
      child: Row(
        children: [
          SizedBox(width: 80, child: Text(label)),
          Expanded(
            child: Slider(
              value: frequency,
              min: minHz,
              max: maxHz,
              divisions: 100,
              label: frequency.round().toString(),
              onChanged: onChanged,
            ),
          ),
          SizedBox(
            width: 70,
            child: Text(
              '${frequency.round()} $unit',
              style: Theme.of(context).textTheme.bodySmall,
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );
  }
}

class _CompressorSlider extends StatelessWidget {
  const _CompressorSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.unit,
    required this.onChanged,
  });
  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String unit;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final decimals = value == value.roundToDouble() ? 0 : 1;
    return Row(
      children: [
        SizedBox(
          width: 78,
          child: Text(
            label,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            label: '${value.toStringAsFixed(decimals)} $unit',
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 62,
          child: Text(
            '${value.toStringAsFixed(decimals)} $unit',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                ),
            textAlign: TextAlign.right,
          ),
        ),
      ],
    );
  }
}

/// Horizontal bar showing the compressor's measured gain reduction.
class _GainReductionReadout extends StatelessWidget {
  const _GainReductionReadout({required this.reductionDb});
  final double reductionDb;

  @override
  Widget build(BuildContext context) {
    final normalized = (reductionDb / 30.0).clamp(0.0, 1.0);
    return Container(
      height: 24,
      decoration: BoxDecoration(
        color: AppTheme.cardColor,
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
        border: Border.all(color: AppTheme.border, width: 1),
      ),
      child: Stack(
        children: [
          Row(
            children: List.generate(30, (i) {
              return Expanded(
                child: Container(
                  decoration: const BoxDecoration(
                    border: Border(
                      right: BorderSide(color: AppTheme.border, width: 0.5),
                    ),
                  ),
                ),
              );
            }),
          ),
          if (normalized > 0)
            FractionallySizedBox(
              alignment: Alignment.centerRight,
              widthFactor: normalized,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.horizontal(
                    left: Radius.circular(
                      normalized > 0.95 ? 0 : AppTheme.radiusSmall,
                    ),
                    right: const Radius.circular(AppTheme.radiusSmall),
                  ),
                  gradient: const LinearGradient(
                    colors: [AppTheme.warning, AppTheme.error],
                  ),
                ),
              ),
            ),
          Center(
            child: Text(
              '-${reductionDb.toStringAsFixed(1)} dB',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: normalized > 0.5 ? Colors.white : AppTheme.textPrimary,
                fontFamily: 'monospace',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// EQ settings — high-pass, 8 parametric bands, low-pass.
class EqSettings {
  const EqSettings({
    required this.bands,
    this.enabled = true,
    this.highPassHz = 80,
    this.lowPassHz = 20000,
    this.compressorEnabled = false,
    this.thresholdDb = -20,
    this.ratio = 4,
    this.attackMs = 10,
    this.releaseMs = 100,
    this.makeupGainDb = 0,
  });
  final bool enabled;
  final double highPassHz;
  final List<EqBand> bands;
  final double lowPassHz;

  /// Dynamics stage applied after the EQ in the engine.
  final bool compressorEnabled;
  final double thresholdDb;
  final double ratio;
  final double attackMs;
  final double releaseMs;
  final double makeupGainDb;

  /// Parse the native `get_track_eq_settings` JSON shape. Always returns
  /// exactly 8 bands (the panel UI indexes 0..7): short lists are padded
  /// with the flat defaults, long lists truncated, and a missing
  /// compressor block (older projects) means disabled with defaults.
  factory EqSettings.fromJson(Map<String, dynamic> json) {
    double numOr(dynamic value, double fallback) =>
        value is num ? value.toDouble() : fallback;

    final rawBands = json['bands'];
    final bands = <EqBand>[];
    if (rawBands is List) {
      for (final raw in rawBands.take(8)) {
        if (raw is! Map) continue;
        bands.add(EqBand(
          frequency: numOr(raw['frequency'], 1000),
          gain: numOr(raw['gain_db'] ?? raw['gain'], 0),
          q: numOr(raw['q'], 1.0),
          enabled: raw['enabled'] == true,
        ));
      }
    }
    while (bands.length < 8) {
      bands.add(EqSettings.flat.bands[bands.length]);
    }

    final compressor = json['compressor'];
    final comp = compressor is Map ? compressor : const <String, dynamic>{};
    return EqSettings(
      enabled: json['enabled'] != false,
      highPassHz: numOr(json['high_pass_hz'], 80),
      lowPassHz: numOr(json['low_pass_hz'], 20000),
      bands: bands,
      compressorEnabled: comp['enabled'] == true,
      thresholdDb: numOr(comp['threshold_db'], -20),
      ratio: numOr(comp['ratio'], 4),
      attackMs: numOr(comp['attack_ms'], 10),
      releaseMs: numOr(comp['release_ms'], 100),
      makeupGainDb: numOr(comp['makeup_gain_db'], 0),
    );
  }

  /// Flat EQ — all bands at 0 dB, sensible default frequencies.
  static const flat = EqSettings(
    enabled: true,
    highPassHz: 80,
    lowPassHz: 20000,
    bands: [
      EqBand(frequency: 60, gain: 0, q: 1.0),
      EqBand(frequency: 120, gain: 0, q: 1.0),
      EqBand(frequency: 250, gain: 0, q: 1.0),
      EqBand(frequency: 500, gain: 0, q: 1.0),
      EqBand(frequency: 1000, gain: 0, q: 1.0),
      EqBand(frequency: 2500, gain: 0, q: 1.0),
      EqBand(frequency: 5000, gain: 0, q: 1.0),
      EqBand(frequency: 10000, gain: 0, q: 1.0),
    ],
  );

  EqSettings copyWith({
    bool? enabled,
    double? highPassHz,
    List<EqBand>? bands,
    double? lowPassHz,
    bool? compressorEnabled,
    double? thresholdDb,
    double? ratio,
    double? attackMs,
    double? releaseMs,
    double? makeupGainDb,
  }) {
    return EqSettings(
      enabled: enabled ?? this.enabled,
      highPassHz: highPassHz ?? this.highPassHz,
      bands: bands ?? this.bands,
      lowPassHz: lowPassHz ?? this.lowPassHz,
      compressorEnabled: compressorEnabled ?? this.compressorEnabled,
      thresholdDb: thresholdDb ?? this.thresholdDb,
      ratio: ratio ?? this.ratio,
      attackMs: attackMs ?? this.attackMs,
      releaseMs: releaseMs ?? this.releaseMs,
      makeupGainDb: makeupGainDb ?? this.makeupGainDb,
    );
  }
}

/// A single parametric EQ band.
class EqBand {
  const EqBand({
    required this.frequency,
    required this.gain,
    required this.q,
    this.enabled = false,
  });
  final double frequency;
  final double gain;
  final double q;
  final bool enabled;

  EqBand copyWith({
    double? frequency,
    double? gain,
    double? q,
    bool? enabled,
  }) {
    return EqBand(
      frequency: frequency ?? this.frequency,
      gain: gain ?? this.gain,
      q: q ?? this.q,
      enabled: enabled ?? this.enabled,
    );
  }
}
