import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/studio_tokens.dart';
import '../data/photo_recipe.dart';

/// Interactive tone-curve graph. Touch near a point to select and
/// drag it; tap anywhere else on the graph to add a point there
/// (then drag it, or use the sliders). Endpoints keep their input
/// position. Precise editing is available through the Input/Output
/// sliders in the hosting panel, so this never has to be
/// gesture-only.
///
/// The graph lives inside the hosting panel's vertical [ListView], so
/// the drag recognizer must win the gesture arena decisively for
/// grabs: [_CurvePanGestureRecognizer] accepts the pointer
/// immediately on touch-down when the down lands within [_grabRadius]
/// of a point, and rejects it otherwise so the panel can still scroll
/// from the rest of the graph. A plain [GestureDetector] pan loses or
/// wins unpredictably against the scroll recognizer depending on
/// drag direction — vertical point drags (the natural way to move a
/// point) were swallowed by the panel scroll on device.
///
/// Callbacks mirror the panel slider pattern: [onDragStart] before a
/// drag begins, [onChanged] with `remember: false` edits during the
/// drag, and [onDragEnd] when the gesture finishes so the panel can
/// push a single undo entry.
class PhotoCurveEditor extends StatefulWidget {
  const PhotoCurveEditor({
    super.key,
    required this.points,
    required this.curveColor,
    required this.selectedIndex,
    required this.onPointSelected,
    required this.onChanged,
    required this.onDragStart,
    required this.onDragEnd,
    this.enabled = true,
  });

  final List<PhotoCurvePoint> points;
  final Color curveColor;
  final int selectedIndex;
  final ValueChanged<int> onPointSelected;
  final ValueChanged<List<PhotoCurvePoint>> onChanged;
  final VoidCallback onDragStart;
  final VoidCallback onDragEnd;
  final bool enabled;

  @override
  State<PhotoCurveEditor> createState() => _PhotoCurveEditorState();
}

class _PhotoCurveEditorState extends State<PhotoCurveEditor> {
  static const _height = 168.0;
  static const _grabRadius = 24.0;

  /// Point being dragged, tracked locally so mid-gesture rebuilds
  /// cannot retarget the drag to a stale index.
  int? _dragIndex;

  /// Whether a claimed pan is actually in flight. The recognizer
  /// also reports cancel for touches it rejected on the way down;
  /// those must not emit a drag-end without a matching drag-start.
  bool _dragActive = false;

  Offset _toLocal(Offset position, Size size) => Offset(
        (position.dx / size.width).clamp(0, 1).toDouble(),
        (1 - position.dy / size.height).clamp(0, 1).toDouble(),
      );

  bool _withinGrabRadius(
      Offset local, Size size, List<PhotoCurvePoint> points, int index) {
    final point = points[index];
    final dx = (point.x - local.dx) * size.width;
    final dy = (point.y - local.dy) * size.height;
    return dx * dx + dy * dy <= _grabRadius * _grabRadius;
  }

  int _nearestPoint(Offset local, Size size) {
    var best = 0;
    var bestDistance = double.infinity;
    for (var i = 0; i < widget.points.length; i++) {
      final point = widget.points[i];
      final dx = (point.x - local.dx) * size.width;
      final dy = (point.y - local.dy) * size.height;
      final distance = dx * dx + dy * dy;
      if (distance < bestDistance) {
        bestDistance = distance;
        best = i;
      }
    }
    return best;
  }

  /// A touch-down claims the arena immediately only when it grabs a
  /// point; touches elsewhere (including on the line between points)
  /// reject so the hosting panel keeps its vertical scroll. Tap
  /// anywhere on the graph to insert a new point there, then drag it.
  bool _shouldClaim(Offset local) {
    if (!widget.enabled) return false;
    final size = context.size;
    if (size == null || size.isEmpty) return false;
    final normalized = _toLocal(local, size);
    final nearest = _nearestPoint(normalized, size);
    return _withinGrabRadius(normalized, size, widget.points, nearest);
  }

  List<PhotoCurvePoint> _movedPoint(int index, Offset local) {
    final points = widget.points;
    double lowerX() => index == 0 ? 0 : points[index - 1].x + 0.02;
    double upperX() =>
        index == points.length - 1 ? 1 : points[index + 1].x - 0.02;
    final point = points[index];
    final fixedInput = index == 0 || index == points.length - 1;
    final moved = PhotoCurvePoint(
      fixedInput ? point.x : local.dx.clamp(lowerX(), upperX()).toDouble(),
      local.dy,
    );
    return [...points]..[index] = moved;
  }

