import 'dart:async';
import 'dart:collection';
import 'dart:convert' show base64Encode;
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show ByteData, Endian, Uint8List;

// Phase F.3 + F.4 + F.5: top-level FFI wrappers
import 'package:editors_pro/src/rust/api/bridge_api.dart'
    show
        AutoBalanceParams,
        applyEqToSamples,
        markersAdd,
        markersGet,
        markersRemove,
        setTrackPan,
        getTrackPan,
        setTrackSolo,
        getTrackSolo,
        setTrackEqSettings,
        getTrackEqSettings,
        setAudioSamples,
        getCurrentLoudness,
        measureTimelineLoudness,
        setActiveLut,
        clearActiveLut,
        getActiveLut;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/services/gallery_picker.dart';
import '../../../core/extensions/context_extensions.dart';
import '../../../core/services/engine_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/studio_tokens.dart';
import '../../../data/models/project_model.dart';
import '../../projects/providers/project_provider.dart';
import '../../settings/providers/settings_provider.dart';
import '../providers/editor_provider.dart';
import '../providers/proxy_provider.dart';
import '../services/media_library_service.dart';
import '../widgets/audio_loudness_meter.dart';
// Phase F.2: pro videographer widgets
import '../widgets/all_tools_sheet.dart';
import '../widgets/audio_meter_bridge.dart';
import '../widgets/audio_mixer_panel.dart';
import '../widgets/color_scopes_panel.dart';
import '../widgets/editor_toolbar.dart';
import '../widgets/effect_catalog.dart';
import '../widgets/eq_panel.dart';
import '../widgets/gpu_status_badge.dart';
import '../widgets/inspector_panel.dart';
import '../widgets/keyframe_graph_editor.dart';
import '../widgets/lut_browser.dart';
import '../widgets/markers_panel.dart';
import '../widgets/media_asset_grid.dart';
import '../widgets/mobile_clip_tools.dart';
import '../widgets/multicam_switcher.dart';
import '../widgets/overlay_layout_panel.dart';
import '../widgets/preview_viewport.dart';
import '../widgets/safe_zones_overlay.dart';
import '../widgets/slip_source_panel.dart';
import '../widgets/smart_edit_panel.dart';
import '../widgets/speed_curve_editor.dart';
import '../widgets/text_panel.dart';
import '../widgets/timeline_panel.dart';

enum _MobileEditorDock {
  tools,
  inspector,
  transitions,
  slip,
  smartEdit,
  overlayLayout
}

/// Main editor screen - the core editing experience
class EditorScreen extends ConsumerStatefulWidget {
  const EditorScreen({
    required this.projectId,
    this.initialMedia = const [],
    super.key,
  });
  final String projectId;
  final List<XFile> initialMedia;

