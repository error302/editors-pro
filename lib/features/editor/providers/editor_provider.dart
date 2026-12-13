import 'dart:async';
import 'dart:developer' as developer;

// Re-export the bridge-generated DTOs so the rest of the app can
// reference them without knowing the bridge internals.
import 'package:editors_pro/src/rust/api/bridge_api.dart'
    show
        EditorsProEngineApi,
        AutoBalanceParams,
        BridgeProjectSettings,
        ColorMatchParams,
        BridgeSpeedCurve,
        BridgeSpeedSegment,
        ClipInfo,
        EffectInfo,
        FootageInterpretationInfo,
        FilterTypeInfo,
        FilterPresetInfo,
        FontInfo,
        GpuInfo,
        MediaAssetInfo,
        ProjectInfo,
        TranscriptionSegmentInfo,
        TransitionTypeInfo;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/extensions/context_extensions.dart';
import '../../../core/services/engine_service.dart';
import '../../../data/models/project_model.dart';
import '../../projects/providers/project_provider.dart';
import '../services/av_sync_coordinator.dart';
import '../services/smart_edit_plan.dart';
import 'engine_bridge_provider.dart';

/// Editor state
class EditorState {
  const EditorState({
    this.isPlaying = false,
    this.currentTimeMs = 0,
    this.durationMs = 0,
    this.renderRevision = 0,
    this.zoomLevel = 1.0,
    this.isImporting = false,
    this.isExporting = false,
    this.exportProgress = 0,
    this.selectedClipId,
    this.selectedTrackId,
    this.leftPanelTab = LeftPanelTab.media,
    this.showInspector = false,
    this.playbackSpeed = 1.0,
    this.lastError,
    this.isAudioPlaying = false,
    this.masterVolume = 1.0,
    this.loudnessTargetLufs,
    this.isDecodingFrame = false,
    this.gpuAvailable = false,
    this.gpuInfo,
    this.hardwareEncoderAvailable = false,
    this.gpuAccelerationEnabled = true,
    this.showSafeZones = false,
    this.safeZoneMode = SafeZoneMode.broadcast,
    this.showAudioMeterBridge = false,
  });
  final bool isPlaying;
  final int currentTimeMs;
  final int durationMs;
  final int renderRevision;
  final double zoomLevel;
  final bool isImporting;
  final bool isExporting;
  final double exportProgress;
  final String? selectedClipId;
  final String? selectedTrackId;
  final LeftPanelTab leftPanelTab;
  final bool showInspector;
  final double playbackSpeed;
  final String? lastError;

  /// Whether audio playback is active (synchronized with video)
  final bool isAudioPlaying;

  /// Master volume level for audio playback (0.0 to 1.0)
  final double masterVolume;

  /// Loudness-normalization target in LUFS for the shared mix
  /// (preview + export), or null (Off). Persisted by the engine in
  /// the project settings, like [masterVolume].
  final double? loudnessTargetLufs;

  /// Whether the editor is currently fetching frames in the playback loop
  final bool isDecodingFrame;

  /// Whether GPU rendering is available on this device
  final bool gpuAvailable;

  /// Detailed GPU adapter information (null when GPU is unavailable)
  final GpuInfo? gpuInfo;

  /// Whether a hardware encoder is available for accelerated export
  final bool hardwareEncoderAvailable;

  /// Whether GPU acceleration is currently enabled by the user
  final bool gpuAccelerationEnabled;

  /// Phase F.2: whether the safe-zones overlay is visible on the preview.
  final bool showSafeZones;

  /// Phase F.2: which safe-zone config to show (broadcast / social / composition).
  final SafeZoneMode safeZoneMode;

  /// Phase F.2: whether the audio meter bridge is visible at the bottom.
  final bool showAudioMeterBridge;

  static const Object _selectionUnchanged = Object();
  static const Object _loudnessTargetUnchanged = Object();

  EditorState copyWith({
    bool? isPlaying,
    int? currentTimeMs,
    int? durationMs,
    int? renderRevision,
    double? zoomLevel,
    bool? isImporting,
    bool? isExporting,
    double? exportProgress,
    Object? selectedClipId = _selectionUnchanged,
    Object? selectedTrackId = _selectionUnchanged,
    LeftPanelTab? leftPanelTab,
    bool? showInspector,
    double? playbackSpeed,
    String? lastError,
    bool clearError = false,
    bool? isAudioPlaying,
    double? masterVolume,
    Object? loudnessTargetLufs = _loudnessTargetUnchanged,
    bool? isDecodingFrame,
    bool? gpuAvailable,
    GpuInfo? gpuInfo,
    bool clearGpuInfo = false,
    bool? hardwareEncoderAvailable,
    bool? gpuAccelerationEnabled,
    bool? showSafeZones,
    SafeZoneMode? safeZoneMode,
    bool? showAudioMeterBridge,
  }) {
    return EditorState(
      isPlaying: isPlaying ?? this.isPlaying,
      currentTimeMs: currentTimeMs ?? this.currentTimeMs,
      durationMs: durationMs ?? this.durationMs,
      renderRevision: renderRevision ?? this.renderRevision,
      zoomLevel: zoomLevel ?? this.zoomLevel,
      isImporting: isImporting ?? this.isImporting,
      isExporting: isExporting ?? this.isExporting,
      exportProgress: exportProgress ?? this.exportProgress,
      selectedClipId: identical(selectedClipId, _selectionUnchanged)
          ? this.selectedClipId
          : selectedClipId as String?,
      selectedTrackId: identical(selectedTrackId, _selectionUnchanged)
          ? this.selectedTrackId
          : selectedTrackId as String?,
      leftPanelTab: leftPanelTab ?? this.leftPanelTab,
      showInspector: showInspector ?? this.showInspector,
      playbackSpeed: playbackSpeed ?? this.playbackSpeed,
      lastError: clearError ? null : (lastError ?? this.lastError),
      isAudioPlaying: isAudioPlaying ?? this.isAudioPlaying,
      masterVolume: masterVolume ?? this.masterVolume,
      loudnessTargetLufs: identical(
              loudnessTargetLufs, _loudnessTargetUnchanged)
          ? this.loudnessTargetLufs
          : loudnessTargetLufs as double?,
      isDecodingFrame: isDecodingFrame ?? this.isDecodingFrame,
      gpuAvailable: gpuAvailable ?? this.gpuAvailable,
      gpuInfo: clearGpuInfo ? null : (gpuInfo ?? this.gpuInfo),
      hardwareEncoderAvailable:
          hardwareEncoderAvailable ?? this.hardwareEncoderAvailable,
      gpuAccelerationEnabled:
          gpuAccelerationEnabled ?? this.gpuAccelerationEnabled,
      showSafeZones: showSafeZones ?? this.showSafeZones,
      safeZoneMode: safeZoneMode ?? this.safeZoneMode,
      showAudioMeterBridge: showAudioMeterBridge ?? this.showAudioMeterBridge,
    );
  }
}

/// Phase F.2: which set of safe-zone overlays to show.
/// Drives the SafeZoneConfig passed to SafeZonesOverlay.
enum SafeZoneMode {
  /// Title-safe (90%) + action-safe (80%) + center crosshair.
  broadcast,

  /// Title-safe (80% for captions) + center crosshair.
  social,

  /// Rule-of-thirds + center crosshair.
  composition,

  /// No overlays.
  off,
}

/// Phase F.2: extended with pro videographer tabs.
enum LeftPanelTab {
  media,
  effects,
  text,
  audio,
  speed,
  keyframes,
  mixer,
  scopes,
  markers,
  luts,
  eq,
  multicam,
}

/// Editor state notifier — mediates between the UI and the Rust engine.
///
/// Phase 4 improvements:
/// - Real-time preview playback with continuous frame decode loop
/// - Clip drag-and-move via engine bridge
/// - Project save/load integration
class EditorNotifier extends StateNotifier<EditorState> {
  EditorNotifier(this._ref, {EditorsProEngineApi? engineApi})
      : _injectedApi = engineApi,
        super(const EditorState());
  final EditorsProEngineApi? _injectedApi;
  EditorsProEngineApi get _api => _injectedApi ?? EngineService.instance.api;
  Timer? _playbackTimer;
  DateTime? _lastFrameTime;
  final Ref _ref;

  @override
  void dispose() {
    _playbackTimer?.cancel();
    // Stop AV sync coordinator
    try {
      _ref.read(avSyncCoordinatorProvider).release();
    } catch (_) {
      // Provider may not be mounted — safe to ignore.
    }
    super.dispose();
  }

  /// Whether the engine is available for use.
  bool get _engineReady =>
      _injectedApi != null || EngineService.instance.isInitialized;

  /// Initialize the editor state from the engine.
  Future<void> initialize() async {
    if (!_engineReady) return;
    state = const EditorState();
    await _syncDurationFromEngine();
    // Check GPU availability on init
    await checkGpuAvailability();
  }

  // ─── Playback ────────────────────────────────────────────────────

  /// Play/pause toggle — uses AV sync coordinator for synchronized
  /// audio-video playback when audio is available.
  void togglePlayback() {
    if (state.isPlaying) {
      _stopPlayback();
    } else {
      state = state.copyWith(isPlaying: true, isAudioPlaying: true);
      _startPlayback();
    }
  }

  /// Stop playback and cancel timer + audio sync
  void _stopPlayback() {
    _playbackTimer?.cancel();
    _playbackTimer = null;
    _lastFrameTime = null;

    // Stop AV sync coordinator
    _ref.read(avSyncCoordinatorProvider).stop();

    state = state.copyWith(isPlaying: false, isAudioPlaying: false);
  }

