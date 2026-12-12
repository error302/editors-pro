import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';

/// Phase F: Video Stabilization panel.
///
/// WIRED: stabilization is a clip-level pre-analysis in the engine
/// (`EditorsProEngine::analyze_stabilization`): it decodes the trimmed
/// source range, estimates per-frame translation with block matching at
/// reduced resolution, smooths the trajectory, and persists the raw
/// motion deltas on the effect. `prepare_video_layer` then applies the
/// per-frame correction (before clip transform keyframes) in the shared
/// preview/export path. Analysis runs lazily on first render — and again
/// automatically after trim/speed/source changes — or explicitly via
/// [onAnalyzeRequested]. Smoothing/mode/strength changes re-bake from
/// the cached deltas without re-decoding.
///
/// The amateur move is to crank smoothing to 100% and get jelly artifacts.
/// The pro move is to smooth just enough, crop to hide edges, and upgrade
/// to a 3D camera solve if motion is parallax-heavy. See
/// persona/skills/video-stabilization/SKILL.md.
class StabilizationPanel extends StatefulWidget {
  const StabilizationPanel({
    required this.onChanged,
    super.key,
    this.initialValues = StabilizationValues.defaults,
    this.onAnalyzeRequested,
  });
  final void Function(StabilizationValues values) onChanged;
  final StabilizationValues initialValues;

  /// Runs the engine pre-analysis for the clip and returns a status
  /// message (summary on success, the engine's error on failure).
  /// Null hides the Analyze button (analysis still runs lazily on render).
  final Future<String> Function()? onAnalyzeRequested;

  @override
  State<StabilizationPanel> createState() => _StabilizationPanelState();
}

class _StabilizationPanelState extends State<StabilizationPanel> {
  late StabilizationValues _v;
  bool _analyzing = false;
  String? _analysisStatus;

  @override
  void initState() {
    super.initState();
    _v = widget.initialValues;
  }

