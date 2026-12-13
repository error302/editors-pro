import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/user_look_service.dart';
import '../../../core/theme/studio_tokens.dart';
import '../../../core/widgets/studio_motion.dart';
import '../../../data/models/project_model.dart';
import '../../../src/rust/api/bridge_api.dart';
import '../../../src/rust/api/effect_thumbnails.dart';
import '../../onboarding/providers/onboarding_provider.dart';
import '../../projects/providers/project_provider.dart';
import '../providers/editor_provider.dart';
import '../../../core/services/engine_service.dart';
import 'effect_comparison.dart';
import 'transition_picker.dart';

/// Effects Studio — library first, controls second (master plan §4.4.F).
///
/// The previous implementation opened onto an intensity slider with no
/// visible library. This opens onto a populated visual grid of real looks and
/// native filters for the selected clip, keeps search one tap away, and only
/// reveals precision controls once something is applied. The library, the
/// stack, the saved looks and every native call are unchanged underneath.
const _kEffectCategories = [
  'Animation',
  'Color',
  'Stylize',
  'Detail',
  'Optics',
  'Analog',
  'Digital',
  'Light',
  'Creative',
  'Keying',
];

const _lookCollections = <String, Set<String>>{
  'Everyday': {
    'linen',
    'coast',
    'clean',
    'cool',
    'warm',
    'golden_hour',
    'arctic',
    'punchy_social',
    'pastel',
    'forest',
    'wedding_airy',
    'sports_punch',
    'soft_skin',
  },
  'Cinema': {
    'silver_print',
    'tungsten',
    'cinematic',
    'dramatic',
    'soft_film',
    'noir',
    'bleach',
    'mono_chrome',
    'midnight',
    'travel_moody',
    'high_contrast_bw',
    'soft_mono',
  },
  'Film & tape': {
    'newsprint',
    'contact_sheet',
    'vintage',
    'film_stock',
    'vhs_89',
    'faded_film',
    'retro_8mm',
    'kodak_gold',
    'fuji_400h',
    'cinestill_800t',
    'ektar_vivid'
  },
  'Creative': {
    'split_glass',
    'burn_in',
    'neon_nights',
    'dreamscape',
    'miniature',
    'datamosh',
    'soft_glow',
    'cyber_neon',
    'sunset_teaser',
    'solar_pop',
    'music_video_pop',
    'night_neon',
  },
};

/// Convenience so call sites can keep the historical name.
typedef EffectStudio = EffectCatalog;

class EffectCatalog extends ConsumerStatefulWidget {
  const EffectCatalog({
    this.keyboardFocusedLayout = false,
    this.initialTab = 0,
    super.key,
  });

  /// The editor gives search the workspace above an open soft keyboard.
  final bool keyboardFocusedLayout;

  /// Tab to open on: 0 Looks, 1 Visual FX, 2 Applied, 3 Transitions,
  /// 4 Saved. All-tools "Transitions" routes here so transitions live
  /// inside Effects instead of a separate panel.
  final int initialTab;
  @override
  ConsumerState<EffectCatalog> createState() => _EffectCatalogState();
}

class _EffectCatalogState extends ConsumerState<EffectCatalog> {
  final _draftValues = <String, double>{};
  final _thumbnails = <String, Uint8List>{};
  final _thumbFailures = <String>{};
  String? _thumbnailClipId;

  /// Render revision the local [_thumbnails] were rendered at. Tiles
  /// are rendered over the clip's current effect chain, so a
  /// revision change must drop them (and re-prime), otherwise the
  /// catalog keeps showing the pre-edit grade.
  int? _thumbnailRevision;
  int _thumbnailGeneration = 0;
  List<FilterTypeInfo> _filters = [];
  List<FilterPresetInfo> _looks = [];
  List<EffectInfo> _effects = [];
  List<UserLook> _myLooks = [];
  final _fxScroll = ScrollController();
  final _searchController = TextEditingController();
  String _query = '';
  String _category = 'All';
  String _lookCollection = 'All';
  bool _favoritesOnly = false;
  bool _searching = false;
  bool _showCompactLookControls = false;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String? _libraryError;
  String? _lookId;
  String? _focusedEffectId;
  double _intensity = 1;
  bool _lookEnabled = true;
  bool _bypassed = false;
  int _tab = 0;
  int _effectRequest = 0;

  // Favourites and recents persist across launches.
  final Set<String> _favoriteFilterNames = {};
  final Set<String> _favoriteLookIds = {};
  final List<String> _recentFilterNames = [];