  /// Start real-time playback from current position.
  ///
  /// When the native engine is available the AV sync coordinator owns the
  /// playhead clock: it derives the position from one wall-clock origin and
  /// keeps it aligned with the audio hardware cursor. Running a second timer
  /// here as well made the two clocks overwrite each other, which showed up as
  /// the playhead jumping backward. Without an engine (widget tests, UI-only
  /// builds) this falls back to a plain elapsed-time timer.
  void _startPlayback() {
    _playbackTimer?.cancel();
    _lastFrameTime = DateTime.now();

    if (_engineReady) {
      unawaited(_ref.read(avSyncCoordinatorProvider).start());
      return;
    }

    // Use ~60Hz tick for smooth video playhead advancement
    const tickMs = 16;
    _playbackTimer =
        Timer.periodic(const Duration(milliseconds: tickMs), (timer) {
      if (!state.isPlaying) {
        timer.cancel();
        _playbackTimer = null;
        return;
      }

      final now = DateTime.now();
      final elapsed = _lastFrameTime != null
          ? now.difference(_lastFrameTime!).inMilliseconds
          : tickMs;
      _lastFrameTime = now;

      // Apply playback speed multiplier
      final adjustedElapsed = (elapsed * state.playbackSpeed).round();

      final newTime = state.currentTimeMs + adjustedElapsed;
      if (newTime >= _effectiveDurationMs) {
        // Loop back to start when reaching the end
        seekTo(0);
      } else {
        seekTo(newTime);
      }
    });
  }

  /// Seek to a specific time position. The clamp derives from the
  /// synced project clips when available, so a retime's new timeline
  /// end is reachable even before [durationMs] is re-synced.
  void seekTo(int timeMs) {
    state = state.copyWith(
      currentTimeMs: timeMs.clamp(0, _effectiveDurationMs),
    );
  }

  /// End of the last clip in the synced project, or 0 when no project
  /// clips are loaded. The engine recomputes this same value on
  /// retime/ripple, so it tracks speed changes immediately.
  int get _clipsEndMs {
    try {
      final project = _ref.read(currentProjectProvider);
      var end = 0;
      for (final track in project?.tracks ?? const <TrackModel>[]) {
        for (final clip in track.clips) {
          final clipEnd = clip.startMs + clip.durationMs;
          if (clipEnd > end) end = clipEnd;
        }
      }
      return end;
    } catch (_) {
      // Provider not mounted (plain unit tests) — no clips-derived end.
      return 0;
    }
  }

  /// Duration used for seek/playback clamping: synced clips win over
  /// the engine-reported [EditorState.durationMs] so clamp, ruler
  /// length and the visible clips always agree.
  int get _effectiveDurationMs {
    final clipsEnd = _clipsEndMs;
    if (clipsEnd > 0) return clipsEnd;
    return state.durationMs > 0 ? state.durationMs : 300000;
  }

  /// Re-derive [EditorState.durationMs] from the synced project clips.
  void _syncDurationFromProjectClips() {
    final end = _clipsEndMs;
    if (end > 0 && end != state.durationMs) {
      state = state.copyWith(durationMs: end);
    }
  }

  /// Set the timeline duration
  void setDuration(int durationMs) {
    state = state.copyWith(durationMs: durationMs);
  }

  // ─── Zoom ────────────────────────────────────────────────────────

  /// Set zoom level. The minimum is low enough for a whole 10-minute project
  /// to fit a phone viewport; the old 0.1 floor forced ~100px/s at zoom 1.0.
  void setZoom(double zoom) {
    state = state.copyWith(zoomLevel: zoom.clamp(0.005, 10.0));
  }

  /// Zoom in
  void zoomIn() {
    setZoom(state.zoomLevel * 1.2);
  }

  /// Zoom out
  void zoomOut() {
    setZoom(state.zoomLevel / 1.2);
  }

  // ─── Selection ───────────────────────────────────────────────────

  /// Select a clip
  void selectClip(String? clipId) {
    state = state.copyWith(
      selectedClipId: clipId,
      selectedTrackId: null,
      showInspector: clipId != null,
    );
  }

  /// Select a track
  void selectTrack(String? trackId) {
    state = state.copyWith(
      selectedClipId: null,
      selectedTrackId: trackId,
      showInspector: trackId != null,
    );
  }

  // ─── State flags ─────────────────────────────────────────────────

  /// Set importing state
  void setImporting(bool importing) {
    state = state.copyWith(isImporting: importing);
  }

  /// Set exporting state
  void setExporting(bool exporting, {double progress = 0}) {
    state = state.copyWith(isExporting: exporting, exportProgress: progress);
  }

  /// Set the left panel tab
  void setLeftPanelTab(LeftPanelTab tab) {
    state = state.copyWith(leftPanelTab: tab);
  }

  /// Toggle inspector visibility
  void toggleInspector() {
    state = state.copyWith(showInspector: !state.showInspector);
  }

  /// Phase F.2: toggle the safe-zones overlay on/off.
  void toggleSafeZones() {
    if (state.safeZoneMode == SafeZoneMode.off) {
      state = state.copyWith(
        showSafeZones: true,
        safeZoneMode: SafeZoneMode.broadcast,
      );
    } else {
      state = state.copyWith(
        showSafeZones: false,
        safeZoneMode: SafeZoneMode.off,
      );
    }
  }

  /// Phase F.2: cycle through safe-zone modes (broadcast → social → composition → off).
  void cycleSafeZoneMode() {
    final next = switch (state.safeZoneMode) {
      SafeZoneMode.broadcast => SafeZoneMode.social,
      SafeZoneMode.social => SafeZoneMode.composition,
      SafeZoneMode.composition => SafeZoneMode.off,
      SafeZoneMode.off => SafeZoneMode.broadcast,
    };
    state = state.copyWith(
      showSafeZones: next != SafeZoneMode.off,
      safeZoneMode: next,
    );
  }

  /// Phase F.2: toggle the audio meter bridge at the bottom of the editor.
  void toggleAudioMeterBridge() {
    state = state.copyWith(showAudioMeterBridge: !state.showAudioMeterBridge);
  }

  /// Set the mixer master fader gain (0.0–1.0).
  ///
  /// The engine is the source of truth: the gain is persisted in the
  /// project settings and applied once in the shared timeline mix, so
  /// preview and export hear the same fader. The Dart preview player
  /// therefore stays at unity gain — applying it here as well would
  /// square the gain in preview. The engine push is fire-and-forget
  /// because the fader fires continuously while dragging; failures are
  /// logged and the next sync from the engine re-reads the stored value.
  /// Serializes master/loudness engine pushes in call order, so a rapid
  /// drag cannot land out of order in the engine and a project save can
  /// await every accepted push before serializing (see
  /// [flushPendingMixerEdits]). Pushes still swallow their own errors
  /// (logged, reconciled by the next engine sync), so the chain itself
  /// never fails.
  Future<void> _mixerPushQueue = Future<void>.value();

  void _queueMixerPush(Future<void> Function() push) {
    _mixerPushQueue = _mixerPushQueue.then((_) => push());
  }

  /// Awaited by project save/export paths: every master/loudness change
  /// accepted by the UI has reached the engine before state is serialized.
  Future<void> flushPendingMixerEdits() => _mixerPushQueue;

  void setMasterVolume(double volume) {
    final clamped = volume.clamp(0.0, 1.0);
    state = state.copyWith(masterVolume: clamped);
    if (_engineReady) {
      _queueMixerPush(() => _pushMasterVolumeToEngine(clamped));
    }
  }

  Future<void> _pushMasterVolumeToEngine(double volume) async {
    try {
      await _api.setMasterVolume(volume: volume);
    } catch (e) {
      developer.log('setMasterVolume engine sync failed: $e',
          name: 'EditorNotifier');
    }
  }

  /// Set the loudness-normalization target (LUFS, null = Off).
  ///
  /// Mirrors [setMasterVolume]: the engine persists the target in
  /// the project settings and applies one gain after the master
  /// fader in the shared preview/export mix, so Dart applies no
  /// gain of its own. Finite values clamp to the engine's
  /// −40…−8 LUFS window; the push is fire-and-forget (the target
  /// changes on discrete picker taps, not drags) with failures
  /// logged for the next sync to reconcile.
  void setLoudnessTarget(double? targetLufs) {
    final sanitized = targetLufs?.clamp(-40.0, -8.0).toDouble();
    state = state.copyWith(loudnessTargetLufs: sanitized);
    if (_engineReady) {
      _queueMixerPush(() => _pushLoudnessTargetToEngine(sanitized));
    }
  }

  /// Awaited variant of the loudness push for callers that must not
  /// race the engine write (export start reads the persisted
  /// setting). Queued behind any earlier mixer pushes so the persisted
  /// setting is the latest one the UI accepted. Failures are logged,
  /// matching the fire-and-forget push — the next engine sync
  /// reconciles state.
  Future<void> syncLoudnessTargetToEngine() async {
    if (!_engineReady) return;
    final target = state.loudnessTargetLufs;
    final queued =
        _mixerPushQueue.then((_) => _pushLoudnessTargetToEngine(target));
    _mixerPushQueue = queued;
    await queued;
  }

  Future<void> _pushLoudnessTargetToEngine(double? targetLufs) async {
    try {
      await _api.setLoudnessTargetLufs(targetLufs: targetLufs);
    } catch (e) {
      developer.log('setLoudnessTarget engine sync failed: $e',
          name: 'EditorNotifier');
    }
  }

  // ─── Bridge-wired operations ─────────────────────────────────────

  /// Undo last action via the Rust engine.
  Future<void> undo() async {
    if (!_engineReady) return;
    try {
      final api = _api;
      await api.undo();
      notifyRenderChanged();
      await _syncDurationFromEngine();
      await _ref.read(projectProvider.notifier).syncFromEngine();
    } catch (e) {
      developer.log('undo failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Undo failed: $e');
    }
  }

  /// Redo last undone action via the Rust engine.
  Future<void> redo() async {
    if (!_engineReady) return;
    try {
      final api = _api;
      await api.redo();
      notifyRenderChanged();
      await _syncDurationFromEngine();
      await _ref.read(projectProvider.notifier).syncFromEngine();
    } catch (e) {
      developer.log('redo failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Redo failed: $e');
    }
  }

