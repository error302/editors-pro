import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:path/path.dart' as p;

import '../../../core/constants/app_constants.dart';
import '../../../core/constants/app_icons.dart';
import '../../../core/extensions/context_extensions.dart';
import '../../../core/services/engine_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/studio_tokens.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../data/models/project_model.dart';
import '../../../src/rust/api/bridge_api.dart' show getTrackSolo, setTrackSolo;
import '../../projects/providers/project_provider.dart';
import '../providers/editor_provider.dart';
import 'audio_waveform_painter.dart';

/// Width of the fixed track-header column on the left of the timeline.
const double _kTrackHeaderWidth = 120;

/// Height of the timeline toolbar (ruler + zoom controls).
const double _kToolbarHeight = 40;

/// Maximum clip start position (1 hour) used when clamping drags.
const int _kMaxClipStartMs = 3600000;

/// Timeline panel — shows tracks and clips with a playhead.
///
class TimelinePanel extends ConsumerStatefulWidget {
  const TimelinePanel(
      {this.height, this.compact = false, this.onAddMedia, super.key});

  final double? height;
  final bool compact;
  final VoidCallback? onAddMedia;

  @override
  ConsumerState<TimelinePanel> createState() => _TimelinePanelState();
}

class _TimelinePanelState extends ConsumerState<TimelinePanel> {
  final ScrollController _horizontalScrollController = ScrollController();
  final ScrollController _verticalScrollController = ScrollController();

  /// Cached waveform data keyed by asset ID (bounded LRU cache).
  final _LruCache<String, List<double>> _waveformCache =
      _LruCache<String, List<double>>(maxSize: 32);

  /// Reflect successful engine solo changes; never indicate an unaccepted edit.
  final Set<String> _soloedTrackIds = <String>{};
  final Set<String> _pendingSoloTrackIds = <String>{};
  final Set<String> _soloHydratedTrackIds = <String>{};
  double _gestureZoom = 1;

  // Geometry for the eager empty-area scrub recognizer (see
  // _ScrubPanGestureRecognizer). Its callbacks outlive a single build,
  // so they read the latest build's values from these fields. The
  // recognizer factory is created once: replacing it per build would
  // dispose the recognizer mid-drag whenever a seek rebuilds the panel.
  double _scrubPixelsPerMs = AppConstants.timelinePixelsPerMs;
  int _scrubDurationMs = 30000;
  double _scrubPlayheadContentX = 0;
  List<Rect> _scrubClipRects = const [];

  bool _scrubRejectsDown(Offset localPosition) {
    // The playhead grab strip (in the overlay above) owns its drags.
    if ((localPosition.dx - _scrubPlayheadContentX).abs() <= 16) {
      return true;
    }
    // Clip bodies and trim handles own their drags.
    for (final rect in _scrubClipRects) {
      if (rect.contains(localPosition)) return true;
    }
    return false;
  }

  late final Map<Type, GestureRecognizerFactory> _scrubGestures =
      <Type, GestureRecognizerFactory>{
    _ScrubPanGestureRecognizer:
        GestureRecognizerFactoryWithHandlers<_ScrubPanGestureRecognizer>(
      () => _ScrubPanGestureRecognizer(rejectsDownAt: _scrubRejectsDown),
      (instance) {
        instance.onUpdate = (details) => _seekAt(
              details.localPosition.dx,
              _scrubPixelsPerMs,
              _scrubDurationMs,
            );
      },
    ),
  };

  /// Phone timelines auto-fit once per mount/project. At the old default
  /// zoom the viewport showed only ~3 seconds, so the playhead/timeline
  /// raced past during playback and made precise editing difficult.
  bool _didAutoFitZoom = false;
  String? _autoFitProjectId;
  double get _headerWidth => widget.compact ? 64 : _kTrackHeaderWidth;

  void _seekAt(double dx, double pixelsPerMs, int duration) {
    final editor = ref.read(editorProvider.notifier);
    if (ref.read(editorProvider).isPlaying) editor.togglePlayback();
    editor.seekTo((dx / pixelsPerMs).round().clamp(0, duration));
  }

  @override
  void dispose() {
    _horizontalScrollController.dispose();
    _verticalScrollController.dispose();
    super.dispose();
  }

  // Track-header toggles go through the engine (and sync back via the
  // provider), so they affect preview/export and survive save/reopen.
  // Dart-only edits here were overwritten by the next engine sync.
  void _toggleVisibility(TrackModel track) {
    unawaited(
        ref.read(editorProvider.notifier).toggleTrackVisibility(track.id));
  }

  void _toggleLock(TrackModel track) {
    unawaited(ref
        .read(editorProvider.notifier)
        .setTrackLocked(track.id, !track.locked));
  }

  void _toggleMute(TrackModel track) {
    unawaited(ref
        .read(editorProvider.notifier)
        .setTrackMuted(track.id, !track.muted));
  }