  @override
  void didUpdateWidget(covariant StabilizationPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialValues != oldWidget.initialValues &&
        _v == oldWidget.initialValues) {
      _v = widget.initialValues;
    }
  }

  void _update(StabilizationValues newV) {
    setState(() => _v = newV);
    widget.onChanged(_v);
  }

  Future<void> _analyze() async {
    final callback = widget.onAnalyzeRequested;
    if (callback == null || _analyzing) return;
    setState(() {
      _analyzing = true;
      _analysisStatus = null;
    });
    final status = await callback();
    if (!mounted) return;
    setState(() {
      _analyzing = false;
      _analysisStatus = status;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Stabilization',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: AppTheme.spacing4),
        Text(
          '2D deshake via block matching over the whole clip. Analysis runs '
          'automatically on first preview (and again after trim/speed '
          'changes); use Analyze to re-run it now. Smooth 30–60%, crop '
          '8–12% to hide edge artifacts. Don\'t crank smoothing — jelly '
          'artifacts.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.textSecondary,
              ),
        ),
        const SizedBox(height: AppTheme.spacing8),
        Row(
          children: [
            OutlinedButton.icon(
              key: const ValueKey('stabilization-analyze'),
              onPressed: widget.onAnalyzeRequested == null || _analyzing
                  ? null
                  : _analyze,
              icon: _analyzing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.analytics_outlined, size: 16),
              label: Text(_analyzing ? 'Analyzing…' : 'Analyze clip'),
            ),
          ],
        ),
        if (_analysisStatus != null) ...[
          const SizedBox(height: AppTheme.spacing4),
          Text(
            _analysisStatus!,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: _analysisStatus!.contains('failed')
                      ? AppTheme.error
                      : AppTheme.textSecondary,
                ),
          ),
        ],
        const SizedBox(height: AppTheme.spacing16),
        SwitchListTile(
          title: const Text('Enable stabilization'),
          value: _v.enabled,
          onChanged: (b) => _update(_v.copyWith(enabled: b)),
        ),
        if (_v.enabled) ...[
          const SizedBox(height: AppTheme.spacing8),
          Text('Strength', style: Theme.of(context).textTheme.bodyMedium),
          Slider(
            key: const ValueKey('stabilization-strength'),
            value: _v.strength,
            min: 0.0,
            max: 1.0,
            divisions: 100,
            label: '${(_v.strength * 100).round()}%',
            onChanged: (v) => _update(_v.copyWith(strength: v)),
          ),
          Text(
            'Correction amount. 0% is identity; 100% is the full smoothed path.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppTheme.textSecondary,
                ),
          ),
          const SizedBox(height: AppTheme.spacing16),
          // Smoothing
          Text('Smoothing', style: Theme.of(context).textTheme.bodyMedium),
          Slider(
            key: const ValueKey('stabilization-smoothing'),
            value: _v.smoothing,
            min: 0.0,
            max: 1.0,
            divisions: 100,
            label: '${(_v.smoothing * 100).round()}%',
            onChanged: (v) => _update(_v.copyWith(smoothing: v)),
          ),
          Text(
            '30–60% is the pro range. 100% = jelly.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppTheme.textSecondary,
                ),
          ),
          const SizedBox(height: AppTheme.spacing16),
          // Crop
          Text('Crop', style: Theme.of(context).textTheme.bodyMedium),
          Slider(
            key: const ValueKey('stabilization-crop'),
            value: _v.crop,
            min: 0.0,
            max: 0.3,
            divisions: 60,
            label: '${(_v.crop * 100).round()}%',
            onChanged: (v) => _update(_v.copyWith(crop: v)),
          ),
          Text(
            '8–12% is the pro range. Hides edge artifacts from translation.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppTheme.textSecondary,
                ),
          ),
          const SizedBox(height: AppTheme.spacing16),
          // Motion mode
          Text('Motion mode', style: Theme.of(context).textTheme.bodyMedium),
          SegmentedButton<StabilizationMotionMode>(
            segments: const [
              ButtonSegment(
                value: StabilizationMotionMode.smooth,
                label: Text('Smooth'),
                tooltip: 'Keep the camera move, just smooth it out',
              ),
              ButtonSegment(
                value: StabilizationMotionMode.locked,
                label: Text('Locked'),
                tooltip:
                    'Lock the camera (no motion). Use for tripod emulation.',
              ),
            ],
            selected: {_v.motionMode},
            onSelectionChanged: (s) =>
                _update(_v.copyWith(motionMode: s.first)),
          ),
          const SizedBox(height: AppTheme.spacing16),
          // 3D upgrade notice
          Container(
            padding: const EdgeInsets.all(AppTheme.spacing8),
            decoration: BoxDecoration(
              color: Colors.orange.withValues(alpha: 0.1),
              border: Border.all(color: Colors.orange.withValues(alpha: 0.5)),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                const Icon(Icons.info_outline, color: Colors.orange, size: 20),
                const SizedBox(width: AppTheme.spacing8),
                Expanded(
                  child: Text(
                    'If motion is parallax-heavy (foreground/background moving '
                    'differently), 2D will produce jelly artifacts. Upgrade '
                    'to a 3D camera solve — marked as `video:` debt.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

enum StabilizationMotionMode { smooth, locked }

class StabilizationValues {
  const StabilizationValues({
    this.enabled = true,
    this.smoothing = 0.5,
    this.crop = 0.1,
    this.strength = 1.0,
    this.motionMode = StabilizationMotionMode.smooth,
  });
  final bool enabled;
  final double smoothing;
  final double crop;

  /// Correction amount 0..1 (0 = identity). Persisted as `stab_strength`;
  /// the panel switch gates it (off → strength 0), independently of the
  /// effect card's own enabled toggle.
  final double strength;
  final StabilizationMotionMode motionMode;

  static const defaults = StabilizationValues();

  /// Hydrate from a saved effect's parameters (engine parameter names).
  factory StabilizationValues.fromParameters(Map<String, double> parameters) {
    double pick(String name, double fallback, double min, double max) =>
        (parameters[name] ?? fallback).clamp(min, max).toDouble();
    final strength = pick('stab_strength', 1.0, 0.0, 1.0);
    return StabilizationValues(
      enabled: strength > 0,
      smoothing: pick('stab_smoothing', 0.5, 0.0, 1.0),
      crop: pick('stab_crop', 0.1, 0.0, 0.3),
      strength: strength == 0 ? 1.0 : strength,
      motionMode: pick('stab_mode', 0.0, 0.0, 1.0).round() >= 1
          ? StabilizationMotionMode.locked
          : StabilizationMotionMode.smooth,
    );
  }

  /// Parameters to persist on the effect, keyed by engine parameter name.
  Map<String, double> toParameters() => {
        'stab_smoothing': smoothing,
        'stab_crop': crop,
        'stab_strength': enabled ? strength : 0.0,
        'stab_mode': motionMode == StabilizationMotionMode.locked ? 1.0 : 0.0,
      };

  StabilizationValues copyWith({
    bool? enabled,
    double? smoothing,
    double? crop,
    double? strength,
    StabilizationMotionMode? motionMode,
  }) {
    return StabilizationValues(
      enabled: enabled ?? this.enabled,
      smoothing: smoothing ?? this.smoothing,
      crop: crop ?? this.crop,
      strength: strength ?? this.strength,
      motionMode: motionMode ?? this.motionMode,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is StabilizationValues &&
      other.enabled == enabled &&
      other.smoothing == smoothing &&
      other.crop == crop &&
      other.strength == strength &&
      other.motionMode == motionMode;

  @override
  int get hashCode =>
      Object.hash(enabled, smoothing, crop, strength, motionMode);
}