  ({TrackModel track, ClipModel clip})? _editableClip(String? clipId) {
    if (!_engineReady) {
      state = state.copyWith(
          lastError: 'The editing engine is not ready. Reopen the project.');
      return null;
    }
    // Every caller of this helper is a timeline mutation. Stop playback first
    // so the preview/audio loop is not reading the timeline while a split,
    // trim, move or delete rewrites it (that caused stutter and edits applied
    // mid-playback).
    if (state.isPlaying) _stopPlayback();
    final project = _ref.read(currentProjectProvider);
    for (final track in project?.tracks ?? <TrackModel>[]) {
      for (final clip in track.clips) {
        if (clip.id != clipId) continue;
        if (track.locked || clip.locked) {
          state = state.copyWith(
              lastError: 'Clip or track is locked. Unlock it before editing.');
          return null;
        }
        return (track: track, clip: clip);
      }
    }
    state = state.copyWith(lastError: 'Select a clip to edit.');
    return null;
  }

  Future<void> _finishClipEdit(
      {String? selectedClipId, bool clearSelection = false}) async {
    state = state.copyWith(
        clearError: true,
        selectedClipId:
            clearSelection ? null : selectedClipId ?? state.selectedClipId,
        selectedTrackId: null,
        showInspector: !clearSelection);
    await _syncDurationFromEngine();
    _refreshEngineState();
    await _ref.read(projectProvider.notifier).syncFromEngine();
    notifyRenderChanged();
  }

  /// Cut at the playhead and select the actual resulting right-hand clip.
  Future<void> splitAtPlayhead() async {
    await _splitClipAt(state.selectedClipId, state.currentTimeMs);
  }

  /// With no selection, a cut is safe only when one visible video clip
  /// spans the playhead. Overlapping video layers require a selection.
  Future<bool> splitVideoAtPlayhead() async {
    if (state.isImporting || state.isExporting) return false;
    final project = _ref.read(currentProjectProvider);
    final time = state.currentTimeMs;
    final candidates = [
      for (final track in project?.tracks ?? const <TrackModel>[])
        if (track.trackType == TrackType.video && track.visible)
          for (final clip in track.clips)
            if (time > clip.startMs && time < clip.startMs + clip.durationMs)
              clip.id,
    ];
    if (candidates.length != 1) {
      state = state.copyWith(
          lastError: candidates.isEmpty
              ? 'Move the playhead inside a video clip to split.'
              : 'Select the video layer you want to split.');
      return false;
    }
    return _splitClipAt(candidates.single, time);
  }

  Future<bool> _splitClipAt(String? clipId, int timeMs) async {
    final selected = _editableClip(clipId);
    if (selected == null) return false;
    final clip = selected.clip;
    if (timeMs <= clip.startMs || timeMs >= clip.startMs + clip.durationMs) {
      state = state.copyWith(
          lastError: 'Move the playhead inside the selected clip to split.');
      return false;
    }
    try {
      final (_, right) =
          await _api.splitClip(clipId: clip.id, timeMs: BigInt.from(timeMs));
      await _finishClipEdit(selectedClipId: right.id);
      return true;
    } catch (e) {
      state = state.copyWith(lastError: 'Split failed: $e');
      return false;
    }
  }

  Future<bool> _editClip(String operation,
      {String? clipId, int? timeMs}) async {
    final selected = _editableClip(clipId ?? state.selectedClipId);
    if (selected == null) return false;
    final clip = selected.clip;
    final isTrim =
        const {'trim_in', 'trim_out', 'ripple_trim_out'}.contains(operation);
    final at = timeMs ?? state.currentTimeMs;
    if (isTrim &&
        (at <= clip.startMs || at >= clip.startMs + clip.durationMs)) {
      state = state.copyWith(
          lastError: 'Move the playhead inside the selected clip to trim.');
      return false;
    }
    try {
      final result = await _api.editClip(
          clipId: clip.id,
          operation: operation,
          timeMs: isTrim ? BigInt.from(at) : null);
      await _finishClipEdit(
          selectedClipId: result?.id,
          clearSelection: operation == 'ripple_delete');
      if (result != null && operation == 'duplicate') seekTo(result.startMs);
      if (isTrim && timeMs != null) seekTo(at);
      return true;
    } catch (e) {
      state = state.copyWith(lastError: 'Could not edit clip: $e');
      return false;
    }
  }

  bool _smartEditApplying = false;

  Future<SmartEditPlan?> analyzeClipAudio(
    SmartEditTarget target,
    int revision, {
    required bool beats,
  }) async {
    if (!_engineReady) throw StateError('Editing engine is not ready');
    final result =
        await _api.analyzeClipAudio(clipId: target.clipId, beats: beats);
    if (result.keep == null && result.cutsMs.isEmpty) return null;
    return SmartEditPlan.fromAudioAnalysis(
      target: target,
      revision: revision,
      keep: result.keep,
      cutsMs: result.cutsMs,
    );
  }

  Future<bool> applySmartEdit(SmartEditPlan plan) async {
    if (_smartEditApplying || state.isImporting || state.isExporting)
      return false;
    final current = smartEditTarget(
        _ref.read(currentProjectProvider), state.selectedClipId);
    if (!plan.matches(current, state.renderRevision)) {
      state = state.copyWith(
          lastError: 'The clip or timeline changed. Review a new plan.');
      return false;
    }
    _smartEditApplying = true;
    try {
      final id = plan.target.clipId;
      final at = plan.timeMs;
      if (plan.keep != null) return await _applyReviewedClipPlan(plan);
      if (plan.command == SmartEditCommand.split) {
        if (plan.timesMs.length > 1) return await _applyReviewedClipPlan(plan);
        final applied = await _splitClipAt(id, at);
        if (applied) seekTo(at);
        return applied;
      }
      return await _editClip(
        plan.command == SmartEditCommand.trimStart ? 'trim_in' : 'trim_out',
        clipId: id,
        timeMs: at,
      );
    } finally {
      _smartEditApplying = false;
    }
  }

  Future<bool> _applyReviewedClipPlan(SmartEditPlan plan) async {
    final target = plan.target;
    if (_editableClip(target.clipId) == null) return false;
    try {
      final api = _api;
      final nativeProject = await api.getProjectInfo();
      final project = _ref.read(projectProvider);
      final current =
          smartEditTarget(project.currentProject, state.selectedClipId);
      if (nativeProject == null ||
          project.isLoading ||
          state.isImporting ||
          state.isExporting ||
          !plan.matches(current, state.renderRevision)) {
        state = state.copyWith(
            lastError: 'The clip or timeline changed. Review a new plan.');
        return false;
      }
      final clips = await api.splitClipBatch(
        projectId: nativeProject.id,
        trackId: target.trackId,
        clipId: target.clipId,
        assetId: target.assetId,
        startMs: target.startMs,
        durationMs: target.durationMs,
        trimStartMs: target.sourceInMs,
        trimEndMs: target.sourceOutMs,
        speed: target.speed,
        timesMs: plan.timesMs,
        keep: plan.keep,
      );
      if (clips.length != plan.timesMs.length + 1) {
        throw StateError('Unexpected number of resulting clips');
      }
      await _finishClipEdit(
          selectedClipId: clips[plan.keep == null ? 1 : 0].id);
      seekTo(plan.timeMs);
      return true;
    } catch (error) {
      state = state.copyWith(lastError: 'Could not apply the edit: $error');
      return false;
    }
  }

  Future<void> duplicateSelected() => _editClip('duplicate');
  Future<void> rippleDeleteSelected() => _editClip('ripple_delete');
  Future<void> trimSelectedInAtPlayhead() => _editClip('trim_in');
  Future<void> trimSelectedOutAtPlayhead() => _editClip('trim_out');
  Future<void> rippleTrimSelectedOutAtPlayhead() =>
      _editClip('ripple_trim_out');

  Future<bool> rollSelectedCutAtPlayhead() async {
    if (!_engineReady || state.isImporting || state.isExporting) return false;
    final target = rollCutTarget(_ref.read(currentProjectProvider),
        state.selectedClipId, state.currentTimeMs);
    if (target == null) {
      state = state.copyWith(
          lastError:
              'Select the left clip and move the playhead inside the adjoining pair.');
      return false;
    }
    try {
      await _api.rollCut(
          leftId: target.leftId,
          rightId: target.rightId,
          expectedCutMs: target.cutMs,
          newCutMs: state.currentTimeMs);
      await _finishClipEdit(selectedClipId: target.leftId);
      return true;
    } catch (error) {
      state = state.copyWith(lastError: 'Could not roll the cut: $error');
      return false;
    }
  }

  Future<bool> slideSelectedClipToPlayhead() async {
    if (!_engineReady || state.isImporting || state.isExporting) return false;
    final at = state.currentTimeMs;
    final target = slideClipTarget(
        _ref.read(currentProjectProvider), state.selectedClipId, at);
    if (target == null) {
      state = state.copyWith(
          lastError:
              'Choose a clip between two adjoining clips and move its start to the playhead.');
      return false;
    }
    try {
      await _api.slideClip(
        leftId: target.leftId,
        clipId: target.clip.id,
        rightId: target.rightId,
        expectedStartMs: target.clip.startMs,
        expectedDurationMs: target.clip.durationMs,
        newStartMs: at,
      );
      await _finishClipEdit(selectedClipId: target.clip.id);
      return true;
    } catch (error) {
      state = state.copyWith(lastError: 'Could not slide the clip: $error');
      return false;
    }
  }

  Future<void> setClipAudio(
    String clipId, {
    double? volume,
    bool? muted,
    bool? pitchLock,
  }) async {
    if (state.isExporting ||
        state.isImporting ||
        _editableClip(clipId) == null) {
      return;
    }
    try {
      await _api.setClipAudio(
          clipId: clipId, volume: volume, muted: muted, pitchLock: pitchLock);
      await _finishClipEdit(selectedClipId: clipId);
    } catch (error) {
      state = state.copyWith(lastError: 'Could not change clip audio: $error');
    }
  }

  /// Set per-clip "interpret footage" overrides and resync. Values
  /// are the engine's serde strings ('auto' defers to detected
  /// tags); [fps] null = Auto. Mirrors [setClipAudio]'s contract:
  /// silently ignored for locked/missing clips, errors surface in
  /// `lastError` instead of diverging the UI silently.
  Future<void> setClipInterpretation(
    String clipId, {
    required String matrix,
    required String range,
    required String rotation,
    required double? fps,
  }) async {
    if (state.isExporting ||
        state.isImporting ||
        _editableClip(clipId) == null) {
      return;
    }
    try {
      await _api.setClipInterpretation(
        clipId: clipId,
        interpretation: FootageInterpretationInfo(
          colorMatrix: matrix,
          colorRange: range,
          rotation: rotation,
          fps: fps,
        ),
      );
      await _finishClipEdit(selectedClipId: clipId);
    } catch (error) {
      state = state.copyWith(
          lastError: 'Could not interpret footage: $error');
    }
  }

