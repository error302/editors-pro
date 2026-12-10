import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';

/// A canvas-sized interaction layer. The outline follows the same center,
/// scale and rotation as the rendered clip.
class TransformHandles extends StatelessWidget {
  const TransformHandles({
    required this.bounds,
    required this.rotation,
    required this.onMove,
    required this.onScale,
    required this.onRotate,
    required this.onEnd,
    required this.onCancel,
    super.key,
    this.enabled = true,
  });

  final Rect bounds;
  final double rotation;
  final ValueChanged<Offset> onMove;
  final ValueChanged<double> onScale;
  final ValueChanged<double> onRotate;
  final VoidCallback onEnd;
  final VoidCallback onCancel;
  final bool enabled;

  Offset _rotated(Offset point) {
    final vector = point - bounds.center;
    return bounds.center +
        Offset(
          vector.dx * math.cos(rotation) - vector.dy * math.sin(rotation),
          vector.dx * math.sin(rotation) + vector.dy * math.cos(rotation),
        );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final canvas = Offset.zero & constraints.biggest;
      final corners = [
        _rotated(bounds.topLeft),
        _rotated(bounds.topRight),
        _rotated(bounds.bottomRight),
        _rotated(bounds.bottomLeft),
      ];
      final top = _rotated(bounds.topCenter);
      final rotationHandle = _rotated(bounds.topCenter.translate(0, -30));
      return IgnorePointer(
        ignoring: !enabled,
        child: Stack(
          fit: StackFit.expand,
          children: [
            IgnorePointer(
              child:
                  CustomPaint(painter: _Outline(corners, top, rotationHandle)),
            ),
            Positioned.fromRect(
              rect: bounds,
              child: Transform.rotate(
                angle: rotation,
                child: MouseRegion(
                  cursor: SystemMouseCursors.move,
                  child: GestureDetector(
                    key: const ValueKey('move-clip-on-canvas'),
                    behavior: HitTestBehavior.opaque,
                    onPanUpdate: (details) => onMove(details.delta),
                    onPanEnd: (_) => onEnd(),
                    onPanCancel: onCancel,
                  ),
                ),
              ),
            ),
            for (var index = 0; index < corners.length; index++)
              _handle(
                context,
                canvas,
                corners[index],
                ValueKey('clip-corner-$index'),
                SystemMouseCursors.resizeUpLeftDownRight,
                const ColoredBox(color: AppTheme.primary),
                (previous, current) {
                  final distance = (previous - bounds.center).distance;
                  if (distance > 1) {
                    onScale((current - bounds.center).distance / distance);
                  }
                },
                index: index,
              ),
            _handle(
              context,
              canvas,
              rotationHandle,
              const ValueKey('rotate-clip-on-canvas'),
              SystemMouseCursors.grab,
              const Icon(Icons.rotate_right, color: Colors.white, size: 16),
              (previous, current) {
                final before = previous - bounds.center;
                final after = current - bounds.center;
                onRotate(after.direction - before.direction);
              },
            ),
          ],
        ),
      );
    });
  }

  Widget _handle(
    BuildContext context,
    Rect canvas,
    Offset anchor,
    Key key,
    MouseCursor cursor,
    Widget mark,
    void Function(Offset previous, Offset current) drag, {
    int? index,
  }) {
    const target = 32.0;
    final center = Offset(
      anchor.dx.clamp(0, canvas.width),
      anchor.dy.clamp(0, canvas.height),
    );
    return Positioned(
      key: key,
      left: center.dx - target / 2,
      top: center.dy - target / 2,
      width: target,
      height: target,
      child: MouseRegion(
        cursor: cursor,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (details) {
            final box = context.findRenderObject()! as RenderBox;
            drag(
              box.globalToLocal(details.globalPosition - details.delta),
              box.globalToLocal(details.globalPosition),
            );
          },
          onPanEnd: (_) => onEnd(),
          onPanCancel: onCancel,
          child: Center(
            child: Container(
              width: index == null ? 22 : 12,
              height: index == null ? 22 : 12,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: index == null ? Colors.purple : AppTheme.primary,
                border: Border.all(color: Colors.white, width: 1.5),
                borderRadius: BorderRadius.circular(index == null ? 11 : 2),
              ),
              child: mark,
            ),
          ),
        ),
      ),
    );
  }
}

class _Outline extends CustomPainter {
  const _Outline(this.corners, this.top, this.rotationHandle);

  final List<Offset> corners;
  final Offset top;
  final Offset rotationHandle;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppTheme.primary
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    canvas.drawPath(Path()..addPolygon(corners, true), paint);
    canvas.drawLine(top, rotationHandle, paint..color = Colors.purple);
  }

  @override
  bool shouldRepaint(_Outline oldDelegate) =>
      oldDelegate.rotationHandle != rotationHandle ||
      oldDelegate.top != top ||
      oldDelegate.corners != corners;
}
