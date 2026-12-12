import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../data/photo_recipe.dart';

/// Interactive tone-curve graph. Tap near a point to select it, tap
/// empty space to add a point there, and drag points to move them.
/// Endpoints keep their input position. Precise editing is available
/// through the Input/Output sliders in the hosting panel, so this
/// never has to be gesture-only.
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

  /// Point being dragged, tracked locally so mid-gesture rebuilds
  /// cannot retarget the drag to a stale index.
  int? _dragIndex;

  Offset _toLocal(Offset position, Size size) => Offset(
        (position.dx / size.width).clamp(0, 1).toDouble(),
        (1 - position.dy / size.height).clamp(0, 1).toDouble(),
      );

  bool _withinGrabRadius(
      Offset local, Size size, List<PhotoCurvePoint> points, int index) {
    final point = points[index];
    final dx = (point.x - local.dx) * size.width;
    final dy = (point.y - local.dy) * size.height;
    return dx * dx + dy * dy <= 24 * 24;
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

  /// Touch-down position captured by [onPanDown]. `onPanStart` only
  /// fires after the touch slop is exceeded, so its position can be
  /// tens of pixels away from where the finger actually landed —
  /// anchoring grab detection to the down position keeps fast drags
  /// from missing (or duplicating) the grabbed point.
  Offset? _downLocal;

  void _panStart(DragStartDetails details) {
    widget.onDragStart();
    final size = context.size;
    if (size == null) return;
    final now = _toLocal(details.localPosition, size);
    final anchor = _downLocal ?? now;
    final nearest = _nearestPoint(anchor, size);
    if (_withinGrabRadius(anchor, size, widget.points, nearest)) {
      _dragIndex = nearest;
      widget.onPointSelected(nearest);
      widget.onChanged(_movedPoint(nearest, now));
    } else if (widget.points.length < PhotoCurves.maxPoints) {
      _dragIndex = _insertPoint(anchor);
    } else {
      _dragIndex = null;
    }
  }

  void _panUpdate(DragUpdateDetails details) {
    final index = _dragIndex;
    final size = context.size;
    if (index == null || size == null || index >= widget.points.length) return;
    widget.onChanged(_movedPoint(index, _toLocal(details.localPosition, size)));
  }

  void _panEnd() {
    _dragIndex = null;
    _downLocal = null;
    widget.onDragEnd();
  }

  @override
  Widget build(BuildContext context) {
    final points = widget.points;
    final selected = widget.selectedIndex.clamp(0, points.length - 1);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.enabled
          ? (details) {
              final size = context.size;
              if (size == null) return;
              final local = _toLocal(details.localPosition, size);
              final nearest = _nearestPoint(local, size);
              if (_withinGrabRadius(local, size, points, nearest)) {
                widget.onPointSelected(nearest);
              }
            }
          : null,
      onPanDown: widget.enabled
          ? (details) {
              final size = context.size;
              if (size != null) {
                _downLocal = _toLocal(details.localPosition, size);
              }
            }
          : null,
      onPanStart: widget.enabled ? _panStart : null,
      onPanUpdate: widget.enabled ? _panUpdate : null,
      onPanEnd: widget.enabled ? (_) => _panEnd() : null,
      onPanCancel: widget.enabled ? _panEnd : null,
      child: Semantics(
        label: 'Tone curve graph. '
            'Selected point ${selected + 1} of ${points.length}.',
        child: CustomPaint(
          size: const Size(double.infinity, _height),
          painter: _CurvePainter(
            points: points,
            curveColor:
                widget.enabled ? widget.curveColor : AppTheme.textSecondary,
            handleColor: AppTheme.textPrimary,
            gridColor: AppTheme.textSecondary.withValues(alpha: 0.18),
            selectedIndex: selected,
          ),
        ),
      ),
    );
  }
}

class _CurvePainter extends CustomPainter {
  _CurvePainter({
    required this.points,
    required this.curveColor,
    required this.handleColor,
    required this.gridColor,
    required this.selectedIndex,
  });

  final List<PhotoCurvePoint> points;
  final Color curveColor;
  final Color handleColor;
  final Color gridColor;
  final int selectedIndex;

  Offset _map(PhotoCurvePoint point, Size size) =>
      Offset(point.x * size.width, (1 - point.y) * size.height);

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var step = 1; step < 4; step++) {
      final at = size.width * step / 4;
      canvas.drawLine(Offset(at, 0), Offset(at, size.height), gridPaint);
      final horizontal = size.height * step / 4;
      canvas.drawLine(
          Offset(0, horizontal), Offset(size.width, horizontal), gridPaint);
    }
    final border = Paint()
      ..color = gridColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawRect(Offset.zero & size, border);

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
      canvas.drawCircle(
        centre,
        selected ? 10 : 7,
        Paint()..color = curveColor,
      );
      canvas.drawCircle(
        centre,
        selected ? 10 : 7,
        Paint()
          ..color = handleColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = selected ? 2.5 : 1.5,
      );
      if (selected) {
        canvas.drawCircle(centre, 2.5, Paint()..color = handleColor);
      }
    }
  }

  @override
  bool shouldRepaint(_CurvePainter oldDelegate) =>
      oldDelegate.points != points ||
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.curveColor != curveColor;
}
