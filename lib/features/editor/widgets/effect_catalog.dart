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

/// Effects Studio — library first, controls second (master plan §4.4.F).
///
/// The previous implementation opened onto an intensity slider with no
/// visible library. This opens onto a populated visual grid of real looks and
/// native filters for the selected clip, keeps search one tap away, and only
/// reveals precision controls once something is applied. The library, the
/// stack, the saved looks and every native call are unchanged underneath.
const _kEffectCategories = [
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

/// Convenience so call sites can keep the historical name.
typedef EffectStudio = EffectCatalog;

class EffectCatalog extends ConsumerStatefulWidget {
  const EffectCatalog({this.keyboardFocusedLayout = false, super.key});

  /// The editor gives search the workspace above an open soft keyboard.
  final bool keyboardFocusedLayout;
  @override
  ConsumerState<EffectCatalog> createState() => _EffectCatalogState();
}

class _EffectCatalogState extends ConsumerState<EffectCatalog> {
  final _draftValues = <String, double>{};
  final _thumbnails = <String, Uint8List>{};
  final _thumbFailures = <String>{};
  String? _thumbnailClipId;
  int _thumbnailGeneration = 0;
  List<FilterTypeInfo> _filters = [];
  List<FilterPresetInfo> _looks = [];
  List<EffectInfo> _effects = [];
  List<UserLook> _myLooks = [];
  final _searchController = TextEditingController();
  String _query = '';
  String _category = 'All';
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
    _loadPreferences();
    _loadCatalog();
    _loadMyLooks();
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

  bool get _canEdit {
    final state = ref.read(editorProvider);
    return !_busy &&
        !state.isImporting &&
        !state.isExporting &&
        _isVisualClip(state.selectedClipId, ref.read(currentProjectProvider));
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

  Future<void> _addFilter(FilterTypeInfo filter) async {
    if (!_canEdit) return;
    final clipId = ref.read(editorProvider).selectedClipId;
    setState(() => _busy = true);
    try {
      final id = await ref.read(editorProvider.notifier).addEffect(filter.name);
      if (!mounted || !_sameClip(clipId)) return;
      if (id == null) {
        _message(
            ref.read(editorProvider).lastError ?? 'Could not add adjustment');
      } else {
        _rememberFilter(filter.name);
        setState(() => _focusedEffectId = id);
        await _loadEffects();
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
      if (query.isEmpty && _category != 'All' && filter.category != _category) {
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
    if (query.isEmpty) return filtered.toList();
    return filtered
        .where((look) =>
            look.name.toLowerCase().contains(query) ||
            look.description.toLowerCase().contains(query))
        .toList();
  }

  /// Real frame of the selected clip, used as the library tile artwork.
  /// It is the clip's own thumbnail, never a stock image implying that an
  /// effect has been rendered; the true graded frame is the canvas preview.
  /// Renders the library artwork through the native grade for the selected
  /// clip. Runs once per clip; each tile updates as its frame arrives and a
  /// failed grade simply keeps the ungraded fallback.
  void _primeThumbnails() {
    final clipId = ref.read(editorProvider).selectedClipId;
    if (clipId == null) return;
    if (_thumbnailClipId != clipId) {
      _thumbnailClipId = clipId;
      _thumbnails.clear();
      _thumbFailures.clear();
    }
    final generation = ++_thumbnailGeneration;
    final timeMs = ref.read(editorProvider).currentTimeMs;
    unawaited(_primeLookThumbnails(clipId, generation, timeMs));
    unawaited(_primeFilterThumbnails(clipId, generation, timeMs));
  }

  Future<void> _primeLookThumbnails(
    String clipId,
    int generation,
    int timeMs,
  ) async {
    for (final look in _looks) {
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
    int timeMs,
  ) async {
    for (final filter in _filters) {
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
    final supports =
        _isVisualClip(state.selectedClipId, ref.watch(currentProjectProvider));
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
    ref.listen(editorProvider.select((state) => state.renderRevision), (_, __) {
      _loadEffects();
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
    if (_error != null) return _buildError();

    return LayoutBuilder(builder: (context, constraints) {
      final inlineControls = constraints.maxHeight < 340;
      final searchingWithKeyboard = _searching &&
          (widget.keyboardFocusedLayout || constraints.maxHeight < 220);
      final clipId = state.selectedClipId;
      final showControls =
          !_searching || (_query.isEmpty && !searchingWithKeyboard);
      return Material(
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
                      child: StudioSegmented(
                        semanticLabel: 'Effect library sections',
                        items: const ['Looks', 'Visual FX', 'Stack', 'Saved'],
                        index: _tab,
                        onChanged: (index) => setState(() => _tab = index),
                      ),
                    ),
                    const SizedBox(width: 4),
                    StudioTapTarget(
                      label: _searching ? 'Close search' : 'Search effects',
                      onTap: _toggleSearch,
                      child: Icon(
                        _searching ? Icons.close : Icons.search,
                        size: 20,
                        color: _searching
                            ? StudioColors.blue
                            : StudioColors.textSecondary,
                      ),
                    ),
                    StudioTapTarget(
                      label: _favoritesOnly ? 'Show all' : 'Show favourites',
                      onTap: () =>
                          setState(() => _favoritesOnly = !_favoritesOnly),
                      child: Icon(
                        _favoritesOnly ? Icons.star : Icons.star_border,
                        size: 20,
                        color: _favoritesOnly
                            ? StudioColors.warning
                            : StudioColors.textSecondary,
                      ),
                    ),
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
                      borderRadius: BorderRadius.circular(StudioRadius.control),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onChanged: (value) => setState(() => _query = value),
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
            if (!inlineControls && showControls)
              _buildBottomBar(enabled, supports, clipId),
          ],
        ),
      );
    });
  }

  void _toggleSearch() {
    if (_searching) FocusScope.of(context).unfocus();
    setState(() {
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
                color: StudioColors.warning, size: 28),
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
                ? 'No favourite looks yet. Tap the star on a look to pin it here.'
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
    final manual =
        _effects.where((effect) => !effect.id.startsWith('look:')).toList();
    final visible = _visibleFilters;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
          StudioSpace.x3, 0, StudioSpace.x3, StudioSpace.x4),
      children: [
        if (!supports) _selectionHint(),
        _categoryChips(),
        const SizedBox(height: StudioSpace.x2),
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
                  onTap: () => _addFilter(filter),
                ),
            ],
          ),
        if (manual.isNotEmpty) ...[
          const SizedBox(height: StudioSpace.x4),
          Text('ON THIS CLIP', style: StudioText.sectionLabel),
          const SizedBox(height: StudioSpace.x2),
          for (final effect in manual)
            _effectRow(effect, enabled, clipId,
                focused: effect.id == _focusedEffectId),
        ],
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
                    onPressed: enabled ? () => _addFilter(filter) : null,
                  ),
            ],
          ),
        ],
      ],
    );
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
              onPressed: () => setState(() => _tab = 0),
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
              onPressed: enabled ? () => setState(() => _tab = 0) : null,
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
                style:
                    const TextStyle(color: StudioColors.warning, fontSize: 12)),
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
                  color: StudioColors.blueSoft,
                  borderRadius: BorderRadius.circular(StudioRadius.control),
                ),
                child: const Icon(Icons.bookmark_outline,
                    size: 18, color: StudioColors.blue),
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
            mainAxisSpacing: StudioSpace.x3,
            crossAxisSpacing: StudioSpace.x3,
            childAspectRatio: 1.12,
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
    return StudioPressable(
      key: key,
      enabled: enabled,
      scale: 0.94,
      semanticLabel: '$label. $caption',
      onTap: enabled ? onTap : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(StudioRadius.control),
                  child: Container(
                    decoration: BoxDecoration(
                      color: StudioColors.elevated,
                      border: Border.all(
                        color: selected
                            ? StudioColors.blue
                            : StudioColors.hairline,
                        width: selected ? 1.6 : 1,
                      ),
                      borderRadius: BorderRadius.circular(StudioRadius.control),
                    ),
                    // The grade the user is browsing, rendered by the same
                    // native effect definitions that apply it. Without a
                    // render the tile falls back to the ungraded clip frame,
                    // never a stand-in image.
                    child: artwork != null
                        ? Image.memory(
                            artwork,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                            errorBuilder: (_, __, ___) => Center(
                              child: Icon(icon,
                                  size: 24, color: StudioColors.textSecondary),
                            ),
                          )
                        : thumbnail == null
                            ? Center(
                                child: Icon(icon,
                                    size: 24,
                                    color: StudioColors.textSecondary),
                              )
                            : Image.file(
                                File(thumbnail),
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Center(
                                  child: Icon(icon,
                                      size: 24,
                                      color: StudioColors.textSecondary),
                                ),
                              ),
                  ),
                ),
                Positioned(
                  left: 6,
                  bottom: 6,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.62),
                      borderRadius: BorderRadius.circular(StudioRadius.capsule),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, size: 10, color: StudioColors.textPrimary),
                        if (onAdd == null) const SizedBox(width: 4),
                      ],
                    ),
                  ),
                ),
                if (selected)
                  const Positioned(
                    left: 6,
                    top: 6,
                    child: Icon(Icons.check_circle,
                        size: 16, color: StudioColors.blue),
                  ),
                if (onFavorite != null)
                  Positioned(
                    right: 0,
                    top: 0,
                    child: Semantics(
                      button: true,
                      label: favorite
                          ? 'Remove $label from favourites'
                          : 'Add $label to favourites',
                      child: InkResponse(
                        onTap: onFavorite,
                        radius: 20,
                        child: SizedBox(
                          width: 32,
                          height: 32,
                          child: Icon(
                            favorite ? Icons.star : Icons.star_border,
                            size: 15,
                            color: favorite
                                ? StudioColors.warning
                                : Colors.white70,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (onAdd != null)
                  Positioned(
                    right: 4,
                    bottom: 4,
                    child: Tooltip(
                      message: addTooltip ?? 'Add $label',
                      child: Semantics(
                        button: true,
                        label: addTooltip ?? 'Add $label',
                        child: InkResponse(
                          onTap: enabled ? onAdd : null,
                          radius: 18,
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: const BoxDecoration(
                              color: StudioColors.blue,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.add,
                                size: 16, color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: StudioColors.textPrimary,
            ),
          ),
          Text(
            caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style:
                const TextStyle(fontSize: 10, color: StudioColors.textTertiary),
          ),
        ],
      ),
    );
  }

  /// Category strip plus a complete category menu.
  ///
  /// The chips scroll horizontally to keep the grid high on small phones;
  /// the menu next to them lists every collection, so no category depends on
  /// horizontal discovery alone.
  Widget _categoryChips() => SizedBox(
        height: 32,
        child: Row(
          children: [
            Expanded(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                // Leave a gap so the last chip is not flush against the
                // category menu button.
                padding: const EdgeInsets.only(right: 6),
                itemCount: _kEffectCategories.length + 1,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (context, index) {
                  final category =
                      index == 0 ? 'All' : _kEffectCategories[index - 1];
                  final selected = _category == category;
                  return StudioPressable(
                    borderRadius: StudioRadius.capsule,
                    onTap: () => setState(() => _category = category),
                    child: AnimatedContainer(
                      duration: StudioMotion.fast,
                      curve: StudioMotion.snappy,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: selected
                            ? StudioColors.blueSoft
                            : StudioColors.elevated,
                        borderRadius:
                            BorderRadius.circular(StudioRadius.capsule),
                        border: Border.all(
                          color: selected
                              ? StudioColors.blueBorder
                              : Colors.transparent,
                        ),
                      ),
                      child: Text(
                        category,
                        style: TextStyle(
                          fontFamily: 'Inter',
                          fontSize: 11.5,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected
                              ? StudioColors.blue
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
                tooltip: 'All categories',
                initialValue: _category,
                onSelected: (value) => setState(() => _category = value),
                itemBuilder: (_) => [
                  for (final category in ['All', ..._kEffectCategories])
                    PopupMenuItem(value: category, child: Text(category)),
                ],
                child: const Icon(Icons.segment, size: 18),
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
            color: focused ? StudioColors.blueBorder : StudioColors.hairline),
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
                'Select a photo or video clip on an unlocked video track to '
                'use looks and adjustments.',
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
      default:
        return Icons.auto_fix_high;
    }
  }
}