  Future<void> _toggleSolo(String trackId) async {
    if (_pendingSoloTrackIds.contains(trackId)) return;
    _pendingSoloTrackIds.add(trackId);
    try {
      if (!EngineService.instance.isInitialized) {
        throw StateError('Audio engine is unavailable');
      }
      final solo = !(await getTrackSolo(trackId: trackId));
      await setTrackSolo(trackId: trackId, solo: solo);
      if (!mounted) return;
      setState(() {
        if (solo) {
          _soloedTrackIds.add(trackId);
        } else {
          _soloedTrackIds.remove(trackId);
        }
      });
      ref.read(editorProvider.notifier).notifyRenderChanged();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not change track solo: $error')),
        );
      }
    } finally {
      _pendingSoloTrackIds.remove(trackId);
    }
  }

  Future<void> _hydrateSolo(String trackId) async {
    try {
      if (!EngineService.instance.isInitialized) return;
      final solo = await getTrackSolo(trackId: trackId);
      if (!mounted) return;
      setState(() {
        if (solo) {
          _soloedTrackIds.add(trackId);
        } else {
          _soloedTrackIds.remove(trackId);
        }
      });
    } catch (_) {
      // Solo stays off in the UI; a later rebuild may retry only if the
      // track leaves and re-enters the project.
    }
  }

  @override
  Widget build(BuildContext context) {
    final editorState = ref.watch(editorProvider);
    final project = ref.watch(currentProjectProvider);
    final tracks = project?.tracks ?? <TrackModel>[];
    for (final track in tracks) {
      if (track.trackType == TrackType.audio &&
          !_soloHydratedTrackIds.contains(track.id)) {
        _soloHydratedTrackIds.add(track.id);
        unawaited(_hydrateSolo(track.id));
      }
    }

    final pixelsPerMs =
        AppConstants.timelinePixelsPerMs * editorState.zoomLevel;
    ref.listen(editorProvider.select((state) => state.currentTimeMs),
        (_, time) {
      if (!widget.compact || !_horizontalScrollController.hasClients) return;
      final position = _horizontalScrollController.position;
      final x = time * pixelsPerMs;
      if (ref.read(editorProvider).isPlaying) {
        // Keep the playhead at a stable anchor and scroll continuously
        // instead of repeatedly jump-centring it as it exits the viewport.
        final target = (x - position.viewportDimension * 0.3)
            .clamp(position.minScrollExtent, position.maxScrollExtent);
        if ((target - position.pixels).abs() > 1) position.jumpTo(target);
      } else if (x < position.pixels ||
          x > position.pixels + position.viewportDimension) {
        position.jumpTo(
          (x - position.viewportDimension / 2)
              .clamp(position.minScrollExtent, position.maxScrollExtent),
        );
      }
    });
    // Duration derives from the synced clips' end so ruler length,
    // seek clamping and the playhead range always match the visible
    // clips — e.g. after a speed retime ripples them, when the cached
    // editor duration may still hold the pre-retime end. Falls back to
    // the engine-reported duration before any clips are loaded.
    var clipsEndMs = 0;
    for (final track in tracks) {
      for (final clip in track.clips) {
        final clipEnd = clip.startMs + clip.durationMs;
        if (clipEnd > clipsEndMs) clipsEndMs = clipEnd;
      }
    }
    final duration = clipsEndMs > 0
        ? clipsEndMs
        : (editorState.durationMs > 0 ? editorState.durationMs : 30000);
    _scrubPixelsPerMs = pixelsPerMs;
    _scrubDurationMs = duration;
    _scrubPlayheadContentX = editorState.currentTimeMs * pixelsPerMs;
    _scrubClipRects = [
      for (var i = 0; i < tracks.length; i++)
        for (final clip in tracks[i].clips)
          Rect.fromLTWH(
            clip.startMs * pixelsPerMs,
            i * AppTheme.trackHeight + 4,
            math.max(clip.durationMs * pixelsPerMs, AppTheme.clipMinWidth),
            AppTheme.trackHeight - 8,
          ),
    ];
    if (widget.compact &&
        !_didAutoFitZoom &&
        duration > 0 &&
        editorState.zoomLevel == AppConstants.defaultTimelineZoom) {
      final projectId = project?.id;
      if (_autoFitProjectId != projectId) {
        _autoFitProjectId = projectId;
        _didAutoFitZoom = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final usable = math.max(
            1.0,
            MediaQuery.sizeOf(context).width - _headerWidth,
          );
          final fitZoom =
              usable / (duration * AppConstants.timelinePixelsPerMs);
          if (fitZoom < AppConstants.defaultTimelineZoom) {
            ref.read(editorProvider.notifier).setZoom(fitZoom);
          }
        });
      }
    }
    final totalWidth = duration * pixelsPerMs + (widget.compact ? 48 : 0);
    final tracksHeight = tracks.length * AppTheme.trackHeight;

    final assets = {
      for (final asset in project?.mediaAssets ?? <MediaAssetModel>[])
        asset.id: asset,
    };

    final hasTracks = tracks.isNotEmpty;
    return Container(
      height: widget.height ??
          (widget.compact
              ? null
              : (MediaQuery.sizeOf(context).height < 500
                  ? 120
                  : AppTheme.timelineMinHeight)),
      decoration: const BoxDecoration(
        color: AppTheme.surface,
        border: Border(top: BorderSide(color: AppTheme.border, width: 1)),
      ),
      child: Column(
        children: [
          _buildTimelineToolbar(context, editorState, duration, totalWidth),
          Expanded(
            child: hasTracks
                ? Theme(
                    data: Theme.of(context).copyWith(
                      scrollbarTheme: ScrollbarThemeData(
                        thumbColor:
                            WidgetStateProperty.all(AppTheme.borderLight),
                        thickness: const WidgetStatePropertyAll(4),
                        radius: const Radius.circular(2),
                        thumbVisibility: const WidgetStatePropertyAll(false),
                      ),
                    ),
                    child: Stack(
                      children: [
                        // Vertical scroll wraps headers + tracks so they stay aligned.
                        Scrollbar(
                          controller: _verticalScrollController,
                          child: SingleChildScrollView(
                            controller: _verticalScrollController,
                            child: SizedBox(
                              height: tracksHeight,
                              child: Row(
                                children: [
                                  _buildTrackHeaders(tracks),
                                  Expanded(
                                    child: Scrollbar(
                                      controller: _horizontalScrollController,
                                      child: SingleChildScrollView(
                                        controller: _horizontalScrollController,
                                        scrollDirection: Axis.horizontal,
                                        // Track drags scrub and edit
                                        // clips; this scrollview's own pan
                                        // recognizer would win the arena
                                        // over both (it accepts at touch
                                        // slop while the scale scrub needs
                                        // twice that, and clip pans
                                        // tie-break to the ancestor).
                                        // Programmatic scrolling (playhead
                                        // follow, scrollbar) still works.
                                        physics:
                                            const NeverScrollableScrollPhysics(),
                                        child: RawGestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          gestures: _scrubGestures,
                                          child: GestureDetector(
                                            behavior: HitTestBehavior.opaque,
                                            onTapUp: (details) => _seekAt(
                                              details.localPosition.dx,
                                              pixelsPerMs,
                                              duration,
                                            ),
                                            // Single-pointer drags on empty
                                            // track areas scrub via the eager
                                            // _ScrubPanGestureRecognizer
                                            // wrapper (it rejects drags
                                            // starting on clips/the playhead
                                            // strip, whose own pans are
                                            // deeper); this scale focal-point
                                            // scrub remains as the fallback
                                            // for clip-area drags with no
                                            // clip pan. Two pointers
                                            // pinch-zoom.
                                            onScaleStart: (_) => _gestureZoom =
                                                ref
                                                    .read(editorProvider)
                                                    .zoomLevel,
                                            onScaleUpdate: (details) {
                                              if (details.pointerCount > 1) {
                                                ref
                                                    .read(
                                                        editorProvider.notifier)
                                                    .setZoom(_gestureZoom *
                                                        details.scale);
                                              } else {
                                                _seekAt(
                                                  details.localFocalPoint.dx,
                                                  pixelsPerMs,
                                                  duration,
                                                );
                                              }
                                            },
                                            child: SizedBox(
                                              width: totalWidth,
                                              child: Stack(
                                                children: tracks
                                                    .asMap()
                                                    .entries
                                                    .map((entry) {
                                                  final index = entry.key;
                                                  final track = entry.value;
                                                  return _TrackRow(
                                                    track: track,
                                                    trackIndex: index,
                                                    zoomLevel:
                                                        editorState.zoomLevel,
                                                    compact: widget.compact,
                                                    selectedClipId: editorState
                                                        .selectedClipId,
                                                    assets: assets,
                                                    waveformCache:
                                                        _waveformCache,
                                                    onClipTap:
                                                        (clipId, timeMs) {
                                                      ref
                                                          .read(editorProvider
                                                              .notifier)
                                                          .selectClip(clipId);
                                                      if (timeMs != null) {
                                                        _seekAt(
                                                            timeMs *
                                                                pixelsPerMs,
                                                            pixelsPerMs,
                                                            duration);
                                                      }
                                                    },
                                                    onTrim: (clipId, timeMs,
                                                        trimStart) {
                                                      ref
                                                          .read(editorProvider
                                                              .notifier)
                                                          .trimClipTo(
                                                            clipId: clipId,
                                                            timeMs: timeMs,
                                                            trimStart:
                                                                trimStart,
                                                          );
                                                    },
                                                    onClipDragEnd:
                                                        (clipId, finalStartMs) {
                                                      ref
                                                          .read(
                                                            editorProvider
                                                                .notifier,
                                                          )
                                                          .moveClip(
                                                            clipId: clipId,
                                                            newStartMs:
                                                                finalStartMs,
                                                          );
                                                    },
                                                  );
                                                }).toList(),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        // Playhead overlay — spans the visible track area only.
                        Positioned(
                          left: _headerWidth,
                          top: 0,
                          right: 0,
                          bottom: 0,
                          child: ClipRect(
                            child: _PlayheadIndicator(
                              compact: widget.compact,
                              currentTimeMs: editorState.currentTimeMs,
                              pixelsPerMs: pixelsPerMs,
                              scrollController: _horizontalScrollController,
                              durationMs: duration,
                              onSeekToMs: (ms) => _seekAt(
                                ms * pixelsPerMs,
                                pixelsPerMs,
                                duration,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                : _buildEmptyState(),
          ),
        ],
      ),
    );
  }

  Widget _buildTimelineToolbar(
    BuildContext context,
    EditorState state,
    int duration,
    double totalWidth,
  ) {
    return Container(
      height: _kToolbarHeight,
      decoration: const BoxDecoration(
        color: AppTheme.surface,
        border: Border(bottom: BorderSide(color: AppTheme.border, width: 1)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: _headerWidth,
            child: widget.compact
                ? PopupMenuButton<String>(
                    tooltip: 'Timeline zoom',
                    icon: const Icon(Icons.zoom_in_map, size: 18),
                    onSelected: (action) {
                      final editor = ref.read(editorProvider.notifier);
                      switch (action) {
                        case 'in':
                          editor.zoomIn();
                        case 'out':
                          editor.zoomOut();
                        case 'fit':
                          if (!_horizontalScrollController.hasClients) return;
                          final position = _horizontalScrollController.position;
                          final usable =
                              math.max(1, position.viewportDimension - 48);
                          editor.setZoom(usable /
                              (duration * AppConstants.timelinePixelsPerMs));
                          position.jumpTo(0);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'in', child: Text('Zoom in')),
                      PopupMenuItem(value: 'out', child: Text('Zoom out')),
                      PopupMenuItem(value: 'fit', child: Text('Fit timeline')),
                    ],
                  )
                : null,
          ),
          Expanded(
            child: ClipRect(
              child: AnimatedBuilder(
                animation: _horizontalScrollController,
                builder: (context, _) {
                  final offset = _horizontalScrollController.hasClients
                      ? _horizontalScrollController.offset
                      : 0.0;
                  void scrub(double x) => _seekAt(
                        x + offset,
                        AppConstants.timelinePixelsPerMs * state.zoomLevel,
                        duration,
                      );
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (details) => scrub(details.localPosition.dx),
                    // Scale focal-point scrub: reliably wins the arena
                    // during drags (plain pan recognizers on this
                    // detector were not firing under fast seeks).
                    onScaleUpdate: (details) =>
                        scrub(details.localFocalPoint.dx),
                    child: Stack(
                      children: [
                        Positioned(
                          left: -offset,
                          top: 0,
                          bottom: 0,
                          width: totalWidth,
                          child: _TimeRuler(
                            durationMs: duration,
                            zoomLevel: state.zoomLevel,
                            currentTimeMs: state.currentTimeMs,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
          if (!widget.compact) ...[
            const SizedBox(width: 8),
            _TimelineIconButton(
              icon: AppIcons.zoomOut,
              tooltip: 'Zoom out',
              size: 14,
              filled: true,
              onTap: () => ref.read(editorProvider.notifier).zoomOut(),
            ),
            const SizedBox(width: 4),
            SizedBox(
              width: 46,
              child: Text(
                '${(state.zoomLevel * 100).round()}%',
                textAlign: TextAlign.center,
                style: context.textTheme.labelSmall?.copyWith(
                  fontFamily: 'Inter',
                  fontFeatures: [FontFeature.tabularFigures()],
                  color: AppTheme.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: 4),
            _TimelineIconButton(
              icon: AppIcons.zoomIn,
              tooltip: 'Zoom in',
              size: 14,
              filled: true,
              onTap: () => ref.read(editorProvider.notifier).zoomIn(),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }

  /// Empty state shown when the project has no tracks yet.
  Widget _buildEmptyState() {
    final onAddMedia = widget.onAddMedia;
    if (onAddMedia != null) {
      return Center(
        child: TextButton.icon(
          onPressed: onAddMedia,
          icon: const Icon(Icons.add, size: 18),
          label: const Text('Add your first clip'),
        ),
      );
    }
    return const Center(child: Text('Add media to start editing'));
  }

  Widget _buildTrackHeaders(List<TrackModel> tracks) {
    return SizedBox(
      width: _headerWidth,
      child: Column(
        children: tracks.map((track) {
          return _TrackHeaderItem(
            track: track,
            compact: widget.compact,
            color: _trackColor(track.trackType),
            isSoloed: _soloedTrackIds.contains(track.id),
            onSelect: () =>
                ref.read(editorProvider.notifier).selectTrack(track.id),
            onToggleVisibility: () => _toggleVisibility(track),
            onToggleLock: () => _toggleLock(track),
            onToggleMute: () => _toggleMute(track),
            onToggleSolo: () => _toggleSolo(track.id),
          );
        }).toList(),
      ),
    );
  }
}

// ─── Top-level helpers ────────────────────────────────────────────────

Color _trackColor(TrackType type) {
  switch (type) {
    case TrackType.video:
      return StudioColors.trackVideo;
    case TrackType.audio:
      return StudioColors.trackAudio;
    case TrackType.text:
      return StudioColors.trackText;
    case TrackType.effect:
      return StudioColors.trackOverlay;
  }
}

String _trackIconPath(TrackType type) {
  switch (type) {
    case TrackType.video:
      return AppIcons.video;
    case TrackType.audio:
      return AppIcons.audio;
    case TrackType.text:
      return AppIcons.text;
    case TrackType.effect:
      return AppIcons.effects;
  }
}

String _trackTypeLabel(TrackType type) {
  switch (type) {
    case TrackType.video:
      return 'Video';
    case TrackType.audio:
      return 'Audio';
    case TrackType.text:
      return 'Text';
    case TrackType.effect:
      return 'Effect';
  }
}

/// Time ruler at the top of the timeline.
class _TimeRuler extends StatelessWidget {
  const _TimeRuler({
    required this.durationMs,
    required this.zoomLevel,
    required this.currentTimeMs,
  });

  final int durationMs;
  final double zoomLevel;
  final int currentTimeMs;

  @override
  Widget build(BuildContext context) {
    final pixelsPerMs = AppConstants.timelinePixelsPerMs * zoomLevel;
    final totalWidth = durationMs * pixelsPerMs;
    final tickInterval = _calculateTickInterval();

    // Two stacked painters: the tick/label layer only repaints when
    // duration/zoom change; the playhead line gets its own
    // RepaintBoundary so 60fps playback updates don't relayout every
    // tick label over the full timeline width.
    return Stack(
      children: [
        CustomPaint(
          size: Size(totalWidth, _kToolbarHeight),
          painter: _TimeRulerPainter(
            durationMs: durationMs,
            zoomLevel: zoomLevel,
            tickInterval: tickInterval,
          ),
        ),
        RepaintBoundary(
          child: CustomPaint(
            size: Size(totalWidth, _kToolbarHeight),
            painter: _PlayheadRulerPainter(
              durationMs: durationMs,
              zoomLevel: zoomLevel,
              currentTimeMs: currentTimeMs,
            ),
          ),
        ),
      ],
    );
  }

  int _calculateTickInterval() {
    const intervals = [100, 200, 500, 1000, 2000, 5000, 10000, 30000, 60000];
    final pixelsPerMs = AppConstants.timelinePixelsPerMs * zoomLevel;
    for (final interval in intervals) {
      if (interval * pixelsPerMs >= 16) return interval;
    }
    return 60000;
  }
}

String rulerTimecode(int ms, {bool tenths = false}) {
  final time = Duration(milliseconds: ms);
  final hours = time.inHours == 0 ? '' : '${time.inHours}:';
  final fraction = tenths ? '.${ms ~/ 100 % 10}' : '';
  return '$hours${time.shortFormatted}$fraction';
}

class _TimeRulerPainter extends CustomPainter {
  const _TimeRulerPainter({
    required this.durationMs,
    required this.zoomLevel,
    required this.tickInterval,
  });

  final int durationMs;
  final double zoomLevel;
  final int tickInterval;

  @override
  void paint(Canvas canvas, Size size) {
    final pixelsPerMs = AppConstants.timelinePixelsPerMs * zoomLevel;

    // Keep the ruler distinct from the media lanes.
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = StudioColors.surface,
    );

    // Baseline separator.
    canvas.drawLine(
      Offset(0, size.height - 1),
      Offset(size.width, size.height - 1),
      Paint()
        ..color = AppTheme.border
        ..strokeWidth = 1,
    );

    final majorPaint = Paint()
      ..color = AppTheme.textDisabled
      ..strokeWidth = 1;
    final minorPaint = Paint()
      ..color = AppTheme.textDisabled.withValues(alpha: 0.5)
      ..strokeWidth = 1;
    final textPainter = TextPainter(textDirection: TextDirection.ltr);

    // Track the last drawn label so duplicated/colliding tick labels
    // are skipped instead of overprinting (adjacent major labels can
    // truncate to the same mm:ss text at sub-second intervals, and at
    // small zooms neighbouring labels would run into each other).
    String? lastLabelText;
    double lastLabelEndX = double.negativeInfinity;
    for (var ms = 0; ms <= durationMs; ms += tickInterval) {
      final x = ms * pixelsPerMs;
      final isMajor = ms % (tickInterval * 5) == 0;
      final tickTop = isMajor ? size.height * 0.45 : size.height * 0.7;
      canvas.drawLine(
        Offset(x, tickTop),
        Offset(x, size.height - 1),
        isMajor ? majorPaint : minorPaint,
      );

      if (isMajor) {
        final label = rulerTimecode(ms, tenths: tickInterval < 200);
        textPainter.text = TextSpan(
          text: label,
          style: const TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 10,
            fontFamily: 'Inter',
            fontFeatures: [FontFeature.tabularFigures()],
            fontWeight: FontWeight.w500,
            height: 1.2,
          ),
        );
        textPainter.layout();
        final labelX = x + 4;
        final collides = labelX < lastLabelEndX + 4;
        if (!collides && label != lastLabelText) {
          textPainter.paint(canvas, Offset(labelX, 3));
          lastLabelText = label;
          lastLabelEndX = labelX + textPainter.width;
        }
      }
    }

  }

  @override
  bool shouldRepaint(covariant _TimeRulerPainter oldDelegate) =>
      durationMs != oldDelegate.durationMs ||
      zoomLevel != oldDelegate.zoomLevel ||
      tickInterval != oldDelegate.tickInterval;
}

/// Playhead line for the ruler, painted in its own RepaintBoundary
/// layer above the tick layer so playback updates don't repaint
/// (and re-layout) every tick label.
class _PlayheadRulerPainter extends CustomPainter {
  const _PlayheadRulerPainter({
    required this.durationMs,
    required this.zoomLevel,
    required this.currentTimeMs,
  });

  final int durationMs;
  final double zoomLevel;
  final int currentTimeMs;

  @override
  void paint(Canvas canvas, Size size) {
    if (currentTimeMs < 0 || currentTimeMs > durationMs) return;
    final px = currentTimeMs * AppConstants.timelinePixelsPerMs * zoomLevel;
    if (px < 0 || px > size.width) return;
    canvas.drawLine(
      Offset(px, 0),
      Offset(px, size.height),
      Paint()
        ..color = AppTheme.playheadColor
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(covariant _PlayheadRulerPainter oldDelegate) =>
      durationMs != oldDelegate.durationMs ||
      zoomLevel != oldDelegate.zoomLevel ||
      currentTimeMs != oldDelegate.currentTimeMs;
}

/// Eager horizontal scrub recognizer for empty timeline areas.
///
/// The stock recognizers lose the arena to the scrollviews' pan
/// recognizers — the scale recognizer needs 36px of focal movement
/// (2× touch slop) to accept a single-pointer pan, and the vertical
/// scroll pan accepts at 18px of vertical travel — so slow drags on
/// empty track rows scrolled the tracks instead of scrubbing whenever
/// the timeline was scrollable in either axis. This recognizer
/// accepts after 8px of horizontal travel, rejects pointer-downs
/// that land on a clip (clip move/trim pans own those) or on the
/// playhead grab strip (its pan owns that), and bows out when a
/// second finger lands so pinch-zoom (scale recognizer) owns
/// two-pointer gestures. Vertical-intent drags never accumulate
/// horizontal distance, so vertical track scrolling still works.
class _ScrubPanGestureRecognizer extends HorizontalDragGestureRecognizer {
  _ScrubPanGestureRecognizer({required this.rejectsDownAt});

  /// Whether a pointer-down at this local (content) position belongs
  /// to a clip or the playhead strip instead of empty-area scrubbing.
  final bool Function(Offset localPosition) rejectsDownAt;

  int? _primaryPointer;

  @override
  void addPointer(PointerDownEvent event) {
    if (_primaryPointer != null) {
      // Second finger: pinch-zoom owns this gesture.
      resolve(GestureDisposition.rejected);
      return;
    }
    if (rejectsDownAt(event.localPosition)) return;
    _primaryPointer = event.pointer;
    super.addPointer(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) =>
      globalDistanceMoved.abs() > 8;

  @override
  void handleEvent(PointerEvent event) {
    if ((event is PointerUpEvent || event is PointerCancelEvent) &&
        event.pointer == _primaryPointer) {
      _primaryPointer = null;
    }
    super.handleEvent(event);
  }
}

/// A single track row with its clips.
class _TrackRow extends StatelessWidget {
  const _TrackRow({
    required this.track,
    required this.trackIndex,
    required this.zoomLevel,
    required this.compact,
    required this.selectedClipId,
    required this.assets,
    required this.waveformCache,
    required this.onClipTap,
    required this.onTrim,
    required this.onClipDragEnd,
  });

  final TrackModel track;
  final int trackIndex;
  final double zoomLevel;
  final bool compact;
  final String? selectedClipId;
  final Map<String, MediaAssetModel> assets;
  final _LruCache<String, List<double>> waveformCache;
  final void Function(String clipId, int? timeMs) onClipTap;
  final void Function(String clipId, int timeMs, bool trimStart) onTrim;
  final void Function(String clipId, int finalStartMs) onClipDragEnd;

  @override
  Widget build(BuildContext context) {
    final pixelsPerMs = AppConstants.timelinePixelsPerMs * zoomLevel;

    return Positioned(
      top: trackIndex * AppTheme.trackHeight,
      left: 0,
      right: 0,
      height: AppTheme.trackHeight,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          color: AppTheme.surface,
          border: Border(bottom: BorderSide(color: AppTheme.border)),
        ),
        child: Stack(
          children: track.clips.map((clip) {
            final width = clip.durationMs * pixelsPerMs;
            final isSelected = clip.id == selectedClipId;
            final canEdit = !track.locked && !clip.locked;
            return Positioned(
              key: ValueKey(clip.id),
              left: clip.startMs * pixelsPerMs,
              top: 4,
              width: math.max(width, AppTheme.clipMinWidth),
              height: AppTheme.trackHeight - 8,
              child: _DraggableClipWidget(
                clip: clip,
                trackType: track.trackType,
                asset: assets[clip.assetId],
                isSelected: isSelected,
                pixelsPerMs: pixelsPerMs,
                onTap: (x) {
                  final offset = (x / pixelsPerMs)
                      .round()
                      .clamp(0, math.max(0, clip.durationMs - 1))
                      .toInt();
                  onClipTap(clip.id, compact ? clip.startMs + offset : null);
                },
                onMove: canEdit && (!compact || isSelected)
                    ? (start) {
                        final snapped =
                            _snapToClipEdges(clip, start, pixelsPerMs);
                        if (snapped != clip.startMs)
                          onClipDragEnd(clip.id, snapped);
                      }
                    : null,
                onTrim: canEdit && isSelected
                    ? (time, trimStart) => onTrim(clip.id, time, trimStart)
                    : null,
                waveformPeaks: waveformCache.get(clip.assetId),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  int _snapToClipEdges(ClipModel moving, int start, double pixelsPerMs) {
    var nearest = start;
    var bestDistance = 8 / pixelsPerMs;
    for (final clip in track.clips) {
      if (clip.id == moving.id) continue;
      for (final target in [
        clip.startMs + clip.durationMs,
        clip.startMs - moving.durationMs,
      ]) {
        final distance = (target - start).abs();
        if (target >= 0 && distance < bestDistance) {
          nearest = target;
          bestDistance = distance.toDouble();
        }
      }
    }
    return nearest;
  }
}

/// Gesture feedback stays local until the user releases the clip or handle.
// Tiles arrive after the cover has already been published to the project.
final filmstripReady = ValueNotifier<String?>(null);

class _DraggableClipWidget extends StatefulWidget {
  const _DraggableClipWidget({
    required this.clip,
    required this.trackType,
    required this.asset,
    required this.isSelected,
    required this.pixelsPerMs,
    required this.onTap,
    required this.onMove,
    required this.onTrim,
    this.waveformPeaks,
  });

  final ClipModel clip;
  final TrackType trackType;
  final MediaAssetModel? asset;
  final bool isSelected;
  final double pixelsPerMs;
  final ValueChanged<double> onTap;
  final ValueChanged<int>? onMove;
  final void Function(int timeMs, bool trimStart)? onTrim;
  final List<double>? waveformPeaks;

  @override
  State<_DraggableClipWidget> createState() => _DraggableClipWidgetState();
}

class _DraggableClipWidgetState extends State<_DraggableClipWidget> {
  double _offset = 0;
  bool? _trimmingStart;
  bool _moving = false;

  /// Real per-timestamp filmstrip tiles discovered next to the main
  /// thumbnail (`<asset>_tile<i>.jpg`). Refreshed only when the asset or
  /// thumbnail changes, never on playhead ticks.
  List<String> _filmstripPaths = const [];
  String? _filmstripKey;

  @override
  void initState() {
    super.initState();
    filmstripReady.addListener(_tilesReady);
    _refreshFilmstrip();
  }

  void _tilesReady() {
    if (widget.asset?.id != filmstripReady.value) return;
    _filmstripKey = null;
    setState(_refreshFilmstrip);
  }

  @override
  void dispose() {
    filmstripReady.removeListener(_tilesReady);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _DraggableClipWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    _refreshFilmstrip();
  }

  void _refreshFilmstrip() {
    final asset = widget.asset;
    final thumb = asset?.thumbnailPath;
    final key = asset == null || thumb == null ? null : '${asset.id}|$thumb';
    // Re-scan while empty: the thumbnail worker writes tiles after this
    // widget first builds, and the thumb path (the key) does not change
    // when only tiles arrive.
    if (key != null && key == _filmstripKey) return;
    _filmstripKey = key;
    if (asset == null || thumb == null || thumb.isEmpty) {
      _filmstripPaths = const [];
      return;
    }
    final dir = File(thumb).parent.path;
    final safe = asset.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    _filmstripPaths = [
      for (var i = 0; i < 32; i++)
        if (File(p.join(dir, '${safe}_tile$i.jpg')).existsSync())
          p.join(dir, '${safe}_tile$i.jpg'),
    ];
  }

  void _reset() => setState(() {
        _offset = 0;
        _moving = false;
        _trimmingStart = null;
      });

  @override
  Widget build(BuildContext context) {
    final clip = widget.clip;
    final label = widget.asset?.fileName ?? _trackTypeLabel(widget.trackType);
    final thumbnail = widget.asset?.thumbnailPath ??
        (widget.asset?.mediaType == MediaType.image
            ? widget.asset?.filePath
            : null);
    final width = clip.durationMs * widget.pixelsPerMs;
    final color = _trackColor(widget.trackType);
    final borderColor = widget.isSelected
        ? StudioColors.textPrimary
        : color.withValues(alpha: 0.48);

    return Semantics(
      button: true,
      selected: widget.isSelected,
      label: label,
      onTap: () => widget.onTap(width / 2),
      child: GestureDetector(
        excludeFromSemantics: true,
        onTapUp: (details) => widget.onTap(details.localPosition.dx),
        onHorizontalDragStart: widget.onMove == null
            ? null
            : (_) {
                setState(() => _moving = true);
              },
        onHorizontalDragUpdate: widget.onMove == null
            ? null
            : (details) {
                setState(() => _offset += details.delta.dx);
              },
        onHorizontalDragCancel: widget.onMove == null ? null : _reset,
        onHorizontalDragEnd: widget.onMove == null
            ? null
            : (_) {
                final start = (clip.startMs + _offset / widget.pixelsPerMs)
                    .round()
                    .clamp(0, _kMaxClipStartMs);
                _reset();
                if (start != clip.startMs) widget.onMove?.call(start);
              },
        child: Transform.translate(
          offset: Offset(_moving ? _offset : 0, 0),
          child: Container(
            decoration: BoxDecoration(
              color: Color.alphaBlend(
                  color.withValues(alpha: .18), StudioColors.surface),
              borderRadius: BorderRadius.circular(5),
              border: Border.all(
                color: borderColor,
                width: widget.isSelected ? 2 : 1,
              ),
            ),
            child: Stack(
              children: [
                if (widget.trackType == TrackType.video &&
                    (_filmstripPaths.isNotEmpty ||
                        (thumbnail != null && thumbnail.isNotEmpty)))
                  Positioned.fill(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LayoutBuilder(builder: (context, bounds) {
                        final paths = _filmstripPaths.isEmpty
                            ? [thumbnail!]
                            : _filmstripPaths;
                        final portrait = (widget.asset?.height ?? 0) >
                            (widget.asset?.width ?? 0);
                        final tileWidth = bounds.maxHeight.clamp(1, 1000) *
                            (portrait ? .62 : 1.12);
                        final tiles =
                            (bounds.maxWidth / tileWidth).ceil().clamp(1, 120);
                        final sourceMs = widget.asset?.durationMs ?? 0;
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: List.generate(tiles, (i) {
                            final fraction = (i + .5) / tiles;
                            final position = sourceMs > 0
                                ? (clip.trimStartMs +
                                        fraction *
                                            clip.durationMs *
                                            clip.speed) /
                                    sourceMs
                                : fraction;
                            final index = (position * paths.length)
                                .floor()
                                .clamp(0, paths.length - 1);
                            return Expanded(
                                child: Image.file(
                              File(paths[index]),
                              fit: BoxFit.cover,
                              cacheHeight: 160,
                              gaplessPlayback: true,
                              errorBuilder: (_, __, ___) =>
                                  const SizedBox.shrink(),
                            ));
                          }),
                        );
                      }),
                    ),
                  ),
                if (widget.waveformPeaks case final peaks?
                    when widget.trackType == TrackType.audio &&
                        peaks.isNotEmpty)
                  Positioned.fill(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: AudioWaveformWidget(
                        peaks: peaks,
                        color: color.withValues(alpha: 0.6),
                        width: math.max(width, AppTheme.clipMinWidth),
                        height: AppTheme.trackHeight - 8,
                      ),
                    ),
                  ),
                if (width > 36)
                  Positioned.fill(
                    left: widget.isSelected ? 14 : 7,
                    right: widget.isSelected ? 14 : 7,
                    child: Align(
                      alignment: thumbnail == null
                          ? Alignment.centerLeft
                          : Alignment.bottomLeft,
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 2),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 1),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .62),
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: Text(
                          thumbnail != null &&
                                  widget.trackType == TrackType.video
                              ? '${(clip.durationMs / 1000).toStringAsFixed(1)}s'
                              : label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontFamily: 'Inter',
                              fontWeight: FontWeight.w600,
                              fontSize: 10.5,
                              color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                if (width >= 92 &&
                    (clip.transitionIn != null || clip.transitionOut != null))
                  Positioned(
                    top: 2,
                    left: clip.transitionIn != null ? 9 : null,
                    right: clip.transitionIn == null ? 9 : null,
                    child: const IgnorePointer(
                        child: ColoredBox(
                            color: Colors.black54,
                            child: Icon(Icons.join_inner_rounded,
                                size: 15, color: Colors.white))),
                  ),
                if (widget.onTrim != null && width >= 40) ...[
                  _handle(true, width, borderColor),
                  _handle(false, width, borderColor),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _handle(bool start, double width, Color color) {
    final clip = widget.clip;
    final offset = _trimmingStart == start ? _offset.abs() : 0.0;
    return Positioned(
      left: start ? offset : null,
      right: start ? null : offset,
      top: 0,
      bottom: 0,
      width: math.min(24, width / 3),
      child: Tooltip(
        message: start ? 'Drag to trim start' : 'Drag to trim end',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (_) => setState(() => _trimmingStart = start),
          onHorizontalDragUpdate: (details) {
            final limit = width * 0.9;
            setState(() => _offset = (_offset + details.delta.dx)
                .clamp(start ? 0.0 : -limit, start ? limit : 0.0));
          },
          onHorizontalDragCancel: _reset,
          onHorizontalDragEnd: (_) {
            final boundary =
                start ? clip.startMs : clip.startMs + clip.durationMs;
            final time = (boundary + _offset / widget.pixelsPerMs).round();
            _reset();
            if (time != boundary) widget.onTrim?.call(time, start);
          },
          child: Align(
            alignment: start ? Alignment.centerLeft : Alignment.centerRight,
            child: Container(
              width: 6,
              height: 25,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Playhead indicator — a red 2px vertical line with a triangle handle
/// at the top and a time badge that scrolls horizontally with the
/// timeline. The line itself is draggable: grabbing it scrubs to an
/// exact frame/position for splitting and trimming.
class _PlayheadIndicator extends StatefulWidget {
  const _PlayheadIndicator({
    required this.compact,
    required this.currentTimeMs,
    required this.pixelsPerMs,
    required this.scrollController,
    required this.durationMs,
    required this.onSeekToMs,
  });

  final bool compact;
  final int currentTimeMs;
  final double pixelsPerMs;
  final ScrollController scrollController;
  final int durationMs;
  final ValueChanged<int> onSeekToMs;

  @override
  State<_PlayheadIndicator> createState() => _PlayheadIndicatorState();
}

class _PlayheadIndicatorState extends State<_PlayheadIndicator> {
  double _dragAccumX = 0;
  int _dragStartMs = 0;

  @override
  Widget build(BuildContext context) {
    final compact = widget.compact;
    final currentTimeMs = widget.currentTimeMs;
    final pixelsPerMs = widget.pixelsPerMs;
    final scrollController = widget.scrollController;
    return LayoutBuilder(
        builder: (context, constraints) => AnimatedBuilder(
              animation: scrollController,
              builder: (context, _) {
                final offset =
                    scrollController.hasClients ? scrollController.offset : 0.0;
                final x = currentTimeMs * pixelsPerMs - offset;
                final timeLabel = rulerTimecode(currentTimeMs, tenths: true);
                final viewport = constraints.maxWidth;
                final badgeWidth = timeLabel.length * 7.0 + 8;
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Vertical 2px line — starts below the badge and handle.
                    Positioned(
                      left: x - AppTheme.playheadWidth / 2,
                      top: compact ? 0 : 24,
                      bottom: 0,
                      child: Container(
                        width: AppTheme.playheadWidth,
                        color: AppTheme.playheadColor,
                      ),
                    ),
                    // The mobile transport already shows the timecode.
                    if (!compact && x >= 0 && x <= viewport)
                      Positioned(
                        left: (x - badgeWidth / 2)
                            .clamp(0.0, math.max(0.0, viewport - badgeWidth)),
                        top: 0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.playheadColor,
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Text(
                            timeLabel,
                            style: const TextStyle(
                              color: StudioColors.canvas,
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                              fontFamily: 'Inter',
                              fontFeatures: [FontFeature.tabularFigures()],
                              height: 1.2,
                            ),
                          ),
                        ),
                      ),
                    // Triangle handle (12×8) just below the time badge, pointing down.
                    Positioned(
                      left: x - 6,
                      top: compact ? 0 : 16,
                      child: const CustomPaint(
                        size: Size(12, 8),
                        painter: _TriangleHandlePainter(
                          color: AppTheme.playheadColor,
                        ),
                      ),
                    ),
                    // Wide invisible grab strip over the playhead line.
                    Positioned(
                      left: x - 16,
                      top: 0,
                      bottom: 0,
                      width: 32,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragStart: (_) {
                          _dragAccumX = 0;
                          _dragStartMs = widget.currentTimeMs;
                        },
                        onHorizontalDragUpdate: (details) {
                          _dragAccumX += details.delta.dx;
                          final target =
                              (_dragStartMs + _dragAccumX / pixelsPerMs)
                                  .round()
                                  .clamp(0, widget.durationMs);
                          widget.onSeekToMs(target);
                        },
                        onHorizontalDragEnd: (_) => _dragAccumX = 0,
                        onHorizontalDragCancel: () => _dragAccumX = 0,
                      ),
                    ),
                  ],
                );
              },
            ));
  }
}

/// Paints a downward-pointing triangle for the playhead handle.
class _TriangleHandlePainter extends CustomPainter {
  const _TriangleHandlePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _TriangleHandlePainter oldDelegate) =>
      color != oldDelegate.color;
}

/// Track header shown in the fixed left column. Renders the type icon,
/// name, and per-track toggles (visibility, lock, and mute/solo for audio).
class _TrackHeaderItem extends StatelessWidget {
  const _TrackHeaderItem({
    required this.track,
    required this.compact,
    required this.color,
    required this.isSoloed,
    required this.onSelect,
    required this.onToggleVisibility,
    required this.onToggleLock,
    required this.onToggleMute,
    required this.onToggleSolo,
  });

  final TrackModel track;
  final bool compact;
  final Color color;
  final bool isSoloed;
  final VoidCallback onSelect;
  final VoidCallback onToggleVisibility;
  final VoidCallback onToggleLock;
  final VoidCallback onToggleMute;
  final VoidCallback onToggleSolo;

  @override
  Widget build(BuildContext context) {
    final isAudio = track.trackType == TrackType.audio;
    final muted = track.muted;

    if (compact) {
      return SizedBox(
        height: AppTheme.trackHeight,
        child: PopupMenuButton<VoidCallback>(
          tooltip: '${track.name} track controls',
          onSelected: (action) => action(),
          itemBuilder: (_) => [
            PopupMenuItem(value: onSelect, child: const Text('Select track')),
            PopupMenuItem(
                value: onToggleVisibility,
                child: Text(track.visible ? 'Hide track' : 'Show track')),
            PopupMenuItem(
                value: onToggleLock,
                child: Text(track.locked ? 'Unlock track' : 'Lock track')),
            if (isAudio) ...[
              PopupMenuItem(
                  value: onToggleMute,
                  child: Text(muted ? 'Unmute track' : 'Mute track')),
              PopupMenuItem(
                  value: onToggleSolo,
                  child: Text(isSoloed ? 'Turn solo off' : 'Solo track')),
            ],
          ],
          child: DecoratedBox(
            decoration: const BoxDecoration(
              color: AppTheme.surfaceVariant,
              border: Border(
                right: BorderSide(color: AppTheme.border),
                bottom: BorderSide(color: AppTheme.border),
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AppIcon(
                  track.locked
                      ? AppIcons.lock
                      : _trackIconPath(track.trackType),
                  size: 15,
                  color: track.visible ? color : AppTheme.textDisabled,
                ),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    track.name,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                    style: context.textTheme.labelSmall,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      height: AppTheme.trackHeight,
      decoration: const BoxDecoration(
        color: AppTheme.surfaceVariant,
        border: Border(
          right: BorderSide(color: AppTheme.border, width: 1),
          bottom: BorderSide(color: AppTheme.border, width: 1),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top: icon + name (tap to select the track).
          Expanded(
            child: GestureDetector(
              onTap: onSelect,
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.only(left: 8, top: 4, right: 4),
                child: Row(
                  children: [
                    Semantics(
                      container: true,
                      excludeSemantics: true,
                      label: '${_trackTypeLabel(track.trackType)} track',
                      child: Opacity(
                        opacity: 0.8,
                        child: AppIcon(
                          _trackIconPath(track.trackType),
                          size: 14,
                          color: color,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        track.name,
                        style: context.textTheme.labelMedium?.copyWith(
                          color: AppTheme.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          // Bottom: per-track toggles row.
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 4, bottom: 2),
            child: Row(
              children: [
                _TimelineIconButton(
                  icon: track.visible ? AppIcons.visible : AppIcons.hidden,
                  tooltip: track.visible ? 'Hide track' : 'Show track',
                  size: 14,
                  color: track.visible
                      ? AppTheme.primaryLight
                      : AppTheme.textDisabled,
                  onTap: onToggleVisibility,
                ),
                _TimelineIconButton(
                  icon: track.locked ? AppIcons.lock : AppIcons.unlock,
                  tooltip: track.locked ? 'Unlock track' : 'Lock track',
                  size: 14,
                  color: track.locked ? AppTheme.error : AppTheme.textDisabled,
                  onTap: onToggleLock,
                ),
                if (isAudio) ...[
                  _TimelineIconButton(
                    icon: AppIcons.audio,
                    tooltip: muted ? 'Unmute audio track' : 'Mute audio track',
                    size: 14,
                    color: muted ? AppTheme.error : AppTheme.textDisabled,
                    onTap: onToggleMute,
                  ),
                  _LabelToggleButton(
                    label: 'S',
                    active: isSoloed,
                    activeColor: AppTheme.warning,
                    onTap: onToggleSolo,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact SVG icon button used in the toolbar and track headers.
class _TimelineIconButton extends StatelessWidget {
  const _TimelineIconButton({
    required this.icon,
    this.tooltip,
    this.onTap,
    this.color,
    this.size = 16,
    this.filled = false,
  });

  final String icon;
  final String? tooltip;
  final VoidCallback? onTap;
  final Color? color;
  final double size;

  /// When true, renders a small [AppTheme.surfaceVariant] rounded square
  /// behind the icon — used for the zoom controls in the toolbar.
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final effectiveColor = color ?? AppTheme.textSecondary;
    final iconWidget = SvgPicture.asset(
      icon,
      width: size,
      height: size,
      colorFilter: ColorFilter.mode(
        effectiveColor,
        BlendMode.srcIn,
      ),
    );

    final Widget button;
    if (filled) {
      button = Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
          child: Container(
            width: 24,
            height: 24,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppTheme.surfaceVariant,
              borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
              border: Border.all(color: AppTheme.border, width: 1),
            ),
            child: iconWidget,
          ),
        ),
      );
    } else {
      button = Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(4),
          child: SizedBox(
            width: 24,
            height: 24,
            child: Center(child: iconWidget),
          ),
        ),
      );
    }

    final tooltipMessage = tooltip;
    if (tooltipMessage == null) return button;
    return Tooltip(
      message: tooltipMessage,
      child: button,
    );
  }
}

/// Small monospace label toggle (M / S) for audio tracks.
class _LabelToggleButton extends StatelessWidget {
  const _LabelToggleButton({
    required this.label,
    required this.active,
    required this.activeColor,
    this.onTap,
  });

  final String label;
  final bool active;
  final Color activeColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final effectiveColor = active ? activeColor : AppTheme.textSecondary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(4),
        child: Container(
          width: 20,
          height: 20,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? activeColor.withValues(alpha: 0.18)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: effectiveColor,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              fontFamily: 'Inter',
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

/// Simple bounded LRU cache used for waveform peaks.
class _LruCache<K, V> {
  _LruCache({required this.maxSize});

  final int maxSize;
  final LinkedHashMap<K, V> _map = LinkedHashMap<K, V>();

  V? get(K key) {
    final value = _map.remove(key);
    if (value != null) {
      _map[key] = value;
    }
    return value;
  }

  void put(K key, V value) {
    _map.remove(key);
    _map[key] = value;
    while (_map.length > maxSize) {
      _map.remove(_map.keys.first);
    }
  }

  void clear() => _map.clear();
}