  Future<bool> replaceClipSource(String clipId, String assetId) async {
    if (_editableClip(clipId) == null) return false;
    try {
      await _api.replaceClipSource(clipId: clipId, assetId: assetId);
      await _finishClipEdit(selectedClipId: clipId);
      _focusSelectedVisualClip();
      return true;
    } catch (error) {
      state =
          state.copyWith(lastError: 'Could not replace clip source: $error');
      return false;
    }
  }

  Future<bool> slipClip(String clipId, int sourceStartMs) async {
    if (_editableClip(clipId) == null) return false;
    try {
      await _api.slipClip(clipId: clipId, sourceStartMs: sourceStartMs);
      await _finishClipEdit(selectedClipId: clipId);
      _focusSelectedVisualClip();
      return true;
    } catch (error) {
      state = state.copyWith(lastError: 'Could not slip clip: $error');
      return false;
    }
  }

  Future<void> trimClipTo({
    required String clipId,
    required int timeMs,
    required bool trimStart,
  }) =>
      _editClip(trimStart ? 'trim_in' : 'trim_out',
          clipId: clipId, timeMs: timeMs);

  /// Delete the currently selected clip via the Rust engine.
  Future<void> deleteSelected() async {
    if (!_engineReady ||
        _deletingClip ||
        state.isImporting ||
        state.isExporting) {
      return;
    }
    final clipId = state.selectedClipId;
    if (clipId == null) return;

    // Phase E.14: refuse to delete a locked clip. The user must unlock
    // it first via the inspector. This protects pinned clips (titles,
    // logos, etc.) from accidental deletion.
    final project = _ref.read(currentProjectProvider);
    if (project != null) {
      final track = project.tracks
          .where((track) => track.clips.any((clip) => clip.id == clipId))
          .firstOrNull;
      final clip = track?.clips.firstWhere((clip) => clip.id == clipId);
      if (track?.locked == true || clip?.locked == true) {
        state = state.copyWith(
          lastError: 'Unlock the clip or its track before deleting it.',
        );
        return;
      }
    }

    _deletingClip = true;
    try {
      final api = _api;
      await api.removeClip(clipId: clipId);
      await _finishClipEdit(clearSelection: state.selectedClipId == clipId);
    } catch (e) {
      developer.log('deleteSelected failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Delete failed: $e');
    } finally {
      _deletingClip = false;
    }
  }

  bool _deletingClip = false;

  /// Import a media file via the Rust engine.
  Future<MediaAssetInfo?> importMedia(String filePath) async {
    if (!_engineReady) return null;
    try {
      final api = _api;
      final assetInfo = await api.importMedia(filePath: filePath);
      await _syncDurationFromEngine();
      _refreshEngineState();
      return assetInfo;
    } catch (e) {
      developer.log('importMedia failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Import failed: $e');
      return null;
    }
  }

  /// Add a clip to a track via the Rust engine.
  Future<bool> addOverlay(String assetId, int startMs) async {
    if (!_engineReady) return false;
    try {
      final clip = await _api.addOverlay(assetId: assetId, startMs: startMs);
      await _finishClipEdit(selectedClipId: clip.id);
      return true;
    } catch (e) {
      state = state.copyWith(lastError: 'Could not add overlay: $e');
      return false;
    }
  }

  Future<Map<String, double>> getOverlayLayout(String clipId, int timeMs) =>
      _api.getOverlayLayout(clipId, timeMs);

  Future<void> setOverlayLayout(
      String clipId, int timeMs, String property, double value) async {
    await _api.setOverlayLayout(clipId, timeMs, property, value);
    _refreshEngineState();
    notifyRenderChanged();
  }

  Future<ClipInfo?> addClipToTrack({
    required String trackId,
    required String assetId,
    required int startMs,
    int durationMs = 0,
  }) async {
    if (!_engineReady) return null;
    try {
      final api = _api;
      final clipInfo = await api.addClip(
        trackId: trackId,
        assetId: assetId,
        startMs: BigInt.from(startMs),
        durationMs: BigInt.from(durationMs),
      );
      await _syncDurationFromEngine();
      _refreshEngineState();
      return clipInfo;
    } catch (e) {
      developer.log('addClipToTrack failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Add clip failed: $e');
      return null;
    }
  }

  /// Move a clip to a new position on the timeline.
  ///
  /// This is the engine-backed implementation for clip drag-and-drop.
  Future<void> moveClip({
    required String clipId,
    required int newStartMs,
    String? newTrackId,
  }) async {
    if (_editableClip(clipId) == null) return;
    try {
      final api = _api;
      await api.moveClip(
        clipId: clipId,
        newStartMs: BigInt.from(newStartMs),
        newTrackId: newTrackId,
      );
      await _finishClipEdit(selectedClipId: clipId);
    } catch (e) {
      developer.log('moveClip failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Move clip failed: $e');
    }
  }

  /// Trim a clip by adjusting its start/end trim points.
  Future<void> trimClip({
    required String clipId,
    required int trimStartMs,
    required int trimEndMs,
  }) async {
    if (_editableClip(clipId) == null) return;
    try {
      final api = _api;
      await api.trimClip(
        clipId: clipId,
        trimStartMs: BigInt.from(trimStartMs),
        trimEndMs: BigInt.from(trimEndMs),
      );
      await _finishClipEdit(selectedClipId: clipId);
    } catch (e) {
      developer.log('trimClip failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Trim clip failed: $e');
    }
  }

  /// Create a new project via the Rust engine.
  Future<ProjectInfo?> createProject(
    String name, {
    int? width,
    int? height,
    double? fps,
  }) async {
    if (!_engineReady) return null;
    try {
      final api = _api;

      BridgeProjectSettings? settings;
      if (width != null || height != null || fps != null) {
        settings = BridgeProjectSettings(
          width: width ?? 1920,
          height: height ?? 1080,
          fps: fps ?? 30.0,
        );
      }

      final projectInfo =
          await api.createProject(name: name, settings: settings);
      await _syncDurationFromEngine();
      _refreshEngineState();
      return projectInfo;
    } catch (e) {
      developer.log('createProject failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Create project failed: $e');
      return null;
    }
  }

  /// Save the current project via the Rust engine.
  Future<void> saveProject({required String filePath}) async {
    if (!_engineReady) return;
    try {
      final api = _api;
      await api.saveProject(filePath: filePath);
    } catch (e) {
      developer.log('saveProject failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Save failed: $e');
    }
  }

  /// Load a project from a .epp file via the Rust engine.
  Future<void> loadProject({required String filePath}) async {
    if (!_engineReady) return;
    try {
      final api = _api;
      await api.loadProject(filePath: filePath);
      await _syncDurationFromEngine();
      _refreshEngineState();
    } catch (e) {
      developer.log('loadProject failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Load failed: $e');
    }
  }

  // ─── Audio Bridge Operations ──────────────────────────────────────

  /// Sync the Dart project model after a track-flag engine write.
  ///
  /// Timeline headers and the inspector read track volume/mute/lock/
  /// visibility from the project model, so an engine-only write left
  /// those controls showing (and toggling from) stale values until an
  /// unrelated clip edit happened to re-sync.
  Future<void> _syncProjectAfterTrackChange() async {
    await _ref.read(projectProvider.notifier).syncFromEngine();
    _refreshEngineState();
  }

  /// Set the volume level for a track via the Rust engine.
  Future<void> setTrackVolume(String trackId, double volume) async {
    if (!_engineReady) return;
    try {
      final api = _api;
      await api.setTrackVolume(trackId: trackId, volume: volume);
      await _syncProjectAfterTrackChange();
    } catch (e) {
      developer.log('setTrackVolume failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Set volume failed: $e');
    }
  }

  /// Set a track's muted flag via the Rust engine (independent of
  /// visibility; the mix silences muted tracks).
  Future<void> setTrackMuted(String trackId, bool muted) async {
    if (!_engineReady) return;
    try {
      final api = _api;
      await api.setTrackMuted(trackId: trackId, muted: muted);
      await _syncProjectAfterTrackChange();
    } catch (e) {
      developer.log('setTrackMuted failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Set mute failed: $e');
    }
  }

  /// Set a track's locked flag via the Rust engine (persisted).
  Future<void> setTrackLocked(String trackId, bool locked) async {
    if (!_engineReady) return;
    try {
      final api = _api;
      await api.setTrackLocked(trackId: trackId, locked: locked);
      await _syncProjectAfterTrackChange();
    } catch (e) {
      developer.log('setTrackLocked failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Set lock failed: $e');
    }
  }

  /// Toggle track visibility (mute/unmute) via the Rust engine.
  Future<void> toggleTrackVisibility(String trackId) async {
    if (!_engineReady) return;
    try {
      final api = _api;
      await api.toggleTrackVisibility(trackId: trackId);
      await _syncProjectAfterTrackChange();
    } catch (e) {
      developer.log('toggleTrackVisibility failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Toggle visibility failed: $e');
    }
  }

  bool _switchingMulticamAngle = false;
  bool _syncingMulticamAudio = false;

  /// Minimum normalised-correlation confidence for multicam audio
  /// sync. Below this the waveforms are treated as unrelated and
  /// sync is refused rather than guessed (mirrors the engine gate).
  static const double multicamSyncMinConfidence = 0.3;

