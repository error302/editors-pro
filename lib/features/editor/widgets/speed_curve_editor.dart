import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/gestures.dart'
    show GestureDisposition, PanGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme/app_theme.dart';
import '../../../src/rust/api/bridge_api.dart' show BridgeSpeedSegment;
import '../providers/editor_provider.dart';

/// Speed segment data
class SpeedSegmentData {
  const SpeedSegmentData({
    required this.startMs,
    required this.endMs,
    required this.startSpeed,
    required this.endSpeed,
    required this.easingName,
  });
  final int startMs;
  final int endMs;
  final double startSpeed;
  final double endSpeed;
  final String easingName;

  SpeedSegmentData copyWith({
    int? startMs,
    int? endMs,
    double? startSpeed,
    double? endSpeed,
    String? easingName,
  }) {
    return SpeedSegmentData(
      startMs: startMs ?? this.startMs,
      endMs: endMs ?? this.endMs,
      startSpeed: startSpeed ?? this.startSpeed,
      endSpeed: endSpeed ?? this.endSpeed,
      easingName: easingName ?? this.easingName,
    );
  }
}

/// Speed curve editor widget
class SpeedCurveEditor extends ConsumerStatefulWidget {
  const SpeedCurveEditor({
    required this.clipId,
    required this.clipDurationMs,
    super.key,
  });
  final String clipId;
  final int clipDurationMs;

  @override
  ConsumerState<SpeedCurveEditor> createState() => _SpeedCurveEditorState();
}

class _SpeedCurveEditorState extends ConsumerState<SpeedCurveEditor> {
  double _currentSpeed = 1.0;
  String _selectedEasing = 'linear';
  final List<SpeedSegmentData> _segments = [];

  /// Last state the engine accepted, so a rejected apply can revert the
  /// local UI instead of pretending the change happened.
  double _appliedSpeed = 1.0;
  List<SpeedSegmentData> _appliedSegments = [];

  final GlobalKey _canvasKey = GlobalKey();
  int? _draggingSegmentIndex;
  bool _draggingStart = false; // true = start point, false = end point

  static const List<double> _speedPresets = [0.25, 0.5, 1.0, 2.0, 4.0];
  static const List<String> _easingTypes = [
    'linear',
    'ease_in',
    'ease_out',
    'ease_in_out',
    'cubic_bezier',
  ];

  // Phase E.17: CapCut-style named velocity ramp presets.
  // Each preset defines a list of (startSpeed, endSpeed, easing) tuples
  // that are applied as consecutive segments across the clip's duration.
  // The presets are inspired by CapCut's "Velocity" templates.
  static const List<_VelocityPreset> _velocityPresets = [
    _VelocityPreset(
      name: 'Montage',
      icon: Icons.movie_filter_outlined,
      // Smooth ramp from 1x → 2x → 1x (typical montage beat-sync feel).
      segments: [
        (1.0, 2.0, 'ease_in_out'),
        (2.0, 1.0, 'ease_in_out'),
      ],
    ),
    _VelocityPreset(
      name: 'Hero',
      icon: Icons.flash_on_outlined,
      // Slow-motion hero entrance: 1x → 0.5x → 1x.
      segments: [
        (1.0, 0.5, 'ease_out'),
        (0.5, 1.0, 'ease_in'),
      ],
    ),
    _VelocityPreset(
      name: 'Bullet',
      icon: Icons.bolt_outlined,
      // Bullet-time effect: 1x → 0.25x → 4x → 1x.
      segments: [
        (1.0, 0.25, 'ease_out'),
        (0.25, 4.0, 'ease_in_out'),
        (4.0, 1.0, 'ease_in'),
      ],
    ),
    _VelocityPreset(
      name: 'Rollercoaster',
      icon: Icons.waves_outlined,
      // Wavy speed: 1x → 2x → 0.5x → 2x → 1x.
      segments: [
        (1.0, 2.0, 'ease_in_out'),
        (2.0, 0.5, 'ease_in_out'),
        (0.5, 2.0, 'ease_in_out'),
        (2.0, 1.0, 'ease_in_out'),
      ],
    ),
    _VelocityPreset(
      name: 'Flash',
      icon: Icons.timer_outlined,
      // Quick acceleration to 4x then snap back to 1x.
      segments: [
        (1.0, 4.0, 'ease_in'),
        (4.0, 1.0, 'linear'),
      ],
    ),
  ];

