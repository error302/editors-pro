import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;
import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/extensions/context_extensions.dart';
import '../../../core/services/engine_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/project_model.dart';
import '../../../src/rust/api/bridge_api.dart' show KeyframeInfo;
import '../../projects/providers/project_provider.dart';
import '../providers/editor_provider.dart';
import 'mobile_clip_tools.dart' show selectedTimelineClip;
import 'proxy_status_badge.dart';
import 'safe_zones_overlay.dart';
import 'text_overlay_handle.dart';
import 'transform_handles.dart';

enum SafeZoneType { actionSafe, titleSafe, centerCross, thirds, centerMarker }

/// Video preview viewport — displays the current frame rendered by the
/// Rust engine and provides playback controls.
///
/// Phase 4 improvements:
/// - Continuous frame decode loop during playback (not just on time change)
/// - Debounced scrub rendering during manual seek
/// - Frame prefetch during idle for smoother playback startup
class PreviewViewport extends ConsumerStatefulWidget {
  const PreviewViewport({super.key, this.frameLoader, this.compact = false});

  final bool compact;

  /// Tests can exercise caching and mutation refresh without loading native code.
  @visibleForTesting
  final Future<Uint8List> Function(int timeMs)? frameLoader;

  @override
  ConsumerState<PreviewViewport> createState() => _PreviewViewportState();
}

class _PreviewViewportState extends ConsumerState<PreviewViewport> {
  /// Encoded bytes for the current frame, or null when no frame
  /// is available.
  Uint8List? _currentFrameBytes;

  /// Whether the safe zones overlay is visible.
  bool _showSafeZones = false;

  /// Currently enabled safe zone types.
  Set<SafeZoneType> _enabledSafeZones = const {
    SafeZoneType.actionSafe,
    SafeZoneType.titleSafe,
  };

  SafeZoneConfig get _safeZoneConfig => SafeZoneConfig(
        showActionSafe: _enabledSafeZones.contains(SafeZoneType.actionSafe),
        showTitleSafe: _enabledSafeZones.contains(SafeZoneType.titleSafe),
        showCenter: _enabledSafeZones.contains(SafeZoneType.centerCross) ||
            _enabledSafeZones.contains(SafeZoneType.centerMarker),
        showRuleOfThirds: _enabledSafeZones.contains(SafeZoneType.thirds),
      );

  int _stepFrame(int currentTimeMs, int direction) {
    final fps = ref.read(currentProjectProvider)?.fps ?? 30;
    final currentFrame = (currentTimeMs * fps / 1000).round();
    return ((currentFrame + direction) * 1000 / fps).round();
  }

  /// LRU cache of the last 10 rendered frames keyed by time position.
  final _frameCache = _LruCache<(int, int), Uint8List>(maxSize: 10);

  /// Whether a frame request is currently in-flight.
  bool _fetchingFrame = false;
  int? _queuedFrameTime;
  int _frameGeneration = 0;
  String? _lastFrameError;

  /// Timer for continuous frame fetching during playback.
  Timer? _playbackDecodeTimer;

  /// Last timeline frame index requested during playback. Playback advances
  /// the playhead faster than the project frame rate, so without this the
  /// viewport would ask for (and decode) duplicate frames.
  int? _lastDecodedFrameIndex;

  @override
  void initState() {
    super.initState();
    // Listen to time changes and request frames.
    ref.listenManual(
      editorProvider.select((s) => s.currentTimeMs),
      _onTimeChanged,
      fireImmediately: true,
    );

    ref.listenManual(editorProvider.select((state) => state.renderRevision),
        (_, __) {
      _invalidateFrames();
    });
    ref.listenManual(currentProjectProvider, (previous, next) {
      if (previous?.id != next?.id) {
        setState(() {
          _currentFrameBytes = null;
          _lastFrameError = null;
        });
      }
      _invalidateFrames();
    });

    // Listen to playback state changes to start/stop continuous decode
    ref.listenManual(
      editorProvider.select((s) => s.isPlaying),
      _onPlaybackChanged,
    );
    // Changing editor layout can replace the viewport while the clock runs.
    if (ref.read(editorProvider).isPlaying) _startContinuousDecode();
  }