  /// Make [trackId] the active multicam angle for the whole timeline.
  ///
  /// Multicam switching here is composed from the existing per-track
  /// bridge flags, which are persisted with the project: the target video
  /// track is made visible and unmuted, every other video track with clips
  /// is hidden and muted. Separate audio tracks are left alone, so a
  /// board-feed recording on its own audio track keeps playing.
  ///
  /// There is no per-clip visibility flag in the engine, so this cannot
  /// record time-based live cuts (angle B only from the playhead). The
  /// switch applies to the whole timeline; users build time-based cuts by
  /// splitting clips and toggling tracks manually. Returns false (with
  /// [EditorState.lastError] set) when the engine is not ready, the track
  /// is gone, or any bridge call fails — the project is still re-synced so
  /// the UI never shows a state the engine did not reach.
  Future<bool> switchMulticamAngle(String trackId) async {
    if (_switchingMulticamAngle) return false;
    if (!_engineReady) {
      state = state.copyWith(
          lastError: 'The editing engine is not ready. Reopen the project.');
      return false;
    }
    final project = _ref.read(currentProjectProvider);
    final videoTracks = [
      for (final track in project?.tracks ?? const <TrackModel>[])
        if (track.trackType == TrackType.video && track.clips.isNotEmpty) track,
    ];
    if (!videoTracks.any((track) => track.id == trackId)) {
      state = state.copyWith(
          lastError: 'That video track is no longer on the timeline.');
      return false;
    }
    _switchingMulticamAngle = true;
    Object? failure;
    try {
      final api = _api;
      for (final track in videoTracks) {
        final isTarget = track.id == trackId;
        try {
          // Visibility has only a toggle in the bridge, so toggle only
          // when the engine-side flag (mirrored in the project model)
          // differs from the desired angle state.
          if (track.visible != isTarget) {
            await api.toggleTrackVisibility(trackId: track.id);
          }
          if (track.muted == isTarget) {
            await api.setTrackMuted(trackId: track.id, muted: !isTarget);
          }
        } catch (e) {
          failure ??= e;
          developer.log('switchMulticamAngle(${track.id}) failed: $e',
              name: 'EditorNotifier');
        }
      }
      await _ref.read(projectProvider.notifier).syncFromEngine();
      _refreshEngineState();
      notifyRenderChanged();
      if (failure != null) {
        state = state.copyWith(
            lastError: 'Could not switch angle completely: $failure');
        return false;
      }
      state = state.copyWith(
        clearError: true,
        selectedClipId: state.selectedClipId,
        selectedTrackId: state.selectedTrackId,
      );
      return true;
    } finally {
      _switchingMulticamAngle = false;
    }
  }

  /// Sync [targetTrackId] to [referenceTrackId] by audio
  /// cross-correlation (the standard separate-recorders workflow).
  ///
  /// Analysis happens in the engine (`estimateMulticamAudioSync`);
  /// on a confident match the target track's clips are shifted by
  /// the measured delta as ONE engine undo step
  /// (`shiftTrackClips`). Below [multicamSyncMinConfidence] the
  /// shift is refused with an honest message — nothing is moved.
  /// Returns a human-readable result message on success, null on
  /// refusal/failure (with [EditorState.lastError] set).
  Future<String?> syncMulticamByAudio({
    required String referenceTrackId,
    required String targetTrackId,
  }) async {
    if (_syncingMulticamAudio) return null;
    if (!_engineReady) {
      state = state.copyWith(
          lastError: 'The editing engine is not ready. Reopen the project.');
      return null;
    }
    if (referenceTrackId == targetTrackId) {
      state = state.copyWith(
          lastError: 'Choose two different angle tracks to sync.');
      return null;
    }
    _syncingMulticamAudio = true;
    try {
      final api = _api;
      final estimate = await api.estimateMulticamAudioSync(
        referenceTrackId: referenceTrackId,
        targetTrackId: targetTrackId,
      );
      if (estimate.confidence < multicamSyncMinConfidence) {
        state = state.copyWith(
          lastError: 'Audio sync refused: the two angles\' audio does '
              'not match confidently (confidence '
              '${estimate.confidence.toStringAsFixed(2)}, minimum '
              '${multicamSyncMinConfidence.toStringAsFixed(2)} required). '
              'Align the angles by hand instead of guessing.',
        );
        return null;
      }
      if (estimate.shiftMs != 0) {
        await api.shiftTrackClips(
          trackId: targetTrackId,
          shiftMs: estimate.shiftMs,
        );
      }
      await _ref.read(projectProvider.notifier).syncFromEngine();
      _refreshEngineState();
      notifyRenderChanged();
      state = state.copyWith(
        clearError: true,
        selectedClipId: state.selectedClipId,
        selectedTrackId: state.selectedTrackId,
      );
      if (estimate.shiftMs == 0) {
        return 'Angles are already in sync by audio.';
      }
      final seconds = (estimate.shiftMs.abs() / 1000).toStringAsFixed(3);
      final direction = estimate.shiftMs > 0 ? 'later' : 'earlier';
      return 'Angle shifted $direction by ${seconds}s to match '
          'audio — applied. Undo available.';
    } catch (e) {
      developer.log('syncMulticamByAudio failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Audio sync failed: $e');
      return null;
    } finally {
      _syncingMulticamAudio = false;
    }
  }

  /// Toggle frame-blend slow motion on a clip via the engine.
  /// Returns false (and records `lastError`) on rejection so the
  /// inspector toggle can revert instead of diverging.
  Future<bool> setClipFrameBlendSlowmo(String clipId, bool enabled) async {
    if (!_engineReady) {
      state = state.copyWith(lastError: 'Editing engine is not ready');
      return false;
    }
    try {
      final api = _api;
      await api.setClipFrameBlendSlowmo(clipId: clipId, enabled: enabled);
      await _effectsChanged();
      return true;
    } catch (e) {
      developer.log('setClipFrameBlendSlowmo failed: $e',
          name: 'EditorNotifier');
      state = state.copyWith(
          lastError: 'Set slow-motion frame blend failed: $e');
      return false;
    }
  }

  /// Get waveform peak data for an audio asset.
  Future<List<double>> getWaveform(String assetId, {int numBins = 200}) async {
    if (!_engineReady) return [];
    try {
      final api = _api;
      final peaks = await api.getWaveform(assetId: assetId, numBins: numBins);
      return peaks.map((e) => e.toDouble()).toList();
    } catch (e) {
      developer.log('getWaveform failed: $e', name: 'EditorNotifier');
      return [];
    }
  }

  /// Read the persisted ducking configuration for a track.
  Future<({bool enabled, double level})> getDucking(String trackId) async {
    if (!_engineReady) throw StateError('Editing engine is not ready');
    final config = await _api.getDuckingConfig(trackId: trackId);
    return (enabled: config.enabled, level: config.duckLevel);
  }

  /// Configure and persist audio ducking for a track.
  Future<void> setDucking(
    String trackId, {
    required bool enabled,
    double duckLevel = 0.3,
  }) async {
    if (!_engineReady) return;
    try {
      final projectId = _ref.read(currentProjectProvider)?.id;
      if (projectId == null) return;
      final saved = await _ref.read(projectProvider.notifier).saveTrackDucking(
            projectId,
            () => _api.setDucking(
              trackId: trackId,
              enabled: enabled,
              duckLevel: duckLevel,
            ),
          );
      if (!saved) throw StateError('Could not save ducking settings');
      await _effectsChanged();
    } catch (e) {
      developer.log('setDucking failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Set ducking failed: $e');
    }
  }

  /// Get the full timeline state from the engine.
  Future<dynamic> getTimelineState() async {
    if (!_engineReady) return null;
    try {
      final api = _api;
      return await api.getTimelineState();
    } catch (e) {
      developer.log('getTimelineState failed: $e', name: 'EditorNotifier');
      return null;
    }
  }

  // ─── Effect Bridge Operations ──────────────────────────────────────

  /// Refresh the rendered image and durable project after a successful mutation.
  void _effectError(String message) {
    state = state.copyWith(
        lastError: message,
        selectedClipId: state.selectedClipId,
        selectedTrackId: state.selectedTrackId);
  }

  Future<void> _effectsChanged() async {
    // Make sure the preview shows the clip that was just edited. Applying an
    // effect while the playhead sits on another clip looked like "nothing
    // happened".
    _focusSelectedVisualClip();
    state = state.copyWith(
        clearError: true,
        selectedClipId: state.selectedClipId,
        selectedTrackId: state.selectedTrackId);
    notifyRenderChanged();
    _refreshEngineState();
    await _ref.read(projectProvider.notifier).syncFromEngine();
    // Speed retime changes the timeline end (and ripples later clips):
    // refresh the editor duration too, or the duration label, ruler
    // length and seek clamp stay at the pre-retime end while the clips
    // already show their new positions.
    await _syncDurationFromEngine();
    _syncDurationFromProjectClips();
  }

  Future<String?> addEffect(String filterTypeName) =>
      addEffectAtStrength(filterTypeName, .75);

  Future<String?> addEffectAtStrength(
      String filterTypeName, double amount) async {
    if (!_engineReady || state.selectedClipId == null) return null;
    try {
      final effect = await _api.addEffect(
          clipId: state.selectedClipId!,
          filterTypeName: filterTypeName,
          amount: amount);
      await _effectsChanged();
      return effect.id;
    } catch (e) {
      _effectError('Add effect failed: $e');
      return null;
    }
  }

  Future<bool> removeEffect(String effectId) async {
    if (!_engineReady || state.selectedClipId == null) return false;
    try {
      await _api.removeEffect(
          clipId: state.selectedClipId!, effectId: effectId);
      await _effectsChanged();
      return true;
    } catch (e) {
      _effectError('Remove effect failed: $e');
      return false;
    }
  }

  Future<bool> setEffectParameter(
      String effectId, String paramName, double value) async {
    if (!_engineReady || state.selectedClipId == null) return false;
    try {
      await _api.setEffectParameter(
          clipId: state.selectedClipId!,
          effectId: effectId,
          paramName: paramName,
          value: value);
      await _effectsChanged();
      return true;
    } catch (e) {
      _effectError('Set parameter failed: $e');
      return false;
    }
  }

  Future<bool> toggleEffect(String effectId) async {
    if (!_engineReady || state.selectedClipId == null) return false;
    try {
      await _api.toggleEffect(
          clipId: state.selectedClipId!, effectId: effectId);
      await _effectsChanged();
      return true;
    } catch (e) {
      _effectError('Toggle effect failed: $e');
      return false;
    }
  }