  static const _favoritesFiltersKey = 'effects.favorites.filters.v1';
  static const _favoritesLooksKey = 'effects.favorites.looks.v1';
  static const _recentsKey = 'effects.recents.v1';

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab.clamp(0, 4);
    _loadPreferences();
    _loadCatalog();
    _loadMyLooks();
    // CapCut behaviour: opening Effects targets the clip under the playhead
    // when nothing is selected, so applying never silently no-ops. An
    // explicitly selected audio/text clip is respected (hint shown instead).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(editorProvider).selectedClipId == null) {
        final target = _playheadClipId();
        if (target != null) {
          ref.read(editorProvider.notifier).selectClip(target);
        }
      }
    });
  }

  void _loadPreferences() {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      _favoriteFilterNames
          .addAll(prefs.getStringList(_favoritesFiltersKey) ?? const []);
      _favoriteLookIds
          .addAll(prefs.getStringList(_favoritesLooksKey) ?? const []);
      _recentFilterNames.addAll(prefs.getStringList(_recentsKey) ?? const []);
    } catch (_) {
      // Preferences may not be ready yet; the session still works.
    }
  }

  void _persistPreferences() {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      prefs.setStringList(_favoritesFiltersKey, _favoriteFilterNames.toList());
      prefs.setStringList(_favoritesLooksKey, _favoriteLookIds.toList());
      prefs.setStringList(_recentsKey, _recentFilterNames);
    } catch (_) {
      // Persisting is best-effort; never block an edit on it.
    }
  }

  @override
  void dispose() {
    _fxScroll.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadCatalog() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final editor = ref.read(editorProvider.notifier);
      final filters = await editor.getFilterCatalog();
      final looks = await editor.getFilterPresets();
      if (filters.isEmpty || looks.isEmpty) {
        throw StateError('The engine returned an empty catalog');
      }
      if (!mounted) return;
      setState(() {
        _filters = filters;
        _looks = looks;
        _loading = false;
      });
      await _loadEffects();
      _primeThumbnails();
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = 'Effects unavailable: $error';
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadMyLooks() async {
    try {
      final looks = await ref.read(userLookServiceProvider).load();
      if (mounted) {
        setState(() {
          _myLooks = looks;
          _libraryError = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _libraryError = 'Could not load saved looks: $error');
      }
    }
  }

  Future<void> _loadEffects() async {
    final request = ++_effectRequest;
    final clipId = ref.read(editorProvider).selectedClipId;
    try {
      final effects =
          await ref.read(editorProvider.notifier).getSelectedClipEffects();
      if (!mounted || request != _effectRequest || !_sameClip(clipId)) return;
      EffectInfo? look;
      for (final effect in effects) {
        if (effect.id.startsWith('look:')) {
          look = effect;
          break;
        }
      }
      var intensity = 1.0;
      for (final parameter in look?.parameters ?? <EffectParameterInfo>[]) {
        if (parameter.name == '__look_intensity') intensity = parameter.value;
      }
      setState(() {
        _effects = effects;
        _draftValues.clear();
        _lookId = look?.id.split(':').elementAtOrNull(1);
        _intensity = intensity.clamp(0.0, 1.0);
        _lookEnabled = look?.enabled ?? true;
      });
    } catch (_) {
      if (!mounted || request != _effectRequest || !_sameClip(clipId)) return;
      setState(() {
        _effects = [];
        _lookId = null;
        _draftValues.clear();
      });
    }
  }

  bool _sameClip(String? clipId) =>
      clipId == ref.read(editorProvider).selectedClipId;

  bool _isVisualClip(String? clipId, ProjectModel? project) {
    if (clipId == null || project == null) return false;
    return project.tracks.any((track) =>
        track.trackType == TrackType.video &&
        !track.locked &&
        track.clips.any((clip) => clip.id == clipId && !clip.locked));
  }

  /// First unlocked visible video clip under the playhead, if any.
  String? _playheadClipId() {
    final project = ref.read(currentProjectProvider);
    if (project == null) return null;
    final timeMs = ref.read(editorProvider).currentTimeMs;
    for (final track in project.tracks) {
      if (track.trackType != TrackType.video ||
          track.locked ||
          !track.visible) {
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

  /// Select the playhead clip when nothing is selected so an apply tap
  /// never silently does nothing. A deliberately selected non-video clip
  /// is respected (returns false) instead of being overridden.
  bool _ensureTargetClip() {
    final selectedId = ref.read(editorProvider).selectedClipId;
    final project = ref.read(currentProjectProvider);
    if (selectedId != null) return _isVisualClip(selectedId, project);
    final target = _playheadClipId();
    if (target == null) return false;
    ref.read(editorProvider.notifier).selectClip(target);
    return true;
  }

  bool get _canEdit {
    final state = ref.read(editorProvider);
    return !_busy &&
        !state.isImporting &&
        !state.isExporting &&
        _ensureTargetClip();
  }

  void _message(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _applyLook(String id, {double? intensity, bool? enabled}) async {
    if (!_canEdit) return;
    final clipId = ref.read(editorProvider).selectedClipId;
    setState(() => _busy = true);
    try {
      final success = await ref.read(editorProvider.notifier).setFilterLook(id,
          intensity: intensity ?? _intensity, enabled: enabled ?? true);
      if (!mounted) return;
      if (!success && _sameClip(clipId)) {
        _message(ref.read(editorProvider).lastError ?? 'Could not apply look');
      }
      await _loadEffects();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _rememberFilter(String name) {
    _recentFilterNames
      ..remove(name)
      ..insert(0, name);
    if (_recentFilterNames.length > 8) _recentFilterNames.removeLast();
    _persistPreferences();
  }

  EffectInfo? _applied(FilterTypeInfo filter) => _effects
      .where((fx) =>
          fx.name == filter.displayName &&
          !fx.parameters.any((p) => p.name.startsWith('__look')))
      .lastOrNull;

  void _focusAdjustment(String id) {
    if (_searching) _toggleSearch();
    setState(() => _focusedEffectId = id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _fxScroll.hasClients) _fxScroll.jumpTo(0);
    });
  }

  Future<void> _previewFilter(FilterTypeInfo filter) async {
    if (!_canEdit) return;
    final current = _applied(filter);
    if (current != null) return _focusAdjustment(current.id);
    final state = ref.read(editorProvider);
    final id = state.selectedClipId;
    final clip = ref
        .read(currentProjectProvider)
        ?.tracks
        .expand((t) => t.clips)
        .where((c) => c.id == id)
        .firstOrNull;
    if (id == null || clip == null) return;
    final amount = await showModalBottomSheet<double>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: StudioColors.surface,
      builder: (_) => _FxAudition(
          filter: filter,
          clip: clip,
          timeMs: state.currentTimeMs,
          initial: _thumbnails['fx:${filter.name}']),
    );
    if (amount != null && mounted && _sameClip(id))
      await _addFilter(filter, amount);
  }

  Future<void> _addFilter(FilterTypeInfo filter, [double? amount]) async {
    if (!_canEdit) return;
    final clipId = ref.read(editorProvider).selectedClipId;
    setState(() => _busy = true);
    try {
      final editor = ref.read(editorProvider.notifier);
      final id = amount == null
          ? await editor.addEffect(filter.name)
          : await editor.addEffectAtStrength(filter.name, amount);
      if (!mounted || !_sameClip(clipId)) return;
      if (id == null) {
        _message(
            ref.read(editorProvider).lastError ?? 'Could not add adjustment');
      } else {
        _rememberFilter(filter.name);
        await _loadEffects();
        if (mounted && _sameClip(clipId)) _focusAdjustment(id);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _mutateEffect(
      String? clipId, Future<bool> Function(EditorNotifier) mutate) async {
    if (!_canEdit || !_sameClip(clipId)) return;
    setState(() => _busy = true);
    try {
      final success = await mutate(ref.read(editorProvider.notifier));
      if (!mounted || !_sameClip(clipId)) return;
      if (!success) {
        _message(ref.read(editorProvider).lastError ??
            'Could not update adjustment');
      }
      await _loadEffects();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveCurrentLook() async {
    if (!_canEdit) return;
    final clipId = ref.read(editorProvider).selectedClipId;
    var draft = '';
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Save look'),
        content: SingleChildScrollView(
          child: TextField(
            key: const ValueKey('look-name'),
            autofocus: true,
            maxLength: 80,
            onChanged: (value) => draft = value,
            decoration: const InputDecoration(labelText: 'Name'),
            onSubmitted: (value) {
              if (value.trim().isNotEmpty) Navigator.pop(context, value.trim());
            },
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () {
                if (draft.trim().isNotEmpty) {
                  Navigator.pop(context, draft.trim());
                }
              },
              child: const Text('Save')),
        ],
      ),
    );
    if (!mounted || name == null) return;
    if (!_sameClip(clipId) || !_canEdit) {
      _message('Select the original clip to save its look');
      return;
    }
    setState(() => _busy = true);
    try {
      final effects =
          await ref.read(editorProvider.notifier).getSelectedClipEffects();
      if (!mounted || !_sameClip(clipId)) return;
      await ref
          .read(userLookServiceProvider)
          .save(name: name, effects: effects);
      await _loadMyLooks();
      _message('Look saved on this device');
    } catch (error) {
      _message('Could not save look: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applySavedLook(UserLook look) async {
    if (!_canEdit) return;
    final clipId = ref.read(editorProvider).selectedClipId;
    setState(() => _busy = true);
    try {
      final success = await ref
          .read(editorProvider.notifier)
          .applyUserLook(look.recipeJson);
      if (!mounted || !_sameClip(clipId)) return;
      if (!success) {
        _message(
            ref.read(editorProvider).lastError ?? 'Could not apply saved look');
      }
      await _loadEffects();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteSavedLook(UserLook look) async {
    try {
      await ref.read(userLookServiceProvider).delete(look.id);
      await _loadMyLooks();
    } catch (error) {
      _message('Could not delete look: $error');
    }
  }

  Future<void> _importLook() async {
    var draft = '';
    final recipe = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Import look'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: TextField(
              key: const ValueKey('import-look-json'),
              onChanged: (value) => draft = value,
              minLines: 3,
              maxLines: 8,
              decoration: const InputDecoration(
                  labelText: 'Paste a look recipe (JSON)'),
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(context, draft),
              child: const Text('Import')),
        ],
      ),
    );
    if (!mounted || recipe == null) return;
    try {
      await ref.read(userLookServiceProvider).importLook(recipe);
      await _loadMyLooks();
      _message('Look imported on this device');
    } catch (error) {
      _message('Could not import look: $error');
    }
  }

  Future<void> _exportLook(UserLook look) async {
    final recipe = ref.read(userLookServiceProvider).exportLook(look);
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Export ${look.name}'),
        content: SizedBox(
            width: 440,
            child: SingleChildScrollView(child: SelectableText(recipe))),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close')),
          TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: recipe));
                if (context.mounted) Navigator.pop(context);
                _message(
                    'Look recipe copied. Share it with another editor to import.');
              },
              child: const Text('Copy recipe')),
        ],
      ),
    );
  }

  List<FilterTypeInfo> get _visibleFilters {
    final query = _query.trim().toLowerCase();
    return _filters.where((filter) {
      if (_favoritesOnly && !_favoriteFilterNames.contains(filter.name)) {
        return false;
      }
      if (query.isEmpty &&
          !_favoritesOnly &&
          _category != 'All' &&
          filter.category != _category) {
        return false;
      }
      if (query.isEmpty) return true;
      return filter.displayName.toLowerCase().contains(query) ||
          filter.category.toLowerCase().contains(query) ||
          filter.parameters
              .any((p) => p.displayName.toLowerCase().contains(query));
    }).toList();
  }

  List<FilterPresetInfo> get _visibleLooks {
    final query = _query.trim().toLowerCase();
    final filtered = _favoritesOnly
        ? _looks.where((look) => _favoriteLookIds.contains(look.id))
        : _looks;
    if (query.isEmpty) {
      final collection = _lookCollections[_lookCollection];
      return collection == null || _favoritesOnly
          ? filtered.toList()
          : filtered.where((look) => collection.contains(look.id)).toList();
    }
    return filtered
        .where((look) =>
            look.name.toLowerCase().contains(query) ||
            look.description.toLowerCase().contains(query))
        .toList();
  }

  /// Grade thumbnails for the active collection through the native pipeline.
  /// Leave the renderer available to the viewer during playback.
  void _primeThumbnails() {
    final state = ref.read(editorProvider);
    final clipId = state.selectedClipId;
    final generation = ++_thumbnailGeneration;
    if (clipId == null || state.isPlaying || _tab > 1) return;
    if (_thumbnailClipId != clipId ||
        _thumbnailRevision != state.renderRevision) {
      _thumbnailClipId = clipId;
      _thumbnailRevision = state.renderRevision;
      _thumbnails.clear();
      _thumbFailures.clear();
    }
    final timeMs = state.currentTimeMs;
    if (_tab == 0) {
      unawaited(_primeLookThumbnails(clipId, generation, timeMs,
          revision: state.renderRevision));
    } else {
      unawaited(_primeFilterThumbnails(clipId, generation, timeMs,
          revision: state.renderRevision));
    }
  }

  Future<void> _primeLookThumbnails(
    String clipId,
    int generation,
    int timeMs, {
    required int revision,
  }) async {
    for (final look in _visibleLooks) {
      if (!mounted || generation != _thumbnailGeneration) return;
      final key = 'look:${look.id}';
      if (_thumbnails.containsKey(key) || _thumbFailures.contains(key)) {
        continue;
      }
      final bytes = await ref.read(effectThumbnailServiceProvider).thumbnail(
            clipId: clipId,
            kind: EffectThumbnailKind.look,
            gradeId: look.id,
            timeMs: timeMs,
            revision: revision,
          );
      if (!mounted || generation != _thumbnailGeneration) return;
      setState(() {
        if (bytes == null) {
          _thumbFailures.add(key);
        } else {
          _thumbnails[key] = bytes;
        }
      });
    }
  }

  Future<void> _primeFilterThumbnails(
    String clipId,
    int generation,
    int timeMs, {
    required int revision,
  }) async {
    for (final filter in _visibleFilters) {
      if (!mounted || generation != _thumbnailGeneration) return;
      final key = 'fx:${filter.name}';
      if (_thumbnails.containsKey(key) || _thumbFailures.contains(key)) {
        continue;
      }
      final bytes = await ref.read(effectThumbnailServiceProvider).thumbnail(
            clipId: clipId,
            kind: EffectThumbnailKind.effect,
            gradeId: filter.displayName,
            timeMs: timeMs,
            revision: revision,
          );
      if (!mounted || generation != _thumbnailGeneration) return;
      setState(() {
        if (bytes == null) {
          _thumbFailures.add(key);
        } else {
          _thumbnails[key] = bytes;
        }
      });
    }
  }

  String? get _clipThumbnailPath {
    final project = ref.watch(currentProjectProvider);
    final clipId = ref.watch(editorProvider.select((s) => s.selectedClipId));
    if (project == null) return null;
    final cover = project.thumbnailPath;
    if (clipId == null) return cover;
    for (final track in project.tracks) {
      for (final clip in track.clips) {
        if (clip.id != clipId) continue;
        for (final asset in project.mediaAssets) {
          if (asset.id != clip.assetId) continue;
          final path = asset.thumbnailPath;
          if (path != null && path.isNotEmpty) return path;
          // Older imports have no per-asset thumbnail; the project cover is
          // still this footage, so tiles stay real artwork instead of icons.
          return cover;
        }
      }
    }
    return cover;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(editorProvider);
    final supports = _isVisualClip(
            state.selectedClipId, ref.watch(currentProjectProvider)) ||
        (state.selectedClipId == null && _playheadClipId() != null);
    final enabled =
        supports && !_busy && !state.isImporting && !state.isExporting;
    ref.listen(editorProvider.select((state) => state.selectedClipId), (_, __) {
      _focusedEffectId = null;
      _showCompactLookControls = false;
      _draftValues.clear();
      _thumbnails.clear();
      _thumbFailures.clear();
      _thumbnailClipId = null;
      _loadEffects();
      _primeThumbnails();
    });
    ref.listen(editorProvider.select((state) => state.isPlaying), (_, playing) {
      // Thumbnail grades share the native compositor with the live viewer.
      if (playing) {
        _thumbnailGeneration++;
      } else {
        _primeThumbnails();
      }
    });
    ref.listen(editorProvider.select((state) => state.renderRevision), (_, __) {
      _loadEffects();
      // Tiles render over the clip's current chain; a revision
      // change means they are stale. Re-priming clears them (see
      // _thumbnailRevision) and the service keys by revision.
      _primeThumbnails();
    });

    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    // A library load failure must not block the Transitions tab,
    // which loads its own catalog independently.
    if (_error != null && _tab != 3) return _buildError();

    return LayoutBuilder(builder: (context, constraints) {
      final inlineControls = constraints.maxHeight < 340;
      final searchingWithKeyboard = _searching &&
          (widget.keyboardFocusedLayout || constraints.maxHeight < 220);
      final clipId = state.selectedClipId;
      final showControls =
          !_searching || (_query.isEmpty && !searchingWithKeyboard);
      final theme = Theme.of(context);
      const silver = Color(0xFFCED6DF);
      return Theme(
          data: theme.copyWith(
            colorScheme: theme.colorScheme.copyWith(
                primary: silver,
                onPrimary: StudioColors.canvas,
                secondaryContainer: StudioColors.elevatedHigh,
                onSecondaryContainer: StudioColors.textPrimary),
            sliderTheme: theme.sliderTheme.copyWith(
                activeTrackColor: silver,
                inactiveTrackColor: StudioColors.elevatedHigh,
                thumbColor: silver,
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6)),
            switchTheme: SwitchThemeData(
                trackColor: WidgetStateProperty.resolveWith((states) =>
                    states.contains(WidgetState.selected)
                        ? silver
                        : StudioColors.elevatedHigh)),
            textButtonTheme: TextButtonThemeData(
                style: TextButton.styleFrom(
                    foregroundColor: silver,
                    textStyle: const TextStyle(
                        fontFamily: 'Inter',
                        fontSize: 12,
                        fontWeight: FontWeight.w600))),
          ),
          child: Material(
            color: StudioColors.surface,
            child: Column(
              children: [
                if (!searchingWithKeyboard)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(StudioSpace.x3,
                        StudioSpace.x2, StudioSpace.x2, StudioSpace.x2),
                    child: Row(
                      children: [
                        Expanded(
                          child: _sections(constraints.maxWidth < 480),
                        ),
                        if (_tab == 2 && clipId != null && _effects.isNotEmpty)
                          TextButton.icon(
                            onPressed: enabled ? () => _compare(clipId) : null,
                            icon: const Icon(Icons.compare_rounded, size: 18),
                            label: const Text('Compare'),
                          ),
                        if (_tab < 2) ...[
                          const SizedBox(width: 4),
                          StudioTapTarget(
                            label:
                                _searching ? 'Close search' : 'Search effects',
                            onTap: _toggleSearch,
                            child: Icon(
                              _searching ? Icons.close : Icons.search,
                              size: 20,
                              color: _searching
                                  ? StudioColors.textPrimary
                                  : StudioColors.textSecondary,
                            ),
                          ),
                          StudioTapTarget(
                            label:
                                _favoritesOnly ? 'Show all' : 'Show favourites',
                            onTap: () => _updateBrowser(
                                () => _favoritesOnly = !_favoritesOnly),
                            child: Icon(
                              _favoritesOnly
                                  ? Icons.bookmark
                                  : Icons.bookmark_border_rounded,
                              size: 20,
                              color: _favoritesOnly
                                  ? StudioColors.textPrimary
                                  : StudioColors.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                if (_searching)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                        StudioSpace.x3, 0, StudioSpace.x3, StudioSpace.x2),
                    child: TextField(
                      key: const ValueKey('effect-search'),
                      controller: _searchController,
                      autofocus: true,
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Search effects and looks',
                        prefixIcon: const Icon(Icons.search, size: 18),
                        suffixIcon: searchingWithKeyboard
                            ? IconButton(
                                tooltip: 'Close search',
                                onPressed: _toggleSearch,
                                icon: const Icon(Icons.close),
                              )
                            : null,
                        filled: true,
                        fillColor: StudioColors.elevated,
                        border: OutlineInputBorder(
                          borderRadius:
                              BorderRadius.circular(StudioRadius.control),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      onChanged: (value) =>
                          _updateBrowser(() => _query = value),
                    ),
                  ),
                if (_busy) const LinearProgressIndicator(minHeight: 2),
                Expanded(
                  child: _buildTabBody(
                    enabled,
                    supports,
                    clipId,
                    inlineLookControls: inlineControls && showControls,
                  ),
                ),
                if (!inlineControls && showControls && _tab != 3)
                  _buildBottomBar(enabled, supports, clipId),
              ],
            ),
          ));
    });
  }

  void _selectSection(int index) {
    if (_searching && index >= 2) _toggleSearch();
    _updateBrowser(() => _tab = index);
  }

  Widget _sections(bool compact) {
    final labels = compact
        ? const ['Looks', 'FX', 'Applied', 'Cuts', 'Saved']
        : const ['Looks', 'Visual FX', 'Applied', 'Transitions', 'Saved'];
    const icons = [
      Icons.photo_filter_rounded,
      Icons.blur_on_rounded,
      Icons.layers_rounded,
      Icons.join_inner_rounded,
      Icons.bookmarks_rounded
    ];
    return Row(children: [
      for (var i = 0; i < labels.length; i++)
        Expanded(
          flex: compact && i == 1
              ? 8
              : i == 2 || i == 3 && !compact
                  ? 14
                  : 11,
          child: Semantics(
            selected: i == _tab,
            button: true,
            label: i == 3 ? 'Transitions' : labels[i],
            excludeSemantics: true,
            onTap: () => _selectSection(i),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => _selectSection(i),
              child: AnimatedContainer(
                duration: StudioMotion.fast,
                height: 46,
                padding: const EdgeInsets.symmetric(horizontal: 2),
                decoration: BoxDecoration(
                  color: i == _tab
                      ? StudioColors.elevatedHigh
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icons[i],
                          size: 18,
                          color: i == _tab
                              ? StudioColors.textPrimary
                              : StudioColors.textSecondary),
                      const SizedBox(height: 3),
                      FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(labels[i],
                              style: TextStyle(
                                  fontFamily: 'Inter',
                                  fontSize: 11.5,
                                  height: 1.1,
                                  fontWeight: i == _tab
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                  color: i == _tab
                                      ? StudioColors.textPrimary
                                      : StudioColors.textSecondary))),
                    ]),
              ),
            ),
          ),
        ),
    ]);
  }

  void _updateBrowser(VoidCallback update) {
    setState(update);
    _primeThumbnails();
  }

  void _toggleSearch() {
    if (_searching) FocusScope.of(context).unfocus();
    _updateBrowser(() {
      _searching = !_searching;
      if (!_searching) {
        _searchController.clear();
        _query = '';
      }
    });
  }

  Widget _buildError() => SingleChildScrollView(
        padding: const EdgeInsets.all(StudioSpace.x5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.warning_amber_rounded,
                color: StudioColors.textPrimary, size: 28),
            const SizedBox(height: StudioSpace.x3),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: StudioColors.textSecondary),
            ),
            const SizedBox(height: StudioSpace.x3),
            OutlinedButton.icon(
              onPressed: _loadCatalog,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Retry'),
            ),
          ],
        ),
      );

  Widget _buildTabBody(bool enabled, bool supports, String? clipId,
      {required bool inlineLookControls}) {
    switch (_tab) {
      case 0:
        return _buildLooksLibrary(enabled, supports, clipId,
            inlineLookControls: inlineLookControls);
      case 1:
        return _buildVisualFx(enabled, supports, clipId);
      case 2:
        return _buildStack(enabled, supports, clipId);
      case 3:
        // Transitions live inside Effects: the picker applies to the
        // selected (or playhead-auto-selected) clip's cut edges.
        return const TransitionPicker(closeOnApply: false);
      default:
        return _buildSaved(enabled, supports);
    }
  }

  // ── Library surfaces ─────────────────────────────────────────────────

  Widget _buildLooksLibrary(bool enabled, bool supports, String? clipId,
      {required bool inlineLookControls}) {
    final looks = _visibleLooks;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
          StudioSpace.x3, 0, StudioSpace.x3, StudioSpace.x4),
      children: [
        if (!supports) _selectionHint(),
        if (_query.trim().isEmpty && !_favoritesOnly) ...[
          _categoryChips(
            categories: ['All', ..._lookCollections.keys],
            selection: _lookCollection,
            onChanged: (value) => _updateBrowser(() => _lookCollection = value),
            menuLabel: 'Look collections',
          ),
          const SizedBox(height: StudioSpace.x2),
        ],
        if (inlineLookControls && supports && _lookId != null) ...[
          ListTile(
            dense: true,
            minTileHeight: 48,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.tune),
            title: const Text('Adjust current look'),
            trailing: Icon(_showCompactLookControls
                ? Icons.expand_less
                : Icons.expand_more),
            onTap: () => setState(
                () => _showCompactLookControls = !_showCompactLookControls),
          ),
          if (_showCompactLookControls)
            _buildBottomBar(enabled, supports, clipId),
        ],
        if (looks.isEmpty)
          _emptyHint(
            _favoritesOnly
                ? 'No favourite looks yet. Bookmark a look to keep it here.'
                : 'No look matches that search.',
          )
        else
          _libraryGrid(
            children: [
              for (final look in looks)
                _libraryTile(
                  key: ValueKey('look-${look.id}'),
                  label: look.name,
                  caption: look.description,
                  icon: Icons.photo_filter_outlined,
                  selected: look.id == _lookId,
                  enabled: enabled,
                  artwork: _thumbnails['look:${look.id}'],
                  favorite: _favoriteLookIds.contains(look.id),
                  onFavorite: () => setState(() {
                    if (!_favoriteLookIds.remove(look.id)) {
                      _favoriteLookIds.add(look.id);
                    }
                    _persistPreferences();
                  }),
                  onTap: () => _applyLook(
                    look.id,
                    intensity: look.id == _lookId ? _intensity : 1,
                  ),
                ),
            ],
          ),
      ],
    );
  }

  Widget _buildVisualFx(bool enabled, bool supports, String? clipId) {
    final focused =
        _effects.where((effect) => effect.id == _focusedEffectId).firstOrNull;
    final visible = _visibleFilters;
    return ListView(
      controller: _fxScroll,
      padding: const EdgeInsets.fromLTRB(
          StudioSpace.x3, 0, StudioSpace.x3, StudioSpace.x4),
      children: [
        if (!supports) _selectionHint(),
        if (supports) _autoEnhanceRow(enabled),
        if (_query.trim().isEmpty && !_favoritesOnly)
          _categoryChips(
            categories: const ['All', ..._kEffectCategories],
            selection: _category,
            onChanged: (value) => _updateBrowser(() => _category = value),
            menuLabel: 'Effect categories',
          ),
        const SizedBox(height: StudioSpace.x2),
        if (focused != null && _query.trim().isEmpty)
          _effectRow(focused, enabled, clipId, focused: true),
        if (enabled && focused == null)
          const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: Text('Tap to preview or adjust. Use + to add instantly.',
                  style: TextStyle(
                      fontSize: 12, color: StudioColors.textSecondary))),
        if (visible.isEmpty)
          _emptyHint('No effect matches that search.')
        else
          _libraryGrid(
            children: [
              for (final filter in visible)
                _libraryTile(
                  key: ValueKey('fx-${filter.name}'),
                  label: filter.displayName,
                  caption: filter.category,
                  icon: _effectIcon(filter.icon),
                  enabled: enabled,
                  artwork: _thumbnails['fx:${filter.name}'],
                  favorite: _favoriteFilterNames.contains(filter.name),
                  addTooltip: 'Add ${filter.displayName}',
                  onFavorite: () => setState(() {
                    if (!_favoriteFilterNames.remove(filter.name)) {
                      _favoriteFilterNames.add(filter.name);
                    }
                    _persistPreferences();
                  }),
                  onAdd: () => _addFilter(filter),
                  selected: _applied(filter) != null,
                  onTap: () => _previewFilter(filter),
                ),
            ],
          ),
        if (_query.isEmpty &&
            !_favoritesOnly &&
            _recentFilterNames.isNotEmpty) ...[
          const SizedBox(height: StudioSpace.x4),
          Text('RECENTLY USED', style: StudioText.sectionLabel),
          const SizedBox(height: StudioSpace.x2),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final name in _recentFilterNames)
                for (final filter in _filters.where((f) => f.name == name))
                  ActionChip(
                    label: Text(filter.displayName),
                    onPressed: enabled ? () => _previewFilter(filter) : null,
                  ),
            ],
          ),
        ],
      ],
    );
  }

  // ── One-tap auto-enhancements ──────────────────────────────────────
  //
  // Both actions measure the composed frame in the engine and write
  // the derived params as ordinary new Temperature/Saturation/
  // Contrast/Brightness effects on the target clip (see
  // EditorNotifier.applyColorMatch / applyAutoBalance). Auto balance
  // is also exposed on the Scopes panel next to the measurement it
  // derives from; this row is the Effects-side entry point.

  String _mmss(int ms) =>
      '${ms ~/ 60000}:${((ms % 60000) ~/ 1000).toString().padLeft(2, '0')}';

  String _clipAssetName(ProjectModel project, ClipModel clip) =>
      project.mediaAssets
          .where((asset) => asset.id == clip.assetId)
          .firstOrNull
          ?.fileName ??
      'Clip at ${_mmss(clip.startMs)}';

  /// Other visible video clips that can serve as a color-match
  /// reference, in timeline order.
  List<ClipModel> _otherVisualClips() {
    final project = ref.read(currentProjectProvider);
    if (project == null) return const [];
    final targetId =
        ref.read(editorProvider).selectedClipId ?? _playheadClipId();
    final clips = project.tracks
        .where((track) => track.trackType == TrackType.video && track.visible)
        .expand((track) => track.clips)
        .where((clip) => clip.id != targetId)
        .toList()
      ..sort((a, b) => a.startMs.compareTo(b.startMs));
    return clips;
  }

  Widget _autoEnhanceRow(bool enabled) {
    final others = _otherVisualClips();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                key: const ValueKey('auto-balance-button'),
                onPressed: enabled ? _autoBalance : null,
                icon: const Icon(Icons.auto_fix_high, size: 17),
                label: const Text('Auto balance'),
              ),
              OutlinedButton.icon(
                key: const ValueKey('match-color-button'),
                onPressed: enabled && others.isNotEmpty
                    ? _pickColorMatchReference
                    : null,
                icon: const Icon(Icons.color_lens_outlined, size: 17),
                label: const Text('Match color to clip…'),
              ),
            ],
          ),
          if (others.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Add another clip to match color between clips.',
                style:
                    TextStyle(fontSize: 11, color: StudioColors.textSecondary),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _autoBalance() async {
    if (!_canEdit) return;
    final clipId = ref.read(editorProvider).selectedClipId;
    setState(() => _busy = true);
    try {
      final params = await ref.read(editorProvider.notifier).applyAutoBalance();
      if (!mounted || !_sameClip(clipId)) return;
      if (params == null) {
        _message(ref.read(editorProvider).lastError ?? 'Auto balance failed');
      } else if (params.isNearNeutral) {
        _message(
            'Already balanced — median luma ${params.medianLuma.round()}/255');
      } else {
        _message('Auto balance applied — median luma '
            '${params.medianLuma.round()}/255 driven toward 118/255'
            '${params.shadowsLift ? ', shadows lifted' : ''}');
      }
      await _loadEffects();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickColorMatchReference() async {
    if (!_canEdit) return;
    final targetId = ref.read(editorProvider).selectedClipId;
    final project = ref.read(currentProjectProvider);
    final others = _otherVisualClips();
    if (project == null || others.isEmpty) {
      _message('Add another clip to match color between clips.');
      return;
    }
    final reference = await showDialog<ClipModel>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Match color to clip'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final clip in others)
                  ListTile(
                    leading: const Icon(Icons.movie_outlined),
                    title: Text(_clipAssetName(project, clip)),
                    subtitle: Text(
                        'Starts ${_mmss(clip.startMs)} · lasts ${_mmss(clip.durationMs)}'),
                    onTap: () => Navigator.pop(context, clip),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (reference == null || !mounted || !_sameClip(targetId)) return;
    setState(() => _busy = true);
    try {
      final params =
          await ref.read(editorProvider.notifier).applyColorMatch(reference.id);
      if (!mounted || !_sameClip(targetId)) return;
      if (params == null) {
        _message(ref.read(editorProvider).lastError ?? 'Color match failed');
      } else if (params.isNearNeutral) {
        _message(
            'Already matches ${_clipAssetName(project, reference)} — nothing to add');
      } else {
        _message('Color matched to ${_clipAssetName(project, reference)}');
      }
      await _loadEffects();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _compare(String clipId) {
    final state = ref.read(editorProvider);
    if (state.isPlaying) ref.read(editorProvider.notifier).togglePlayback();
    FocusScope.of(context).unfocus();
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => EffectComparison(
          load: () => EngineService.instance.api
              .compareClipEffects(clipId, state.currentTimeMs)),
    ));
  }

  Widget _buildStack(bool enabled, bool supports, String? clipId) {
    if (!supports) return _selectionHint();
    if (_effects.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(StudioSpace.x5),
        children: [
          const Icon(Icons.layers_outlined,
              size: 30, color: StudioColors.textTertiary),
          const SizedBox(height: StudioSpace.x3),
          const Text(
            'Nothing on this clip yet. Add a look or a visual effect and it '
            'appears here in render order.',
            textAlign: TextAlign.center,
            style: TextStyle(color: StudioColors.textSecondary, fontSize: 12.5),
          ),
          const SizedBox(height: StudioSpace.x4),
          Center(
            child: FilledButton.tonalIcon(
              onPressed: () => _updateBrowser(() => _tab = 0),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Add effect'),
            ),
          ),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(
          StudioSpace.x3, StudioSpace.x2, StudioSpace.x3, StudioSpace.x4),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Applied top to bottom. Reorder with the arrows.',
                style:
                    TextStyle(fontSize: 11, color: StudioColors.textSecondary),
              ),
            ),
            TextButton.icon(
              onPressed: enabled ? () => _updateBrowser(() => _tab = 0) : null,
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Add effect'),
            ),
          ],
        ),
        const SizedBox(height: StudioSpace.x2),
        for (final effect in _effects)
          _effectRow(effect, enabled, clipId,
              focused: effect.id == _focusedEffectId),
      ],
    );
  }

  Widget _buildSaved(bool enabled, bool supports) => ListView(
        padding: const EdgeInsets.all(StudioSpace.x3),
        children: [
          if (!supports) _selectionHint(),
          const Text(
            'Save a look you built on one clip, then reuse it on another. '
            'Saved looks stay on this device; export a recipe to share it.',
            style: TextStyle(fontSize: 12, color: StudioColors.textSecondary),
          ),
          const SizedBox(height: StudioSpace.x3),
          Wrap(
            spacing: StudioSpace.x2,
            runSpacing: StudioSpace.x2,
            children: [
              FilledButton.tonalIcon(
                onPressed:
                    enabled && _effects.isNotEmpty ? _saveCurrentLook : null,
                icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                label: const Text('Save current look'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _importLook,
                icon: const Icon(Icons.input, size: 18),
                label: const Text('Import look'),
              ),
            ],
          ),
          if (_libraryError != null) ...[
            const SizedBox(height: StudioSpace.x3),
            Text(_libraryError!,
                style: const TextStyle(
                    color: StudioColors.textPrimary, fontSize: 12)),
            TextButton(onPressed: _loadMyLooks, child: const Text('Retry')),
          ] else if (_myLooks.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: StudioSpace.x6),
              child: Text('No saved looks yet.',
                  style: TextStyle(color: StudioColors.textSecondary)),
            ),
          for (final look in _myLooks)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: StudioColors.elevatedHigh,
                  borderRadius: BorderRadius.circular(StudioRadius.control),
                ),
                child: const Icon(Icons.bookmark_outline,
                    size: 18, color: StudioColors.textPrimary),
              ),
              title: Text(look.name),
              subtitle: const Text('Tap to apply to the selected clip'),
              onTap: enabled ? () => _applySavedLook(look) : null,
              trailing: PopupMenuButton<String>(
                tooltip: 'Look options: ${look.name}',
                onSelected: (action) {
                  if (action == 'delete') {
                    _deleteSavedLook(look);
                  } else {
                    _exportLook(look);
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                      value: 'export', child: Text('Export recipe')),
                  const PopupMenuItem(
                      value: 'delete', child: Text('Delete look')),
                ],
              ),
            ),
        ],
      );

  // ── Building blocks ──────────────────────────────────────────────────

  Widget _libraryGrid({required List<Widget> children}) => LayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.maxWidth >= 620
              ? 4
              : constraints.maxWidth < 330
                  ? 2
                  : 3;
          return GridView.count(
            crossAxisCount: columns,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: StudioSpace.x1,
            crossAxisSpacing: StudioSpace.x1,
            childAspectRatio: 0.90,
            children: children,
          );
        },
      );

  Widget _libraryTile({
    required String label,
    required String caption,
    required IconData icon,
    required bool enabled,
    required VoidCallback onTap,
    Key? key,
    bool selected = false,

    /// Graded frame rendered by the native pipeline for this exact tile.
    Uint8List? artwork,
    bool favorite = false,
    VoidCallback? onFavorite,
    VoidCallback? onAdd,
    String? addTooltip,
  }) {
    final thumbnail = _clipThumbnailPath;
    final placeholder = Center(
      child: DecoratedBox(
        decoration: const BoxDecoration(
            shape: BoxShape.circle, color: StudioColors.surface),
        child: Padding(
            padding: const EdgeInsets.all(9),
            child: Icon(icon, size: 22, color: StudioColors.textPrimary)),
      ),
    );
    final preview = switch ((artwork, thumbnail)) {
      (final Uint8List pixels, _) => Image.memory(
          pixels,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => placeholder,
        ),
      (_, final String path) => Image.file(
          File(path),
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => placeholder,
        ),
      _ => placeholder,
    };
    return StudioPressable(
      key: key,
      semanticLabel: '$label. $caption',
      onTap: enabled ? onTap : null,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: selected ? StudioColors.elevatedHigh : StudioColors.surface,
          borderRadius: BorderRadius.circular(StudioRadius.control),
          border: Border.all(
            color: selected ? StudioColors.textPrimary : Colors.transparent,
            width: selected ? 2 : 1,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Column(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: ColoredBox(
                    color: StudioColors.elevated,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        preview,
                        if (selected)
                          const Positioned(
                            left: 5,
                            top: 5,
                            child: Icon(Icons.check_circle,
                                size: 19, color: StudioColors.textPrimary),
                          ),
                        if (onFavorite != null)
                          Positioned(
                            top: 0,
                            right: 0,
                            child: IconButton(
                              tooltip: favorite
                                  ? 'Remove $label from favourites'
                                  : 'Add $label to favourites',
                              onPressed: onFavorite,
                              constraints: const BoxConstraints.tightFor(
                                  width: 34, height: 34),
                              padding: EdgeInsets.zero,
                              iconSize: 16,
                              style: IconButton.styleFrom(
                                backgroundColor: Colors.black54,
                                foregroundColor: favorite
                                    ? StudioColors.textPrimary
                                    : StudioColors.textPrimary,
                              ),
                              icon: Icon(favorite
                                  ? Icons.bookmark
                                  : Icons.bookmark_border_rounded),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              SizedBox(
                height: 32,
                child: Padding(
                  padding: const EdgeInsets.only(left: 5),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: 'Inter',
                            fontSize: 12.5,
                            letterSpacing: -0.15,
                            fontWeight: FontWeight.w600,
                            color: StudioColors.textPrimary,
                          ),
                        ),
                      ),
                      if (onAdd != null)
                        IconButton(
                          tooltip: addTooltip ?? 'Add $label',
                          onPressed: enabled ? onAdd : null,
                          constraints: const BoxConstraints.tightFor(
                              width: 32, height: 32),
                          padding: EdgeInsets.zero,
                          icon: const Icon(Icons.add, size: 17),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Category strip plus a complete category menu.
  ///
  /// The chips scroll horizontally to keep the grid high on small phones;
  /// the menu next to them lists every collection, so no category depends on
  /// horizontal discovery alone.
  Widget _categoryChips({
    required List<String> categories,
    required String selection,
    required ValueChanged<String> onChanged,
    required String menuLabel,
  }) =>
      SizedBox(
        height: 32,
        child: Row(
          children: [
            Expanded(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                // Leave a gap so the last chip is not flush against the
                // category menu button.
                padding: const EdgeInsets.only(right: 6),
                itemCount: categories.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (context, index) {
                  final category = categories[index];
                  final selected = selection == category;
                  return StudioPressable(
                    borderRadius: 4,
                    onTap: () => onChanged(category),
                    child: AnimatedContainer(
                      duration: StudioMotion.fast,
                      curve: StudioMotion.snappy,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        border: Border(
                            bottom: BorderSide(
                          color: selected
                              ? StudioColors.textPrimary
                              : Colors.transparent,
                          width: 2,
                        )),
                      ),
                      child: Text(
                        category,
                        style: TextStyle(
                          fontFamily: 'Inter',
                          fontSize: 12,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected
                              ? StudioColors.textPrimary
                              : StudioColors.textSecondary,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            SizedBox(
              width: 32,
              height: 32,
              // A `child` (not `icon`) avoids PopupMenuButton's 48 px IconButton
              // minimum, which used to clip the icon inside this 32 px row.
              child: PopupMenuButton<String>(
                tooltip: menuLabel,
                initialValue: selection,
                onSelected: onChanged,
                itemBuilder: (_) => [
                  for (final category in categories)
                    PopupMenuItem(value: category, child: Text(category)),
                ],
                child: const Icon(Icons.tune_rounded, size: 18),
                padding: EdgeInsets.zero,
              ),
            ),
          ],
        ),
      );

  Widget _effectRow(EffectInfo effect, bool enabled, String? clipId,
      {bool focused = false}) {
    final parameters = effect.parameters
        .where((p) =>
            !p.name.startsWith('__') &&
            p.value.isFinite &&
            p.minValue.isFinite &&
            p.maxValue.isFinite &&
            p.maxValue > p.minValue)
        .toList();
    return Container(
      margin: const EdgeInsets.only(bottom: StudioSpace.x2),
      padding: const EdgeInsets.fromLTRB(
          StudioSpace.x3, StudioSpace.x2, StudioSpace.x2, StudioSpace.x2),
      decoration: BoxDecoration(
        color: StudioColors.elevated,
        borderRadius: BorderRadius.circular(StudioRadius.card),
        border: Border.all(
            color: focused ? StudioColors.textSecondary : Colors.transparent),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  effect.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
              Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: effect.enabled,
                  onChanged: enabled
                      ? (_) => _mutateEffect(
                          clipId, (editor) => editor.toggleEffect(effect.id))
                      : null,
                ),
              ),
              StudioTapTarget(
                label: 'Remove ${effect.name}',
                onTap: enabled
                    ? () => _mutateEffect(
                        clipId, (editor) => editor.removeEffect(effect.id))
                    : null,
                child: const Icon(Icons.close, size: 18),
              ),
            ],
          ),
          if (parameters.isEmpty)
            const Text('This adjustment has no numeric controls.',
                style:
                    TextStyle(fontSize: 11, color: StudioColors.textTertiary)),
          for (final p in parameters) _parameterRow(effect, p, enabled, clipId),
        ],
      ),
    );
  }

  Widget _parameterRow(
      EffectInfo effect, EffectParameterInfo p, bool enabled, String? clipId) {
    final key = '${effect.id}-${p.name}';
    final value = (_draftValues[key] ?? p.value).clamp(p.minValue, p.maxValue);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(p.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 11.5, color: StudioColors.textSecondary)),
            ),
            Text(
              value.toStringAsFixed(2),
              style: const TextStyle(
                fontSize: 11.5,
                fontFeatures: StudioText.tabular,
                color: StudioColors.textPrimary,
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 2.5,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
          ),
          child: Slider(
            key: ValueKey('adjustment-$key'),
            value: value,
            min: p.minValue,
            max: p.maxValue,
            onChanged: enabled && effect.enabled
                ? (next) {
                    if (_sameClip(clipId)) {
                      setState(() => _draftValues[key] = next);
                    }
                  }
                : null,
            onChangeEnd: enabled && effect.enabled
                ? (next) => _mutateEffect(
                    clipId,
                    (editor) =>
                        editor.setEffectParameter(effect.id, p.name, next))
                : null,
          ),
        ),
      ],
    );
  }

  /// Compact applied-look summary with intensity, shown under the library so
  /// the selected effect and its strength stay adjacent to the tiles.
  Widget _buildBottomBar(bool enabled, bool supports, String? clipId) {
    final lookId = _lookId;
    if (!supports) return const SizedBox.shrink();
    if (_tab == 0 && lookId != null) {
      final look = _looks.where((l) => l.id == lookId).firstOrNull;
      return Container(
        padding: const EdgeInsets.fromLTRB(
            StudioSpace.x3, StudioSpace.x2, StudioSpace.x3, StudioSpace.x2),
        decoration: const BoxDecoration(
          color: StudioColors.surface,
          border: Border(top: BorderSide(color: StudioColors.hairline)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Text('Intensity',
                    style:
                        TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                const SizedBox(width: StudioSpace.x2),
                Expanded(
                  child: Text(
                    look?.name ?? lookId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 11, color: StudioColors.textSecondary),
                  ),
                ),
                Text(
                  '${(_intensity * 100).round()}%',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    fontFeatures: StudioText.tabular,
                  ),
                ),
                Transform.scale(
                  scale: 0.8,
                  child: Switch(
                    value: _lookEnabled,
                    onChanged: enabled
                        ? (value) => _applyLook(lookId, enabled: value)
                        : null,
                  ),
                ),
              ],
            ),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              ),
              child: Slider(
                value: _intensity,
                onChanged: enabled
                    ? (value) {
                        if (_sameClip(clipId)) {
                          setState(() => _intensity = value);
                        }
                      }
                    : null,
                onChangeEnd: enabled
                    ? (value) => _applyLook(lookId,
                        intensity: value, enabled: _lookEnabled)
                    : null,
              ),
            ),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: StudioSpace.x2,
              children: [
                if (clipId != null)
                  IconButton(
                    tooltip: 'Compare effects',
                    icon: const Icon(Icons.compare_rounded, size: 20),
                    onPressed: enabled ? () => _compare(clipId) : null,
                  ),
                TextButton.icon(
                  onPressed: enabled ? () => _applyLook('') : null,
                  icon: const Icon(Icons.close, size: 15),
                  label: const Text('Remove look'),
                ),
                TextButton.icon(
                  onPressed:
                      enabled && _effects.isNotEmpty ? _toggleAllEffects : null,
                  icon: Icon(
                    _bypassed
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 15,
                  ),
                  label: Text(_bypassed ? 'Restore' : 'Bypass'),
                ),
              ],
            ),
          ],
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Future<void> _toggleAllEffects() async {
    final clipId = ref.read(editorProvider).selectedClipId;
    final restore = _bypassed;
    _bypassed = !_bypassed;
    for (final effect in List<EffectInfo>.from(_effects)) {
      final wantEnabled = restore;
      if (effect.enabled == wantEnabled) continue;
      await _mutateEffect(clipId, (editor) => editor.toggleEffect(effect.id));
    }
  }

  Widget _selectionHint() => Padding(
        padding: const EdgeInsets.only(bottom: StudioSpace.x3),
        child: Row(
          children: [
            const Icon(Icons.info_outline,
                size: 15, color: StudioColors.textSecondary),
            const SizedBox(width: StudioSpace.x2),
            Expanded(
              child: Text(
                'Move the playhead over a video clip — effects apply to the '
                'clip under the playhead automatically.',
                style: const TextStyle(
                    fontSize: 11.5, color: StudioColors.textSecondary),
              ),
            ),
          ],
        ),
      );

  Widget _emptyHint(String message) => Padding(
        padding: const EdgeInsets.symmetric(vertical: StudioSpace.x6),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style:
              const TextStyle(fontSize: 12, color: StudioColors.textSecondary),
        ),
      );

  IconData _effectIcon(String key) {
    switch (key) {
      case 'brightness':
        return Icons.brightness_6;
      case 'contrast':
        return Icons.contrast;
      case 'saturation':
        return Icons.palette_outlined;
      case 'hue':
        return Icons.color_lens_outlined;
      case 'blur':
        return Icons.blur_on;
      case 'sharpen':
        return Icons.details;
      case 'grayscale':
        return Icons.filter_b_and_w;
      case 'sepia':
        return Icons.filter_vintage;
      case 'invert':
        return Icons.invert_colors;
      case 'vignette':
        return Icons.vignette;
      case 'temperature':
        return Icons.thermostat;
      case 'film_grain':
        return Icons.grain;
      case 'halation':
        return Icons.flare;
      case 'chromatic_aberration':
        return Icons.blur_circular;
      case 'vhs':
        return Icons.videocam_outlined;
      case 'light_leak':
        return Icons.wb_sunny_outlined;
      case 'duotone':
        return Icons.tonality;
      case 'bleach_bypass':
        return Icons.auto_awesome;
      case 'tilt_shift':
        return Icons.center_focus_strong;
      case 'glitch':
        return Icons.broken_image_outlined;
      case 'posterize':
        return Icons.layers_outlined;
      case 'solarize':
        return Icons.brightness_high_outlined;
      case 'pixelate':
        return Icons.grid_view;
      default:
        return Icons.auto_fix_high;
    }
  }
}

