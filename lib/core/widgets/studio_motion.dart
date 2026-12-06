import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/studio_tokens.dart';

/// Shared micro-interactions for Editors Pro.
///
/// Each primitive applies one or two of the twenty interaction principles:
/// squash & stretch + anticipation on press, staggering for pose-to-pose
/// entrance, a sliding indicator for slow-in/slow-out selection changes, and
/// oversized hit areas for Fitts's law. All of them collapse to instant when
/// the platform asks for reduced motion.

/// Press feedback with squash & stretch and a spring release.
class StudioPressable extends StatefulWidget {
  const StudioPressable({
    required this.child,
    required this.onTap,
    this.onLongPress,
    this.semanticLabel,
    this.borderRadius = StudioRadius.control,
    this.scale = 0.955,
    this.haptic = true,
    this.enabled = true,
    super.key,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semanticLabel;
  final double borderRadius;
  final double scale;
  final bool haptic;

  /// Explicit enabled flag so an unavailable tool still shows its label but
  /// never fakes a working action.
  final bool enabled;

  @override
  State<StudioPressable> createState() => _StudioPressableState();
}

class _StudioPressableState extends State<StudioPressable> {
  bool _down = false;

  bool get _usable =>
      widget.enabled && (widget.onTap != null || widget.onLongPress != null);

  void _setDown(bool value) {
    if (!_usable || _down == value) return;
    setState(() => _down = value);
  }

  void _handleTap() {
    if (!_usable || widget.onTap == null) return;
    if (widget.haptic) HapticFeedback.selectionClick();
    widget.onTap!();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = StudioMotion.reduced(context);
    final scale = _down && _usable ? widget.scale : 1.0;
    return Semantics(
      button: widget.onTap != null,
      enabled: _usable,
      label: widget.semanticLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _setDown(true),
        onTapCancel: () => _setDown(false),
        onTapUp: (_) => _setDown(false),
        onTap: _handleTap,
        onLongPress: _usable ? widget.onLongPress : null,
        child: AnimatedScale(
          scale: scale,
          duration: reduce ? Duration.zero : (_down ? StudioMotion.instant : StudioMotion.fast),
          curve: _down ? StudioMotion.snappy : StudioMotion.spring,
          child: AnimatedOpacity(
            opacity: widget.enabled ? 1 : 0.38,
            duration: reduce ? Duration.zero : StudioMotion.fast,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Pose-to-pose entrance: children arrive in sequence, each easing in.
class StudioStagger extends StatefulWidget {
  const StudioStagger({
    required this.children,
    this.step = const Duration(milliseconds: 45),
    this.lead = const Duration(milliseconds: 40),
    this.offset = const Offset(0, 10),
    super.key,
  });

  final List<Widget> children;
  final Duration step;
  final Duration lead;
  final Offset offset;

  @override
  State<StudioStagger> createState() => _StudioStaggerState();
}

class _StudioStaggerState extends State<StudioStagger>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.lead + widget.step * widget.children.length,
  )..forward();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (StudioMotion.reduced(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: widget.children,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < widget.children.length; i++)
          AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              final total = _controller.duration!.inMilliseconds;
              final start = widget.step.inMilliseconds * i;
              final span = (total - start).clamp(1, total);
              final t = ((_controller.value * total - start) / span)
                  .clamp(0.0, 1.0);
              final eased = StudioMotion.standard.transform(t);
              return Opacity(
                opacity: eased,
                child: Transform.translate(
                  offset: Offset(
                    widget.offset.dx * (1 - eased),
                    widget.offset.dy * (1 - eased),
                  ),
                  child: child,
                ),
              );
            },
            child: widget.children[i],
          ),
      ],
    );
  }
}

/// Compact segmented control with a sliding pill (slow in, slow out).
class StudioSegmented extends StatelessWidget {
  const StudioSegmented({
    required this.items,
    required this.index,
    required this.onChanged,
    this.semanticLabel,
    super.key,
  });

  final List<String> items;
  final int index;
  final ValueChanged<int> onChanged;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final reduce = StudioMotion.reduced(context);
    return Semantics(
      container: true,
      label: semanticLabel,
      child: Container(
        height: 40,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: StudioColors.elevated,
          borderRadius: BorderRadius.circular(StudioRadius.control),
        ),
        child: Stack(
          children: [
            AnimatedAlign(
              alignment: Alignment(-1 + (index * 2) / (items.length - 1), 0),
              duration: reduce ? Duration.zero : StudioMotion.normal,
              curve: StudioMotion.standard,
              child: FractionallySizedBox(
                widthFactor: 1 / items.length,
                heightFactor: 1,
                child: Container(
                  decoration: BoxDecoration(
                    color: StudioColors.blue,
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ),
            Row(
              children: [
                for (var i = 0; i < items.length; i++)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        if (i == index) return;
                        HapticFeedback.selectionClick();
                        onChanged(i);
                      },
                      child: Center(
                        child: AnimatedDefaultTextStyle(
                          duration: reduce
                              ? Duration.zero
                              : StudioMotion.fast,
                          curve: StudioMotion.snappy,
                          style: TextStyle(
                            fontFamily: 'Inter',
                            fontSize: 12.5,
                            fontWeight: i == index
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: i == index
                                ? Colors.white
                                : StudioColors.textSecondary,
                          ),
                          child: Text(
                            items[i],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 36 × 4 drag affordance used by every rounded sheet.
class StudioSheetHandle extends StatelessWidget {
  const StudioSheetHandle({this.margin = const EdgeInsets.only(top: 8, bottom: 6), super.key});
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) => Center(
        child: Container(
          margin: margin,
          width: 36,
          height: 4,
          decoration: BoxDecoration(
            color: StudioColors.textTertiary,
            borderRadius: BorderRadius.circular(StudioRadius.capsule),
          ),
        ),
      );
}

/// A rounded studio sheet body: handle, title row, then content.
class StudioSheetFrame extends StatelessWidget {
  const StudioSheetFrame({
    required this.title,
    required this.child,
    this.onClose,
    this.trailing,
    this.subtitle,
    super.key,
  });

  final String title;
  final String? subtitle;
  final Widget child;
  final VoidCallback? onClose;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: StudioColors.surface,
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(StudioRadius.sheet)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const StudioSheetHandle(),
          Padding(
            padding: const EdgeInsets.fromLTRB(
                StudioSpace.x4, 0, StudioSpace.x2, StudioSpace.x3),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: StudioColors.textPrimary,
                          letterSpacing: -0.2,
                        ),
                      ),
                      if (subtitle != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            subtitle!,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: StudioColors.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (trailing != null) trailing!,
                if (onClose != null)
                  IconButton(
                    tooltip: 'Done',
                    onPressed: onClose,
                    icon: const Icon(Icons.close_rounded, size: 22),
                  ),
              ],
            ),
          ),
          Flexible(child: child),
        ],
      ),
    );
  }
}

/// Over-sized invisible hit area for compact icons (Fitts's law).
class StudioTapTarget extends StatelessWidget {
  const StudioTapTarget({
    required this.child,
    required this.onTap,
    required this.label,
    this.minSize = StudioSpace.touchTarget,
    super.key,
  });

  final Widget child;
  final VoidCallback? onTap;
  final String label;
  final double minSize;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: Tooltip(
          message: label,
          child: InkResponse(
            onTap: onTap,
            radius: minSize / 2,
            child: SizedBox(
              width: minSize,
              height: minSize,
              child: Center(child: child),
            ),
          ),
        ),
      );
}