  /// Run (or re-run) the engine's stabilization pre-analysis for [clipId].
  /// Returns a human-readable status: the engine's summary on success
  /// (including the honest "no measurable motion" case) or its error
  /// message on failure (locked clip, still image, variable speed…).
  Future<String> analyzeStabilizationForClip(String clipId) async {
    if (!_engineReady) return 'Editing engine is not ready';
    try {
      final info = await _api.analyzeStabilization(clipId: clipId);
      if (info.maxCorrection == 0) {
        return 'Analysis complete: no measurable camera motion in this clip.';
      }
      return 'Analysis complete: ${info.samples} samples, '
          'max correction ${info.maxCorrection.toStringAsFixed(1)} px.';
    } catch (e) {
      return 'Stabilization analysis failed: $e';
    }
  }

  Future<List<FilterTypeInfo>> getFilterCatalog() async {
    if (!_engineReady) throw StateError('Editing engine is not ready');
    return _api.getFilterCatalog();
  }

  Future<List<FilterPresetInfo>> getFilterPresets() async {
    if (!_engineReady) throw StateError('Editing engine is not ready');
    return _api.getFilterPresets();
  }

  Future<List<EffectInfo>> getSelectedClipEffects() async {
    if (!_engineReady) throw StateError('Editing engine is not ready');
    final clipId = state.selectedClipId;
    if (clipId == null) return [];
    return _api.getClipEffects(clipId: clipId);
  }

  Future<bool> applyFilterPreset(String presetId) => setFilterLook(presetId);

  Future<bool> setFilterLook(String presetId,
      {double intensity = 1, bool enabled = true}) async {
    if (!_engineReady || state.selectedClipId == null) {
      _effectError('Select a clip in an initialized editor');
      return false;
    }
    try {
      await _api.setFilterLook(
          clipId: state.selectedClipId!,
          presetId: presetId,
          intensity: intensity,
          enabled: enabled);
      _focusSelectedVisualClip();
      await _effectsChanged();
      return true;
    } catch (e) {
      _effectError('Apply look failed: $e');
      return false;
    }
  }

  // ─── One-tap auto-enhancements ─────────────────────────────────────
  //
  // Both apply paths write the engine-derived params as *new*
  // Temperature/Saturation/Contrast/Brightness filter effects on the
  // target clip (appended after any existing grade, which the
  // engine's composed-frame measurement already accounts for).
  // Near-neutral params are skipped so re-tapping a matched clip
  // adds nothing. Each add/set is an engine timeline command, so
  // undo works — one undo step per underlying operation (up to
  // eight for a full color match when nothing is skipped), not a
  // single composite step; there is no macro-command in the engine.