  @override
  void dispose() {
    _playbackDecodeTimer?.cancel();
    super.dispose();
  }

  void _invalidateFrames() {
    _frameGeneration++;
    _frameCache.clear();
    _requestFrame(ref.read(editorProvider).currentTimeMs);
  }

  void _onTimeChanged(int? previous, int next) {
    // During playback, the continuous decode timer handles frame fetching.
    // We only request frames here for manual seeks.
    final isPlaying = ref.read(editorProvider).isPlaying;
    if (!isPlaying) {
      _requestFrame(next);
    }
  }

  void _onPlaybackChanged(bool? wasPlaying, bool isPlaying) {
    if (isPlaying) {
      _startContinuousDecode();
    } else {
      _stopContinuousDecode();
      // When playback stops, render the current frame
      _requestFrame(ref.read(editorProvider).currentTimeMs);
    }
  }

  /// Start continuous frame decode during playback.
  ///
  /// Ticks at ~60 Hz and lets [_requestFrame]'s in-flight suppression decide
  /// the real rate: a fast decode shows every frame, a slow one simply skips
  /// requests. The old fixed 66 ms timer capped preview at ~15 fps no matter
  /// how fast the engine was, which made 30 fps footage look choppy. The
  /// request cadence is capped at 60 fps even for 120 fps projects: asking
  /// the engine for 120 decodes/s when the source is 30/60 fps only contends
  /// for the bridge lock and makes motion feel slower, not smoother.
  void _startContinuousDecode() {
    _playbackDecodeTimer?.cancel();
    _lastDecodedFrameIndex = null;
    _playbackDecodeTimer = Timer.periodic(const Duration(milliseconds: 16), (
      _,
    ) {
      if (!mounted) return;
      final state = ref.read(editorProvider);
      if (!state.isPlaying) {
        _stopContinuousDecode();
        return;
      }
      final fps = ref.read(currentProjectProvider)?.fps ?? 0;
      final effectiveFps = fps > 60 ? 60.0 : fps;
      final frameInterval = effectiveFps > 0 ? 1000 / effectiveFps : 0;
      // Without a known frame rate there is no bucket to dedup on: the old
      // frameIndex == -1 check meant exactly one frame was ever requested
      // during playback, stranding the preview if that frame was discarded
      // (far seek) or failed. Request every tick and let _fetchingFrame
      // suppression throttle instead.
      if (frameInterval > 0) {
        final frameIndex = (state.currentTimeMs / frameInterval).floor();
        if (frameIndex == _lastDecodedFrameIndex) return;
        _lastDecodedFrameIndex = frameIndex;
      }
      _requestFrame(state.currentTimeMs);
    });
  }

  /// Stop the continuous decode loop.
  void _stopContinuousDecode() {
    _playbackDecodeTimer?.cancel();
    _playbackDecodeTimer = null;
  }