  @override
  ConsumerState<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends ConsumerState<EditorScreen>
    with WidgetsBindingObserver {
  Timer? _autoSaveTimer;
  DateTime _lastAutoSave = DateTime.now();
  bool _exitInProgress = false;
  bool _autoSaveChecking = false;
  Completer<void>? _importCompletion;
  final MediaLibraryService _mediaLibrary = MediaLibraryService();
  final Queue<_ThumbnailJob> _thumbnailJobs = Queue<_ThumbnailJob>();
  bool _thumbnailWorkerRunning = false;
  String? _importStatusLabel;
  int _importDoneCount = 0;
  int _importTotalCount = 0;
  final _previewKey = GlobalKey();
  _MobileEditorDock? _mobileDock;

  /// Tab the Effects panel should open on (3 = Transitions, reached
  /// from All tools so transitions live inside Effects).
  int _effectsInitialTab = 0;

  /// Phase F.2: in-memory timeline markers. In a full integration these
  /// would be persisted via the engine's `effects/markers.rs` module.
  /// For now, scoped to the screen lifetime.

  /// Phase F.5: the currently-loaded LUT (parsed JSON from lutLoadCubeContent).
  /// When non-null, the LUT is applied in the engine's get_frame via setActiveLut.
  Map<String, dynamic>? _loadedLutJson;

  /// Latest computed scopes, shown inline in the Scopes panel.
  ScopesData? _scopesData;

  /// Scopes refresh bookkeeping: the (playhead, renderRevision) key
  /// the displayed scopes were measured at, the key a refresh is
  /// already scheduled/running for, an in-flight guard, and the
  /// debounce timer. See [_refreshScopes].
  String? _scopesAppliedKey;
  String? _scopesRequestedKey;
  bool _scopesRefreshInFlight = false;
  Timer? _scopesDebounceTimer;

  /// Phase F.5: LUT application intensity (0.0 = no LUT, 1.0 = full LUT).
  double _lutIntensity = 1.0;

  /// One-shot guard for restoring the engine's saved active LUT into the
  /// LUT panel when it opens (reopened projects keep the LUT applied in
  /// the engine even though this screen's fields start empty).
  bool _lutRestoreAttempted = false;

  /// Phase F.3: current EQ settings JSON (stored when the user changes the
  /// EQ panel; applied to audio samples on playback).

  /// Phase F.6: cached Future for mixer tracks. Avoids re-fetching on every
  /// widget rebuild. Set to null to invalidate (e.g., when tracks change).
  Future<List<MixerTrack>>? _mixerTracksFuture;
  String? _mixerProjectId;
  List<MixerTrack> _mixerSnapshot = const [];
  final Map<String, MixerTrack> _mixerOverrides = {};
  Timer? _mixerReloadTimer;

  /// Phase F.6: cached Future for markers. Invalidated on add/delete.
  Future<List<Marker>>? _markersFuture;

  /// Cached stored-EQ load for the EQ panel, keyed by the resolved track so
  /// reopening the panel shows the settings actually saved in the engine
  /// instead of a flat default that would overwrite them on first touch.
  Future<EqSettings>? _eqSettingsFuture;
  String? _eqSettingsTrackId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _autoSaveTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      unawaited(_autoSaveIfDue());
    });
    // Initialize the editor state
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await ref.read(editorProvider.notifier).initialize();
      if (!mounted ||
          ref.read(currentProjectProvider)?.id != widget.projectId) {
        return;
      }
      // Backfill missing thumbnails/filmstrip tiles for assets imported
      // before tiles existed (or whose tile pass was interrupted) —
      // otherwise their clips stay flat colour blocks forever.
      _queueThumbnailsForCurrentProject();
      if (widget.initialMedia.isEmpty) return;
      await _runMediaImport(() async => _fromImagePicker(widget.initialMedia));
    });
  }

  Future<void> _autoSaveIfDue() async {
    if (_autoSaveChecking || _exitInProgress) return;
    _autoSaveChecking = true;
    try {
      await ref.read(settingsProvider.notifier).ensureLoaded();
      if (!mounted || _exitInProgress) return;
      final settings = ref.read(settingsProvider);
      final enabled = settings.autoSaveEnabled;
      final minutes = settings.autoSaveIntervalMinutes.clamp(1, 10);
      if (enabled &&
          DateTime.now().difference(_lastAutoSave).inMinutes >= minutes) {
        _lastAutoSave = DateTime.now();
        await ref.read(projectProvider.notifier).saveCurrentProject();
      }
    } catch (error, stackTrace) {
      developer.log('Automatic save could not run',
          name: 'EditorScreen', error: error, stackTrace: stackTrace);
    } finally {
      _autoSaveChecking = false;
    }
  }

  Future<void> _exitEditor() async {
    if (_exitInProgress) return;
    _exitInProgress = true;
    if (ref.read(editorProvider).isPlaying) {
      ref.read(editorProvider.notifier).togglePlayback();
    }
    await _importCompletion?.future;
    if (!mounted) return;
    final saved = await ref.read(projectProvider.notifier).saveCurrentProject();
    if (!mounted) return;
    _exitInProgress = false;
    if (saved) {
      context.go('/');
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content:
              Text('Could not save project. Please try again before leaving.'),
        ),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Save on every loss of foreground, including transient `inactive`
    // (notification shade, permission dialog).
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(ref.read(projectProvider.notifier).saveCurrentProject());
    }
    // Pause only when the app is actually leaving the foreground. Pausing on
    // `inactive` stopped playback for transient system dialogs, which read as
    // playback "stopping by itself".
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (ref.read(editorProvider).isPlaying) {
        ref.read(editorProvider.notifier).togglePlayback();
      }
    }
  }

  @override
  void dispose() {
    _autoSaveTimer?.cancel();
    _mixerReloadTimer?.cancel();
    _scopesDebounceTimer?.cancel();
    _thumbnailJobs.clear();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final editorState = ref.watch(editorProvider);
    final project = ref.watch(currentProjectProvider);
    final screenSize = MediaQuery.sizeOf(context);
    final screenWidth = screenSize.width;
    final shortScreen = screenSize.height < 500;
    final mobile = screenWidth < 1200 || screenSize.height < 600;
    final sideBySide = shortScreen && screenWidth >= 600;
    final tabletToolRail = mobile && !sideBySide && screenWidth >= 760;
    final dock = mobile || _mobileDock == _MobileEditorDock.smartEdit
        ? _mobileDock
        : null;
    // Portrait phones show the back-icon context strip under an open
    // panel, so the panel's own close button is redundant there.
    final portraitPanelStrip =
        mobile && !sideBySide && !tabletToolRail && dock != null;

    final effectsOpen = mobile && (dock == _MobileEditorDock.transitions ||
        (dock == _MobileEditorDock.tools && editorState.leftPanelTab == LeftPanelTab.effects));
    final largePanel = effectsOpen || (dock == _MobileEditorDock.tools &&
        editorState.leftPanelTab == LeftPanelTab.scopes);
    // Let the keyboard and results share the phone while typing. The editor
    // provider retains selection and playhead when the canvas is hidden.
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final effectsSearchFocus = effectsOpen &&
        !sideBySide &&
        !tabletToolRail &&
        keyboard > 0 &&
        screenSize.height - keyboard < 500;

    final (selectedTrack, selectedClip) =
        selectedTimelineClip(project, editorState.selectedClipId);
    final preview = Stack(
      fit: StackFit.expand,
      children: [
        PreviewViewport(key: _previewKey, compact: mobile),
        if (editorState.showSafeZones &&
            editorState.safeZoneMode != SafeZoneMode.off)
          IgnorePointer(
            child: SafeZonesOverlay(
              config: _safeZoneConfigFor(editorState.safeZoneMode),
              previewAspectRatio:
                  (project?.width ?? 1920) / (project?.height ?? 1080),
            ),
          ),
        if (editorState.isImporting)
          ColoredBox(
            color: Colors.black54,
            child: Center(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(
                              _importStatusLabel ?? 'Importing media…',
                              style: context.textTheme.labelLarge,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: 220,
                        child: LinearProgressIndicator(
                          value: _importTotalCount > 0
                              ? _importDoneCount / _importTotalCount
                              : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );

    final isOverlay = selectedTrack?.isOverlay ?? false;
    final source = project?.mediaAssets
        .where((asset) => asset.id == selectedClip?.assetId)
        .firstOrNull;
    final slipLimit = selectedClip == null || source == null
        ? null
        : slipSourceLimit(selectedClip, source);
    final timeline = TimelinePanel(
      compact: mobile,
      onAddMedia: mobile ? _importMedia : null,
      height: sideBySide
          ? 96
          : shortScreen
              ? 96
              : (mobile && dock != null)
                  // An open tool panel still leaves a usable timeline rather
                  // than collapsing it to one thin row.
                  ? 132
                  : (screenSize.height * 0.28).clamp(136.0, 252.0),
    );
    final clipTools = MobileClipTools(
      compact: dock != null,
      onOpenTools: _openTools,
      onOpenAllTools: _openAllTools,
      onInspector: () => _openDock(_MobileEditorDock.inspector),
      onTransition: () => _openDock(_MobileEditorDock.transitions),
      onSmartEdit: () => _openDock(_MobileEditorDock.smartEdit),
      onSlip:
          slipLimit == null ? null : () => _openDock(_MobileEditorDock.slip),
      onSave: _saveFromTools,
      onAddMedia: _importMedia,
      onReplaceSource: _chooseReplacementSource,
      onAddOverlay: _importOverlay,
      onOverlayLayout:
          isOverlay ? () => _openDock(_MobileEditorDock.overlayLayout) : null,
    );
    final mobileTools = switch (dock) {
      _MobileEditorDock.tools => _buildLeftPanel(
          context,
          editorState,
          onClose: _closeDock,
          hideCloseButton: portraitPanelStrip,
          effectsKeyboardFocus: effectsSearchFocus,
        ),
      _MobileEditorDock.inspector => _buildDockPanel(
          title: 'Inspector',
          showClose: !portraitPanelStrip,
          child: InspectorPanel(onReplaceSource: _chooseReplacementSource),
        ),
      _MobileEditorDock.transitions => _buildDockPanel(
          title: 'Effects',
          showClose: !portraitPanelStrip,
          child: EffectCatalog(
            key: const ValueKey('effects-transitions'),
            initialTab: 3,
          ),
        ),
      _MobileEditorDock.slip => _buildDockPanel(
          title: 'Slip source',
          showClose: !portraitPanelStrip,
          child: selectedClip == null || slipLimit == null
              ? const Center(
                  child: Text(
                      'Select a video or audio clip with extra source footage.'))
              : SlipSourcePanel(
                  key: ValueKey(selectedClip.id),
                  sourceStartMs: selectedClip.trimStartMs,
                  limitMs: slipLimit,
                  apply: (position) async {
                    final applied = await ref
                        .read(editorProvider.notifier)
                        .slipClip(selectedClip.id, position);
                    if (applied &&
                        mounted &&
                        _mobileDock == _MobileEditorDock.slip) {
                      _closeDock();
                    }
                  },
                ),
        ),
      _MobileEditorDock.smartEdit => _buildDockPanel(
          title: 'SmartEdit',
          showClose: !portraitPanelStrip,
          child: const SmartEditPanel(),
        ),
      _MobileEditorDock.overlayLayout => _buildDockPanel(
          title: 'Overlay layout',
          showClose: !portraitPanelStrip,
          child: !isOverlay || selectedClip == null
              ? const Center(child: Text('Select an overlay on the timeline.'))
              : OverlayLayoutPanel(
                  key: ValueKey(selectedClip.id),
                  timeMs: editorState.currentTimeMs,
                  revision: editorState.renderRevision,
                  playing: editorState.isPlaying,
                  enabled: !(selectedTrack?.locked ?? false) &&
                      !selectedClip.locked &&
                      !editorState.isImporting &&
                      !editorState.isExporting,
                  load: (timeMs) => ref
                      .read(editorProvider.notifier)
                      .getOverlayLayout(selectedClip.id, timeMs),
                  apply: (timeMs, property, value) => ref
                      .read(editorProvider.notifier)
                      .setOverlayLayout(
                          selectedClip.id, timeMs, property, value),
                ),
        ),
      null => null,
    };
    final mobileActions =
        selectedClip != null ? clipTools : _buildMobileImportBar();

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (mobileTools != null) {
          _closeDock();
        } else {
          unawaited(_exitEditor());
        }
      },
      child: Scaffold(
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              EditorToolbar(onExit: _exitEditor, projectOnly: mobile),
              if (!mobile) _buildViewerToolbar(editorState, false),
              if (sideBySide)
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: preview),
                      const VerticalDivider(width: 1),
                      Expanded(
                        flex: 2,
                        child: Column(
                          children: [
                            Expanded(
                              child: mobileTools ?? timeline,
                            ),
                            if (mobileTools != null) timeline,
                            mobileActions,
                          ],
                        ),
                      ),
                    ],
                  ),
                )
              else ...[
                if (!effectsSearchFocus)
                  Expanded(
                    flex: largePanel ? 2 : 1,
                    child: mobile
                        ? tabletToolRail && mobileTools != null
                            ? Row(
                                children: [
                                  Expanded(child: preview),
                                  const VerticalDivider(width: 1),
                                  SizedBox(
                                    width: (screenWidth * 0.42).clamp(320, 440),
                                    child: mobileTools,
                                  ),
                                ],
                              )
                            : preview
                        : Row(
                            children: [
                              _buildLeftPanel(context, editorState,
                                  isTablet: true),
                              Expanded(flex: 3, child: preview),
                              Expanded(
                                flex: 2,
                                child: mobileTools ??
                                    InspectorPanel(
                                        onReplaceSource:
                                            _chooseReplacementSource),
                              ),
                            ],
                          ),
                  ),
                if (editorState.showAudioMeterBridge &&
                    (!mobile || dock == null))
                  _buildAudioMeterBridge(context, editorState),
                if (!effectsSearchFocus) timeline,
                if (mobile && !tabletToolRail && mobileTools != null)
                  Expanded(
                    key: const ValueKey('mobile-editor-tool-panel'),
                    flex: largePanel ? 3 : 1,
                    child: mobileTools,
                  ),
                // Portrait phones keep a bottom strip under the panel:
                // the main tool strip when closed, or a back-icon
                // context strip while a panel is open (the panel's own
                // close affordance is hidden in that mode to avoid two
                // competing close buttons). Short landscape keeps the
                // dock beside the side-by-side panel.
                if (mobile && mobileTools == null) mobileActions,
                if (mobile && !tabletToolRail && mobileTools != null)
                  _buildContextStrip(editorState),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildViewerToolbar(EditorState state, bool compact) {
    return Container(
      height: 48,
      decoration: const BoxDecoration(
        color: StudioColors.surface,
        border: Border(bottom: BorderSide(color: StudioColors.hairline)),
      ),
      child: Row(
        children: [
          const SizedBox(width: StudioSpace.x4),
          const Icon(
            Icons.crop_landscape,
            size: 16,
            color: StudioColors.textSecondary,
          ),
          const SizedBox(width: StudioSpace.x2),
          const Expanded(
            child: Text(
              'Viewer',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: StudioColors.textPrimary,
              ),
            ),
          ),
          if (!compact) ...[
            const GpuStatusBadge(),
            const SizedBox(width: StudioSpace.x2),
            IconButton(
              tooltip: 'SmartEdit',
              color: StudioColors.textSecondary,
              onPressed: () => _openDock(_MobileEditorDock.smartEdit),
              icon: const Icon(Icons.auto_awesome_outlined),
            ),
            const SizedBox(width: StudioSpace.x2),
          ],
          IconButton(
            tooltip: 'Safe zones: ${state.safeZoneMode.name}',
            isSelected: state.showSafeZones,
            color: state.showSafeZones
                ? StudioColors.control
                : StudioColors.textSecondary,
            onPressed: () =>
                ref.read(editorProvider.notifier).cycleSafeZoneMode(),
            icon: const Icon(Icons.crop_free, size: 19),
          ),
          IconButton(
            tooltip: 'Audio meters',
            isSelected: state.showAudioMeterBridge,
            color: state.showAudioMeterBridge
                ? StudioColors.control
                : StudioColors.textSecondary,
            onPressed: () =>
                ref.read(editorProvider.notifier).toggleAudioMeterBridge(),
            icon: const Icon(Icons.graphic_eq, size: 19),
          ),
          const SizedBox(width: StudioSpace.x1),
        ],
      ),
    );
  }

  /// Searchable All Tools drawer. Every entry maps to an existing panel or
  /// action, so discovery never creates a dead end.
  Future<void> _openAllTools() async {
    final choice = await showAllToolsSheet(context);
    if (!mounted || choice == null) return;
    final state = ref.read(editorProvider);
    switch (choice.action) {
      case 'inspector':
        _openDock(_MobileEditorDock.inspector);
      case 'transitions':
        // Transitions live inside Effects (tab 3), not a separate panel.
        _openTools(LeftPanelTab.effects, effectsTab: 3);
      case 'smartEdit':
        _openDock(_MobileEditorDock.smartEdit);
      case 'slip':
        _openDock(_MobileEditorDock.slip);
      case 'overlay':
        _openDock(_MobileEditorDock.overlayLayout);
      case 'addAudio':
        if (!state.isImporting && !state.isExporting) await _importAudio();
      case 'audioMeters':
        ref.read(editorProvider.notifier).toggleAudioMeterBridge();
      case 'saveProject':
        if (!state.isImporting && !state.isExporting) await _saveFromTools();
      default:
        if (choice.tab != null) _openTools(choice.tab!);
    }
  }

  void _openTools(LeftPanelTab tab, {int effectsTab = 0}) {
    _effectsInitialTab = effectsTab;
    ref.read(editorProvider.notifier).setLeftPanelTab(tab);
    final size = MediaQuery.sizeOf(context);
    if (size.width < 1200 || size.height < 600) {
      _openDock(_MobileEditorDock.tools);
    }
  }

  Future<void> _saveFromTools() async {
    final saved = await ref.read(projectProvider.notifier).saveCurrentProject();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text(saved ? 'Project saved' : 'Could not save project')),
    );
  }

  void _openDock(_MobileEditorDock dock) => setState(() => _mobileDock = dock);

  void _closeDock() => setState(() => _mobileDock = null);

  Widget _buildDockPanel({
    required String title,
    required Widget child,
    bool showClose = true,
  }) {
    return Material(
      color: StudioColors.surface,
      child: Column(
        children: [
          SizedBox(
            height: 48,
            child: Row(
              children: [
                const SizedBox(width: StudioSpace.x3),
                Expanded(
                    child: Text(title, style: context.textTheme.titleSmall)),
                if (showClose)
                  IconButton(
                    tooltip: 'Close ${title.toLowerCase()}',
                    color: StudioColors.textSecondary,
                    onPressed: _closeDock,
                    icon: const Icon(Icons.close, size: 20),
                  ),
              ],
            ),
          ),
          const Divider(height: 1, color: StudioColors.hairline),
          Expanded(child: child),
        ],
      ),
    );
  }

  /// Trailing-edge fade for the horizontally scrolling bottom strips:
  /// advertises more actions off-screen without intercepting taps.
  Widget _stripTrailingFade() => Positioned(
        right: 0,
        top: 0,
        bottom: 0,
        width: 28,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [
                  StudioColors.surface.withValues(alpha: 0),
                  StudioColors.surface,
                ],
              ),
            ),
          ),
        ),
      );

  Widget _buildMobileImportBar() {
    final hasVideo = ref.watch(currentProjectProvider)?.tracks.any(
              (track) =>
                  track.trackType == TrackType.video && track.clips.isNotEmpty,
            ) ??
        false;
    final (importing, exporting) = ref.watch(editorProvider
        .select((state) => (state.isImporting, state.isExporting)));
    // Horizontally scrollable icon strip: every action keeps a
    // comfortable fixed width and proper label instead of squeezing
    // five slots into the phone width.
    Widget action(Widget child) => SizedBox(width: 78, child: child);
    return Container(
      height: 54,
      decoration: const BoxDecoration(
        color: StudioColors.surface,
        border: Border(top: BorderSide(color: StudioColors.hairline)),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                action(MobileEditAction(
                  icon: Icons.add_photo_alternate_rounded,
              label: 'Add media',
              onPressed: importing ? null : _importMedia,
              primary: true,
            )),
            action(MobileEditAction(
              icon:
                  hasVideo ? Icons.layers_outlined : Icons.audio_file_outlined,
              label: hasVideo ? 'Overlay' : 'Audio',
              tooltip: hasVideo ? 'Add overlay at playhead' : 'Add audio',
              onPressed: importing || exporting
                  ? null
                  : hasVideo
                      ? _importOverlay
                      : _importAudio,
            )),
            action(MobileEditAction(
              icon: Icons.content_cut,
              label: 'Split',
              tooltip: 'Split video at playhead',
              onPressed: importing || exporting
                  ? null
                  : () async {
                      final applied = await ref
                          .read(editorProvider.notifier)
                          .splitVideoAtPlayhead();
                      if (!applied && mounted) {
                        final error = ref.read(editorProvider).lastError;
                        if (error != null) {
                          ScaffoldMessenger.of(context)
                              .showSnackBar(SnackBar(content: Text(error)));
                        }
                      }
                    },
            )),
            action(MobileEditAction(
              icon: Icons.auto_awesome_rounded,
              label: 'Effects',
              onPressed: () => _openTools(LeftPanelTab.effects),
            )),
            action(MobileEditAction(
              icon: Icons.title,
              label: 'Text',
              tooltip: 'Add text',
              onPressed: () => _openTools(LeftPanelTab.text),
            )),
                action(MobileEditAction(
                  icon: Icons.widgets_rounded,
                  label: 'Tools',
                  tooltip: 'All editor tools',
                  onPressed: _openAllTools,
                )),
                const SizedBox(width: StudioSpace.x2),
              ],
            ),
          ),
          _stripTrailingFade(),
        ],
      ),
    );
  }

  /// Bottom strip shown while a tool panel is open (portrait phones):
  /// a back icon returns to the main tool strip, and the remaining
  /// slots switch directly between the main panels — no hunting
  /// through the All-tools sheet mid-edit.
  Widget _buildContextStrip(EditorState state) {
    Widget item(IconData icon, String label, VoidCallback? onPressed,
            {bool primary = false, String? tooltip}) =>
        SizedBox(
          width: 78,
          child: MobileEditAction(
            icon: icon,
            label: label,
            tooltip: tooltip,
            primary: primary,
            onPressed: onPressed,
          ),
        );
    final isToolsDock = _mobileDock == _MobileEditorDock.tools;
    return Container(
      height: 54,
      decoration: const BoxDecoration(
        color: StudioColors.surface,
        border: Border(top: BorderSide(color: StudioColors.hairline)),
      ),
      // Fresh scroll position per context so Back is always visible
      // immediately instead of inheriting the main strip's offset.
      child: Stack(
        fit: StackFit.expand,
        children: [
          SingleChildScrollView(
            key: ValueKey(
                'context-strip-${_mobileDock}-${isToolsDock ? state.leftPanelTab : 'dock'}'),
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                item(Icons.arrow_back, 'Back', _closeDock,
                    primary: true, tooltip: 'Back to tools'),
            if (isToolsDock) ...[
              item(Icons.auto_awesome_rounded, 'Effects',
                  () => _openTools(LeftPanelTab.effects),
                  primary: state.leftPanelTab == LeftPanelTab.effects),
              item(Icons.speed, 'Speed', () => _openTools(LeftPanelTab.speed),
                  primary: state.leftPanelTab == LeftPanelTab.speed),
              item(Icons.graphic_eq_rounded, 'Scopes',
                  () => _openTools(LeftPanelTab.scopes),
                  primary: state.leftPanelTab == LeftPanelTab.scopes),
              item(Icons.palette_outlined, 'LUTs',
                  () => _openTools(LeftPanelTab.luts),
                  primary: state.leftPanelTab == LeftPanelTab.luts),
              item(Icons.graphic_eq, 'Audio EQ',
                  () => _openTools(LeftPanelTab.eq),
                  primary: state.leftPanelTab == LeftPanelTab.eq),
              item(Icons.photo_library_outlined, 'Media',
                  () => _openTools(LeftPanelTab.media),
                  primary: state.leftPanelTab == LeftPanelTab.media),
                ] else
                  item(Icons.save_outlined, 'Save', _saveFromTools,
                      tooltip: 'Save project'),
                const SizedBox(width: StudioSpace.x2),
              ],
            ),
          ),
          _stripTrailingFade(),
        ],
      ),
    );
  }

  /// Phase F.2: Audio Meter Bridge — the loudness strip plus real per-track
  /// VU meters, shown between the main content area and the timeline.
  ///
  /// Phase F.3: the loudness row uses a _LiveLoudnessBuilder that polls the
  /// engine's `getCurrentLoudness` FFI every 1 second. The poll interval is
  /// intentionally slow because loudness is an integrated measurement.
  ///
  /// Phase F.6: the VU row is the real `AudioMeterBridge`, which polls
  /// `getCurrentMeters` (peak/RMS of the audio the engine last mixed).
  Widget _buildAudioMeterBridge(BuildContext context, EditorState state) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: AppTheme.spacing12),
          decoration: BoxDecoration(
            color: AppTheme.surface,
            border: Border(
              top: BorderSide(color: AppTheme.border.withValues(alpha: 0.5)),
              bottom: BorderSide(color: AppTheme.border.withValues(alpha: 0.5)),
            ),
          ),
          child: Row(
            children: [
              // Label
              const Text(
                'LOUDNESS',
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                  color: AppTheme.textSecondary,
                ),
              ),
              const SizedBox(width: AppTheme.spacing12),
              // Compact loudness display — single line, live-polled
              Expanded(
                child: _LiveLoudnessBuilder(
                  target: LoudnessTarget.ebuR128,
                  builder: (context, reading) => _CompactLoudnessBar(
                    reading: reading,
                    target: LoudnessTarget.ebuR128,
                  ),
                ),
              ),
              const SizedBox(width: AppTheme.spacing8),
              // Open full meter button
              IconButton(
                icon: const Icon(Icons.open_in_full, size: 16),
                tooltip: 'Open full loudness meter',
                onPressed: () => _showLoudnessMeterDialog(context),
                iconSize: 16,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              ),
            ],
          ),
        ),
        const AudioMeterBridge(),
      ],
    );
  }

  /// Phase F.2: map a SafeZoneMode to a SafeZoneConfig for the overlay widget.
  SafeZoneConfig _safeZoneConfigFor(SafeZoneMode mode) {
    switch (mode) {
      case SafeZoneMode.broadcast:
        return SafeZoneConfig.broadcast;
      case SafeZoneMode.social:
        return SafeZoneConfig.social;
      case SafeZoneMode.composition:
        return SafeZoneConfig.composition;
      case SafeZoneMode.off:
        return SafeZoneConfig.none;
    }
  }

  Widget _buildLeftPanel(
    BuildContext context,
    EditorState state, {
    bool isTablet = false,
    VoidCallback? onClose,
    bool hideCloseButton = false,
    bool effectsKeyboardFocus = false,
  }) {
    return Container(
      // Phase E.19: tablets get a wider left panel (320 vs 240) so
      // media thumbnails and effect names don't truncate.
      width: onClose != null || hideCloseButton
          ? double.infinity
          : (isTablet ? 320 : 240),
      color: AppTheme.surface,
      child: Column(
        children: [
          // One header for the open tool. Switching tools happens through the
          // All Tools drawer, so the panel never stacks a second navigation
          // bar above the tool's own controls.
          Container(
            height: 48,
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: StudioColors.hairline)),
            ),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'All tools',
                  onPressed: _openAllTools,
                  icon: const Icon(Icons.grid_view_rounded, size: 19),
                ),
                Expanded(
                  child: Text(
                    _panelTitle(state.leftPanelTab),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: StudioColors.textPrimary,
                    ),
                  ),
                ),
                if (onClose != null && !hideCloseButton)
                  IconButton(
                    tooltip: 'Close tools',
                    onPressed: onClose,
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
              ],
            ),
          ),

          // Panel content
          Expanded(
            child: _buildLeftPanelContent(
              context,
              state,
              effectsKeyboardFocus: effectsKeyboardFocus,
            ),
          ),
        ],
      ),
    );
  }

  /// Title of the tool currently filling the left panel / dock.
  String _panelTitle(LeftPanelTab tab) {
    switch (tab) {
      case LeftPanelTab.media:
        return 'Media';
      case LeftPanelTab.effects:
        return 'Effects';
      case LeftPanelTab.text:
        return 'Text';
      case LeftPanelTab.audio:
        return 'Audio';
      case LeftPanelTab.speed:
        return 'Speed';
      case LeftPanelTab.keyframes:
        return 'Keyframes';
      case LeftPanelTab.mixer:
        return 'Mixer';
      case LeftPanelTab.scopes:
        return 'Scopes';
      case LeftPanelTab.markers:
        return 'Markers';
      case LeftPanelTab.luts:
        return 'LUTs';
      case LeftPanelTab.eq:
        return 'Audio EQ';
      case LeftPanelTab.multicam:
        return 'Multicam';
    }
  }

  Widget _buildLeftPanelContent(
    BuildContext context,
    EditorState state, {
    bool effectsKeyboardFocus = false,
  }) {
    switch (state.leftPanelTab) {
      case LeftPanelTab.media:
        return _buildMediaLibrary(context);
      case LeftPanelTab.audio:
        return _buildAudioPanel(context);
      case LeftPanelTab.effects:
        return _buildEffectsPanel(
          context,
          keyboardFocusedLayout: effectsKeyboardFocus,
        );
      case LeftPanelTab.text:
        return _buildTextPanel(context);
      case LeftPanelTab.speed:
        return _buildSpeedPanel(context, state);
      case LeftPanelTab.keyframes:
        return _buildKeyframesPanel(context, state);
      case LeftPanelTab.mixer:
        return _buildMixerPanel(context, state);
      case LeftPanelTab.scopes:
        return _buildScopesPanel(context, state);
      case LeftPanelTab.markers:
        return _buildMarkersPanel(context, state);
      case LeftPanelTab.luts:
        return _buildLutPanel(context, state);
      case LeftPanelTab.eq:
        return _buildEqPanel(context, state);
      case LeftPanelTab.multicam:
        return const MulticamPanel();
    }
  }

  // ─── Phase F.2: Pro videographer panel builders ──────────────────────

  /// Per-track audio mixer with volume, pan, mute, solo, master fader.
  ///
  /// Phase F.3: pulls the real audio track list from the engine via
  /// `getTimelineState()`. The Future is cached in _mixerTracksFuture to
  /// avoid re-fetching on every widget rebuild; [_invalidateMixerCache]
  /// clears it (debounced) after a successful change so reopening or
  /// reconciling shows engine truth. Optimistic per-track overrides
  /// keep faders/buttons responsive during a drag instead of snapping
  /// back to the cached snapshot; failures revert the override and
  /// surface a snackbar.
  Widget _buildMixerPanel(BuildContext context, EditorState state) {
    if (_mixerProjectId != widget.projectId) {
      _mixerProjectId = widget.projectId;
      _mixerTracksFuture = null;
      _mixerOverrides.clear();
    }
    _mixerTracksFuture ??= _loadMixerTracks();
    return FutureBuilder<List<MixerTrack>>(
      future: _mixerTracksFuture,
      builder: (context, snapshot) {
        if (snapshot.data != null) {
          _mixerSnapshot = snapshot.data!;
        }
        final tracks = [
          for (final track in _mixerSnapshot)
            _mixerOverrides[track.id] ?? track,
        ];
        if (snapshot.data == null && snapshot.hasError) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Could not load mixer tracks.'),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => _invalidateMixerCache(immediate: true),
                  child: const Text('Retry'),
                ),
              ],
            ),
          );
        }
        if (snapshot.data == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return AudioMixerPanel(
          tracks: tracks,
          master: MixerMaster(volume: state.masterVolume),
          onVolumeChanged: (trackId, volume) => _mixerChange(
            context,
            trackId,
            (track) => track.copyWith(volume: volume),
            () => EngineService.instance.api
                .setTrackVolume(trackId: trackId, volume: volume),
            'volume',
          ),
          onPanChanged: (trackId, pan) => _mixerChange(
            context,
            trackId,
            (track) => track.copyWith(pan: pan),
            () => setTrackPan(trackId: trackId, pan: pan),
            'pan',
          ),
          onMuteToggled: (trackId, muted) => _mixerChange(
            context,
            trackId,
            (track) => track.copyWith(muted: muted),
            () => EngineService.instance.api
                .setTrackMuted(trackId: trackId, muted: muted),
            'mute',
          ),
          onSoloToggled: (trackId, solo) => _mixerChange(
            context,
            trackId,
            (track) => track.copyWith(solo: solo),
            () => setTrackSolo(trackId: trackId, solo: solo),
            'solo',
          ),
          onMasterVolumeChanged: (volume) {
            ref.read(editorProvider.notifier).setMasterVolume(volume);
          },
          onOpenLoudnessMeter: () => _showLoudnessMeterDialog(context),
        );
      },
    );
  }

  void _invalidateMixerCache({bool immediate = false}) {
    _mixerReloadTimer?.cancel();
    if (immediate) {
      _mixerTracksFuture = null;
      _mixerOverrides.clear();
      if (mounted) setState(() {});
      return;
    }
    // Debounce: reconciling refetch waits until fader drags pause.
    _mixerReloadTimer = Timer(const Duration(milliseconds: 500), () {
      _mixerTracksFuture = null;
      if (mounted) setState(() {});
    });
  }

  void _mixerChange(
    BuildContext context,
    String trackId,
    MixerTrack Function(MixerTrack) update,
    Future<void> Function() apply,
    String label,
  ) {
    MixerTrack? current;
    for (final track in _mixerSnapshot) {
      if (track.id == trackId) {
        current = _mixerOverrides[trackId] ?? track;
        break;
      }
    }
    if (current == null) return;
    if (!EngineService.instance.isInitialized) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Audio engine unavailable — $label not applied.')),
      );
      return;
    }
    final previous = _mixerOverrides[trackId];
    setState(() => _mixerOverrides[trackId] = update(current!));
    unawaited(
      apply().then((_) {
        // Keep the override until the reconciling refetch lands.
        _invalidateMixerCache();
      }).catchError((Object e) {
        developer.log('Mixer $label failed: $e', name: 'MixerPanel');
        if (!mounted) return;
        setState(() {
          if (previous == null) {
            _mixerOverrides.remove(trackId);
          } else {
            _mixerOverrides[trackId] = previous;
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not apply mixer $label: $e')),
        );
      }),
    );
  }

  /// Phase F.3 + F.4: fetch the timeline state from the engine and convert
  /// the audio tracks into MixerTrack objects. Also fetches per-track pan
  /// and solo via the new setTrackPan/setTrackSolo FFIs.
  Future<List<MixerTrack>> _loadMixerTracks() async {
    if (!EngineService.instance.isInitialized) return const [];
    // Errors propagate to the FutureBuilder, which shows a Retry state
    // instead of a bogus "No audio tracks yet".
    {
      final timeline = await EngineService.instance.api.getTimelineState();
      if (timeline == null) return const [];
      final audioTracks =
          timeline.tracks.where((t) => t.trackType == 'audio').toList();
      // Fetch pan + solo for each track in parallel.
      final futures = audioTracks.map((t) async {
        var pan = 0.0;
        var solo = false;
        try {
          pan = await getTrackPan(trackId: t.id);
          solo = await getTrackSolo(trackId: t.id);
        } catch (e) {
          // Fall back to defaults if the FFI call fails.
          developer.log(
            'getTrackPan/Solo failed for ${t.id}: $e',
            name: 'MixerPanel',
          );
        }
        return MixerTrack(
          id: t.id,
          name: t.name,
          volume: t.volume,
          pan: pan,
          muted: t.muted,
          solo: solo,
        );
      });
      return await Future.wait(futures);
    }
  }

  /// Color scopes — waveform, vectorscope, RGB parade, histogram.
  ///
  /// The displayed scopes are keyed to the (playhead, renderRevision)
  /// they were measured at. While paused, a key change (seek, effect /
  /// LUT / transition edit) schedules a debounced re-measure; during
  /// playback the panel shows the last measurement labelled STALE
  /// instead of hammering the engine per frame, and re-measures once
  /// when playback pauses. Manual Refresh always measures immediately.
  Widget _buildScopesPanel(BuildContext context, EditorState state) {
    final key = _scopesKeyFor(state);
    if (state.isPlaying) {
      _scopesDebounceTimer?.cancel();
      _scopesRequestedKey = null;
    } else if (_scopesAppliedKey != key &&
        _scopesRequestedKey != key) {
      _scheduleScopesRefresh();
    }
    return ColorScopesPanel(
      scopes: _scopesData,
      autoRefresh: false,
      isStale: _scopesData != null && _scopesAppliedKey != key,
      onRequestRefresh: () => _refreshScopes(context),
      onAutoBalance: () => _applyAutoBalance(context),
      autoBalanceDisabledReason: _autoBalanceDisabledReason(state),
    );
  }

  /// Why one-tap auto-balance is unavailable right now, or null when
  /// it can run: needs a target clip (selection or playhead), a
  /// measured frame, and paused playback (the engine re-measures the
  /// composed frame, which races the live preview while playing).
  String? _autoBalanceDisabledReason(EditorState state) {
    if (state.isPlaying) return 'Pause playback to auto-balance';
    if (state.selectedClipId == null) {
      final project = ref.read(currentProjectProvider);
      final timeMs = state.currentTimeMs;
      final hasPlayheadClip = project?.tracks.any((track) =>
              track.trackType == TrackType.video &&
              !track.locked &&
              track.visible &&
              track.clips.any((clip) =>
                  !clip.locked &&
                  timeMs >= clip.startMs &&
                  timeMs < clip.startMs + clip.durationMs)) ??
          false;
      if (!hasPlayheadClip) {
        return 'Select a clip or move the playhead over one';
      }
    }
    if (_scopesData == null || scopesDataIsEmpty(_scopesData!)) {
      return 'No frame measured yet — tap Refresh';
    }
    return null;
  }

  Future<void> _applyAutoBalance(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final AutoBalanceParams? params =
        await ref.read(editorProvider.notifier).applyAutoBalance();
    if (!context.mounted) return;
    if (params == null) {
      messenger.showSnackBar(SnackBar(
          content: Text(ref.read(editorProvider).lastError ??
              'Auto balance failed')));
    } else if (params.isNearNeutral) {
      messenger.showSnackBar(SnackBar(
          content: Text(
              'Already balanced — median luma ${params.medianLuma.round()}/255')));
    } else {
      messenger.showSnackBar(SnackBar(
          content: Text(
              'Auto balance applied — median luma ${params.medianLuma.round()}/255 '
              'driven toward 118/255${params.shadowsLift ? ', shadows lifted' : ''}')));
    }
  }

  String _scopesKeyFor(EditorState state) =>
      '${state.currentTimeMs}:${state.renderRevision}';

  /// Debounced auto-refresh: scrubbing and slider drags bump the key
  /// continuously, so measure once 350 ms after things settle.
  void _scheduleScopesRefresh() {
    _scopesRequestedKey = _scopesKeyFor(ref.read(editorProvider));
    _scopesDebounceTimer?.cancel();
    _scopesDebounceTimer = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      final current = ref.read(editorProvider);
      _scopesRequestedKey = null;
      if (current.isPlaying || current.leftPanelTab != LeftPanelTab.scopes) return;
      if (_scopesAppliedKey == _scopesKeyFor(current)) return;
      unawaited(_refreshScopes(context));
    });
  }

  /// Fetch the composed frame at the *current* playhead and compute
  /// scopes from it.
  ///
  /// The native engine measures the composed RGBA canvas before JPEG encoding.
  /// A result whose playhead/revision moved on during the fetch is
  /// discarded (and re-measured, paused) rather than presented as
  /// current. Failures leave the previous scopes labelled STALE and
  /// never mark them applied.
  Future<void> _refreshScopes(BuildContext context) async {
    if (_scopesRefreshInFlight) return;
    if (!EngineService.instance.isInitialized) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Engine not initialized — open a project first.'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    // Snapshot the live state now, not the state captured when the
    // refresh closure was built.
    final snapshot = ref.read(editorProvider);
    final snapshotKey = _scopesKeyFor(snapshot);
    _scopesDebounceTimer?.cancel();
    _scopesRequestedKey = snapshotKey;
    _scopesRefreshInFlight = true;
    try {
      final result = await EngineService.instance.api.timelineScopes(
        snapshot.durationMs > 0
            ? snapshot.currentTimeMs.clamp(0, snapshot.durationMs - 1)
            : snapshot.currentTimeMs,
      );
      if (!context.mounted || !mounted) return;
      final current = ref.read(editorProvider);
      if (_scopesKeyFor(current) != snapshotKey) {
        // The frame on screen changed while measuring: discard this
        // result instead of presenting it as current.
        return;
      }

      // Parse into the ScopesData DTO and show it inline in the panel.
      final scopes = _parseScopesResult(result);
      if (!context.mounted || !mounted) return;
      setState(() {
        _scopesData = scopes;
        _scopesAppliedKey = snapshotKey;
      });
    } catch (e) {
      developer.log('_refreshScopes failed: $e', name: 'ScopesPanel');
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Scopes refresh failed: $e'),
          duration: const Duration(seconds: 3),
        ),
      );
    } finally {
      _scopesRefreshInFlight = false;
      if (mounted) {
        final latest = ref.read(editorProvider);
        if (!latest.isPlaying && latest.leftPanelTab == LeftPanelTab.scopes &&
            _scopesKeyFor(latest) != snapshotKey &&
            _scopesAppliedKey != _scopesKeyFor(latest)) {
          _scheduleScopesRefresh();
        } else if (_scopesRequestedKey == snapshotKey) {
          _scopesRequestedKey = null;
        }
      }
    }
  }

  /// Phase F.3: parse the JSON result from computeScopes into the ScopesData DTO.
  ScopesData _parseScopesResult(Map<String, dynamic> json) {
    final wf = json['waveform'] as Map<String, dynamic>;
    final vs = json['vectorscope'] as Map<String, dynamic>;
    final rp = json['rgb_parade'] as Map<String, dynamic>;
    final hg = json['histogram'] as Map<String, dynamic>;

    final wfWidth = (wf['width'] as num).toInt();
    final wfColumns = (wf['columns'] as List)
        .map((col) => (col as List).map((v) => (v as num).toInt()).toList())
        .toList();

    final vsSize = (vs['size'] as num).toInt();
    final vsGrid = (vs['grid'] as List).map((v) => (v as num).toInt()).toList();

    final rpWidth = (rp['width'] as num).toInt();
    List<List<int>> parseParadeChannel(dynamic channel) {
      return (channel as List)
          .map((col) => (col as List).map((v) => (v as num).toInt()).toList())
          .toList();
    }

    final histBins =
        (hg['bins'] as List).map((v) => (v as num).toInt()).toList();

    return ScopesData(
      waveform: WaveformData(width: wfWidth, columns: wfColumns),
      vectorscope: VectorscopeData(size: vsSize, grid: vsGrid),
      rgbParade: RgbParadeData(
        width: rpWidth,
        red: parseParadeChannel(rp['red']),
        green: parseParadeChannel(rp['green']),
        blue: parseParadeChannel(rp['blue']),
      ),
      histogram: HistogramData(bins: histBins),
    );
  }

  /// Timeline markers — chapter, note, sync, QC, edit, audio, VFX.
  ///
  /// Phase F.3: persists via the engine's `markers_add` / `markers_remove`
  /// FFI arms. The Future is cached in _markersFuture to avoid re-fetching
  /// on every rebuild. Invalidated when markers are added/removed.
  Widget _buildMarkersPanel(BuildContext context, EditorState state) {
    _markersFuture ??= _loadMarkers();
    return FutureBuilder<List<Marker>>(
      future: _markersFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        final markers = snapshot.data ?? const <Marker>[];
        return MarkersPanel(
          markers: markers,
          onAddMarker: (type, color, note) =>
              _addMarker(state.currentTimeMs, type, color, note),
          onDeleteMarker: (markerId) async {
            await _deleteMarker(markerId);
          },
          onJumpToMarker: (markerId) {
            // The marker may have been deleted after this list was
            // built; a stale jump is a no-op, not a crash.
            final marker =
                markers.where((m) => m.id == markerId).firstOrNull;
            if (marker != null) _seekToMs(marker.timeMs);
          },
        );
      },
    );
  }

  /// Phase F.3: load all markers from the engine and convert to the
  /// Flutter `Marker` DTO. Marker colors and types come back as strings
  /// from the engine (snake_case); we map them back to the enum values.
  Future<List<Marker>> _loadMarkers() async {
    if (!EngineService.instance.isInitialized) return const [];
    try {
      final result = await markersGet();
      return result.map(_engineMarkerToFlutter).toList();
    } catch (e) {
      developer.log('_loadMarkers failed: $e', name: 'MarkersPanel');
      return const [];
    }
  }

  /// Phase F.3: add a marker via the engine FFI and refresh the local list.
  /// Returns false (and surfaces the failure) instead of silently
  /// dropping the marker, so the panel keeps the typed note.
  Future<bool> _addMarker(
    int timeMs,
    MarkerType type,
    MarkerColor color,
    String note,
  ) async {
    if (!EngineService.instance.isInitialized) {
      _showMarkerError('Audio engine unavailable — marker not added.');
      return false;
    }
    try {
      await markersAdd(
        name: note.isEmpty ? type.label : note,
        positionMs: timeMs.toDouble(),
        color: _markerColorToString(color),
        markerType: _markerTypeToString(type),
        comment: note,
      );
      // Invalidate cache + rebuild so the FutureBuilder re-fetches.
      _markersFuture = null;
      if (mounted) setState(() {});
      return true;
    } catch (e) {
      developer.log('_addMarker failed: $e', name: 'MarkersPanel');
      _showMarkerError('Could not add marker: $e');
      return false;
    }
  }

  void _showMarkerError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  /// Phase F.3: remove a marker via the engine FFI and refresh the local list.
  Future<void> _deleteMarker(String markerId) async {
    if (!EngineService.instance.isInitialized) {
      _showMarkerError('Audio engine unavailable — marker not deleted.');
      return;
    }
    try {
      await markersRemove(id: markerId);
      _markersFuture = null;
      if (mounted) setState(() {});
    } catch (e) {
      developer.log('_deleteMarker failed: $e', name: 'MarkersPanel');
      _showMarkerError('Could not delete marker: $e');
    }
  }

  /// Convert engine marker JSON → Flutter Marker DTO.
  Marker _engineMarkerToFlutter(Map<String, dynamic> json) {
    return Marker(
      id: json['id'] as String,
      timeMs: (json['position_ms'] as num).toInt(),
      type: _stringToMarkerType(json['marker_type'] as String? ?? 'standard'),
      color: _stringToMarkerColor(json['color'] as String? ?? 'blue'),
      note: json['comment'] as String? ?? json['name'] as String? ?? '',
    );
  }

  String _markerColorToString(MarkerColor c) {
    switch (c) {
      case MarkerColor.red:
        return 'red';
      case MarkerColor.orange:
        return 'orange';
      case MarkerColor.yellow:
        return 'yellow';
      case MarkerColor.green:
        return 'green';
      case MarkerColor.blue:
        return 'blue';
      case MarkerColor.purple:
        return 'purple';
      case MarkerColor.pink:
        return 'pink';
      case MarkerColor.white:
        return 'gray'; // engine has no 'white'
    }
  }

  MarkerColor _stringToMarkerColor(String s) {
    switch (s.toLowerCase()) {
      case 'red':
        return MarkerColor.red;
      case 'orange':
        return MarkerColor.orange;
      case 'yellow':
        return MarkerColor.yellow;
      case 'green':
        return MarkerColor.green;
      case 'blue':
        return MarkerColor.blue;
      case 'purple':
        return MarkerColor.purple;
      case 'pink':
        return MarkerColor.pink;
      case 'gray':
      case 'grey':
      default:
        return MarkerColor.white; // map engine gray → Flutter white
    }
  }

  String _markerTypeToString(MarkerType t) {
    switch (t) {
      case MarkerType.chapter:
        return 'chapter';
      case MarkerType.note:
        return 'comment';
      case MarkerType.sync:
        return 'sync';
      case MarkerType.qc:
        return 'error';
      case MarkerType.edit:
        return 'edit';
      case MarkerType.audio:
        return 'musicbeat';
      case MarkerType.vfx:
        return 'custom';
    }
  }

  MarkerType _stringToMarkerType(String s) {
    switch (s.toLowerCase()) {
      case 'chapter':
        return MarkerType.chapter;
      case 'comment':
        return MarkerType.note;
      case 'todo':
        return MarkerType.qc;
      case 'error':
        return MarkerType.qc;
      case 'musicbeat':
      case 'music_beat':
      case 'beat':
        return MarkerType.audio;
      case 'custom':
        return MarkerType.vfx;
      case 'sync':
        return MarkerType.sync;
      case 'edit':
        return MarkerType.edit;
      case 'standard':
      default:
        return MarkerType.note;
    }
  }

  /// LUT browser — import .cube, apply with intensity slider.
  ///
  /// Phase F.3: when a LUT is loaded, store its JSON in the editor state
  /// Phase F.5: LUT browser — applies LUT via setActiveLut FFI.
  /// The engine applies the LUT in get_frame itself, so every preview
  /// frame is LUT-processed. This retires the 'LUT applied lazily' debt.
  Future<void> _restoreActiveLut() async {
    if (!EngineService.instance.isInitialized) return;
    try {
      final active = await getActiveLut();
      if (!mounted || active == null) return;
      final lut = active['lut'];
      if (lut is! Map) return;
      final intensity = active['intensity'];
      setState(() {
        _loadedLutJson = lut.cast<String, dynamic>();
        if (intensity is num) {
          _lutIntensity = intensity.toDouble().clamp(0.0, 1.0).toDouble();
        }
      });
    } catch (e) {
      developer.log('_restoreActiveLut failed: $e', name: 'LutPanel');
    }
  }

  Widget _buildLutPanel(BuildContext context, EditorState state) {
    if (_loadedLutJson == null && !_lutRestoreAttempted) {
      _lutRestoreAttempted = true;
      unawaited(_restoreActiveLut());
    }
    return LutBrowser(
      initialIntensity: _lutIntensity,
      initialLutName: _loadedLutJson == null ? null : 'Previously loaded LUT',
      onLutSelected: (lutJson) async {
        _loadedLutJson = lutJson;
        final applied = await _applyActiveLut();
        if (!mounted || !context.mounted || !applied) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('LUT applied to preview. Adjust intensity live.'),
            duration: Duration(seconds: 2),
          ),
        );
      },
      onIntensityChanged: (intensity) {
        _lutIntensity = intensity;
        _applyActiveLut();
      },
      onClear: () async {
        _loadedLutJson = null;
        await _applyActiveLut();
      },
    );
  }

  /// Phase F.5: apply (or clear) the active LUT via the engine FFI.
  Future<bool> _applyActiveLut() async {
    if (!EngineService.instance.isInitialized) return false;
    try {
      if (_loadedLutJson == null || _lutIntensity <= 0.001) {
        await clearActiveLut();
      } else {
        await setActiveLut(
          lutJson: _loadedLutJson!,
          intensity: _lutIntensity,
        );
      }
      if (mounted) ref.read(editorProvider.notifier).notifyRenderChanged();
      return true;
    } catch (e) {
      developer.log('_applyActiveLut failed: $e', name: 'LutPanel');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not apply LUT: $e')),
        );
      }
      return false;
    }
  }

  /// 8-band parametric EQ — high-pass, 8 bands, low-pass.
  ///
  /// Phase F.3: applies the EQ chain via `applyEqToSamples` FFI when the
  /// user changes any band. The EQ is applied to the currently-selected
  /// audio clip's samples (or the master mix if no clip is selected).
  /// Track an EQ/tool edit should land on: the selected track, else the
  /// selected clip's track, else the first audio track, else the first
  /// video track (embedded audio). Returns null only with no tracks at
  /// all — never a made-up id the engine mixer would silently ignore.
  String? _resolveEqTrackId(EditorState state) {
    final project = ref.read(currentProjectProvider);
    if (project == null) return state.selectedTrackId;
    bool trackExists(String id) =>
        project.tracks.any((track) => track.id == id);
    final selected = state.selectedTrackId;
    if (selected != null && trackExists(selected)) return selected;
    final clipId = state.selectedClipId;
    if (clipId != null) {
      for (final track in project.tracks) {
        if (track.clips.any((clip) => clip.id == clipId)) return track.id;
      }
    }
    for (final track in project.tracks) {
      if (track.trackType == TrackType.audio) return track.id;
    }
    for (final track in project.tracks) {
      if (track.trackType == TrackType.video) return track.id;
    }
    return selected;
  }

  /// Clip a per-clip tool (Speed/Keyframes) should edit: the selected
  /// clip, else the clip under the playhead — opening the tool never
  /// dead-ends on "select a clip first" when a clip is right there.
  (String clipId, int durationMs)? _resolveToolClip(EditorState state) {
    final project = ref.read(currentProjectProvider);
    if (project == null) return null;
    final selectedId = state.selectedClipId;
    if (selectedId != null) {
      for (final track in project.tracks) {
        for (final clip in track.clips) {
          if (clip.id == selectedId) return (clip.id, clip.durationMs);
        }
      }
    }
    final timeMs = state.currentTimeMs;
    for (final track in project.tracks) {
      for (final clip in track.clips) {
        if (timeMs >= clip.startMs && timeMs < clip.startMs + clip.durationMs) {
          return (clip.id, clip.durationMs);
        }
      }
    }
    return null;
  }

  Future<EqSettings> _loadEqSettings(String trackId) {
    if (_eqSettingsTrackId == trackId && _eqSettingsFuture != null) {
      return _eqSettingsFuture!;
    }
    _eqSettingsTrackId = trackId;
    final future = () async {
      if (!EngineService.instance.isInitialized) return EqSettings.flat;
      try {
        final stored = await getTrackEqSettings(trackId: trackId);
        return stored == null ? EqSettings.flat : EqSettings.fromJson(stored);
      } catch (e) {
        developer.log('Stored EQ load failed: $e', name: 'EqPanel');
        return EqSettings.flat;
      }
    }();
    _eqSettingsFuture = future;
    return future;
  }

  Widget _buildEqPanel(BuildContext context, EditorState state) {
    final trackId = _resolveEqTrackId(state);
    if (trackId == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          'Import a video or audio clip first — EQ applies to its track '
          'automatically.',
          textAlign: TextAlign.center,
        ),
      );
    }
    return FutureBuilder<EqSettings>(
      future: _loadEqSettings(trackId),
      builder: (context, snapshot) {
        return EqPanel(
          key: ValueKey('eq-$trackId'),
          trackId: trackId,
          initialSettings: snapshot.data ?? EqSettings.flat,
          onChanged: (settings) {
            _applyEqSettings(settings, ref.read(editorProvider));
          },
        );
      },
    );
  }

  /// Phase F.5: Convert EqSettings (Flutter DTO) to JSON for FFI calls.
  /// Single source of truth — used by both _applyEqSettings and _applyEqToSelectedClip.
  static Map<String, dynamic> _eqSettingsToJson(EqSettings settings) {
    return {
      'enabled': settings.enabled,
      'high_pass_hz': settings.highPassHz,
      'low_pass_hz': settings.lowPassHz,
      'bands': settings.bands
          .map(
            (b) => {
              'frequency': b.frequency,
              'gain_db': b.gain,
              'q': b.q,
              'enabled': b.enabled,
            },
          )
          .toList(),
      // The engine applies this after the EQ cascade (serde default keeps
      // older payloads valid).
      'compressor': {
        'enabled': settings.compressorEnabled,
        'threshold_db': settings.thresholdDb,
        'ratio': settings.ratio,
        'attack_ms': settings.attackMs,
        'release_ms': settings.releaseMs,
        'makeup_gain_db': settings.makeupGainDb,
      },
    };
  }

  /// Phase F.3 + F.4: apply EQ settings to the current audio clip's samples.
  ///
  /// Persists the EQ settings per-track via `setTrackEqSettings` (so the
  /// mixer can apply them during playback). When a clip is selected, also
  /// fetches the audio samples, applies the EQ chain immediately via
  /// `applyEqToSamples`, and writes the result back to the engine's audio
  /// cache via `setAudioSamples` — so the user hears the change instantly
  /// on the next preview scrub.
  ///
  /// video: EQ applied per-clip on demand, upgrade to real-time streaming
  /// EQ when the audio pipeline supports per-track effect chains natively
  /// (the per-track settings are already stored; the mixer just needs to
  /// call apply_eq_chain when rendering each track).
  Future<void> _applyEqSettings(EqSettings settings, EditorState state) async {
    if (!EngineService.instance.isInitialized) return;

    try {
      final settingsJson = _eqSettingsToJson(settings);

      // Phase F.4: persist the EQ settings per-track so the mixer can
      // apply them during playback. Resolve the real track (selected
      // track/clip, else first audio/video track) — a made-up id would
      // be stored where the mixer never looks and EQ would do nothing.
      final trackId = _resolveEqTrackId(state);
      if (trackId == null) {
        developer.log('EQ apply skipped: project has no tracks',
            name: 'EqPanel');
        return;
      }
      await setTrackEqSettings(trackId: trackId, settings: settingsJson);
      // Keep the reopen cache in sync with what was just saved.
      _eqSettingsTrackId = trackId;
      _eqSettingsFuture = Future.value(settings);
      developer.log(
        'EQ settings persisted for track $trackId: '
        '${settings.bands.where((b) => b.enabled).length} bands active',
        name: 'EqPanel',
      );

      // Store for later application

      // Phase F.4: if a clip is selected, also apply immediately to the
      // audio cache so the user hears the change on the next scrub.
      // This requires the selected clip's asset_id, which we don't have
      // directly — we'd need to look it up from the timeline state.
      // video: immediate apply requires asset_id lookup from clip_id;
      // add a get_clip_asset_id FFI or extend TrackInfo/ClipInfo to expose it.
      if (state.selectedClipId != null) {
        // Try to fetch the clip's audio samples and apply EQ immediately.
        // This is best-effort — if it fails, the per-track settings will
        // still be applied on the next playback.
        try {
          await _applyEqToSelectedClip(settings, state);
        } catch (e) {
          developer.log(
            'Immediate EQ apply failed (per-track settings still persisted): $e',
            name: 'EqPanel',
          );
        }
      }
    } catch (e) {
      developer.log('_applyEqSettings failed: $e', name: 'EqPanel');
    }
  }

  /// Phase F.4: best-effort immediate EQ application to the selected clip.
  ///
  /// Fetches the timeline state, finds the selected clip, fetches its
  /// Phase F.5: immediate EQ application to the selected clip's audio.
  /// Uses TrackInfo.clips (now parsed) to find the asset_id, fetches
  /// samples, applies EQ, writes back via setAudioSamples.
  Future<void> _applyEqToSelectedClip(
    EqSettings settings,
    EditorState state,
  ) async {
    final timeline = await EngineService.instance.api.getTimelineState();
    if (timeline == null || state.selectedClipId == null) return;

    // Phase F.5: find the selected clip via TrackInfo.clips
    String? assetId;
    int? clipStartMs;
    int? clipDurationMs;
    for (final track in timeline.tracks) {
      for (final clip in track.clips) {
        if (clip.id == state.selectedClipId) {
          assetId = clip.assetId;
          clipStartMs = clip.startMs;
          clipDurationMs = clip.durationMs;
          break;
        }
      }
      if (assetId != null) break;
    }
    if (assetId == null || clipStartMs == null || clipDurationMs == null) {
      return;
    }

    try {
      final samples = await EngineService.instance.api.getAudioSamples(
        assetId: assetId,
        startMs: BigInt.from(clipStartMs),
        durationMs: BigInt.from(clipDurationMs),
      );
      if (samples.isEmpty) return;

      final sampleBytes = Uint8List(samples.length * 4);
      for (var i = 0; i < samples.length; i++) {
        final byteData = ByteData.view(sampleBytes.buffer, i * 4, 4);
        byteData.setFloat32(0, samples[i], Endian.little);
      }
      final samplesB64 = base64Encode(sampleBytes);
      final settingsJson = _eqSettingsToJson(settings);

      final resultB64 = await applyEqToSamples(
        settings: settingsJson,
        samplesBase64: samplesB64,
        sampleRate: 44100,
      );

      await setAudioSamples(
        assetId: assetId,
        samplesBase64: resultB64,
        sampleRate: 44100,
        channels: 2,
      );

      developer.log(
        'EQ immediate-apply succeeded for asset $assetId',
        name: 'EqPanel',
      );
    } catch (e) {
      developer.log('_applyEqToSelectedClip failed: $e', name: 'EqPanel');
      rethrow;
    }
  }

  /// Phase F.2: show the loudness meter in a floating dialog (called from
  /// the mixer panel's loudness-meter button).
  ///
  /// Phase F.3: the dialog is a _LoudnessMeterDialog stateful widget that
  /// polls the engine's `analyzeLoudness` FFI every 500ms with the current
  /// audio samples. Replaces the hardcoded placeholder values.
  void _showLoudnessMeterDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => const _LoudnessMeterDialog(),
    );
  }

  /// Seek the playhead to a specific time in milliseconds.
  /// Used by the markers panel to jump to a marker.
  void _seekToMs(int timeMs) {
    ref.read(editorProvider.notifier).seekTo(timeMs);
  }

  Widget _buildMediaLibrary(BuildContext context) {
    final assets = ref.watch(mediaAssetsProvider);

    if (assets.isEmpty) {
      return SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.add_circle_outline,
                size: 48,
                color: AppTheme.textDisabled,
              ),
              const SizedBox(height: 16),
              Text(
                'Import Media',
                style: context.textTheme.titleSmall
                    ?.copyWith(color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 8),
              Text(
                'Tap + to add videos, audio, or images',
                style: context.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: () => _importMedia(),
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: const Text('Choose from Gallery'),
              ),
              TextButton.icon(
                onPressed: () => _browseMediaFiles(),
                icon: const Icon(Icons.folder_open, size: 18),
                label: const Text('Browse files'),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton.icon(
                onPressed: () => _importMedia(),
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: const Text('Choose from Gallery'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(44),
                ),
              ),
              Align(
                alignment: Alignment.center,
                child: TextButton.icon(
                  onPressed: () => _browseMediaFiles(),
                  icon: const Icon(Icons.folder_open, size: 18),
                  label: const Text('Browse files'),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: MediaAssetGrid(
            assets: assets,
            onAddToTimeline: (asset) => _onMediaAssetTap(asset),
          ),
        ),
      ],
    );
  }

  Widget _buildAudioPanel(BuildContext context) {
    final assets = ref.watch(mediaAssetsProvider);
    final audioAssets =
        assets.where((a) => a.mediaType == MediaType.audio).toList();

    return Column(
      children: [
        // Import audio button
        Padding(
          padding: const EdgeInsets.all(8),
          child: OutlinedButton.icon(
            onPressed: () => _importAudio(),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('Import Audio'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(36),
            ),
          ),
        ),

        // Audio assets list
        if (audioAssets.isEmpty)
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.music_note,
                      size: 48,
                      color: AppTheme.textDisabled,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'No Audio Files',
                      style: context.textTheme.titleSmall?.copyWith(
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Import MP3, WAV, AAC, FLAC,\nor OGG audio files',
                      style: context.textTheme.bodySmall,
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
          )
        else
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.all(8),
              itemCount: audioAssets.length,
              itemBuilder: (context, index) {
                final asset = audioAssets[index];
                return Card(
                  child: ListTile(
                    dense: true,
                    leading: Container(
                      width: 48,
                      height: 32,
                      decoration: BoxDecoration(
                        color: AppTheme.audioTrackColor.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: const Icon(
                        Icons.audiotrack,
                        color: AppTheme.audioTrackColor,
                        size: 18,
                      ),
                    ),
                    title: Text(
                      asset.fileName,
                      style: context.textTheme.bodySmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: asset.durationMs != null
                        ? Text(
                            Duration(milliseconds: asset.durationMs!).formatted,
                            style: context.textTheme.labelSmall,
                          )
                        : null,
                    trailing: IconButton(
                      icon: const Icon(Icons.add_circle_outline, size: 18),
                      onPressed: () => _addAssetToTimeline(asset),
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildEffectsPanel(
    BuildContext context, {
    bool keyboardFocusedLayout = false,
  }) {
    return EffectCatalog(
      key: ValueKey('effects-$_effectsInitialTab'),
      keyboardFocusedLayout: keyboardFocusedLayout,
      initialTab: _effectsInitialTab,
    );
  }

  Widget _buildTextPanel(BuildContext context) {
    return const TextPanel();
  }

  Widget _buildSpeedPanel(BuildContext context, EditorState state) {
    // Selected clip, else the clip under the playhead (same auto-target
    // rule as Effects) so the tool opens working instead of dead-ending.
    final resolved = _resolveToolClip(state);
    final clipId = resolved?.$1;
    final clipDurationMs = resolved?.$2 ?? 5000;

    if (clipId == null) {
      return SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.speed, size: 48, color: AppTheme.textDisabled),
              const SizedBox(height: 16),
              Text(
                'No Clip Under the Playhead',
                style: context.textTheme.titleSmall?.copyWith(
                  color: AppTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Move the playhead over a clip — its speed curve opens '
                'here automatically.\nYou can also tap a clip on the timeline.',
                style: context.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(8),
      child: SpeedCurveEditor(
        clipId: clipId,
        clipDurationMs: clipDurationMs,
      ),
    );
  }

  Widget _buildKeyframesPanel(BuildContext context, EditorState state) {
    // Selected clip, else the clip under the playhead (same auto-target
    // rule as Effects) so the tool opens working instead of dead-ending.
    final resolved = _resolveToolClip(state);
    final clipId = resolved?.$1;
    final clipDurationMs = resolved?.$2 ?? 5000;

    if (clipId == null) {
      return SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.timeline,
                size: 48,
                color: AppTheme.textDisabled,
              ),
              const SizedBox(height: 16),
              Text(
                'No Clip Under the Playhead',
                style: context.textTheme.titleSmall?.copyWith(
                  color: AppTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Move the playhead over a clip — its keyframes open here '
                'automatically.\nYou can also tap a clip on the timeline.',
                style: context.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    return KeyframeGraphEditor(
      clipId: clipId,
      clipDurationMs: clipDurationMs,
    );
  }

  /// Find an existing project asset with identical sampled content and the
  /// same byte size. Size pre-filtering keeps this cheap; the sampled hash
  /// prevents false positives from unrelated same-size files.
  Future<MediaAssetModel?> _findDuplicateAsset(String copiedPath) async {
    try {
      final copied = File(copiedPath);
      if (!await copied.exists()) return null;
      final size = await copied.length();
      if (size <= 0) return null;
      final project = ref.read(currentProjectProvider);
      if (project == null) return null;
      final candidates = project.mediaAssets
          .where(
            (asset) =>
                asset.fileSizeBytes == size &&
                File(asset.filePath).existsSync(),
          )
          .toList();
      if (candidates.isEmpty) return null;
      final fingerprint =
          await MediaLibraryService.sampledFingerprint(copiedPath);
      for (final candidate in candidates) {
        if (await MediaLibraryService.sampledFingerprint(candidate.filePath) ==
            fingerprint) {
          return candidate;
        }
      }
    } catch (error) {
      developer.log(
        'Duplicate check failed: $error',
        name: 'MediaLibrary',
      );
    }
    return null;
  }

  /// Media-tab tap: missing files relink instead of adding a broken clip.
  Future<void> _onMediaAssetTap(MediaAssetModel asset) async {
    if (!File(asset.filePath).existsSync()) {
      await _relinkMediaAsset(asset);
      return;
    }
    await _addAssetToTimeline(asset);
  }

  Future<void> _relinkMediaAsset(MediaAssetModel asset) async {
    final state = ref.read(editorProvider);
    if (state.isImporting || state.isExporting || _exitInProgress) return;
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const [
        'mp4',
        'mov',
        'mkv',
        'webm',
        'avi',
        'm4v',
        'wmv',
        'flv',
        '3gp',
        'mpg',
        'mpeg',
        'ts',
        'mp3',
        'wav',
        'aac',
        'm4a',
        'ogg',
        'flac',
        'opus',
        'wma',
        'jpg',
        'jpeg',
        'png',
        'gif',
        'bmp',
        'webp',
      ],
      allowMultiple: false,
      withReadStream: true,
    );
    final file = result?.files.singleOrNull;
    if (file == null || !mounted) return;
    try {
      final copy = await _mediaLibrary.copyIntoLibrary(
        sourcePath: file.path ?? file.identifier ?? '',
        fileName: file.name,
        readStream: file.readStream,
      );
      final updated = asset.copyWith(
        filePath: copy.path,
        fileName: file.name,
        clearThumbnail: true,
      );
      await ref.read(projectProvider.notifier).relinkMediaAsset(updated);
      if (!mounted) return;
      final project = ref.read(currentProjectProvider);
      var clipStartMs = 0;
      for (final track in project?.tracks ?? const <TrackModel>[]) {
        for (final clip in track.clips) {
          if (clip.assetId == updated.id) {
            clipStartMs = clip.startMs;
            break;
          }
        }
      }
      _queueMediaThumbnail(updated, clipStartMs);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Relinked ${file.name}')),
      );
    } catch (error) {
      developer.log(
        'Media relink failed for ${asset.fileName}: $error',
        name: 'MediaLibrary',
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not relink that media file.')),
        );
      }
    }
  }

  /// Filmstrip density: roughly one recognisable frame per 1.5s of
  /// source (min 4, max 24) so scrubbing shows actual content across
  /// the whole clip instead of a few sparse stills.
  static int _desiredTileCount(int durationMs) {
    if (durationMs < 2000) return 0;
    final byCadence = (durationMs / 1500).ceil();
    return byCadence.clamp(4, 24);
  }

  /// Queue thumbnail/tile backfill for every asset in the opened
  /// project at its first clip's timeline position.
  void _queueThumbnailsForCurrentProject() {
    final project = ref.read(currentProjectProvider);
    if (project == null) return;
    for (final asset in project.mediaAssets) {
      if (asset.mediaType == MediaType.audio) continue;
      var startMs = 0;
      for (final track in project.tracks) {
        for (final clip in track.clips) {
          if (clip.assetId == asset.id) {
            startMs = clip.startMs;
            break;
          }
        }
      }
      _queueMediaThumbnail(asset, startMs);
    }
  }

  /// Queue real thumbnail rendering one asset at a time. A multi-select must
  /// not enqueue twenty concurrent full-resolution decodes on the UI path.
  void _queueMediaThumbnail(MediaAssetModel asset, int timelineStartMs) {
    if (asset.mediaType == MediaType.audio) return;
    final projectId = ref.read(currentProjectProvider)?.id;
    if (projectId == null) return;
    if (asset.mediaType == MediaType.image) {
      unawaited(ref
          .read(projectProvider.notifier)
          .updateMediaThumbnail(asset.id, asset.filePath));
      return;
    }
    if (_thumbnailJobs.any((job) => job.asset.id == asset.id)) return;
    final existingThumb = asset.thumbnailPath;
    var tilesOnly = false;
    if (existingThumb != null && existingThumb.isNotEmpty) {
      // Thumbnail exists — only queue when its filmstrip tiles are
      // missing or too sparse (older imports never got tiles, or the
      // pass was cut short). Previously this returned early forever,
      // leaving clips as flat colour blocks with no frames to scrub
      // against.
      final dir = File(existingThumb).parent.path;
      final safe = asset.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
      var existingTiles = 0;
      while (existingTiles < 32 &&
          File('$dir/${safe}_tile$existingTiles.jpg').existsSync()) {
        existingTiles++;
      }
      if (existingTiles >= _desiredTileCount(asset.durationMs ?? 0)) return;
      tilesOnly = true;
    }
    _thumbnailJobs.add(_ThumbnailJob(
      projectId: projectId,
      asset: asset,
      timelineStartMs: timelineStartMs,
      tilesOnly: tilesOnly,
    ));
    unawaited(_drainThumbnailJobs());
  }

  Future<void> _drainThumbnailJobs() async {
    if (_thumbnailWorkerRunning) return;
    _thumbnailWorkerRunning = true;
    try {
      while (mounted && _thumbnailJobs.isNotEmpty) {
        final job = _thumbnailJobs.removeFirst();
        if (ref.read(currentProjectProvider)?.id != job.projectId) continue;
        try {
          if (!job.tilesOnly) {
            final bytes = await EngineService.instance.api.getFramePreview(
              timeMs: BigInt.from(job.timelineStartMs),
              maxWidth: 480,
            );
            if (bytes.isEmpty) continue;
            final thumbnail = await _mediaLibrary.writeThumbnail(
              assetId: job.asset.id,
              jpegBytes: bytes,
            );
            if (!mounted ||
                ref.read(currentProjectProvider)?.id != job.projectId) {
              continue;
            }
            await ref
                .read(projectProvider.notifier)
                .updateMediaThumbnail(job.asset.id, thumbnail.path);
          }

          // Filmstrip tiles at real timestamps inside the clip, generated by
          // the same single worker so a multi-select stays bounded.
          final durationMs = job.asset.durationMs ?? 0;
          final tileCount = _desiredTileCount(durationMs);
          for (var i = 0; i < tileCount; i++) {
            if (!mounted ||
                ref.read(currentProjectProvider)?.id != job.projectId) {
              break;
            }
            final offset = (((i + 0.5) / tileCount) * durationMs)
                .round()
                .clamp(0, math.max(0, durationMs - 1));
            final tileBytes = await EngineService.instance.api.getFramePreview(
              timeMs: BigInt.from(job.timelineStartMs + offset),
              maxWidth: 320,
            );
            if (tileBytes.isEmpty) continue;
            await _mediaLibrary.writeFilmstripTile(
              assetId: job.asset.id,
              index: i,
              jpegBytes: tileBytes,
            );
          }
          if (mounted && tileCount > 0) {
            filmstripReady.value = job.asset.id;
            filmstripReady.value = null;
          }
        } catch (error) {
          developer.log(
            'Thumbnail generation failed for ${job.asset.fileName}: $error',
            name: 'MediaLibrary',
          );
        }
      }
    } finally {
      _thumbnailWorkerRunning = false;
      if (mounted && _thumbnailJobs.isNotEmpty) {
        unawaited(_drainThumbnailJobs());
      }
    }
  }

  // ─── "Add to Timeline" Implementation ───────────────────────────

  /// Add a media asset to the appropriate track on the timeline.
  ///
  /// Finds the first track matching the asset's type, calculates the
  /// start position (append after the last clip), and calls the Rust
  /// engine to create the clip via the Command pattern.
  Future<bool> _addAssetToTimeline(
    MediaAssetModel asset, {
    bool showFeedback = true,
    ValueChanged<int>? onAdded,
  }) async {
    final project = ref.read(currentProjectProvider);
    if (project == null) return false;

    // Determine which track type this asset goes on
    final TrackType targetTrackType;
    switch (asset.mediaType) {
      case MediaType.video:
      case MediaType.image:
        targetTrackType = TrackType.video;
        break;
      case MediaType.audio:
        targetTrackType = TrackType.audio;
        break;
    }

    // Find the first track of the matching type
    final targetTrack = project.tracks
        .where((t) => t.trackType == targetTrackType && !t.isOverlay)
        .firstOrNull;

    if (targetTrack == null) {
      if (showFeedback && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No ${targetTrackType.name} track found')),
        );
      }
      return false;
    }

    // Calculate the start position: append after the last clip on the track
    final lastClipEnd = targetTrack.clips.isEmpty
        ? 0
        : targetTrack.clips
            .map((c) => c.startMs + c.durationMs)
            .reduce((a, b) => a > b ? a : b);

    final clipDurationMs = asset.mediaType == MediaType.image
        ? ((asset.durationMs ?? 0) > 0 ? asset.durationMs! : 5000)
        : asset.durationMs;
    if (clipDurationMs == null || clipDurationMs <= 0) {
      if (showFeedback && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not read the duration for ${asset.fileName}.'),
          ),
        );
      }
      return false;
    }

    // Call into the Rust engine to add the clip
    final clipInfo = await ref.read(editorProvider.notifier).addClipToTrack(
          trackId: targetTrack.id,
          assetId: asset.id,
          startMs: lastClipEnd,
          durationMs: clipDurationMs,
        );

    if (clipInfo != null) {
      // Update the Flutter model to reflect the new clip
      final clip = ClipModel(
        id: clipInfo.id,
        assetId: asset.id,
        startMs: lastClipEnd,
        durationMs: clipDurationMs,
      );
      ref.read(projectProvider.notifier).addClipToTrack(targetTrack.id, clip);
      onAdded?.call(lastClipEnd);

      if (showFeedback && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Added ${asset.fileName} to ${targetTrack.name}'),
            duration: const Duration(seconds: 1),
          ),
        );
      }
      return true;
    } else {
      if (showFeedback && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to add clip')),
        );
      }
      return false;
    }
  }

  /// Add a text overlay to the text track.

  Future<void> _chooseReplacementSource() async {
    final project = ref.read(currentProjectProvider);
    final state = ref.read(editorProvider);
    final (track, clip) = selectedTimelineClip(project, state.selectedClipId);
    if (project == null ||
        track == null ||
        clip == null ||
        state.isImporting ||
        state.isExporting ||
        _exitInProgress ||
        track.locked ||
        clip.locked) {
      return;
    }
    final isAudio = track.trackType == TrackType.audio;
    final candidates = project.mediaAssets
        .where((asset) =>
            asset.id != clip.assetId &&
            (isAudio
                ? asset.mediaType == MediaType.audio
                : asset.mediaType != MediaType.audio))
        .toList();

    final choice = await showModalBottomSheet<({String? assetId, bool browse})>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          Text('Replace source',
              style: Theme.of(sheetContext).textTheme.titleLarge),
          ListTile(
            leading: const Icon(Icons.folder_open_outlined),
            title: const Text('Choose from device'),
            onTap: () =>
                Navigator.pop(sheetContext, (assetId: null, browse: true)),
          ),
          for (final asset in candidates)
            ListTile(
              leading: Icon(switch (asset.mediaType) {
                MediaType.audio => Icons.audiotrack,
                MediaType.image => Icons.image_outlined,
                MediaType.video => Icons.movie_outlined,
              }),
              title: Text(asset.fileName,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () => Navigator.pop(
                  sheetContext, (assetId: asset.id, browse: false)),
            ),
        ],
      ),
    );
    if (!mounted ||
        choice == null ||
        ref.read(currentProjectProvider)?.id != project.id) {
      return;
    }
    if (choice.browse) {
      await _runMediaImport(() async {
        if (isAudio) {
          final result = await FilePicker.platform.pickFiles(
            type: FileType.audio,
            withReadStream: true,
          );
          final file = result?.files.singleOrNull;
          return file == null
              ? []
              : [
                  _PickedMedia(
                    path: file.path ?? file.identifier,
                    name: file.name,
                    readStream: file.readStream,
                  ),
                ];
        }
        final file = (await pickGallery(multiple: false)).singleOrNull;
        return file == null
            ? []
            : [_PickedMedia(path: file.path, name: file.name)];
      }, replacementClipId: clip.id);
      return;
    }
    final assetId = choice.assetId;
    if (assetId == null) return;
    final replaced = await ref
        .read(editorProvider.notifier)
        .replaceClipSource(clip.id, assetId);
    if (!mounted || ref.read(currentProjectProvider)?.id != project.id) return;
    if (!replaced) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ref.read(editorProvider).lastError ??
            'Could not replace clip source.'),
      ));
      return;
    }
    final saved = await ref.read(projectProvider.notifier).saveCurrentProject();
    if (!mounted || saved) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Clip source changed. Save the project again.'),
    ));
  }

  /// Open Android's gallery-style picker for photos and videos.
  Future<void> _importMedia() => _pickVisualMedia();
  Future<void> _importOverlay() => _pickVisualMedia(asOverlay: true);

  Future<void> _pickVisualMedia({bool asOverlay = false}) async {
    await _runMediaImport(() async {
      final files = await pickGallery();
      return _fromImagePicker(files);
    }, asOverlay: asOverlay);
  }

  List<_PickedMedia> _fromImagePicker(List<XFile> files) => files
      .map((file) => _PickedMedia(path: file.path, name: file.name))
      .toList();

  Future<void> _importAudio() async {
    await _runMediaImport(() async {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.audio,
        allowMultiple: true,
        withReadStream: true,
      );
      return result?.files
              .map((file) => _PickedMedia(
                    path: file.path ?? file.identifier,
                    name: file.name,
                    readStream: file.readStream,
                  ))
              .toList() ??
          const [];
    });
  }

  Future<void> _browseMediaFiles() async {
    await _runMediaImport(() async {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: [
          'mp4',
          'avi',
          'mov',
          'mkv',
          'webm',
          'flv',
          'wmv',
          '3gp',
          'm4v',
          'mpg',
          'mpeg',
          'ts',
          'mp3',
          'wav',
          'aac',
          'flac',
          'ogg',
          'm4a',
          'wma',
          'opus',
          'jpg',
          'jpeg',
          'png',
          'gif',
          'bmp',
          'webp',
        ],
        allowMultiple: true,
        withReadStream: true,
      );
      return result?.files
              .map((file) => _PickedMedia(
                    path: file.path ?? file.identifier,
                    name: file.name,
                    readStream: file.readStream,
                  ))
              .toList() ??
          const [];
    });
  }

  Future<void> _runMediaImport(
    Future<List<_PickedMedia>> Function() pickFiles, {
    bool asOverlay = false,
    String? replacementClipId,
  }) async {
    final editorNotifier = ref.read(editorProvider.notifier);
    final state = ref.read(editorProvider);
    if (state.isImporting || state.isExporting || _exitInProgress) return;
    final playhead = state.currentTimeMs;
    final projectId = ref.read(currentProjectProvider)?.id;
    if (projectId == null) return;
    bool sameProject() =>
        mounted && ref.read(currentProjectProvider)?.id == projectId;
    final completion = Completer<void>();
    _importCompletion = completion;
    editorNotifier.setImporting(true);
    try {
      final pickedFiles = await pickFiles();
      if (pickedFiles.isEmpty || !sameProject()) return;

      if (!EngineService.instance.isInitialized &&
          !await EngineService.instance.initialize()) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'The gallery opened, but the editing engine could not start. Restart the app and try again.',
              ),
            ),
          );
        }
        return;
      }

      var importedCount = 0;
      var timelineAddedCount = 0;
      final failedFiles = <String>[];
      final timelineFailures = <String>[];
      final duplicateNames = <String>[];
      final thumbnailJobs = <({MediaAssetModel asset, int startMs})>[];
      String? replacementError;
      for (var fileIndex = 0; fileIndex < pickedFiles.length; fileIndex++) {
        final pickedFile = pickedFiles[fileIndex];
        if (!sameProject()) return;
        if (mounted) {
          setState(() {
            _importTotalCount = pickedFiles.length;
            _importDoneCount = fileIndex;
            _importStatusLabel =
                'Importing ${fileIndex + 1} of ${pickedFiles.length}: ${pickedFile.name}';
          });
        }
        try {
          final sourcePath = pickedFile.path ?? '';
          if (sourcePath.isEmpty && pickedFile.readStream == null) {
            throw StateError('The selected file could not be opened.');
          }

          final copy = await _mediaLibrary.copyIntoLibrary(
            sourcePath: sourcePath,
            fileName: pickedFile.name,
            readStream: pickedFile.readStream,
          );
          if (!sameProject()) {
            await copy.delete();
            return;
          }

          MediaAssetModel? importedAsset;
          final duplicate = await _findDuplicateAsset(copy.path);
          if (!sameProject()) {
            await copy.delete();
            return;
          }
          if (duplicate != null) {
            // Identical bytes are already in the project: drop the extra
            // copy and reuse the existing asset/clips instead of importing
            // (and transcoding) the same media again.
            await copy.delete();
            importedAsset = duplicate;
            duplicateNames.add(pickedFile.name);
            importedCount++;
          } else {
            final assetInfo = await editorNotifier.importMedia(copy.path);
            if (assetInfo == null) {
              await copy.delete();
              throw StateError(
                  'The editing engine could not read this format.');
            }

            if (!sameProject()) return;
            await ref.read(projectProvider.notifier).importMedia(
                  assetInfo.filePath,
                  pickedFile.name,
                  _mediaTypeFromString(assetInfo.mediaType),
                  assetId: assetInfo.id,
                  durationMs: assetInfo.durationMs?.toInt(),
                  width: assetInfo.width?.toInt(),
                  height: assetInfo.height?.toInt(),
                  fileSizeBytes: assetInfo.fileSizeBytes.toInt(),
                  codec: assetInfo.codec,
                  bitrate: assetInfo.bitrate?.toInt(),
                  detectedFps: assetInfo.detectedFps,
                  detectedColorMatrix: assetInfo.detectedColorMatrix,
                  detectedColorRange: assetInfo.detectedColorRange,
                  detectedRotationDegrees: assetInfo.detectedRotationDegrees,
                );
            importedCount++;

            importedAsset = ref
                .read(currentProjectProvider)
                ?.mediaAssets
                .where((asset) => asset.id == assetInfo.id)
                .firstOrNull;
          }
          if (importedAsset == null) {
            timelineFailures.add(pickedFile.name);
            continue;
          }

          var timelineStartMs = playhead;
          final added = replacementClipId != null
              ? await editorNotifier.replaceClipSource(
                  replacementClipId, importedAsset.id)
              : asOverlay
                  ? await editorNotifier.addOverlay(importedAsset.id, playhead)
                  : await _addAssetToTimeline(
                      importedAsset,
                      showFeedback: false,
                      onAdded: (startMs) => timelineStartMs = startMs,
                    );
          if (added) {
            thumbnailJobs.add(
              (asset: importedAsset, startMs: timelineStartMs),
            );
          }
          if (!added && replacementClipId != null) {
            replacementError = ref.read(editorProvider).lastError;
          }
          if (added) {
            timelineAddedCount++;
          } else {
            timelineFailures.add(pickedFile.name);
          }
          if (mounted) {
            setState(() => _importDoneCount = fileIndex + 1);
          }
        } catch (error, stackTrace) {
          if (mounted) {
            setState(() => _importDoneCount = fileIndex + 1);
          }
          failedFiles.add(pickedFile.name);
          developer.log(
            'Media import failed for ${pickedFile.name}',
            name: 'EditorScreen',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }

      if (!sameProject()) return;
      final projectSaved = importedCount == 0 ||
          await ref.read(projectProvider.notifier).saveCurrentProject();
      if (!mounted) return;
      for (final job in thumbnailJobs) {
        _queueMediaThumbnail(job.asset, job.startMs);
      }
      // Pick up any native proxy work queued by the import so the preview
      // badge starts polling without waiting for a manual refresh.
      unawaited(ref.read(proxyProvider.notifier).refreshProxyInfo());
      final messages = <String>[];
      if (timelineAddedCount > 0) {
        messages.add(
          replacementClipId != null
              ? 'Clip source replaced.'
              : asOverlay
                  ? 'Added $timelineAddedCount overlay${timelineAddedCount == 1 ? '' : 's'} at the playhead.'
                  : 'Added $timelineAddedCount item${timelineAddedCount == 1 ? '' : 's'} to the timeline.',
        );
      }
      if (duplicateNames.isNotEmpty) {
        messages.add(
          'Already in project: ${duplicateNames.take(2).join(', ')}.',
        );
      }
      if (failedFiles.isNotEmpty) {
        messages.add('Could not import: ${failedFiles.take(2).join(', ')}.');
      }
      if (replacementError != null) {
        messages.add(replacementError);
      } else if (timelineFailures.isNotEmpty) {
        messages.add(
          'Imported, but could not add to the timeline: ${timelineFailures.take(2).join(', ')}.',
        );
      }
      if (messages.isEmpty) {
        messages.add('No items were imported.');
      }
      if (!projectSaved) {
        messages.add('Project save failed; save again before closing.');
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(messages.join(' '))),
      );
    } catch (error, stackTrace) {
      developer.log(
        'Could not open media picker',
        name: 'EditorScreen',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open the media picker: $error')),
        );
      }
    } finally {
      if (mounted) {
        editorNotifier.setImporting(false);
        setState(() {
          _importStatusLabel = null;
          _importDoneCount = 0;
          _importTotalCount = 0;
        });
      }
      completion.complete();
      if (identical(_importCompletion, completion)) _importCompletion = null;
    }
  }

  /// Map the string media type returned by the Rust engine to the
  /// Dart [MediaType] enum.
  MediaType _mediaTypeFromString(String type) {
    switch (type.toLowerCase()) {
      case 'video':
        return MediaType.video;
      case 'audio':
        return MediaType.audio;
      case 'image':
        return MediaType.image;
      default:
        return MediaType.video;
    }
  }
}