  /// Clip a one-tap enhancement should target: the selection, else
  /// the first unlocked visible video clip under the playhead
  /// (mirrors the Effects panel's target logic).
  String? _autoEnhanceTargetClipId() {
    final selected = state.selectedClipId;
    if (selected != null) return selected;
    final project = _ref.read(currentProjectProvider);
    if (project == null) return null;
    final timeMs = state.currentTimeMs;
    for (final track in project.tracks) {
      if (track.trackType != TrackType.video || track.locked || !track.visible) {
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

  /// Add one filter effect (engine defaults, no library amount
  /// scaling) and set its single parameter to [value].
  Future<String> _addFilterParameter(
    String clipId,
    String filterTypeName,
    String paramName,
    double value,
  ) async {
    final effect = await _api.addEffect(
      clipId: clipId,
      filterTypeName: filterTypeName,
    );
    try {
      await _api.setEffectParameter(
        clipId: clipId,
        effectId: effect.id,
        paramName: paramName,
        value: value,
      );
    } catch (e) {
      // Don't strand a default-valued effect behind a failed write.
      try {
        await _api.removeEffect(clipId: clipId, effectId: effect.id);
      } catch (_) {
        // The original failure is the one to surface.
      }
      rethrow;
    }
    return effect.id;
  }

  Future<void> _rollbackAddedEffects(
      String clipId, List<String> effectIds) async {
    for (final effectId in effectIds.reversed) {
      try {
        await _api.removeEffect(clipId: clipId, effectId: effectId);
      } catch (e) {
        developer.log('auto-enhance rollback failed for $effectId: $e',
            name: 'EditorNotifier');
      }
    }
  }

  /// Match the selected clip's color to [referenceClipId]'s measured
  /// stats. Returns the derived params on success (including the
  /// near-neutral "already matches" case, which writes nothing), or
  /// null with [EditorState.lastError] set on failure.
  Future<ColorMatchParams?> applyColorMatch(String referenceClipId) async {
    final targetClipId = state.selectedClipId;
    if (!_engineReady || targetClipId == null) {
      _effectError('Select a clip to match color to');
      return null;
    }
    if (referenceClipId == targetClipId) {
      _effectError('Choose a different reference clip');
      return null;
    }
    final addedIds = <String>[];
    try {
      final params = await _api.matchClipColor(
        referenceClipId: referenceClipId,
        targetClipId: targetClipId,
        atTimeMs: state.currentTimeMs,
      );
      // Order is part of the derivation (see engine auto_enhance):
      // Temperature → Saturation → Contrast → Brightness.
      if (params.temperature.abs() >= 0.005) {
        addedIds.add(await _addFilterParameter(
            targetClipId, 'Temperature', 'temperature', params.temperature));
      }
      if ((params.saturation - 1).abs() >= 0.005) {
        addedIds.add(await _addFilterParameter(
            targetClipId, 'Saturation', 'saturation', params.saturation));
      }
      if (params.contrast.abs() >= 0.005) {
        addedIds.add(await _addFilterParameter(
            targetClipId, 'Contrast', 'contrast', params.contrast));
      }
      if (params.brightness.abs() >= 0.005) {
        addedIds.add(await _addFilterParameter(
            targetClipId, 'Brightness', 'brightness', params.brightness));
      }
      await _effectsChanged();
      return params;
    } catch (e) {
      await _rollbackAddedEffects(targetClipId, addedIds);
      _effectError('Color match failed: $e');
      return null;
    }
  }

  /// One-tap auto-balance of the selected (or playhead) clip toward
  /// a 118/255 median luma. Returns the derived params on success
  /// (including "already balanced", which writes nothing), or null
  /// with [EditorState.lastError] set on failure.
  Future<AutoBalanceParams?> applyAutoBalance() async {
    if (!_engineReady) {
      _effectError('Select a clip in an initialized editor');
      return null;
    }
    final targetClipId = _autoEnhanceTargetClipId();
    if (targetClipId == null) {
      _effectError('Select a clip or move the playhead over a clip');
      return null;
    }
    if (state.selectedClipId != targetClipId) {
      selectClip(targetClipId);
    }
    final addedIds = <String>[];
    try {
      final params = await _api.autoBalanceClip(
        clipId: targetClipId,
        atTimeMs: state.currentTimeMs,
      );
      // Order is part of the derivation: Contrast (shadows lift)
      // first, then Brightness closes the median gap.
      if (params.shadowsLift) {
        addedIds.add(await _addFilterParameter(
            targetClipId, 'Contrast', 'contrast', params.contrast));
      }
      if (params.brightness.abs() >= 0.005) {
        addedIds.add(await _addFilterParameter(
            targetClipId, 'Brightness', 'brightness', params.brightness));
      }
      await _effectsChanged();
      return params;
    } catch (e) {
      await _rollbackAddedEffects(targetClipId, addedIds);
      _effectError('Auto balance failed: $e');
      return null;
    }
  }

  void _focusSelectedVisualClip() {
    final project = _ref.read(currentProjectProvider);
    for (final track in project?.tracks ?? <TrackModel>[]) {
      for (final clip in track.clips) {
        if (clip.id != state.selectedClipId) continue;
        if (state.currentTimeMs < clip.startMs ||
            state.currentTimeMs >= clip.startMs + clip.durationMs) {
          if (state.isPlaying) _stopPlayback();
          seekTo(clip.startMs);
        }
        return;
      }
    }
  }

  Future<bool> applyUserLook(String recipeJson) async {
    final selected = _editableClip(state.selectedClipId);
    if (selected == null || selected.track.trackType != TrackType.video)
      return false;
    try {
      await _api.applyEffectRecipe(
          clipId: selected.clip.id, recipeJson: recipeJson);
      _focusSelectedVisualClip();
      await _effectsChanged();
      return true;
    } catch (error) {
      _effectError('Could not apply saved look: $error');
      return false;
    }
  }

  /// Add a transition to the selected clip.
  Future<String?> addTransition(
    String transitionType,
    int durationMs,
    String direction, {
    String easing = 'auto',
  }) async {
    if (!_engineReady) return null;
    final clipId = state.selectedClipId;
    if (clipId == null) return null;
    try {
      final api = _api;
      final info = await api.addTransition(
        clipId: clipId,
        transitionType: transitionType,
        durationMs: BigInt.from(durationMs),
        direction: direction,
        easing: easing,
      );
      await _effectsChanged();
      return info.id;
    } catch (e) {
      developer.log('addTransition failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Add transition failed: $e');
      return null;
    }
  }

  /// Remove a transition from the selected clip.
  Future<void> removeTransition(String direction) async {
    if (!_engineReady) return;
    final clipId = state.selectedClipId;
    if (clipId == null) return;
    try {
      final api = _api;
      await api.removeTransition(clipId: clipId, direction: direction);
      await _effectsChanged();
    } catch (e) {
      developer.log('removeTransition failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Remove transition failed: $e');
    }
  }

  /// Get the transition catalog from the engine.
  Future<List<TransitionTypeInfo>> getTransitionCatalog() async {
    if (!_engineReady) return [];
    try {
      final api = _api;
      return await api.getTransitionCatalog();
    } catch (e) {
      developer.log('getTransitionCatalog failed: $e', name: 'EditorNotifier');
      return [];
    }
  }

  // ─── Text Overlay Bridge Operations ────────────────────────────────

  /// Add a text clip to a track via the Rust engine.
  ///
  /// [styleExtras] carries background box / outline / shadow / animation
  /// (see `TextClipProperties.styleExtras`); omit for a plain clip.
  Future<ClipInfo?> addTextClip({
    required String trackId,
    required String text,
    required String fontFamily,
    required double fontSize,
    required String colorHex,
    required double positionX,
    required double positionY,
    required int startMs,
    required int durationMs,
    Map<String, dynamic>? styleExtras,
  }) async {
    if (!_engineReady) return null;
    try {
      final api = _api;
      final clipInfo = await api.addTextClip(
        trackId: trackId,
        text: text,
        fontFamily: fontFamily,
        fontSize: fontSize,
        colorHex: colorHex,
        positionX: positionX,
        positionY: positionY,
        startMs: startMs,
        durationMs: durationMs,
        styleExtras: styleExtras,
      );
      await _syncDurationFromEngine();
      _refreshEngineState();
      await _ref.read(projectProvider.notifier).syncFromEngine();
      notifyRenderChanged();
      return clipInfo;
    } catch (e) {
      developer.log('addTextClip failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Add text clip failed: $e');
      return null;
    }
  }

  /// Invalidates rendered frames after an authoritative native mutation.
  void notifyRenderChanged() {
    state = state.copyWith(
      renderRevision: state.renderRevision + 1,
      selectedClipId: state.selectedClipId,
      selectedTrackId: state.selectedTrackId,
    );
  }

  Future<void> _textMutationQueue = Future<void>.value();
  Future<void> _transformMutationQueue = Future<void>.value();
  Object? _textEditFailure;

  /// Save/export/project transitions wait for edits already accepted by the UI.
  Future<void> flushPendingCanvasEdits() async {
    await Future.wait([_textMutationQueue, _transformMutationQueue]);
    if (_textEditFailure != null) {
      throw StateError('Pending text edits were not saved: $_textEditFailure');
    }
  }

  /// Serialize partial updates so rapid typing/sliders cannot restore stale data.
  Future<bool> updateTextOverlay({
    required String clipId,
    String? content,
    String? fontFamily,
    double? fontSize,
    String? colorHex,
    double? positionX,
    double? positionY,
    Map<String, dynamic>? styleExtras,
  }) {
    final result = Completer<bool>();
    _textMutationQueue = _textMutationQueue.then((_) async {
      if (!_engineReady) {
        _textEditFailure = StateError('The editing engine is not ready.');
        result.complete(false);
        return;
      }
      try {
        await _api.updateTextOverlay(
          clipId: clipId,
          content: content,
          fontFamily: fontFamily,
          fontSize: fontSize,
          colorHex: colorHex,
          positionX: positionX,
          positionY: positionY,
          styleExtras: styleExtras,
        );
        await _ref.read(projectProvider.notifier).syncFromEngine();
        _refreshEngineState();
        notifyRenderChanged();
        _textEditFailure = null;
        result.complete(true);
      } catch (error) {
        _textEditFailure = error;
        developer.log('Update text failed: $error', name: 'EditorNotifier');
        state = state.copyWith(
          lastError: 'Update text failed: $error',
          selectedClipId: state.selectedClipId,
          selectedTrackId: state.selectedTrackId,
        );
        result.complete(false);
      }
    });
    return result.future;
  }

  Future<void> updateTextPosition({
    required String clipId,
    required double positionX,
    required double positionY,
  }) async {
    await updateTextOverlay(
        clipId: clipId, positionX: positionX, positionY: positionY);
  }

  Future<void> updateTextStyle({
    required String clipId,
    required String fontFamily,
    required double fontSize,
    required String colorHex,
  }) async {
    await updateTextOverlay(
        clipId: clipId,
        fontFamily: fontFamily,
        fontSize: fontSize,
        colorHex: colorHex);
  }

  /// Get the list of available fonts from the engine.
  Future<List<FontInfo>> getAvailableFonts() async {
    if (!_engineReady) return [];
    try {
      final api = _api;
      return await api.getAvailableFonts();
    } catch (e) {
      developer.log('getAvailableFonts failed: $e', name: 'EditorNotifier');
      return [];
    }
  }

  /// Check whether undo is available.
  Future<bool> canUndo() async {
    if (!_engineReady) return false;
    try {
      final api = _api;
      return await api.canUndo();
    } catch (e) {
      return false;
    }
  }

  /// Check whether redo is available.
  Future<bool> canRedo() async {
    if (!_engineReady) return false;
    try {
      final api = _api;
      return await api.canRedo();
    } catch (e) {
      return false;
    }
  }

  // ─── Speed & Keyframe Bridge Operations ───────────────────────────

  /// Set the playback speed for a clip via the engine. Returns false
  /// (and records `lastError`) when the engine rejects the change so
  /// callers can revert their local UI instead of diverging silently.
  Future<bool> setClipSpeed(String clipId, double speed) async {
    if (!_engineReady) {
      state = state.copyWith(lastError: 'Editing engine is not ready');
      return false;
    }
    try {
      final api = _api;
      developer.log(
        'setClipSpeed: clipId=$clipId, speed=$speed',
        name: 'EditorNotifier',
      );
      final curve = BridgeSpeedCurve.constant(speed);
      await api.setClipSpeedCurve(clipId: clipId, curve: curve);
      // Full project sync (not just the refresher): retiming changes
      // clip durations and later clips' starts in the Dart model.
      await _effectsChanged();
      return true;
    } catch (e) {
      developer.log('setClipSpeed failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Set clip speed failed: $e');
      return false;
    }
  }

  /// Set a multi-segment speed curve for a clip. Segments are typed
  /// bridge DTOs — the previous `List<dynamic>` of maps (or widget
  /// objects) threw at runtime inside the map indexing. Returns false
  /// (and records `lastError`) on rejection.
  Future<bool> setClipSpeedCurve(
      String clipId, List<BridgeSpeedSegment> segments) async {
    if (!_engineReady) {
      state = state.copyWith(lastError: 'Editing engine is not ready');
      return false;
    }
    try {
      final api = _api;
      developer.log(
        'setClipSpeedCurve: clipId=$clipId, segments=${segments.length}',
        name: 'EditorNotifier',
      );
      final curve = BridgeSpeedCurve(segments: segments);
      await api.setClipSpeedCurve(clipId: clipId, curve: curve);
      // Full project sync (not just the refresher): retiming changes
      // clip durations and later clips' starts in the Dart model.
      await _effectsChanged();
      return true;
    } catch (e) {
      developer.log('setClipSpeedCurve failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Set speed curve failed: $e');
      return false;
    }
  }

  /// The clip's currently stored speed curve, or null when unavailable.
  Future<BridgeSpeedCurve?> getClipSpeedCurve(String clipId) async {
    if (!_engineReady) return null;
    try {
      final info = await _api.getClipSpeedCurve(clipId: clipId);
      return BridgeSpeedCurve(
        segments: info.segments
            .map(
              (s) => BridgeSpeedSegment(
                startMs: s.startMs,
                endMs: s.endMs,
                startSpeed: s.startSpeed,
                endSpeed: s.endSpeed,
                easingName: s.easingName,
              ),
            )
            .toList(),
      );
    } catch (e) {
      developer.log('getClipSpeedCurve failed: $e', name: 'EditorNotifier');
      return null;
    }
  }

  /// Add a keyframe to a clip property via the engine.
  Future<void> addKeyframe(
    String clipId,
    String property,
    int timeMs,
    double value,
    String easingName,
  ) async {
    if (!_engineReady) return;
    try {
      final api = _api;
      await api.addKeyframe(
        clipId: clipId,
        property: property,
        timeMs: timeMs,
        value: value,
        easingName: easingName,
      );
      _refreshEngineState();
    } catch (e) {
      developer.log('addKeyframe failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Add keyframe failed: $e');
    }
  }

  /// Remove a keyframe from a clip property via the engine.
  Future<void> removeKeyframe(
    String clipId,
    String property,
    String keyframeId,
  ) async {
    if (!_engineReady) return;
    try {
      final api = _api;
      await api.removeKeyframe(
        clipId: clipId,
        property: property,
        keyframeId: keyframeId,
      );
      _refreshEngineState();
    } catch (e) {
      developer.log('removeKeyframe failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Remove keyframe failed: $e');
    }
  }

  /// Update a keyframe on a clip property via the engine.
  Future<void> updateKeyframe(
    String clipId,
    String property,
    String keyframeId, {
    double? value,
    String? easing,
  }) async {
    if (!_engineReady) return;
    try {
      final api = _api;
      await api.updateKeyframe(
        clipId: clipId,
        property: property,
        keyframeId: keyframeId,
        value: value,
        easingName: easing,
      );
      _refreshEngineState();
    } catch (e) {
      developer.log('updateKeyframe failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Update keyframe failed: $e');
    }
  }

  /// Get keyframes for a clip property.
  Future<List<dynamic>> getKeyframes(String clipId, String property) async {
    if (!_engineReady) return [];
    try {
      final api = _api;
      return await api.getKeyframes(clipId: clipId, property: property);
    } catch (e) {
      developer.log('getKeyframes failed: $e', name: 'EditorNotifier');
      return [];
    }
  }

  /// Commit one canvas gesture using the renderer's absolute units.
  Future<void> updateClipTransform({
    required String clipId,
    required int timeMs,
    required Map<String, double> values,
  }) {
    final edit = _transformMutationQueue.then(
      (_) => _applyClipTransform(clipId, timeMs, values),
    );
    _transformMutationQueue = edit.then<void>((_) {}, onError: (Object _) {});
    return edit;
  }

  Future<void> _applyClipTransform(
    String clipId,
    int timeMs,
    Map<String, double> values,
  ) async {
    if (!_engineReady || values.isEmpty) return;
    try {
      for (final entry in values.entries) {
        final points =
            await _api.getKeyframes(clipId: clipId, property: entry.key);
        final sampleTime = points.length == 1 ? points.single.timeMs : timeMs;
        final existing =
            points.where((point) => point.timeMs == sampleTime).firstOrNull;
        if (existing != null) {
          await _api.updateKeyframe(
            clipId: clipId,
            property: entry.key,
            keyframeId: existing.id,
            value: entry.value,
          );
        } else {
          await _api.addKeyframe(
            clipId: clipId,
            property: entry.key,
            timeMs: sampleTime,
            value: entry.value,
            easingName: points.lastOrNull?.easingName ?? 'Linear',
          );
        }
      }
    } finally {
      _refreshEngineState();
      notifyRenderChanged();
    }
  }

  // ─── Internal helpers ────────────────────────────────────────────

  /// Read the timeline duration from the engine and update state.
  ///
  /// Also re-reads the persisted master fader gain: this runs on editor
  /// init (after the state reset) and after project create/load, which is
  /// what restores the fader position when a project is reopened.
  Future<void> _syncDurationFromEngine() async {
    if (!_engineReady) return;
    try {
      final api = _api;
      final duration = await api.getTimelineDuration();
      state = state.copyWith(durationMs: duration.toInt());
    } catch (e) {
      developer.log('syncDuration failed: $e', name: 'EditorNotifier');
    }
    await _syncMasterVolumeFromEngine();
  }

  /// Read the persisted master fader gain from the engine project and
  /// update state. Leaves the current value untouched when no project is
  /// open in the engine.
  Future<void> _syncMasterVolumeFromEngine() async {
    if (!_engineReady) return;
    try {
      final info = await _api.getProjectInfo();
      if (info != null) {
        state = state.copyWith(
          masterVolume: info.masterVolume.clamp(0.0, 1.0),
          loudnessTargetLufs:
              info.loudnessTargetLufs?.clamp(-40.0, -8.0).toDouble(),
        );
      }
    } catch (e) {
      developer.log('syncMasterVolume failed: $e', name: 'EditorNotifier');
    }
  }

  /// Invalidate the engine-state caches so that downstream providers
  /// (project info, timeline duration) re-read fresh data.
  void _refreshEngineState() {
    try {
      _ref.read(engineStateRefresherProvider.notifier).refresh();
    } catch (_) {
      // Provider may not be mounted yet — safe to ignore.
    }
  }

  // ─── GPU Acceleration (Phase 8) ──────────────────────────────────

  /// Check GPU availability and update state.
  ///
  /// Queries the engine for GPU info and updates the editor state
  /// with the results. Called during initialization and can be called
  /// again to re-check after a GPU toggle.
  Future<void> checkGpuAvailability() async {
    if (!_engineReady) return;
    try {
      final api = _api;
      final available = await api.isGpuAvailable();
      final gpuInfo = await api.getGpuInfo();
      state = state.copyWith(
        gpuAvailable: available,
        gpuInfo: gpuInfo,
        hardwareEncoderAvailable: gpuInfo.isHardwareEncoderAvailable,
      );
      developer.log(
        'GPU availability: $available, HW encoder: ${gpuInfo.isHardwareEncoderAvailable}',
        name: 'EditorNotifier',
      );
    } catch (e) {
      developer.log('checkGpuAvailability failed: $e', name: 'EditorNotifier');
      state = state.copyWith(gpuAvailable: false, clearGpuInfo: true);
    }
  }

  /// Toggle GPU acceleration on or off.
  ///
  /// When [enabled] is `false`, the engine will use CPU-only rendering
  /// even if a GPU is available. This is useful for debugging or when
  /// GPU rendering produces incorrect results on a particular device.
  Future<void> toggleGpuAcceleration(bool enabled) async {
    if (!_engineReady) return;
    try {
      final api = _api;
      await api.setGpuAcceleration(enabled: enabled);
      state = state.copyWith(gpuAccelerationEnabled: enabled);
      developer.log(
        'GPU acceleration ${enabled ? "enabled" : "disabled"} by user',
        name: 'EditorNotifier',
      );
    } catch (e) {
      developer.log('toggleGpuAcceleration failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Toggle GPU acceleration failed: $e');
    }
  }

  // ─── Chroma Key Operations (Phase 10.1) ────────────────────────────

  /// Add a chroma key effect to a clip with the specified parameters.
  ///
  /// Returns the [EffectInfo] for the newly created effect, or `null`
  /// on failure. After adding the effect, the engine state is refreshed
  /// so the UI reflects the new effect in the inspector panel.
  Future<EffectInfo?> addChromaKeyEffect(
    String clipId, {
    double targetHue = 120.0,
    double hueTolerance = 30.0,
    double saturationTolerance = 0.4,
    double softness = 0.15,
    double spillSuppression = 0.5,
  }) async {
    if (!_engineReady) return null;
    try {
      final service = EngineService.instance;
      final result = await service.addChromaKeyEffect(
        clipId,
        targetHue,
        hueTolerance,
        saturationTolerance,
        softness,
        spillSuppression,
      );
      await _effectsChanged();
      developer.log(
        'addChromaKeyEffect: clipId=$clipId, targetHue=$targetHue',
        name: 'EditorNotifier',
      );
      return result;
    } catch (e) {
      developer.log('addChromaKeyEffect failed: $e', name: 'EditorNotifier');
      _effectError('Add chroma key effect failed: $e');
      return null;
    }
  }

  /// Pick a color from the preview frame at the given coordinates.
  ///
  /// Returns the RGB values as a list [r, g, b] in the range 0–255,
  /// or `null` on failure. This is used by the eyedropper tool in the
  /// chroma key UI to select the target color directly from the video.
  Future<List<double>?> pickColorFromFrame(int timeMs, int x, int y) async {
    if (!_engineReady) return null;
    try {
      final service = EngineService.instance;
      final result = await service.pickColorFromFrame(timeMs, x, y);
      developer.log(
        'pickColorFromFrame: timeMs=$timeMs, x=$x, y=$y → $result',
        name: 'EditorNotifier',
      );
      return result;
    } catch (e) {
      developer.log('pickColorFromFrame failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Pick color from frame failed: $e');
      return null;
    }
  }

  // ─── Transcription Operations (Phase 10.2) ────────────────────────

  /// Transcribe audio from a media asset.
  ///
  /// Returns a list of [TranscriptionSegmentInfo] DTOs with timestamped
  /// text segments, or an empty list on failure.
  Future<List<TranscriptionSegmentInfo>> transcribeAudio(
    String assetId,
    String language,
  ) async {
    if (!_engineReady) return [];
    try {
      final service = EngineService.instance;
      final segments = await service.transcribeAudio(assetId, language);
      developer.log(
        'transcribeAudio: assetId=$assetId, language=$language → ${segments.length} segments',
        name: 'EditorNotifier',
      );
      return segments;
    } catch (e) {
      developer.log('transcribeAudio failed: $e', name: 'EditorNotifier');
      state = state.copyWith(lastError: 'Transcription failed: $e');
      return [];
    }
  }

  /// Create text clips on a text track from a transcription result.
  ///
  /// Transcribes the audio from the given asset and creates text clips
  /// on the specified track, one for each transcription segment.
  /// Returns the IDs of the newly created text clips.
  Future<List<String>> addSubtitlesFromTranscription(
    String assetId,
    String trackId,
  ) async {
    if (!_engineReady) return [];
    try {
      final service = EngineService.instance;
      final clipIds = await service.addSubtitlesFromTranscription(
        assetId,
        trackId,
      );
      _refreshEngineState();
      developer.log(
        'addSubtitlesFromTranscription: assetId=$assetId, trackId=$trackId → ${clipIds.length} clips',
        name: 'EditorNotifier',
      );
      return clipIds;
    } catch (e) {
      developer.log(
        'addSubtitlesFromTranscription failed: $e',
        name: 'EditorNotifier',
      );
      state = state.copyWith(
        lastError: 'Add subtitles from transcription failed: $e',
      );
      return [];
    }
  }
}

/// Provider for editor state
final editorProvider =
    StateNotifierProvider<EditorNotifier, EditorState>((ref) {
  return EditorNotifier(ref);
});

({String leftId, String rightId, int cutMs})? rollCutTarget(
    ProjectModel? project, String? selected, int playheadMs) {
  for (final track in project?.tracks ?? const <TrackModel>[]) {
    if (track.locked ||
        (track.trackType != TrackType.video &&
            track.trackType != TrackType.audio)) {
      continue;
    }
    final left = track.clips.where((clip) => clip.id == selected).firstOrNull;
    if (left == null || left.locked || playheadMs <= left.startMs) continue;
    final cut = left.startMs + left.durationMs;
    if (playheadMs == cut) return null;
    final touching = track.clips
        .where((clip) => clip.id != left.id && clip.startMs == cut)
        .take(2)
        .toList();
    if (touching.length != 1) return null;
    final right = touching.single;
    if (right.locked || playheadMs >= right.startMs + right.durationMs)
      return null;
    return (leftId: left.id, rightId: right.id, cutMs: cut);
  }
  return null;
}

({String leftId, ClipModel clip, String rightId})? slideClipTarget(
    ProjectModel? project, String? selected, int playheadMs) {
  for (final track in project?.tracks ?? const <TrackModel>[]) {
    if (track.locked ||
        (track.trackType != TrackType.video &&
            track.trackType != TrackType.audio)) {
      continue;
    }
    final clip = track.clips.where((clip) => clip.id == selected).firstOrNull;
    if (clip == null || clip.locked || playheadMs == clip.startMs) continue;
    final end = clip.startMs + clip.durationMs;
    final before = track.clips
        .where((item) =>
            item.id != clip.id &&
            item.startMs + item.durationMs == clip.startMs)
        .take(2)
        .toList();
    final after = track.clips
        .where((item) => item.id != clip.id && item.startMs == end)
        .take(2)
        .toList();
    if (before.length != 1 || after.length != 1) return null;
    final left = before.single;
    final right = after.single;
    if (left.locked ||
        right.locked ||
        playheadMs <= left.startMs ||
        playheadMs + clip.durationMs >= right.startMs + right.durationMs)
      return null;
    return (leftId: left.id, clip: clip, rightId: right.id);
  }
  return null;
}

/// Provider for current playback time formatted
final playbackTimeProvider = Provider<String>((ref) {
  final timeMs = ref.watch(editorProvider.select((s) => s.currentTimeMs));
  return Duration(milliseconds: timeMs).formatted;
});

/// Provider for duration formatted
final durationTimeProvider = Provider<String>((ref) {
  final durationMs = ref.watch(editorProvider.select((s) => s.durationMs));
  return Duration(milliseconds: durationMs).formatted;
});

/// Provider for waveform data, keyed by asset ID
final waveformProvider =
    FutureProvider.family<List<double>, String>((ref, assetId) async {
  final notifier = ref.read(editorProvider.notifier);
  return notifier.getWaveform(assetId);
});