  static bool _samePoints(List<PhotoCurvePoint> a, List<PhotoCurvePoint> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  int _insertPoint(Offset local) {
    var index = 0;
    while (index < widget.points.length && widget.points[index].x < local.dx) {
      index++;
    }
    final lower = index == 0 ? 0.02 : widget.points[index - 1].x + 0.02;
    final upper =
        index == widget.points.length ? 0.98 : widget.points[index].x - 0.02;
    if (lower > upper) {
      // Gap too narrow for a new point; drag the nearest existing one.
      final nearest = (index - 1).clamp(0, widget.points.length - 1);
      widget.onPointSelected(nearest);
      return nearest;
    }
    final x = local.dx.clamp(lower, upper).toDouble();
    final next = [...widget.points]
      ..insert(index, PhotoCurvePoint(x, local.dy));
    widget.onPointSelected(index);
    widget.onChanged(next);
    return index;
  }

  void _panStart(DragStartDetails details) {
    if (!widget.enabled) return;
    widget.onDragStart();
    _dragActive = true;
    final size = context.size;
    if (size == null) return;
    // The recognizer accepts on touch-down, so the start position is
    // exactly where the finger landed — no slop overshoot to undo.
    final now = _toLocal(details.localPosition, size);
    final nearest = _nearestPoint(now, size);
    if (_withinGrabRadius(now, size, widget.points, nearest)) {
      _dragIndex = nearest;
      widget.onPointSelected(nearest);
      final moved = _movedPoint(nearest, now);
      // A plain touch on the point must not emit a no-op edit (it
      // would still cost an undo entry in the hosting panel).
      if (!_samePoints(moved, widget.points)) widget.onChanged(moved);
    } else if (widget.points.length < PhotoCurves.maxPoints) {
      _dragIndex = _insertPoint(now);
    } else {
      _dragIndex = null;
    }
  }

  void _panUpdate(DragUpdateDetails details) {
    if (!widget.enabled) return;
    final index = _dragIndex;
    final size = context.size;
    if (index == null || size == null || index >= widget.points.length) return;
    widget.onChanged(_movedPoint(index, _toLocal(details.localPosition, size)));
  }

  void _panEnd() {
    if (!_dragActive) return;
    _dragActive = false;
    _dragIndex = null;
    widget.onDragEnd();
  }

  /// Tap (no drag) on empty space inserts a point there. Taps near a
  /// point never reach here — the pan recognizer already claimed
  /// those touches on the way down and selected the point.
  void _tapUp(TapUpDetails details) {
    if (!widget.enabled) return;
    final size = context.size;
    if (size == null) return;
    final local = _toLocal(details.localPosition, size);
    final nearest = _nearestPoint(local, size);
    if (_withinGrabRadius(local, size, widget.points, nearest)) return;
    if (widget.points.length >= PhotoCurves.maxPoints) return;
    widget.onDragStart();
    _insertPoint(local);
    widget.onDragEnd();
  }

  @override
  Widget build(BuildContext context) {
    final points = widget.points;
    final selected = widget.selectedIndex.clamp(0, points.length - 1);
    final curveColor =
        widget.enabled ? widget.curveColor : StudioColors.textSecondary;
    // Handles need a contrasting ring: dark on a pale curve, white on
    // a saturated one.
    final ringColor = curveColor.computeLuminance() > 0.55
        ? StudioColors.canvas
        : Colors.white;
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: widget.enabled
          ? {
              _CurvePanGestureRecognizer: GestureRecognizerFactoryWithHandlers<
                  _CurvePanGestureRecognizer>(
                () => _CurvePanGestureRecognizer(shouldClaim: _shouldClaim),
                (recognizer) {
                  recognizer
                    ..onStart = _panStart
                    ..onUpdate = _panUpdate
                    ..onEnd = (_) {
                      _panEnd();
                    }
                    ..onCancel = _panEnd;
                },
              ),
              TapGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                () => TapGestureRecognizer(),
                (recognizer) => recognizer.onTapUp = _tapUp,
              ),
            }
          : const {},
      child: Semantics(
        label: 'Tone curve graph. '
            'Selected point ${selected + 1} of ${points.length}.',
        child: Container(
          decoration: BoxDecoration(
            color: StudioColors.canvas,
            borderRadius: BorderRadius.circular(StudioRadius.control),
            border: Border.all(color: StudioColors.hairline),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(StudioRadius.control - 1),
            child: CustomPaint(
              size: const Size(double.infinity, _height),
              painter: _CurvePainter(
                points: points,
                curveColor: curveColor,
                ringColor: ringColor,
                gridColor: StudioColors.textSecondary.withValues(alpha: 0.16),
                identityColor:
                    StudioColors.textSecondary.withValues(alpha: 0.4),
                selectedIndex: selected,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Pan recognizer that decides the arena on touch-down: grabs near
/// a point are accepted immediately (before the hosting scroll view
/// can claim the gesture), everything else is rejected so panel
/// scrolling from the rest of the graph still works.
class _CurvePanGestureRecognizer extends PanGestureRecognizer {
  _CurvePanGestureRecognizer({required this.shouldClaim});

  final bool Function(Offset localPosition) shouldClaim;

  @override
  void addPointer(PointerDownEvent event) {
    super.addPointer(event);
    resolve(shouldClaim(event.localPosition)
        ? GestureDisposition.accepted
        : GestureDisposition.rejected);
  }
}

class _CurvePainter extends CustomPainter {
  _CurvePainter({
    required this.points,
    required this.curveColor,
    required this.ringColor,
    required this.gridColor,
    required this.identityColor,
    required this.selectedIndex,
  });

  final List<PhotoCurvePoint> points;
  final Color curveColor;
  final Color ringColor;
  final Color gridColor;
  final Color identityColor;
  final int selectedIndex;

  Offset _map(PhotoCurvePoint point, Size size) =>
      Offset(point.x * size.width, (1 - point.y) * size.height);

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    final centerPaint = Paint()
      ..color = gridColor.withValues(alpha: gridColor.a * 1.8)
      ..strokeWidth = 1;
    for (var step = 1; step < 4; step++) {
      final paint = step == 2 ? centerPaint : gridPaint;
      final at = size.width * step / 4;
      canvas.drawLine(Offset(at, 0), Offset(at, size.height), paint);
      final horizontal = size.height * step / 4;
      canvas.drawLine(
          Offset(0, horizontal), Offset(size.width, horizontal), paint);
    }

    // Dashed identity diagonal the curve bends away from.
    final identity = Path()
      ..moveTo(0, size.height)
      ..lineTo(size.width, 0);
    final dashed = Path()..addPath(identity, Offset.zero);
    for (final metric in dashed.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final segment = metric.extractPath(distance, distance + 7);
        canvas.drawPath(
          segment,
          Paint()
            ..color = identityColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        );
        distance += 13;
      }
    }

    final curve = Path();
    const samples = 64;
    for (var i = 0; i <= samples; i++) {
      final x = i / samples;
      final offset =
          _map(PhotoCurvePoint(x, evaluatePhotoCurve(points, x)), size);
      if (i == 0) {
        curve.moveTo(offset.dx, offset.dy);
      } else {
        curve.lineTo(offset.dx, offset.dy);
      }
    }

    // Filled tint under the curve, then a soft glow under the stroke.
    final fill = Path.from(curve)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..color = curveColor.withValues(alpha: 0.13)
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      curve,
      Paint()
        ..color = curveColor.withValues(alpha: 0.16)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawPath(
      curve,
      Paint()
        ..color = curveColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round,
    );

    for (var i = 0; i < points.length; i++) {
      final centre = _map(points[i], size);
      final selected = i == selectedIndex;
      final endpoint = i == 0 || i == points.length - 1;
      if (selected) {
        canvas.drawCircle(
          centre,
          endpoint ? 17 : 15,
          Paint()..color = curveColor.withValues(alpha: 0.22),
        );
      }
      final ringPaint = Paint()
        ..color = ringColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = selected ? 2.5 : 1.5;
      if (endpoint) {
        // Endpoints are rounded squares so the fixed-input handles
        // read differently from draggable interior points.
        final rect = Rect.fromCenter(
          center: centre,
          width: selected ? 15 : 13,
          height: selected ? 15 : 13,
        );
        final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(4));
        canvas.drawRRect(rrect, Paint()..color = curveColor);
        canvas.drawRRect(rrect, ringPaint);
      } else {
        final radius = selected ? 8.5 : 7.0;
        canvas.drawCircle(centre, radius, Paint()..color = curveColor);
        canvas.drawCircle(centre, radius, ringPaint);
      }
      if (selected) {
        canvas.drawCircle(centre, 2.8, Paint()..color = ringColor);
      }
    }
  }

  @override
  bool shouldRepaint(_CurvePainter oldDelegate) =>
      oldDelegate.points != points ||
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.curveColor != curveColor ||
      oldDelegate.ringColor != ringColor ||
      oldDelegate.gridColor != gridColor ||
      oldDelegate.identityColor != identityColor;
}