class _PickedMedia {
  const _PickedMedia({required this.path, required this.name, this.readStream});

  final String? path;
  final String name;
  final Stream<List<int>>? readStream;
}

class _ThumbnailJob {
  const _ThumbnailJob({
    required this.projectId,
    required this.asset,
    required this.timelineStartMs,
    this.tilesOnly = false,
  });

  final String projectId;
  final MediaAssetModel asset;
  final int timelineStartMs;

  /// Thumbnail already exists; only (re)generate its filmstrip tiles.
  final bool tilesOnly;
}

// Note: _EffectCard replaced by EffectCatalog widget in effect_catalog.dart

// ─── Phase F.2: Helper widgets for the editor screen ───────────────────

/// Compact horizontal loudness bar — used in the Audio Meter Bridge.
/// Renders integrated LUFS, true-peak, target, and a compliance indicator
/// in a single line.
class _CompactLoudnessBar extends StatelessWidget {
  const _CompactLoudnessBar({required this.reading, required this.target});
  final LoudnessReading reading;
  final LoudnessTarget target;

  @override
  Widget build(BuildContext context) {
    final loudnessOk =
        (reading.integratedLufs - target.integratedTarget).abs() <=
            target.integratedTolerance + 0.5;
    final truePeakOk = reading.truePeakDbtp <= target.truePeakCeiling;
    final allOk = loudnessOk && truePeakOk;

    return Row(
      children: [
        _Metric(
          label: 'I',
          value: reading.integratedLufs.toStringAsFixed(1),
          unit: 'LUFS',
          target: target.integratedTarget.toStringAsFixed(0),
          ok: loudnessOk,
        ),
        const SizedBox(width: AppTheme.spacing12),
        _Metric(
          label: 'S',
          value: reading.shortTermLufs.toStringAsFixed(1),
          unit: 'LUFS',
          target: '',
          ok: true,
        ),
        const SizedBox(width: AppTheme.spacing12),
        _Metric(
          label: 'M',
          value: reading.momentaryLufs.toStringAsFixed(1),
          unit: 'LUFS',
          target: '',
          ok: true,
        ),
        const SizedBox(width: AppTheme.spacing12),
        _Metric(
          label: 'TP',
          value: reading.truePeakDbtp.toStringAsFixed(1),
          unit: 'dBTP',
          target: '≤ ${target.truePeakCeiling.toStringAsFixed(0)}',
          ok: truePeakOk,
        ),
        const SizedBox(width: AppTheme.spacing12),
        // Compliance pill
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: (allOk ? Colors.green : Colors.red).withValues(alpha: 0.15),
            border: Border.all(
              color: (allOk ? Colors.green : Colors.red).withValues(alpha: 0.5),
            ),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                allOk ? Icons.check_circle : Icons.warning,
                size: 12,
                color: allOk ? Colors.green : Colors.red,
              ),
              const SizedBox(width: 4),
              Text(
                allOk ? 'COMPLIANT' : 'NON-COMPLIANT',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  color: allOk ? Colors.green : Colors.red,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                target.label,
                style: const TextStyle(
                  fontSize: 9,
                  color: AppTheme.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({
    required this.label,
    required this.value,
    required this.unit,
    required this.target,
    required this.ok,
  });
  final String label;
  final String value;
  final String unit;
  final String target;
  final bool ok;

  @override
  Widget build(BuildContext context) {
    final color = ok ? Colors.green : Colors.red;
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 9,
            color: AppTheme.textSecondary,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(width: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.bold,
            color: color,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: 2),
        Text(
          unit,
          style: TextStyle(
            fontSize: 9,
            color: color,
          ),
        ),
        if (target.isNotEmpty) ...[
          const SizedBox(width: 4),
          Text(
            '($target)',
            style: const TextStyle(
              fontSize: 9,
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ],
    );
  }
}

/// Phase F.2: small badge showing the current safe-zone mode, displayed
/// at the top-right of the preview viewport.

// ─── Phase F.3: Live loudness polling widgets ──────────────────────────

/// Polls the engine's `analyzeLoudness` FFI on a timer and rebuilds its
/// child with the latest reading.
///
/// Used by the Audio Meter Bridge (compact) and the _LoudnessMeterDialog
/// (full). The poll interval is 1 second — loudness is an integrated
/// measurement, faster polling just wastes CPU.
///
/// video: 1-second poll interval, upgrade to real-time streaming loudness
/// when the audio pipeline supports per-frame LUFS output.
class _LiveLoudnessBuilder extends StatefulWidget {
  const _LiveLoudnessBuilder({
    required this.target,
    required this.builder,
  });
  final LoudnessTarget target;
  final Widget Function(BuildContext context, LoudnessReading reading) builder;

  @override
  State<_LiveLoudnessBuilder> createState() => _LiveLoudnessBuilderState();
}

class _LiveLoudnessBuilderState extends State<_LiveLoudnessBuilder> {
  Timer? _timer;
  LoudnessReading _reading = LoudnessReading.silent;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (!EngineService.instance.isInitialized) return;
    try {
      // Phase F.4: poll the engine's last computed loudness reading.
      // The engine updates this whenever audio is mixed (preview playback
      // or export). If no audio has been analyzed yet, this returns null
      // and we display silence.
      final result = await getCurrentLoudness();
      if (result == null) {
        if (mounted) {
          setState(() => _reading = LoudnessReading.silent);
        }
        return;
      }
      final reading = LoudnessReading(
        integratedLufs:
            (result['integrated_lufs'] as num?)?.toDouble() ?? -70.0,
        shortTermLufs: (result['short_term_lufs'] as num?)?.toDouble() ?? -70.0,
        momentaryLufs: (result['momentary_lufs'] as num?)?.toDouble() ?? -70.0,
        truePeakDbtp: (result['true_peak_dbtp'] as num?)?.toDouble() ?? -70.0,
      );
      if (mounted) {
        setState(() => _reading = reading);
      }
    } catch (e) {
      developer.log(
        '_LiveLoudnessBuilder refresh failed: $e',
        name: 'LoudnessMeter',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return widget.builder(context, _reading);
  }
}

/// Phase F.3: Full loudness meter dialog — stateful, polls every 500ms,
/// lets the user switch the target (EBU R128 / ATSC A/85 / YouTube / TikTok / Podcast).
class _LoudnessMeterDialog extends StatefulWidget {
  const _LoudnessMeterDialog();

  @override
  State<_LoudnessMeterDialog> createState() => _LoudnessMeterDialogState();
}

class _LoudnessMeterDialogState extends State<_LoudnessMeterDialog> {
  LoudnessTarget _target = LoudnessTarget.ebuR128;
  Timer? _timer;
  LoudnessReading _reading = LoudnessReading.silent;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer =
        Timer.periodic(const Duration(milliseconds: 500), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (!EngineService.instance.isInitialized) return;
    try {
      // Phase F.4: poll the engine's last computed loudness reading.
      // Same pattern as _LiveLoudnessBuilder but at 2x the rate (500ms).
      final result = await getCurrentLoudness();
      if (result == null) {
        if (mounted) {
          setState(() => _reading = LoudnessReading.silent);
        }
        return;
      }
      final reading = LoudnessReading(
        integratedLufs:
            (result['integrated_lufs'] as num?)?.toDouble() ?? -70.0,
        shortTermLufs: (result['short_term_lufs'] as num?)?.toDouble() ?? -70.0,
        momentaryLufs: (result['momentary_lufs'] as num?)?.toDouble() ?? -70.0,
        truePeakDbtp: (result['true_peak_dbtp'] as num?)?.toDouble() ?? -70.0,
      );
      if (mounted) {
        setState(() => _reading = reading);
      }
    } catch (e) {
      developer.log(
        '_LoudnessMeterDialog refresh failed: $e',
        name: 'LoudnessMeter',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing16),
        child: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text(
                    'Loudness Meter',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => Navigator.pop(context),
                    iconSize: 18,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                  ),
                ],
              ),
              const SizedBox(height: AppTheme.spacing8),
              // Target picker
              DropdownButton<LoudnessTarget>(
                value: _target,
                isExpanded: true,
                items: const [
                  DropdownMenuItem(
                    value: LoudnessTarget.ebuR128,
                    child: Text('EBU R128 (−23 LUFS) — EU broadcast'),
                  ),
                  DropdownMenuItem(
                    value: LoudnessTarget.atscA85,
                    child: Text('ATSC A/85 (−24 LKFS) — US broadcast'),
                  ),
                  DropdownMenuItem(
                    value: LoudnessTarget.youtube,
                    child: Text('YouTube (−14 LUFS)'),
                  ),
                  DropdownMenuItem(
                    value: LoudnessTarget.tiktok,
                    child: Text('TikTok (−18 LUFS)'),
                  ),
                  DropdownMenuItem(
                    value: LoudnessTarget.podcast,
                    child: Text('Apple Podcasts (−16 LUFS)'),
                  ),
                ],
                onChanged: (t) {
                  if (t != null) setState(() => _target = t);
                },
              ),
              const SizedBox(height: AppTheme.spacing16),
              AudioLoudnessMeter(
                reading: _reading,
                target: _target,
              ),
              const SizedBox(height: AppTheme.spacing8),
              // Refresh button (manual refresh — useful when the engine
              // doesn't have continuous audio playback running)
              Row(
                children: [
                  const Icon(Icons.info_outline, size: 14, color: Colors.grey),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      'Reads from the engine audio cache. Play the timeline '
                      'or tap Measure timeline for the integrated reading.',
                      style: TextStyle(fontSize: 11, color: Colors.grey[600]),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      try {
                        await measureTimelineLoudness();
                        await _refresh();
                      } catch (e) {
                        developer.log(
                          'measure timeline loudness failed: $e',
                          name: 'LoudnessMeter',
                        );
                      }
                    },
                    icon: const Icon(Icons.straighten, size: 16),
                    label: const Text('Measure timeline'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