  Future<void> _requestFrame(int timeMs, {bool isRetry = false}) async {
    if (widget.frameLoader == null && !EngineService.instance.isInitialized)
      return;
    if (_fetchingFrame) {
      _queuedFrameTime = timeMs;
      return;
    }
    final revision = ref.read(editorProvider).renderRevision;
    final project = ref.read(currentProjectProvider);
    final projectId = project?.id;
    final generation = _frameGeneration;
    // Bound the long edge, including portrait projects. The native preview
    // renders the same composition, then resizes and encodes it as JPEG.
    final width = project?.width ?? 1920;
    final height = project?.height ?? 1080;
    final previewWidth =
        ref.read(editorProvider).isPlaying && widget.frameLoader == null
            ? math.max(1, (720 * width / math.max(width, height)).round())
            : 0;
    final cacheKey = (timeMs, previewWidth);

    // Check the cache first.
    final cached = _frameCache.get(cacheKey);
    if (cached != null) {
      if (mounted) {
        setState(() {
          _currentFrameBytes = cached;
          _lastFrameError = null;
        });
      }
      return;
    }

    _fetchingFrame = true;
    var failed = false;
    try {
      final apiTime = BigInt.from(timeMs);
      final bytes = await (widget.frameLoader?.call(timeMs) ??
          (previewWidth == 0
              ? EngineService.instance.api.getFrame(timeMs: apiTime)
              : EngineService.instance.api
                  .getFramePreview(timeMs: apiTime, maxWidth: previewWidth)));

      if (!mounted) return;
      if (generation != _frameGeneration ||
          revision != ref.read(editorProvider).renderRevision ||
          projectId != ref.read(currentProjectProvider)?.id) {
        _queuedFrameTime = ref.read(editorProvider).currentTimeMs;
        return;
      }

      // Only apply if the user hasn't moved on to a very different position.
      // Paused, require the exact playhead: a preview-width (720) JPEG
      // issued just before pause must not be discarded for its width —
      // showing it beats the placeholder, and the pause-triggered request
      // (queued behind this one) replaces it with the full-size frame.
      // The cache key still records the issue width, so the full-size
      // slot is never poisoned by a preview-width entry.
      final currentTimeMs = ref.read(editorProvider).currentTimeMs;
      if (bytes.isNotEmpty &&
          (ref.read(editorProvider).isPlaying
              ? (currentTimeMs - timeMs).abs() < 500
              : currentTimeMs == timeMs)) {
        _frameCache.put(cacheKey, bytes);
        setState(() {
          _currentFrameBytes = bytes;
          _lastFrameError = null;
        });
      }
    } catch (e) {
      failed = true;
      developer.log(
        'getFrame failed at ${timeMs}ms: $e',
        name: 'PreviewViewport',
      );
      if (mounted) {
        setState(() => _lastFrameError = '$e');
      }
      // Leave the previous frame (or placeholder) in place.
    } finally {
      _fetchingFrame = false;
      // The decoding indicator is driven by _fetchingFrame; an empty/failed
      // frame takes no setState above, so rebuild here or the spinner (and
      // any pumpAndSettle) would spin forever.
      if (mounted && _currentFrameBytes == null) setState(() {});
      final queued = _queuedFrameTime;
      _queuedFrameTime = null;
      if (mounted && queued != null) {
        unawaited(_requestFrame(queued));
      } else if (mounted && failed && !isRetry) {
        // A thrown decode (e.g. decoder not ready yet on the first
        // request after a seek) with nothing queued would leave the
        // placeholder stuck until the next seek, so retry the current
        // position once. Empty results are legitimate placeholders
        // (gaps) and intentionally not retried — the next seek,
        // revision change, or play re-requests them. Retry the CURRENT
        // position rather than requiring now == timeMs: if the playhead
        // advanced a few ms during the failed decode (playback) the
        // exact-equality guard silently stranded the placeholder, and
        // a real seek/revision change would have queued a request
        // (handled above) instead of reaching this branch.
        final now = ref.read(editorProvider).currentTimeMs;
        unawaited(_requestFrame(now, isRetry: true));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final editorState = ref.watch(editorProvider);
    final project = ref.watch(currentProjectProvider);

    return Container(
      color: Colors.black,
      child: Column(
        children: [
          // Overlay toggle toolbar (above preview)
          if (!widget.compact) _buildOverlayToolbar(context, editorState),

          // Preview area
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio:
                    (project?.width ?? 1920) / (project?.height ?? 1080),
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: AppTheme.border, width: 1),
                  ),
                  child: Stack(
                    children: [
                      // Video frame display
                      Center(child: _buildPreviewContent(context, editorState)),

                      // Proxy state is visible on phone and desktop alike.
                      const Positioned(
                        top: 8,
                        left: 8,
                        child: ProxyStatusBadge(),
                      ),

                      // Safe zones overlay
                      if (_showSafeZones)
                        SafeZonesOverlay(config: _safeZoneConfig),

                      // Text overlay handles for selected text clips
                      _buildTextOverlayHandles(context, editorState),

                      // Transform handles for selected clips (move, scale, rotate)
                      _buildTransformHandles(context, editorState),

                      // Playback controls overlay
                      if (!widget.compact &&
                          !editorState.isPlaying &&
                          editorState.selectedClipId == null)
                        Center(
                          child: GestureDetector(
                            onTap: () => ref
                                .read(editorProvider.notifier)
                                .togglePlayback(),
                            child: Container(
                              width: 64,
                              height: 64,
                              decoration: const BoxDecoration(
                                color: AppTheme.primary,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.play_arrow,
                                color: Colors.white,
                                size: 36,
                              ),
                            ),
                          ),
                        ),

                      // Playback speed indicator
                      if (editorState.playbackSpeed != 1.0)
                        Positioned(
                          top: 8,
                          right: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.surfaceVariant,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              '${editorState.playbackSpeed}x',
                              style: const TextStyle(
                                color: AppTheme.textPrimary,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),

                      // Decoding indicator
                      if (_fetchingFrame && _currentFrameBytes == null)
                        const Positioned(
                          bottom: 8,
                          right: 8,
                          child: SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppTheme.primary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // Scrub bar below preview
          if (widget.compact)
            _buildMobileTransport(context, editorState)
          else
            _buildScrubBar(context, editorState),
        ],
      ),
    );
  }

  Widget _buildMobileTransport(BuildContext context, EditorState state) {
    final editor = ref.read(editorProvider.notifier);
    final hasMedia = state.durationMs > 0 && !state.isImporting;
    void step(int direction) {
      if (state.isPlaying) editor.togglePlayback();
      editor.seekTo(_stepFrame(state.currentTimeMs, direction));
    }

    return Material(
      color: AppTheme.surface,
      // Shrink-wrap the tap targets: the default 48 px padded targets make the
      // transport row overflow on phone-landscape widths.
      child: Theme(
        data: Theme.of(context)
            .copyWith(materialTapTargetSize: MaterialTapTargetSize.shrinkWrap),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  label: 'Playhead time',
                  child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        Duration(milliseconds: state.currentTimeMs).formatted,
                        textAlign: TextAlign.center,
                        style: context.textTheme.labelMedium?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      )),
                ),
              ),
              IconButton(
                tooltip: 'Previous frame',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                onPressed:
                    hasMedia && state.currentTimeMs > 0 ? () => step(-1) : null,
                icon: const Icon(Icons.skip_previous, size: 20),
              ),
              IconButton.filledTonal(
                tooltip: state.isPlaying ? 'Pause' : 'Play',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 36),
                onPressed: hasMedia ? editor.togglePlayback : null,
                icon: Icon(state.isPlaying ? Icons.pause : Icons.play_arrow,
                    size: 22),
              ),
              IconButton(
                tooltip: 'Next frame',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                onPressed: hasMedia && state.currentTimeMs < state.durationMs
                    ? () => step(1)
                    : null,
                icon: const Icon(Icons.skip_next, size: 20),
              ),
              Expanded(
                child: Semantics(
                  label: 'Project duration',
                  child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        Duration(milliseconds: state.durationMs).formatted,
                        textAlign: TextAlign.center,
                        style: context.textTheme.labelSmall?.copyWith(
                          color: AppTheme.textSecondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      )),
                ),
              ),
              GestureDetector(
                onLongPress: _showSafeZonePicker,
                child: IconButton(
                  tooltip: 'Safe zones',
                  isSelected: _showSafeZones,
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 36, minHeight: 36),
                  onPressed: () =>
                      setState(() => _showSafeZones = !_showSafeZones),
                  icon: const Icon(Icons.crop_free, size: 17),
                ),
              ),
              // Real per-track/master meters. The desktop layout exposes this
              // in the viewer toolbar; phones need it here or the meters are
              // unreachable on the primary target.
              IconButton(
                tooltip: 'Audio meters',
                isSelected: state.showAudioMeterBridge,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                onPressed: () =>
                    ref.read(editorProvider.notifier).toggleAudioMeterBridge(),
                icon: const Icon(Icons.graphic_eq, size: 17),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Build the overlay toggle toolbar above the preview viewport.
  ///
  /// Contains toggle buttons for:
  /// - Safe zones overlay
  /// - Zebra (overexposure warning) overlay
  /// - Frame step backward/forward buttons
  Widget _buildOverlayToolbar(BuildContext context, EditorState editorState) {
    return Container(
      height: 32,
      decoration: const BoxDecoration(
        color: AppTheme.surface,
        border: Border(bottom: BorderSide(color: AppTheme.border)),
      ),
      child: Row(
        children: [
          // Frame step backward
          IconButton(
            icon: const Icon(Icons.skip_previous, size: 16),
            tooltip: 'Previous frame',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            color: AppTheme.textSecondary,
            onPressed: () {
              final newTime = _stepFrame(editorState.currentTimeMs, -1)
                  .clamp(0, editorState.durationMs);
              ref.read(editorProvider.notifier).seekTo(newTime);
            },
          ),

          // Frame step forward
          IconButton(
            icon: const Icon(Icons.skip_next, size: 16),
            tooltip: 'Next frame',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            color: AppTheme.textSecondary,
            onPressed: () {
              final newTime = _stepFrame(editorState.currentTimeMs, 1)
                  .clamp(0, editorState.durationMs);
              ref.read(editorProvider.notifier).seekTo(newTime);
            },
          ),

          Container(width: 1, height: 16, color: AppTheme.border),

          // Safe zones toggle
          _OverlayToggleButton(
            icon: Icons.crop_free,
            label: 'Safe',
            isActive: _showSafeZones,
            onTap: () {
              setState(() => _showSafeZones = !_showSafeZones);
            },
            onLongPress: () {
              // Long press opens safe zone type selector
              _showSafeZonePicker();
            },
          ),

          const Spacer(),

          // Active overlay indicators
          if (_showSafeZones)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: AppTheme.primary.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(AppTheme.radiusFull),
              ),
              child: Text(
                [
                  if (_showSafeZones) 'SAFE',
                ].join(' + '),
                style: const TextStyle(
                  color: AppTheme.primaryLight,
                  fontSize: 9,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Show a dialog to pick which safe zone types to display.
  void _showSafeZonePicker() {
    showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              backgroundColor: AppTheme.surface,
              title: const Text(
                'Safe Zone Types',
                style: TextStyle(color: AppTheme.textPrimary, fontSize: 16),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: SafeZoneType.values.map((type) {
                  final isEnabled = _enabledSafeZones.contains(type);
                  return CheckboxListTile(
                    value: isEnabled,
                    title: Text(
                      _safeZoneTypeName(type),
                      style: const TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 13,
                      ),
                    ),
                    subtitle: Text(
                      _safeZoneTypeDescription(type),
                      style: const TextStyle(
                        color: AppTheme.textDisabled,
                        fontSize: 10,
                      ),
                    ),
                    activeColor: AppTheme.primary,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    onChanged: (checked) {
                      setDialogState(() {
                        final newZones = Set<SafeZoneType>.from(
                          _enabledSafeZones,
                        );
                        if (checked == true) {
                          newZones.add(type);
                        } else {
                          newZones.remove(type);
                        }
                        _enabledSafeZones = newZones;
                      });
                      setState(() {});
                    },
                  );
                }).toList(),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Done'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  String _safeZoneTypeName(SafeZoneType type) {
    switch (type) {
      case SafeZoneType.actionSafe:
        return 'Action Safe';
      case SafeZoneType.titleSafe:
        return 'Title Safe';
      case SafeZoneType.centerCross:
        return 'Center Cross';
      case SafeZoneType.thirds:
        return 'Rule of Thirds';
      case SafeZoneType.centerMarker:
        return 'Center Marker';
    }
  }

  String _safeZoneTypeDescription(SafeZoneType type) {
    switch (type) {
      case SafeZoneType.actionSafe:
        return '90% frame boundary';
      case SafeZoneType.titleSafe:
        return '80% frame boundary';
      case SafeZoneType.centerCross:
        return 'Thin crosshair at center';
      case SafeZoneType.thirds:
        return 'Composition grid lines';
      case SafeZoneType.centerMarker:
        return 'Circle + crosshair at center';
    }
  }

  Widget _buildPreviewContent(BuildContext context, EditorState state) {
    // Always show the composed frame, including effects, layers and text.
    // If we have decoded frame bytes, display them.
    if (_currentFrameBytes != null && _currentFrameBytes!.isNotEmpty) {
      return Image.memory(
        _currentFrameBytes!,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        errorBuilder: (context, error, stackTrace) {
          // If the PNG data is corrupt, fall back to the placeholder.
          return _buildPlaceholder(context, state);
        },
      );
    }

    return _buildPlaceholder(context, state);
  }

  Widget _buildPlaceholder(BuildContext context, EditorState state) {
    return Container(
      color: AppTheme.background,
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.movie_creation_outlined,
                size: 64,
                color: AppTheme.textDisabled,
              ),
              const SizedBox(height: 16),
              Text(
                'Preview',
                style: context.textTheme.titleMedium?.copyWith(
                  color: AppTheme.textDisabled,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                Duration(milliseconds: state.currentTimeMs).formatted,
                style: context.textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                  color: AppTheme.textSecondary,
                ),
              ),
              if (_lastFrameError != null) ...[
                const SizedBox(height: 8),
                Text(
                  'Frame unavailable',
                  style: context.textTheme.bodySmall?.copyWith(
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Build text overlay handles for any selected text clip.
  ///
  /// When a text clip is selected, this renders a draggable bounding box
  /// with resize handles on the preview viewport.
  Widget _buildTextOverlayHandles(
    BuildContext context,
    EditorState editorState,
  ) {
    final project = ref.watch(currentProjectProvider);
    if (project == null || editorState.selectedClipId == null) {
      return const SizedBox.shrink();
    }

    // Find the selected clip and check if it's on a text track
    ClipModel? selectedClip;
    TrackModel? selectedTrack;
    for (final track in project.tracks) {
      for (final clip in track.clips) {
        if (clip.id == editorState.selectedClipId) {
          selectedClip = clip;
          selectedTrack = track;
          break;
        }
      }
      if (selectedClip != null) break;
    }

    if (selectedClip == null || selectedTrack?.trackType != TrackType.text) {
      return const SizedBox.shrink();
    }

    if (!selectedTrack!.visible ||
        editorState.currentTimeMs < selectedClip.startMs ||
        editorState.currentTimeMs >=
            selectedClip.startMs + selectedClip.durationMs) {
      return const SizedBox.shrink();
    }
    final text = selectedClip.textProperties;
    final painter = TextPainter(
      text: TextSpan(
          text: text.content,
          style: TextStyle(
            fontFamily: text.fontFamily.startsWith('Inter') ? 'Inter' : null,
            fontWeight: text.fontFamily == 'Inter-Bold'
                ? FontWeight.w700
                : text.fontFamily == 'Inter-SemiBold'
                    ? FontWeight.w600
                    : FontWeight.w400,
            fontSize: text.fontSize,
          )),
      textDirection: TextDirection.ltr,
    )..layout();
    final overlayData = TextOverlayData(
      clipId: selectedClip.id,
      text: text.content,
      positionX: text.positionX,
      positionY: text.positionY,
      width: (painter.width / project.width).clamp(0.015, 1.0),
      height: (painter.height / project.height).clamp(0.025, 1.0),
      fontFamily: text.fontFamily,
      fontSize: text.fontSize,
      colorHex: text.colorHex,
      isSelected: true,
    );
    painter.dispose();

    return TextOverlayHandle(
      key: ValueKey('text-handle-${selectedClip.id}'),
      data: overlayData,
      onPositionChanged: (clipId, posX, posY) {
        ref.read(editorProvider.notifier).updateTextPosition(
              clipId: clipId,
              positionX: posX,
              positionY: posY,
            );
      },
      onTap: () {
        // Keep the clip selected (already is)
      },
    );
  }

  /// Build transform handles for the selected clip.
  ///
  /// When a clip is selected and has keyframe support, this renders
  /// move/scale/rotate handles on the preview viewport.
  Widget _buildTransformHandles(BuildContext context, EditorState editorState) {
    final project = ref.watch(currentProjectProvider);
    if (project == null || editorState.selectedClipId == null) {
      return const SizedBox.shrink();
    }

    final (track, clip) =
        selectedTimelineClip(project, editorState.selectedClipId);
    if (track == null ||
        clip == null ||
        track.trackType != TrackType.video ||
        !track.visible ||
        track.locked ||
        clip.locked ||
        editorState.isPlaying ||
        editorState.isImporting ||
        editorState.isExporting ||
        editorState.currentTimeMs < clip.startMs ||
        editorState.currentTimeMs >= clip.startMs + clip.durationMs ||
        !EngineService.instance.isInitialized) {
      return const SizedBox.shrink();
    }
    final asset = project.mediaAssets
        .where((asset) => asset.id == clip.assetId)
        .firstOrNull;
    final canvas = Size(project.width.toDouble(), project.height.toDouble());
    final source = Size(
      (asset?.width ?? project.width).toDouble(),
      (asset?.height ?? project.height).toDouble(),
    );
    return Positioned.fill(
      child: _ClipTransformOverlay(
        key: ValueKey((project.id, clip.id, editorState.currentTimeMs)),
        clipId: clip.id,
        timeMs: editorState.currentTimeMs,
        revision: editorState.renderRevision,
        canvas: canvas,
        source: source.isEmpty ? canvas : source,
      ),
    );
  }

  Widget _buildScrubBar(BuildContext context, EditorState state) {
    return Container(
      height: 32,
      decoration: const BoxDecoration(
        color: AppTheme.surface,
        border: Border(top: BorderSide(color: AppTheme.border)),
      ),
      child: Row(
        children: [
          // Current time
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              Duration(milliseconds: state.currentTimeMs).formatted,
              style: context.textTheme.labelSmall?.copyWith(
                fontFamily: 'monospace',
                color: AppTheme.textSecondary,
              ),
            ),
          ),

          // Scrubber
          Expanded(
            child: SliderTheme(
              data: const SliderThemeData(
                activeTrackColor: AppTheme.primary,
                thumbColor: Colors.white,
                inactiveTrackColor: AppTheme.borderLight,
                trackHeight: 2,
                thumbShape: RoundSliderThumbShape(enabledThumbRadius: 5),
              ),
              child: Slider(
                value: state.durationMs > 0
                    ? state.currentTimeMs / state.durationMs
                    : 0,
                onChanged: (value) {
                  final timeMs = (value * state.durationMs).round();
                  ref.read(editorProvider.notifier).seekTo(timeMs);
                },
              ),
            ),
          ),

          // Duration
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              Duration(milliseconds: state.durationMs).formatted,
              style: context.textTheme.labelSmall?.copyWith(
                fontFamily: 'monospace',
                color: AppTheme.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════
// Overlay Toggle Button
// ═══════════════════════════════════════════════════════════════════════

class _ClipTransformOverlay extends ConsumerStatefulWidget {
  const _ClipTransformOverlay({
    required super.key,
    required this.clipId,
    required this.timeMs,
    required this.revision,
    required this.canvas,
    required this.source,
  });

  final String clipId;
  final int timeMs;
  final int revision;
  final Size canvas;
  final Size source;

  @override
  ConsumerState<_ClipTransformOverlay> createState() =>
      _ClipTransformOverlayState();
}

class _ClipTransformOverlayState extends ConsumerState<_ClipTransformOverlay> {
  static const _defaults = {
    'position_x': 0.0,
    'position_y': 0.0,
    'scale': 1.0,
    'rotation': 0.0,
  };

  late Future<Map<String, double>> _values = _loadValues();
  final _draft = <String, double>{};
  bool _saving = false;

  @override
  void didUpdateWidget(_ClipTransformOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revision != widget.revision && !_saving) {
      _values = _loadValues();
    }
  }

  Future<Map<String, double>> _loadValues() async {
    final api = EngineService.instance.api;
    final clipId = widget.clipId;
    final time = widget.timeMs;
    final entries = await Future.wait(_defaults.entries.map((entry) async {
      final points =
          await api.getKeyframes(clipId: clipId, property: entry.key);
      return MapEntry(entry.key, _sample(points, time, entry.value));
    }));
    return Map.fromEntries(entries);
  }

  // Match the native keyframe interpolation at the selected timestamp.
  double _sample(List<KeyframeInfo> points, int time, double defaultValue) {
    if (points.isEmpty) return defaultValue;
    if (time <= points.first.timeMs) return points.first.value;
    final next = points.indexWhere((point) => point.timeMs > time);
    if (next < 0) return points.last.value;
    final before = points[next - 1];
    final after = points[next];
    final t = (time - before.timeMs) / (after.timeMs - before.timeMs);
    final eased = switch (before.easingName) {
      'Ease In' => t * t * t,
      'Ease Out' => 1 - math.pow(1 - t, 3),
      'Ease In-Out' ||
      'Cubic Bezier' =>
        t < 0.5 ? 4 * t * t * t : 1 - math.pow(2 - 2 * t, 3) / 2,
      _ => t,
    };
    return before.value + (after.value - before.value) * eased;
  }

  Future<void> _commit() async {
    if (_draft.isEmpty || _saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(editorProvider.notifier).updateClipTransform(
            clipId: widget.clipId,
            timeMs: widget.timeMs,
            values: Map.of(_draft),
          );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save the clip transform')),
        );
      }
      developer.log('Clip transform failed: $error', name: 'PreviewViewport');
    } finally {
      if (mounted) {
        setState(() {
          _draft.clear();
          _saving = false;
          _values = _loadValues();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _values,
      builder: (context, snapshot) {
        final stored = snapshot.data;
        if (stored == null || snapshot.hasError) return const SizedBox.shrink();
        return LayoutBuilder(builder: (context, constraints) {
          final viewport = constraints.biggest;
          if (viewport.isEmpty) return const SizedBox.shrink();
          final xRatio = viewport.width / widget.canvas.width;
          final yRatio = viewport.height / widget.canvas.height;
          final fitted =
              applyBoxFit(BoxFit.contain, widget.source, viewport).destination;
          double value(String property) =>
              _draft[property] ?? stored[property]!;
          final center = viewport.center(Offset(
            value('position_x') * xRatio,
            value('position_y') * yRatio,
          ));
          final scale = value('scale').clamp(0.05, 8.0);
          return TransformHandles(
            bounds: Rect.fromCenter(
              center: center,
              width: fitted.width * scale,
              height: fitted.height * scale,
            ),
            rotation: value('rotation') * math.pi / 180,
            enabled:
                !_saving && snapshot.connectionState == ConnectionState.done,
            onMove: (delta) => setState(() {
              _draft['position_x'] = (value('position_x') + delta.dx / xRatio)
                  .clamp(-widget.canvas.width, widget.canvas.width);
              _draft['position_y'] = (value('position_y') + delta.dy / yRatio)
                  .clamp(-widget.canvas.height, widget.canvas.height);
            }),
            onScale: (ratio) => setState(() {
              _draft['scale'] = (scale * ratio).clamp(0.05, 8.0);
            }),
            onRotate: (radians) => setState(() {
              final degrees = value('rotation') + radians * 180 / math.pi;
              _draft['rotation'] = (degrees + 180) % 360 - 180;
            }),
            onEnd: _commit,
            onCancel: () => setState(_draft.clear),
          );
        });
      },
    );
  }
}

/// A compact toggle button for the overlay toolbar.
class _OverlayToggleButton extends StatelessWidget {
  const _OverlayToggleButton({
    required this.icon,
    required this.label,
    required this.isActive,
    required this.onTap,
    this.onLongPress,
  });
  final IconData icon;
  final String label;
  final bool isActive;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: BoxDecoration(
          color: isActive ? AppTheme.surfaceVariant : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
          border: Border.all(
            color: isActive ? AppTheme.primary : Colors.transparent,
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: isActive ? AppTheme.primaryLight : AppTheme.textSecondary,
            ),
            const SizedBox(width: 3),
            Text(
              label,
              style: TextStyle(
                color:
                    isActive ? AppTheme.primaryLight : AppTheme.textSecondary,
                fontSize: 10,
                fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════
// Zebra Overlay Painter
// ═══════════════════════════════════════════════════════════════════════

/// Simple LRU cache backed by a [LinkedHashMap].
///
/// Evicts the least-recently-used entry when [maxSize] is exceeded.
class _LruCache<K, V> {
  _LruCache({required this.maxSize});

  final int maxSize;
  final LinkedHashMap<K, V> _map = LinkedHashMap<K, V>();

  V? get(K key) {
    final value = _map.remove(key);
    if (value != null) {
      // Re-insert at the end so it becomes most-recently-used.
      _map[key] = value;
    }
    return value;
  }

  void put(K key, V value) {
    _map.remove(key); // Remove if it already exists.
    _map[key] = value;
    while (_map.length > maxSize) {
      _map.remove(_map.keys.first);
    }
  }

  void clear() => _map.clear();
}