class _FxAudition extends StatefulWidget {
  const _FxAudition(
      {required this.filter,
      required this.clip,
      required this.timeMs,
      this.initial});
  final FilterTypeInfo filter;
  final ClipModel clip;
  final int timeMs;
  final Uint8List? initial;

  @override
  State<_FxAudition> createState() => _FxAuditionState();
}

class _FxAuditionState extends State<_FxAudition> {
  double amount = .75;
  late int time;
  Uint8List? frame, before;
  bool comparing = false, failed = false, rendering = false;
  Timer? debounce;
  int generation = 0;
  bool get motion => widget.filter.category == 'Animation';
  int get last =>
      widget.clip.startMs + (widget.clip.durationMs - 1).clamp(0, 1 << 50);

  @override
  void initState() {
    super.initState();
    final start = widget.clip.startMs;
    time = motion
        ? start + ((last - start) * .35).round()
        : widget.timeMs.clamp(start, last);
    frame = widget.initial;
    _render();
  }

  void _schedule() {
    generation++;
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 130), _render);
  }

  Future<void> _render() async {
    if (rendering || !mounted) return;
    rendering = true;
    final request = generation;
    final stamp = BigInt.from(time);
    try {
      final api = EngineService.instance.api;
      final result = await api.renderEffectPreview(
          clipId: widget.clip.id,
          effectName: widget.filter.displayName,
          intensity: amount,
          timeMs: stamp,
          maxWidth: 720);
      if (!mounted || request != generation) return;
      setState(() {
        frame = result;
        failed = false;
      });
      if (before == null) {
        final base = await api.getFramePreview(timeMs: stamp);
        if (mounted && request == generation) setState(() => before = base);
      }
    } catch (_) {
      if (mounted && request == generation) setState(() => failed = true);
    } finally {
      rendering = false;
      if (mounted && request != generation) _schedule();
    }
  }

  @override
  void dispose() {
    debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final display = comparing ? before : frame;
    return SafeArea(
        child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Expanded(
              child: Text(widget.filter.displayName,
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w600))),
          const CloseButton(),
        ]),
        if (widget.filter.description.isNotEmpty)
          Align(
              alignment: Alignment.centerLeft,
              child: Text(widget.filter.description)),
        const SizedBox(height: 12),
        ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: ColoredBox(
                color: Colors.black,
                child: SizedBox(
                    width: double.infinity,
                    height: MediaQuery.sizeOf(context).height * .34,
                    child: display == null
                        ? Center(
                            child: failed
                                ? const Text('Preview unavailable')
                                : const CircularProgressIndicator())
                        : Image.memory(display,
                            gaplessPlayback: true,
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => const Center(
                                child: Text('Preview unavailable')))))),
        if (failed && display != null) const Text('Preview could not refresh'),
        if (motion && last > widget.clip.startMs)
          Row(children: [
            const Text('Scrub'),
            Expanded(
                child: Slider(
                    min: widget.clip.startMs.toDouble(),
                    max: last.toDouble(),
                    value: time.toDouble(),
                    onChanged: (value) {
                      setState(() {
                        time = value.round();
                        before = null;
                      });
                      _schedule();
                    })),
            Text(
                '${((time - widget.clip.startMs) / 1000).toStringAsFixed(2)} s'),
          ]),
        if (widget.filter.parameters.isNotEmpty &&
            widget.filter.icon != 'chroma_key')
          Row(children: [
            const Text('Strength'),
            Expanded(
                child: Slider(
                    value: amount,
                    min: .01,
                    divisions: 99,
                    onChanged: (value) {
                      setState(() => amount = value);
                      _schedule();
                    })),
            Text('${(amount * 100).round()}%'),
          ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
              child: Listener(
            onPointerDown: (_) => setState(() => comparing = before != null),
            onPointerUp: (_) => setState(() => comparing = false),
            onPointerCancel: (_) => setState(() => comparing = false),
            child: OutlinedButton(
                onPressed: before == null ? null : () {},
                child: Text(comparing ? 'Before' : 'Hold to compare')),
          )),
          const SizedBox(width: 12),
          Expanded(
              child: FilledButton(
                  onPressed: () => Navigator.pop(context, amount),
                  child: const Text('Apply effect'))),
        ]),
      ]),
    ));
  }
}
