import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/extensions/context_extensions.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/studio_tokens.dart';
import '../../../core/widgets/studio_motion.dart';
import '../../../data/models/project_model.dart';
import '../../../src/rust/api/bridge_api.dart';
import '../../projects/providers/project_provider.dart';
import '../providers/editor_provider.dart';

({bool before, bool after, String? hint}) transitionEdges(
    TrackModel? track, ClipModel? clip) {
  if (track == null || clip == null || track.trackType != TrackType.video) {
    return (
      before: false,
      after: false,
      hint: 'Select a clip on a video track.'
    );
  }
  final index = track.clips.indexWhere((item) => item.id == clip.id);
  if (index < 0 || track.locked || clip.locked) {
    return (
      before: false,
      after: false,
      hint: 'Unlock the clip and its video track.'
    );
  }
  final previous = index > 0 ? track.clips[index - 1] : null;
  final next = track.clips.elementAtOrNull(index + 1);
  final left = previous != null &&
      previous.startMs + previous.durationMs == clip.startMs;
  final right = next != null && clip.startMs + clip.durationMs == next.startMs;
  final before = left &&
      !previous.locked &&
      previous.durationMs >= 2 &&
      clip.durationMs >= 2;
  final after =
      right && !next.locked && next.durationMs >= 2 && clip.durationMs >= 2;
  return (
    before: before,
    after: after,
    hint: before || after
        ? null
        : !left && !right
            ? 'Place two clips end to end on the same video track.'
            : (left && previous.locked) || (right && next.locked)
                ? 'Unlock the neighboring clip to add a transition.'
                : 'The clips are too short for a transition.'
  );
}

/// Transition picker — shows available transition types and lets the user
/// apply one to the selected clip's in-point or out-point.
class TransitionPicker extends ConsumerStatefulWidget {
  const TransitionPicker({this.closeOnApply = true, super.key});

  final bool closeOnApply;

  @override
  ConsumerState<TransitionPicker> createState() => _TransitionPickerState();
}