  @override
  void didUpdateWidget(SpeedCurveEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A retime (own apply, or undo) changes the clip's timeline
    // duration; scale segment times to match so the graph stays
    // proportional instead of compressing into the first few percent.
    if (oldWidget.clipDurationMs != widget.clipDurationMs &&
        oldWidget.clipDurationMs > 0 &&
        widget.clipDurationMs > 0 &&
        _segments.isNotEmpty) {
      final factor = widget.clipDurationMs / oldWidget.clipDurationMs;
      setState(() {
        for (var i = 0; i < _segments.length; i++) {
          final s = _segments[i];
          final start =
              (s.startMs * factor).round().clamp(0, widget.clipDurationMs);
          final end = (s.endMs * factor)
              .round()
              .clamp(start + 1, widget.clipDurationMs);
          _segments[i] = s.copyWith(startMs: start, endMs: end);
        }
        _appliedSegments = List.of(_segments);
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _segments.add(
      SpeedSegmentData(
        startMs: 0,
        endMs: widget.clipDurationMs,
        startSpeed: 1.0,
        endSpeed: 1.0,
        easingName: 'linear',
      ),
    );
    _appliedSegments = List.of(_segments);
    unawaited(_loadExistingCurve());
  }

  /// Load the curve already stored on the clip so reopening Speed shows
  /// the applied state (e.g. 0.5×) instead of always resetting to 1×.
  Future<void> _loadExistingCurve() async {
    final curve = await ref
        .read(editorProvider.notifier)
        .getClipSpeedCurve(widget.clipId);
    if (!mounted || curve == null || curve.segments.isEmpty) return;
    final duration = widget.clipDurationMs;
    if (duration <= 0) return;

    String normalizeEasing(String raw) {
      final snake = raw.toLowerCase().replaceAll(' ', '_').replaceAll('-', '_');
      return _easingTypes.contains(snake) ? snake : 'linear';
    }

    final loaded = <SpeedSegmentData>[];
    for (final s in curve.segments) {
      final start = s.startMs.clamp(0, duration);
      final end = s.endMs.clamp(start + 1, duration);
      if (end <= start) continue;
      loaded.add(SpeedSegmentData(
        startMs: start,
        endMs: end,
        startSpeed: s.startSpeed,
        endSpeed: s.endSpeed,
        easingName: normalizeEasing(s.easingName),
      ));
    }
    if (loaded.isEmpty) return;
    // A constant curve stored before a retime may end at the pre-retime
    // duration; its tail speed is the same constant, so extend it to
    // the full current duration for an honest graph.
    if (loaded.length == 1 && loaded.first.endMs < duration) {
      loaded[0] = loaded.first.copyWith(endMs: duration);
    }

    setState(() {
      _segments
        ..clear()
        ..addAll(loaded);
      _currentSpeed = loaded.length == 1
          ? loaded.first.startSpeed
          : loaded.fold<double>(
                  0, (sum, s) => sum + (s.startSpeed + s.endSpeed) / 2) /
              loaded.length;
      _selectedEasing = loaded.first.easingName;
      _appliedSpeed = _currentSpeed;
      _appliedSegments = List.of(loaded);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFF2A2A3E)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header
          Row(
            children: [
              const Icon(Icons.speed, color: AppTheme.primary, size: 18),
              const SizedBox(width: 8),
              const Text(
                'Speed Curve',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                '${_currentSpeed.toStringAsFixed(2)}x',
                style: TextStyle(
                  color: _currentSpeed == 1.0
                      ? AppTheme.textSecondary
                      : AppTheme.primary,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Speed curve canvas. Drags only start near a curve endpoint;
          // starting anywhere else falls through so the panel scrolls
          // normally (previously the canvas swallowed most scrolls).
          SizedBox(
            key: _canvasKey,
            height: 120,
            child: RawGestureDetector(
              behavior: HitTestBehavior.opaque,
              gestures: {
                PanGestureRecognizer: GestureRecognizerFactoryWithHandlers<
                    _EndpointPanRecognizer>(
                  () => _EndpointPanRecognizer(_hitEndpointForRecognizer),
                  (instance) {
                    instance.onStart = _onCanvasDragStart;
                    instance.onUpdate = _onCanvasDragUpdate;
                    instance.onEnd = _onCanvasDragEnd;
                  },
                ),
              },
              child: CustomPaint(
                painter: _SpeedCurvePainter(
                  segments: _segments,
                  durationMs: widget.clipDurationMs,
                  currentSpeed: _currentSpeed,
                ),
                size: Size.infinite,
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Speed presets
          Wrap(
            spacing: 6,
            children: _speedPresets.map((speed) {
              final isSelected = (_currentSpeed - speed).abs() < 0.01;
              return ChoiceChip(
                label: Text('${speed}x'),
                selected: isSelected,
                onSelected: (_) => _setSpeed(speed),
                labelStyle: TextStyle(
                  color: isSelected ? Colors.black : AppTheme.textPrimary,
                  fontSize: 11,
                ),
                selectedColor: AppTheme.primary,
                backgroundColor: AppTheme.surfaceVariant,
                side: const BorderSide(color: Color(0xFF2A2A3E)),
                visualDensity: VisualDensity.compact,
              );
            }).toList(),
          ),
          const SizedBox(height: 12),

          // Phase E.17: CapCut-style velocity ramp presets.
          // These are named speed-ramp patterns that apply a multi-segment
          // curve to the clip. Tapping a preset calls _applyVelocityPreset
          // which constructs the appropriate SpeedSegmentData list.
          const Text(
            'Velocity Ramps',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _velocityPresets.map((preset) {
              return ActionChip(
                label: Text(preset.name),
                avatar: Icon(preset.icon, size: 16, color: AppTheme.primary),
                onPressed: () => _applyVelocityPreset(preset),
                labelStyle: const TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 11,
                ),
                backgroundColor: AppTheme.surfaceVariant,
                side: const BorderSide(color: Color(0xFF2A2A3E)),
                visualDensity: VisualDensity.compact,
              );
            }).toList(),
          ),
          const SizedBox(height: 8),

          // Easing selector
          Row(
            children: [
              const Text(
                'Easing: ',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceVariant,
                    borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _selectedEasing,
                      isDense: true,
                      isExpanded: true,
                      dropdownColor: AppTheme.surfaceVariant,
                      style: const TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 12,
                      ),
                      items: _easingTypes.map((easing) {
                        return DropdownMenuItem(
                          value: easing,
                          child:
                              Text(easing.replaceAll('_', ' ').toUpperCase()),
                        );
                      }).toList(),
                      onChanged: (value) {
                        if (value != null) {
                          // Rewrite every segment's easing so the change
                          // visibly affects the existing curve, not only
                          // segments created afterwards.
                          setState(() {
                            _selectedEasing = value;
                            for (var i = 0; i < _segments.length; i++) {
                              _segments[i] =
                                  _segments[i].copyWith(easingName: value);
                            }
                          });
                          unawaited(_applyCurve());
                        }
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          // Custom speed slider
          Row(
            children: [
              const Text(
                'Custom: ',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
              ),
              Expanded(
                child: Slider(
                  value: _currentSpeed,
                  min: 0.1,
                  max: 8.0,
                  divisions: 79,
                  activeColor: AppTheme.primary,
                  label: '${_currentSpeed.toStringAsFixed(1)}x',
                  // Drag updates locally only; the retime is applied once
                  // on release instead of flooding the engine (and undo
                  // stack) with a command per drag tick.
                  onChanged: (value) {
                    setState(() {
                      _currentSpeed = value;
                      _segments
                        ..clear()
                        ..add(SpeedSegmentData(
                          startMs: 0,
                          endMs: widget.clipDurationMs,
                          startSpeed: value,
                          endSpeed: value,
                          easingName: _selectedEasing,
                        ));
                    });
                  },
                  onChangeEnd: (_) => unawaited(_applyCurve()),
                ),
              ),
            ],
          ),

          // Add ramp button
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _addRampSegment,
              icon: const Icon(Icons.trending_up, size: 16),
              label: const Text('Add Speed Ramp'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.primary,
                side: const BorderSide(color: Color(0xFF2A2A3E)),
              ),
            ),
          ),
          const SizedBox(height: 6),

          // Reset button
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _resetToUniform,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Reset to Uniform'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.textSecondary,
                side: const BorderSide(color: Color(0xFF2A2A3E)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _setSpeed(double speed) {
    setState(() {
      _currentSpeed = speed;
      _segments.clear();
      _segments.add(
        SpeedSegmentData(
          startMs: 0,
          endMs: widget.clipDurationMs,
          startSpeed: speed,
          endSpeed: speed,
          easingName: _selectedEasing,
        ),
      );
    });
    unawaited(_applyCurve());
  }

  /// Phase E.17: apply a named velocity ramp preset to the clip.
  ///
  /// Divides the clip duration into N equal segments (where N is the
  /// preset's segment count) and assigns each segment the preset's
  /// (startSpeed, endSpeed, easing) values. The user can then fine-tune
  /// individual segments via the existing drag UI.
  void _applyVelocityPreset(_VelocityPreset preset) {
    setState(() {
      _segments.clear();
      final segCount = preset.segments.length;
      final segDuration = widget.clipDurationMs ~/ segCount;
      for (var i = 0; i < segCount; i++) {
        final (startSpeed, endSpeed, easing) = preset.segments[i];
        _segments.add(
          SpeedSegmentData(
            startMs: i * segDuration,
            endMs: (i == segCount - 1)
                ? widget.clipDurationMs
                : (i + 1) * segDuration,
            startSpeed: startSpeed,
            endSpeed: endSpeed,
            easingName: easing,
          ),
        );
      }
      // Set the current speed to the average of the preset's segment
      // speeds so the speed preset chips reflect the applied state.
      final avgSpeed = preset.segments
              .map((s) => (s.$1 + s.$2) / 2)
              .reduce((a, b) => a + b) /
          segCount;
      _currentSpeed = avgSpeed;
    });
    unawaited(_applyCurve());
  }

  void _addRampSegment() {
    setState(() {
      final midPoint = widget.clipDurationMs ~/ 2;
      _segments.clear();
      _segments.addAll([
        SpeedSegmentData(
          startMs: 0,
          endMs: midPoint,
          startSpeed: _currentSpeed,
          endSpeed: _currentSpeed * 2.0,
          easingName: _selectedEasing,
        ),
        SpeedSegmentData(
          startMs: midPoint,
          endMs: widget.clipDurationMs,
          startSpeed: _currentSpeed * 2.0,
          endSpeed: _currentSpeed,
          easingName: _selectedEasing,
        ),
      ]);
    });
    unawaited(_applyCurve());
  }

  void _resetToUniform() {
    setState(() {
      _segments.clear();
      _segments.add(
        SpeedSegmentData(
          startMs: 0,
          endMs: widget.clipDurationMs,
          startSpeed: _currentSpeed,
          endSpeed: _currentSpeed,
          easingName: 'linear',
        ),
      );
    });
    unawaited(_applyCurve());
  }

  double _canvasWidth() {
    final box = _canvasKey.currentContext?.findRenderObject() as RenderBox?;
    return box?.size.width ?? (MediaQuery.of(context).size.width - 48);
  }

  /// Nearest segment endpoint within touch reach, if any. Used both to
  /// claim drags and to let the panel scroll everywhere else.
  ({int index, bool isStart})? _hitEndpoint(Offset local) {
    const canvasHeight = 120.0;
    final canvasWidth = _canvasWidth();
    final duration = widget.clipDurationMs > 0 ? widget.clipDurationMs : 1;
    var closestDist = 36.0;
    ({int index, bool isStart})? hit;
    for (var i = 0; i < _segments.length; i++) {
      final seg = _segments[i];
      final start = Offset(
        seg.startMs / duration * canvasWidth,
        _speedToY(seg.startSpeed, canvasHeight),
      );
      final end = Offset(
        seg.endMs / duration * canvasWidth,
        _speedToY(seg.endSpeed, canvasHeight),
      );
      final startDist = (local - start).distance;
      if (startDist < closestDist) {
        closestDist = startDist;
        hit = (index: i, isStart: true);
      }
      final endDist = (local - end).distance;
      if (endDist < closestDist) {
        closestDist = endDist;
        hit = (index: i, isStart: false);
      }
    }
    return hit;
  }

  bool _hitEndpointForRecognizer(Offset local) => _hitEndpoint(local) != null;

  void _onCanvasDragStart(DragStartDetails details) {
    final hit = _hitEndpoint(details.localPosition);
    _draggingSegmentIndex = hit?.index;
    _draggingStart = hit?.isStart ?? true;
  }

  void _onCanvasDragUpdate(DragUpdateDetails details) {
    final index = _draggingSegmentIndex;
    if (index == null || index >= _segments.length) return;
    const canvasHeight = 120.0;
    final canvasWidth = _canvasWidth();
    final seg = _segments[index];

    // Vertical drag moves along the log speed axis.
    final currentSpeed = _draggingStart ? seg.startSpeed : seg.endSpeed;
    final currentY = _speedToY(currentSpeed, canvasHeight);
    final newSpeed =
        _tToSpeed(1.0 - (currentY + details.delta.dy) / canvasHeight)
            .clamp(0.1, 8.0);
    final timeDelta =
        (details.delta.dx / canvasWidth * widget.clipDurationMs).round();

    setState(() {
      if (_draggingStart) {
        final newTime = (seg.startMs + timeDelta).clamp(0, seg.endMs - 100);
        _segments[index] = seg.copyWith(
          startSpeed: newSpeed,
          startMs: newTime,
        );
      } else {
        final newTime = (seg.endMs + timeDelta)
            .clamp(seg.startMs + 100, widget.clipDurationMs);
        _segments[index] = seg.copyWith(
          endSpeed: newSpeed,
          endMs: newTime,
        );
      }
    });
    // Local-only during the drag; applied once on release (see drag end).
  }

  void _onCanvasDragEnd(DragEndDetails details) {
    _draggingSegmentIndex = null;
    unawaited(_applyCurve());
  }

  /// Applies the local segments as the clip's single speed curve.
  /// Previously this fired two unawaited calls (constant speed, then a
  /// curve the provider misread as maps), so preset taps threw inside
  /// the provider, set `lastError`, and left the timeline unchanged
  /// while the UI claimed the new speed. Now: one typed call, awaited,
  /// with revert + visible error on rejection.
  Future<void> _applyCurve() async {
    final bridgeSegments = _segments
        .map(
          (s) => BridgeSpeedSegment(
            startMs: s.startMs,
            endMs: s.endMs,
            startSpeed: s.startSpeed,
            endSpeed: s.endSpeed,
            easingName: s.easingName,
          ),
        )
        .toList();
    final ok = await ref
        .read(editorProvider.notifier)
        .setClipSpeedCurve(widget.clipId, bridgeSegments);
    if (!mounted) return;
    if (ok) {
      _appliedSpeed = _currentSpeed;
      _appliedSegments = List.of(_segments);
      return;
    }
    final error =
        ref.read(editorProvider).lastError ?? 'Could not apply speed change';
    setState(() {
      _currentSpeed = _appliedSpeed;
      _segments
        ..clear()
        ..addAll(_appliedSegments);
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(error),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
      ),
    );
  }
}

/// Log-scale mapping for the speed graph: 0.25× at the bottom edge,
/// 8× at the top, 1× at 40% height. A linear 0–8 scale crushed every
/// useful speed (0.25–2×) into the bottom eighth, colliding the axis
/// labels and the old (misplaced) mid-canvas "1x" reference line.
double _speedToT(double speed) =>
    (math.log(speed / 0.25) / math.log(32.0)).clamp(0.0, 1.0);
double _tToSpeed(double t) =>
    0.25 * math.pow(32.0, t.clamp(0.0, 1.0)).toDouble();
double _speedToY(double speed, double height) =>
    height * (1.0 - _speedToT(speed));

/// Custom painter for the speed curve visualization
class _SpeedCurvePainter extends CustomPainter {
  _SpeedCurvePainter({
    required this.segments,
    required this.durationMs,
    required this.currentSpeed,
  });
  final List<SpeedSegmentData> segments;
  final int durationMs;
  final double currentSpeed;

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = const Color(0xFF2A2A3E).withValues(alpha: 0.5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    // Horizontal gridlines sit exactly on the labelled speeds (log
    // scale, so every label is evenly spaced and readable). The 1×
    // line is emphasised — it is the only reference that matters.
    const labelSpeeds = [0.25, 0.5, 1.0, 2.0, 4.0, 8.0];
    const labelText = ['0.25×', '0.5×', '1×', '2×', '4×', '8×'];
    final refPaint = Paint()
      ..color = AppTheme.primary.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (var i = 0; i < labelSpeeds.length; i++) {
      final y = _speedToY(labelSpeeds[i], size.height);
      canvas.drawLine(
        Offset(0, y),
        Offset(size.width, y),
        labelSpeeds[i] == 1.0 ? refPaint : gridPaint,
      );
      final labelTp = TextPainter(
        text: TextSpan(
          text: labelText[i],
          style: TextStyle(
            color: labelSpeeds[i] == 1.0
                ? AppTheme.primary
                : AppTheme.textSecondary,
            fontSize: 9,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final labelY =
          (y - labelTp.height / 2).clamp(0.0, size.height - labelTp.height);
      labelTp.paint(canvas, Offset(4, labelY));
    }
    for (var i = 0; i <= 8; i++) {
      final x = size.width * i / 8;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }

    if (segments.isEmpty || durationMs == 0) return;

    // Draw speed curve
    final curvePaint = Paint()
      ..color = AppTheme.primary
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;

    final fillPaint = Paint()
      ..color = AppTheme.primary.withValues(alpha: 0.1)
      ..style = PaintingStyle.fill;

    final path = Path();
    final fillPath = Path();
    const steps = 100;

    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      final timeMs = (t * durationMs).round();

      // Find speed at this time
      var speed = 1.0;
      for (final seg in segments) {
        if (timeMs >= seg.startMs && timeMs <= seg.endMs) {
          final segT = (seg.endMs - seg.startMs) > 0
              ? (timeMs - seg.startMs) / (seg.endMs - seg.startMs)
              : 0.0;
          final easedT = _applyEasing(segT, seg.easingName);
          speed = seg.startSpeed + (seg.endSpeed - seg.startSpeed) * easedT;
          break;
        }
      }

      final x = t * size.width;
      final y = _speedToY(speed, size.height);

      if (i == 0) {
        path.moveTo(x, y);
        fillPath.moveTo(x, size.height);
        fillPath.lineTo(x, y);
      } else {
        path.lineTo(x, y);
        fillPath.lineTo(x, y);
      }
    }

    // Complete the fill path
    fillPath.lineTo(size.width, size.height);
    fillPath.close();

    canvas.drawPath(fillPath, fillPaint);
    canvas.drawPath(path, curvePaint);

    // Draw segment endpoints
    for (final seg in segments) {
      for (final entry in [
        (timeMs: seg.startMs, speed: seg.startSpeed),
        (timeMs: seg.endMs, speed: seg.endSpeed),
      ]) {
        final t = entry.timeMs / durationMs;
        final x = t * size.width;
        final y = _speedToY(entry.speed, size.height);

        // Outer glow
        canvas.drawCircle(
          Offset(x, y),
          6,
          Paint()..color = AppTheme.primary.withValues(alpha: 0.3),
        );
        // Filled circle
        canvas.drawCircle(
          Offset(x, y),
          4,
          Paint()..color = AppTheme.primary,
        );
        // Border
        canvas.drawCircle(
          Offset(x, y),
          4,
          Paint()
            ..color = AppTheme.surface
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );
      }
    }
  }

  double _applyEasing(double t, String easingName) {
    switch (easingName) {
      case 'ease_in':
        return t * t;
      case 'ease_out':
        return 1 - (1 - t) * (1 - t);
      case 'ease_in_out':
        return t < 0.5 ? 2 * t * t : 1 - (-2 * t + 2) * (-2 * t + 2) / 2;
      case 'cubic_bezier':
        // Simplified cubic bezier approximation
        return t * t * (3 - 2 * t);
      case 'linear':
      default:
        return t;
    }
  }

  @override
  bool shouldRepaint(covariant _SpeedCurvePainter oldDelegate) =>
      // Segments mutate in place during drags, so identity/length
      // checks miss live updates — repainting this small canvas on
      // every build is cheap and always correct.
      true;
}

/// Phase E.17: a named velocity ramp preset (CapCut-style).
///
/// Each preset is a list of (startSpeed, endSpeed, easing) tuples that
/// are applied as consecutive segments across the clip's duration. The
/// segments divide the clip evenly — e.g., a 3-segment preset on a
/// 10-second clip gets segments of [0-3.33s, 3.33-6.67s, 6.67-10s].
class _VelocityPreset {
  const _VelocityPreset({
    required this.name,
    required this.icon,
    required this.segments,
  });
  final String name;
  final IconData icon;
  final List<(double, double, String)> segments;
}

/// Pan recognizer that only claims drags starting on a curve endpoint.
/// Anywhere else it rejects immediately so the surrounding panel
/// scroll view keeps the gesture — the curve no longer swallows most
/// attempts to scroll the Speed panel.
class _EndpointPanRecognizer extends PanGestureRecognizer {
  _EndpointPanRecognizer(this._hitTest);

  final bool Function(Offset localPosition) _hitTest;

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerDownEvent && !_hitTest(event.localPosition)) {
      resolvePointer(event.pointer, GestureDisposition.rejected);
      return;
    }
    super.handleEvent(event);
  }
}