class _TransitionPickerState extends ConsumerState<TransitionPicker>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(vsync: this);

  void _preview(int milliseconds) {
    _motion.duration = Duration(milliseconds: milliseconds.clamp(100, 2000));
    _motion.forward(from: 0);
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  static const _motionOptions = {
    'auto': 'Default',
    'linear': 'Linear',
    'ease_in': 'Ease in',
    'ease_out': 'Ease out',
    'ease_in_out': 'Ease in and out',
  };
  String _group = 'All';
  List<TransitionTypeInfo> _transitions = [];
  bool _isApplying = false;
  bool _isLoading = true;
  String? _target;
  String _direction = 'out'; // "in" or "out"
  int? _draftDurationMs;
  String? _draftEasing;
  bool _autoTargeted = false;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
    // Same rule as Effects/Speed: with nothing selected, target the
    // clip under the playhead instead of opening a dead panel.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(editorProvider).selectedClipId != null) return;
      final target = _playheadClipId();
      if (target != null) {
        setState(() => _autoTargeted = true);
        ref.read(editorProvider.notifier).selectClip(target);
      }
    });
  }

  String? _playheadClipId() {
    final project = ref.read(currentProjectProvider);
    if (project == null) return null;
    final timeMs = ref.read(editorProvider).currentTimeMs;
    for (final track in project.tracks) {
      if (track.locked || !track.visible) continue;
      if (track.trackType != TrackType.video) {
        continue;
      }
      for (final clip in track.clips) {
        if (!clip.locked &&
            timeMs >= clip.startMs &&
            timeMs < clip.startMs + clip.durationMs) {
          return clip.id;
        }
      }
    }
    return null;
  }

  Future<void> _loadCatalog() async {
    final notifier = ref.read(editorProvider.notifier);
    final catalog = await notifier.getTransitionCatalog();
    if (mounted) {
      setState(() {
        _transitions = catalog;
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final editorState = ref.watch(editorProvider);
    final project = ref.watch(currentProjectProvider);
    final track = project?.tracks
        .where((track) =>
            track.clips.any((clip) => clip.id == editorState.selectedClipId))
        .firstOrNull;
    final selectedClip = track?.clips
        .where((clip) => clip.id == editorState.selectedClipId)
        .firstOrNull;
    final edges = transitionEdges(track, selectedClip);
    final direction = edges.before == edges.after
        ? _direction
        : edges.before
            ? 'in'
            : 'out';
    if (_direction != direction || _target != selectedClip?.id) {
      _target = selectedClip?.id;
      _direction = direction;
      _draftDurationMs = null;
      _draftEasing = null;
    }
    final shown = _transitions
        .where((item) => _group == 'All' || _family(item.icon) == _group)
        .toList();
    final selectedTransition = _direction == 'in'
        ? selectedClip?.transitionIn
        : selectedClip?.transitionOut;
    final durationMs =
        _draftDurationMs ?? selectedTransition?.durationMs ?? 500;
    final savedEasing = selectedTransition?.easing ?? 'auto';
    final easing = _draftEasing ??
        (_motionOptions.containsKey(savedEasing) ? savedEasing : 'auto');
    final canApply = (edges.before || edges.after) &&
        !_isApplying &&
        !editorState.isExporting &&
        !editorState.isImporting;

    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      children: [
        if (edges.hint != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(edges.hint!, style: context.textTheme.bodyMedium),
          )
        else if (_autoTargeted && selectedClip != null)
          const Padding(
            padding: EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Text(
              'Applying to the clip under the playhead — tap a clip to choose another.',
              style: TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
            ),
          ),
        // Direction selector
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Cut edge',
                style: context.textTheme.labelMedium?.copyWith(
                  color: AppTheme.textDisabled,
                  letterSpacing: 1,
                ),
              ),
              ChoiceChip(
                label: const Text('Before', style: TextStyle(fontSize: 11)),
                selected: _direction == 'in',
                onSelected: _isApplying || !edges.before
                    ? null
                    : (_) => _selectEdge('in'),
                visualDensity: VisualDensity.compact,
              ),
              ChoiceChip(
                label: const Text('After', style: TextStyle(fontSize: 11)),
                selected: _direction == 'out',
                onSelected: _isApplying || !edges.after
                    ? null
                    : (_) => _selectEdge('out'),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ),

        // Duration slider
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Text('Duration', style: context.textTheme.bodySmall),
              Expanded(
                child: Slider(
                  value: durationMs.clamp(100, 2000).toDouble(),
                  min: 100,
                  max: 2000,
                  divisions: 19,
                  onChanged: canApply
                      ? (v) => setState(() => _draftDurationMs = v.round())
                      : null,
                ),
              ),
              SizedBox(
                width: 50,
                child: Text(
                  '${(durationMs / 1000).toStringAsFixed(1)}s',
                  style: context.textTheme.labelSmall?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                  textAlign: TextAlign.right,
                ),
              ),
            ],
          ),
        ),

        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: DropdownButtonFormField<String>(
            initialValue: easing,
            key: ValueKey((selectedClip?.id, _direction, easing)),
            decoration: const InputDecoration(labelText: 'Motion'),
            isExpanded: true,
            items: [
              for (final option in _motionOptions.entries)
                DropdownMenuItem(value: option.key, child: Text(option.value)),
            ],
            onChanged: canApply
                ? (value) => setState(() => _draftEasing = value)
                : null,
          ),
        ),
        if (selectedTransition != null &&
            (_draftDurationMs != null || _draftEasing != null))
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              onPressed: canApply
                  ? () => _addTransition(
                        selectedTransition.transitionType,
                        durationMs,
                        easing,
                      )
                  : null,
              child: const Text('Apply changes'),
            ),
          ),
        if (_transitions.isNotEmpty)
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
            TextButton.icon(
              onPressed: () => _preview(durationMs),
              icon: const Icon(Icons.play_circle_outline_rounded, size: 18),
              label: const Text('Preview motion'),
            ),
            if (canApply)
              const Text('Hold a tile to inspect',
                  style:
                      TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
          ]),
        const Divider(height: 1),

        if (_transitions.length > 8)
          SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (final group in [
                  'All',
                  ..._transitions.map((t) => _family(t.icon)).toSet()
                ])
                  TextButton(
                      onPressed: () => setState(() => _group = group),
                      style: TextButton.styleFrom(
                          foregroundColor: _group == group
                              ? Colors.white
                              : AppTheme.textSecondary),
                      child: Text(group,
                          style: TextStyle(
                              decoration: group == _group
                                  ? TextDecoration.underline
                                  : null))),
              ])),
        if (_isLoading)
          const LinearProgressIndicator()
        else if (_transitions.isEmpty)
          const ListTile(title: Text('Transitions are unavailable'))
        else
          // Visual tiles like the Effects library: icon, name, and a
          // clear selected state — not a plain text list.
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 118,
              mainAxisExtent: 92,
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
            ),
            itemCount: shown.length,
            itemBuilder: (context, index) {
              final transition = shown[index];
              final isSelected =
                  selectedTransition?.transitionType.toLowerCase() ==
                      transition.name.replaceAll(' ', '').toLowerCase();
              return StudioPressable(
                enabled: canApply,
                scale: 0.97,
                semanticLabel: transition.displayName,
                onLongPress: () {
                  if (track == null || selectedClip == null) return;
                  final index = track.clips.indexOf(selectedClip) -
                      (_direction == 'in' ? 1 : 0);
                  String? thumbnail(ClipModel clip) => project?.mediaAssets
                      .where((asset) => asset.id == clip.assetId)
                      .firstOrNull
                      ?.thumbnailPath;
                  showDialog<void>(
                      context: context,
                      builder: (_) => _TransitionStudy(
                            transition: transition,
                            easing: easing,
                            durationMs: durationMs,
                            first: thumbnail(track.clips[index]),
                            second: thumbnail(track.clips[index + 1]),
                          ));
                },
                onTap: () =>
                    _addTransition(transition.name, durationMs, easing),
                child: Container(
                  decoration: BoxDecoration(
                    color: isSelected
                        ? AppTheme.textPrimary.withValues(alpha: 0.10)
                        : AppTheme.surfaceVariant,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: isSelected
                          ? AppTheme.textPrimary
                          : Colors.transparent,
                      width: 1.5,
                    ),
                  ),
                  child: Stack(
                    children: [
                      Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CustomPaint(
                              size: const Size(54, 32),
                              painter:
                                  _CutDiagram(transition.icon, _motion, easing),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              transition.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (isSelected)
                        const Positioned(
                          top: 6,
                          right: 6,
                          child: Icon(
                            Icons.check_circle,
                            size: 16,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        if (selectedTransition != null)
          TextButton(
            onPressed: canApply ? _removeTransition : null,
            child: const Text('Remove transition'),
          ),
      ],
    );
  }

  void _selectEdge(String direction) {
    if (_direction == direction || _isApplying) return;
    setState(() {
      _direction = direction;
      _draftDurationMs = null;
      _draftEasing = null;
    });
  }

  Future<void> _addTransition(
      String typeName, int durationMs, String easing) async {
    setState(() => _isApplying = true);
    final notifier = ref.read(editorProvider.notifier);
    final id = await notifier.addTransition(
      typeName,
      durationMs,
      _direction,
      easing: easing,
    );
    if (!mounted) return;
    setState(() {
      _isApplying = false;
      if (id != null) {
        _draftDurationMs = null;
        _draftEasing = null;
      }
    });
    if (id != null && widget.closeOnApply) Navigator.of(context).pop();
  }

  Future<void> _removeTransition() async {
    setState(() => _isApplying = true);
    await ref.read(editorProvider.notifier).removeTransition(_direction);
    if (mounted) setState(() => _isApplying = false);
  }
}

/// A small two-tone diagram of the incoming region at the cut.
class _CutDiagram extends CustomPainter {
  _CutDiagram(this.kind, this.motion, this.easing) : super(repaint: motion);
  final AnimationController motion;
  final String easing;

  double get progress {
    if (!motion.isAnimating) return .5;
    final t = motion.value;
    return _ease(t, easing, kind);
  }

  final String kind;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(rect, const Radius.circular(4)));
    canvas.drawRect(rect, Paint()..color = const Color(0xFF535B65));
    final fill = Paint()..color = const Color(0xFFDCE2E9);
    final t = progress;
    if (kind.startsWith('dip')) {
      canvas.drawRect(
          rect,
          fill
            ..color = Color.lerp(
                t < .5 ? const Color(0xFF535B65) : const Color(0xFFDCE2E9),
                kind == 'dip_black' ? Colors.black : Colors.white,
                1 - (2 * t - 1).abs())!);
    } else if (_family(kind) == 'Camera') {
      canvas.translate(rect.center.dx, rect.center.dy);
      if (kind.startsWith('spin'))
        canvas.rotate((kind == 'spin' ? 1 : -1) * t * 1.57);
      final z = kind == 'zoom_out' ? 1 - t : t;
      canvas.drawRect(
          Rect.fromCenter(
              center: Offset.zero,
              width: size.width * (.25 + .7 * z),
              height: size.height * (.25 + .7 * z)),
          fill);
    } else if (kind == 'fade' || kind == 'dissolve') {
      if (motion.isAnimating) {
        fill.color = fill.color.withValues(alpha: t);
      } else {
        fill.shader =
            const LinearGradient(colors: [Color(0xFF535B65), Color(0xFFDCE2E9)])
                .createShader(rect);
      }
      canvas.drawRect(rect, fill);
    } else {
      canvas.drawPath(_CutMask(kind, t).getClip(size), fill);
      if (kind == 'slide_left' || kind == 'slide_right') {
        final x = (kind == 'slide_left' ? 1 - t : t) * size.width;
        canvas.drawLine(
            Offset(x, 0),
            Offset(x, size.height),
            Paint()
              ..color = Colors.black
              ..strokeWidth = 2);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CutDiagram oldDelegate) =>
      kind != oldDelegate.kind ||
      easing != oldDelegate.easing ||
      motion != oldDelegate.motion;
}

String _family(String kind) {
  if (kind.startsWith('slide') ||
      kind.startsWith('cover') ||
      kind.startsWith('split')) return 'Slide';
  if (kind.startsWith('zoom') || kind.startsWith('spin')) return 'Camera';
  if (kind.startsWith('dip') || ['fade', 'dissolve', 'mosaic'].contains(kind))
    return 'Blend';
  return 'Wipe';
}

double _ease(double t, String easing, String kind) {
  final u = 1 - t;
  return switch (easing) {
    'ease_in' => t * t * t,
    'ease_out' => 1 - u * u * u,
    'ease_in_out' => t < .5 ? 4 * t * t * t : 1 - 4 * u * u * u,
    'auto'
        when kind == 'dissolve' ||
            _family(kind) == 'Camera' ||
            kind.startsWith('dip') ||
            kind.startsWith('cover') ||
            kind.startsWith('split') ||
            ['slide_up', 'slide_down', 'mosaic'].contains(kind) =>
      t * t * (3 - 2 * t),
    _ => t,
  };
}

class _CutMask extends CustomClipper<Path> {
  const _CutMask(this.kind, this.t);
  final String kind;
  final double t;

  @override
  Path getClip(Size size) {
    final rect = Offset.zero & size;
    final path = Path();
    final w = size.width, h = size.height;
    void box(double x, double y, double width, double height) =>
        path.addRect(Rect.fromLTWH(x * w, y * h, width * w, height * h));

    final edge = (1 - t) / 2;
    switch (kind) {
      case 'slide_up':
      case 'cover_up':
        box(0, 1 - t, 1, t);
      case 'slide_down':
      case 'cover_down':
        box(0, 0, 1, t);
      case 'split_close':
        box(0, 0, t / 2, 1);
        box(1 - t / 2, 0, t / 2, 1);
      case 'split_open':
      case 'barn_doors':
        box(edge, 0, t, 1);
      case 'letterbox':
        box(0, edge, 1, t);
      case 'cross_iris':
        box(edge, 0, t, 1);
        box(0, edge, 1, t);
      case 'mosaic':
      case 'checkerboard':
        for (var y = 0; y < 6; y++) {
          for (var x = 0; x < 10; x++) {
            final amount = (2 * t - (x + y) % 2).clamp(0.0, 1.0);
            box(x / 10, y / 6, amount / 10, 1 / 6);
          }
        }
      case 'blinds':
        for (var i = 0; i < 8; i++) {
          box(0, i / 8, 1, t / 8);
        }
      case 'diamond':
        path
          ..moveTo(w / 2, h * (.5 - t))
          ..lineTo(w * (.5 + t), h / 2)
          ..lineTo(w / 2, h * (.5 + t))
          ..lineTo(w * (.5 - t), h / 2)
          ..close();
      case 'diagonal_wipe':
        path
          ..lineTo(2 * w * t, 0)
          ..lineTo(0, 2 * h * t)
          ..close();
      case 'circle_wipe':
        path.addOval(Rect.fromCircle(
            center: rect.center, radius: rect.center.distance * t));
      case 'clock_wipe':
        path
          ..moveTo(w / 2, h / 2)
          ..arcTo(Rect.fromCircle(center: rect.center, radius: w), -1.571,
              6.283185 * t, false)
          ..close();
      case 'wipe_up':
        box(0, 0, 1, t);
      case 'wipe_down':
        box(0, 1 - t, 1, t);
      case 'wipe_left':
        box(0, 0, t, 1);
      case 'wipe_right':
        box(1 - t, 0, t, 1);

      case 'cover_left':
      case 'slide_left':
        box(1 - t, 0, t, 1);
      case 'cover_right':
      case 'slide_right':
        box(0, 0, t, 1);
    }
    return path;
  }

  @override
  bool shouldReclip(_CutMask oldClipper) =>
      oldClipper.t != t || oldClipper.kind != kind;
}

/// Animate existing clip thumbnails locally without editing the timeline.
class _TransitionStudy extends StatefulWidget {
  const _TransitionStudy(
      {required this.transition,
      required this.easing,
      required this.durationMs,
      required this.first,
      required this.second});
  final TransitionTypeInfo transition;
  final String easing;
  final int durationMs;
  final String? first, second;

  @override
  State<_TransitionStudy> createState() => _TransitionStudyState();
}

class _TransitionStudyState extends State<_TransitionStudy>
    with SingleTickerProviderStateMixin {
  late final animation = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: widget.durationMs.clamp(2, 2000)));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (StudioMotion.reduced(context)) {
        animation.value = .5;
      } else {
        animation.forward();
      }
    });
  }

  @override
  void dispose() {
    animation.dispose();
    super.dispose();
  }

  Widget still(String? path, String letter) {
    final placeholder = ColoredBox(
      color: letter == 'A' ? AppTheme.surfaceVariant : AppTheme.textPrimary,
      child: Center(
          child: Text(letter,
              style: TextStyle(
                  fontSize: 42,
                  color: letter == 'A' ? Colors.white : Colors.black))),
    );
    if (path == null || path.isEmpty) return placeholder;
    return Image.file(File(path),
        fit: BoxFit.cover,
        cacheWidth: 720,
        errorBuilder: (_, __, ___) => placeholder);
  }

  @override
  Widget build(BuildContext context) {
    final first = still(widget.first, 'A'), second = still(widget.second, 'B');
    final kind = widget.transition.icon;
    return Dialog(
        child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
            title: Text(widget.transition.displayName),
            subtitle: Text('Motion preview · ${widget.durationMs} ms'),
            trailing: const CloseButton()),
        AnimatedBuilder(
            animation: animation,
            builder: (_, __) {
              final t = _ease(animation.value, widget.easing, kind);
              final direction = switch (kind.split('_').last) {
                'left' => const Offset(-1, 0),
                'right' => const Offset(1, 0),
                'up' => const Offset(0, -1),
                _ => const Offset(0, 1),
              };
              final pulse = 1 - (2 * t - 1).abs();
              Widget camera(Widget child, bool incoming) {
                if (kind.startsWith('spin'))
                  return Transform.rotate(
                      angle: pulse * (kind == 'spin' ? .45 : -.45),
                      child: Transform.scale(
                          scale: 1 + pulse * .72, child: child));
                return Transform.scale(
                    scale: incoming
                        ? (kind == 'zoom_out' ? 2 - t : 1)
                        : (kind == 'zoom_in' ? 1 + t : 1),
                    child: child);
              }

              return Column(children: [
                AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ClipRect(
                        child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (kind.startsWith('dip')) ...[
                          t < .5 ? first : second,
                          ColoredBox(
                              color: (kind == 'dip_black'
                                      ? Colors.black
                                      : Colors.white)
                                  .withValues(alpha: pulse)),
                        ] else if (_family(kind) == 'Camera') ...[
                          camera(first, false),
                          Opacity(opacity: t, child: camera(second, true)),
                        ] else if (kind.startsWith('split')) ...[
                          kind == 'split_open' ? second : first,
                          for (final side in [-1, 1])
                            FractionalTranslation(
                                translation: Offset(
                                    side *
                                        (kind == 'split_open' ? t : 1 - t) /
                                        2,
                                    0),
                                child: ClipPath(
                                    clipper: _CutMask(
                                        side < 0 ? 'slide_right' : 'slide_left',
                                        .5),
                                    child:
                                        kind == 'split_open' ? first : second)),
                        ] else if (kind.startsWith('slide_') ||
                            kind.startsWith('cover_')) ...[
                          FractionalTranslation(
                              translation: direction *
                                  (kind.startsWith('cover') ? 0 : t),
                              child: first),
                          FractionalTranslation(
                              translation: direction * (t - 1), child: second),
                        ] else ...[
                          first,
                          if (kind == 'fade' || kind == 'dissolve')
                            Opacity(opacity: t, child: second)
                          else
                            ClipPath(clipper: _CutMask(kind, t), child: second),
                        ],
                      ],
                    ))),
                Row(children: [
                  IconButton(
                      tooltip: 'Replay transition',
                      icon: const Icon(Icons.replay_rounded),
                      onPressed: () => animation.forward(from: 0)),
                  Expanded(
                      child: Slider(
                          value: animation.value,
                          onChanged: (value) => animation.value = value)),
                ]),
              ]);
            }),
      ])),
    ));
  }
}
