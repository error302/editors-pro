import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/user_look_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/project_model.dart';
import '../../../src/rust/api/bridge_api.dart';
import '../../projects/providers/project_provider.dart';
import '../providers/editor_provider.dart';

/// Categories shown as filter chips, in display order. "All" is implicit.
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

/// Native looks, adjustment controls and reusable recipes share the preview dock.
class EffectCatalog extends ConsumerStatefulWidget {
  const EffectCatalog({super.key});
  @override
  ConsumerState<EffectCatalog> createState() => _EffectCatalogState();
}

class _EffectCatalogState extends ConsumerState<EffectCatalog> {
  final _adjustmentsScroll = ScrollController();
  final _draftValues = <String, double>{};
  List<FilterTypeInfo> _filters = [];
  List<FilterPresetInfo> _looks = [];
  List<EffectInfo> _effects = [];
  List<UserLook> _myLooks = [];
  final _searchController = TextEditingController();
  String _query = '';
  String _category = 'All';
  bool _favoritesOnly = false;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String? _libraryError;
  String? _lookId;
  String? _focusedEffectId;
  double _intensity = 1;
  bool _lookEnabled = true;
  int _effectRequest = 0;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
    _loadMyLooks();
  }

  @override
  void dispose() {
    _adjustmentsScroll.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadCatalog() async {
    setState(() { _loading = true; _error = null; });
    try {
      final editor = ref.read(editorProvider.notifier);
      final filters = await editor.getFilterCatalog();
      final looks = await editor.getFilterPresets();
      if (filters.isEmpty || looks.isEmpty) throw StateError('The engine returned an empty catalog');
      if (!mounted) return;
      setState(() { _filters = filters; _looks = looks; _loading = false; });
      await _loadEffects();
    } catch (error) {
      if (mounted) setState(() { _error = 'Effects unavailable: $error'; _loading = false; });
    }
  }

  Future<void> _loadMyLooks() async {
    try {
      final looks = await ref.read(userLookServiceProvider).load();
      if (mounted) setState(() { _myLooks = looks; _libraryError = null; });
    } catch (error) {
      if (mounted) setState(() => _libraryError = 'Could not load saved looks: $error');
    }
  }

  Future<void> _loadEffects() async {
    final request = ++_effectRequest;
    final clipId = ref.read(editorProvider).selectedClipId;
    try {
      final effects = await ref.read(editorProvider.notifier).getSelectedClipEffects();
      if (!mounted || request != _effectRequest || !_sameClip(clipId)) return;
      EffectInfo? look;
      for (final effect in effects) {
        if (effect.id.startsWith('look:')) { look = effect; break; }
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
      setState(() { _effects = []; _lookId = null; _draftValues.clear(); });
    }
  }

  bool _sameClip(String? clipId) => clipId == ref.read(editorProvider).selectedClipId;

  bool _isVisualClip(String? clipId, ProjectModel? project) {
    if (clipId == null || project == null) return false;
    return project.tracks.any((track) => track.trackType == TrackType.video &&
      !track.locked && track.clips.any((clip) => clip.id == clipId && !clip.locked));
  }

  bool get _canEdit {
    final state = ref.read(editorProvider);
    return !_busy && !state.isImporting && !state.isExporting &&
      _isVisualClip(state.selectedClipId, ref.read(currentProjectProvider));
  }

  void _message(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _applyLook(String id, {double? intensity, bool? enabled}) async {
    if (!_canEdit) return;
    final clipId = ref.read(editorProvider).selectedClipId;
    setState(() => _busy = true);
    try {
      final success = await ref.read(editorProvider.notifier).setFilterLook(id,
        intensity: intensity ?? _intensity, enabled: enabled ?? true);
      if (!mounted) return;
      if (!success && _sameClip(clipId)) _message(ref.read(editorProvider).lastError ?? 'Could not apply look');
      await _loadEffects();
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _addFilter(FilterTypeInfo filter) async {
    if (!_canEdit) return;
    final clipId = ref.read(editorProvider).selectedClipId;
    setState(() => _busy = true);
    try {
      final id = await ref.read(editorProvider.notifier).addEffect(filter.name);
      if (!mounted || !_sameClip(clipId)) return;
      if (id == null) {
        _message(ref.read(editorProvider).lastError ?? 'Could not add adjustment');
      } else {
        setState(() => _focusedEffectId = id);
        await _loadEffects();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _adjustmentsScroll.hasClients) _adjustmentsScroll.jumpTo(0);
        });
      }
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _mutateEffect(String? clipId, Future<bool> Function(EditorNotifier) mutate) async {
    if (!_canEdit || !_sameClip(clipId)) return;
    setState(() => _busy = true);
    try {
      final success = await mutate(ref.read(editorProvider.notifier));
      if (!mounted || !_sameClip(clipId)) return;
      if (!success) _message(ref.read(editorProvider).lastError ?? 'Could not update adjustment');
      await _loadEffects();
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _saveCurrentLook() async {
    if (!_canEdit) return;
    final clipId = ref.read(editorProvider).selectedClipId;
    var draft = '';
    final name = await showDialog<String>(context: context, builder: (context) => AlertDialog(
      title: const Text('Save look'),
      content: SingleChildScrollView(child: TextField(key: const ValueKey('look-name'),
        autofocus: true, maxLength: 80, onChanged: (value) => draft = value,
        decoration: const InputDecoration(labelText: 'Name'),
        onSubmitted: (value) { if (value.trim().isNotEmpty) Navigator.pop(context, value.trim()); })),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(onPressed: () { if (draft.trim().isNotEmpty) Navigator.pop(context, draft.trim()); }, child: const Text('Save')),
      ],
    ));
    if (!mounted || name == null) return;
    if (!_sameClip(clipId) || !_canEdit) { _message('Select the original clip to save its look'); return; }
    setState(() => _busy = true);
    try {
      final effects = await ref.read(editorProvider.notifier).getSelectedClipEffects();
      if (!mounted || !_sameClip(clipId)) return;
      await ref.read(userLookServiceProvider).save(name: name, effects: effects);
      await _loadMyLooks();
      _message('Look saved on this device');
    } catch (error) { _message('Could not save look: $error'); }
    finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _applySavedLook(UserLook look) async {
    if (!_canEdit) return;
    final clipId = ref.read(editorProvider).selectedClipId;
    setState(() => _busy = true);
    try {
      final success = await ref.read(editorProvider.notifier).applyUserLook(look.recipeJson);
      if (!mounted || !_sameClip(clipId)) return;
      if (!success) _message(ref.read(editorProvider).lastError ?? 'Could not apply saved look');
      await _loadEffects();
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _deleteSavedLook(UserLook look) async {
    try {
      await ref.read(userLookServiceProvider).delete(look.id);
      await _loadMyLooks();
    } catch (error) { _message('Could not delete look: $error'); }
  }

  Future<void> _importLook() async {
    var draft = '';
    final recipe = await showDialog<String>(context: context, builder: (context) => AlertDialog(
      title: const Text('Import look'),
      content: SizedBox(width: 440, child: SingleChildScrollView(child: TextField(
        key: const ValueKey('import-look-json'), onChanged: (value) => draft = value, minLines: 3, maxLines: 8,
        decoration: const InputDecoration(labelText: 'Paste a look recipe (JSON)')))),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(context, draft), child: const Text('Import'))],
    ));
    if (!mounted || recipe == null) return;
    try {
      await ref.read(userLookServiceProvider).importLook(recipe);
      await _loadMyLooks();
      _message('Look imported on this device');
    } catch (error) { _message('Could not import look: $error'); }
  }

  Future<void> _exportLook(UserLook look) async {
    final recipe = ref.read(userLookServiceProvider).exportLook(look);
    await showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: Text('Export ${look.name}'),
      content: SizedBox(width: 440, child: SingleChildScrollView(child: SelectableText(recipe))),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        TextButton(onPressed: () async {
          await Clipboard.setData(ClipboardData(text: recipe));
          if (context.mounted) Navigator.pop(context);
          _message('Look recipe copied. Share it with another editor to import.');
        }, child: const Text('Copy recipe'))],
    ));
  }

  Widget _selectionNotice(bool supports) => supports ? const SizedBox.shrink() : const Padding(
    padding: EdgeInsets.all(12), child: Text(
      'Select a photo or video clip on an unlocked video track to use looks and adjustments.'));

  /// Filters matching the current search/category/favorites selection.
  List<FilterTypeInfo> get _visibleFilters {
    final query = _query.trim().toLowerCase();
    return _filters.where((filter) {
      if (_favoritesOnly && !_favoriteFilterNames.contains(filter.name)) {
        return false;
      }
      // A search query searches the whole library; the category chip only
      // narrows browsing.
      if (query.isEmpty && _category != 'All' && filter.category != _category) {
        return false;
      }
      if (query.isEmpty) return true;
      return filter.displayName.toLowerCase().contains(query) ||
          filter.category.toLowerCase().contains(query) ||
          filter.parameters.any(
            (p) => p.displayName.toLowerCase().contains(query));
    }).toList();
  }

  /// Looks matching the current search. Favorites/recent are shown separately.
  List<FilterPresetInfo> get _visibleLooks {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return _looks;
    return _looks
        .where((look) =>
            look.name.toLowerCase().contains(query) ||
            look.description.toLowerCase().contains(query))
        .toList();
  }

  // Favorites and recents are session-scoped; persisting them is a follow-up.
  final Set<String> _favoriteFilterNames = {};
  final Set<String> _favoriteLookIds = {};
  final List<String> _recentFilterNames = [];

  void _rememberFilter(String name) {
    _recentFilterNames
      ..remove(name)
      ..insert(0, name);
    if (_recentFilterNames.length > 8) _recentFilterNames.removeLast();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(editorProvider);
    final supports = _isVisualClip(state.selectedClipId, ref.watch(currentProjectProvider));
    final enabled = supports && !_busy && !state.isImporting && !state.isExporting;
    ref.listen(editorProvider.select((state) => state.selectedClipId), (_, __) {
      _focusedEffectId = null;
      _draftValues.clear();
      _loadEffects();
    });
    ref.listen(editorProvider.select((state) => state.renderRevision), (_, __) => _loadEffects());
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return SingleChildScrollView(padding: const EdgeInsets.all(16),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.warning_amber_outlined), const SizedBox(height: 12),
        Text(_error!, textAlign: TextAlign.center), const SizedBox(height: 12),
        OutlinedButton.icon(onPressed: _loadCatalog, icon: const Icon(Icons.refresh), label: const Text('Retry')),
      ]));
    return DefaultTabController(length: 4, child: Column(children: [
      TabBar(isScrollable: true, tabAlignment: TabAlignment.start,
        tabs: const [Tab(text: 'Looks'), Tab(text: 'Visual FX'), Tab(text: 'Stack'), Tab(text: 'My looks')]),
      _buildSearchBar(),
      if (_busy) const LinearProgressIndicator(minHeight: 2),
      Expanded(child: TabBarView(children: [
        _buildLooks(enabled, supports, state.selectedClipId),
        _buildAdjustments(enabled, supports, state.selectedClipId),
        _buildStack(enabled, supports, state.selectedClipId),
        _buildMyLooks(enabled, supports),
      ])),
    ]));
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      child: Row(children: [
        Expanded(
          child: SizedBox(
            height: 38,
            child: TextField(
              key: const ValueKey('effect-search'),
              controller: _searchController,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search effects and looks',
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                      ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
          ),
        ),
        const SizedBox(width: 6),
        IconButton(
          tooltip: _favoritesOnly ? 'Show all effects' : 'Show favorites',
          isSelected: _favoritesOnly,
          onPressed: () => setState(() => _favoritesOnly = !_favoritesOnly),
          icon: Icon(
            _favoritesOnly ? Icons.star : Icons.star_border,
            size: 20,
            color: _favoritesOnly ? AppTheme.warning : AppTheme.textSecondary,
          ),
        ),
      ]),
    );
  }

  Widget _buildCategoryChips() {
    final categories = ['All', ..._kEffectCategories];
    return SizedBox(
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        itemCount: categories.length,
        separatorBuilder: (_, __) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final category = categories[index];
          final selected = _category == category;
          return ChoiceChip(
            label: Text(category, style: const TextStyle(fontSize: 11)),
            selected: selected,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => setState(() => _category = category),
          );
        },
      ),
    );
  }

  Widget _filterTile(FilterTypeInfo filter, bool enabled) {
    final isFavorite = _favoriteFilterNames.contains(filter.name);
    return ListTile(
      key: ValueKey('fx-${filter.name}'),
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      leading: CircleAvatar(
        radius: 15,
        backgroundColor: AppTheme.primary.withValues(alpha: 0.15),
        child: Icon(_effectIcon(filter.icon), size: 16, color: AppTheme.primary),
      ),
      title: Text(filter.displayName, style: const TextStyle(fontSize: 13)),
      subtitle: Text(filter.description, maxLines: 2, overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11)),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          tooltip: isFavorite ? 'Remove favorite' : 'Favorite',
          icon: Icon(isFavorite ? Icons.star : Icons.star_border, size: 18),
          onPressed: () => setState(() {
            if (isFavorite) {
              _favoriteFilterNames.remove(filter.name);
            } else {
              _favoriteFilterNames.add(filter.name);
            }
          }),
        ),
        IconButton(
          tooltip: 'Add ${filter.displayName}',
          icon: const Icon(Icons.add_circle_outline, size: 20),
          onPressed: enabled
              ? () {
                  _rememberFilter(filter.name);
                  _addFilter(filter);
                }
              : null,
        ),
      ]),
    );
  }

  /// Preview tile for the selected clip: shows the live frame, before/after.
  /// Compact summary of the applied look inside the Visual FX tab, so the
  /// intensity/enable controls are always next to a visible effect entry.
  Widget _buildAppliedLookCard(bool enabled, String? clipId) {
    final lookId = _lookId;
    if (lookId == null) return const SizedBox.shrink();
    final look = _looks.where((l) => l.id == lookId).firstOrNull;
    return Card(
      margin: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        child: Row(children: [
          const Icon(Icons.check_circle, size: 16, color: AppTheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text('Look: ${look?.name ?? lookId}',
                style: const TextStyle(fontSize: 12)),
          ),
          Text('${(_intensity * 100).round()}%',
              style: const TextStyle(fontSize: 11)),
          IconButton(
            tooltip: 'Manage look',
            icon: const Icon(Icons.tune, size: 18),
            onPressed: enabled ? () => _applyLook(lookId) : null,
          ),
          IconButton(
            tooltip: 'Reset look',
            icon: const Icon(Icons.close, size: 18),
            onPressed: enabled ? () => _applyLook('') : null,
          ),
        ]),
      ),
    );
  }

  Widget _buildPreviewTile(bool enabled, String? clipId) {
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.surfaceVariant,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(children: [
        const Icon(Icons.movie_filter_outlined, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            _effects.isEmpty
                ? 'Select a clip, then add an effect to preview it.'
                : '${_effects.length} effect${_effects.length == 1 ? '' : 's'} on this clip',
            style: const TextStyle(fontSize: 12),
          ),
        ),
        if (_effects.isNotEmpty)
          TextButton.icon(
            onPressed: enabled ? () => _toggleAllEffects(clipId) : null,
            icon: const Icon(Icons.visibility_off_outlined, size: 15),
            label: const Text('Bypass', style: TextStyle(fontSize: 11)),
          ),
      ]),
    );
  }

  /// Temporarily disables every effect on the clip, or restores them, so the
  /// user can compare before and after.
  bool _bypassed = false;
  Future<void> _toggleAllEffects(String? clipId) async {
    final restore = _bypassed;
    _bypassed = !_bypassed;
    // Toggle only effects whose state differs from the desired state.
    for (final effect in List<EffectInfo>.from(_effects)) {
      final wantEnabled = restore;
      if (effect.enabled == wantEnabled) continue;
      await _mutateEffect(clipId, (editor) => editor.toggleEffect(effect.id));
    }
  }

  Widget _buildStack(bool enabled, bool supports, String? clipId) {
    if (!supports) return _selectionNotice(false);
    if (_effects.isEmpty) {
      return ListView(padding: const EdgeInsets.all(16), children: [
        _selectionNotice(supports),
        const Text('No effects on this clip yet. Add adjustments or a look from the other tabs.',
            style: TextStyle(fontSize: 12)),
      ]);
    }
    return ListView(padding: const EdgeInsets.all(8), children: [
      const Padding(
        padding: EdgeInsets.all(8),
        child: Text('Effect stack', style: TextStyle(fontWeight: FontWeight.w600)),
      ),
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: 8),
        child: Text('Applied top to bottom. Reorder with the arrows.',
            style: TextStyle(fontSize: 11)),
      ),
      ..._effects.map((effect) => _adjustmentCard(effect, enabled, clipId)),
    ]);
  }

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

  Widget _buildLooks(bool enabled, bool supports, String? clipId) {
    final lookId = _lookId;
    return ListView(padding: const EdgeInsets.all(8), children: [
      _selectionNotice(supports),
      if (lookId != null) ...[
        Row(children: [const Expanded(child: Text('Intensity')), Text('${(_intensity * 100).round()}%')]),
        Slider(value: _intensity, min: 0, max: 1,
          onChanged: enabled ? (value) { if (_sameClip(clipId)) setState(() => _intensity = value); } : null,
          onChangeEnd: enabled ? (value) { if (_sameClip(clipId)) _applyLook(lookId, intensity: value, enabled: _lookEnabled); } : null),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Look enabled'), value: _lookEnabled,
          onChanged: enabled ? (value) { if (_sameClip(clipId)) _applyLook(lookId, enabled: value); } : null),
        Align(alignment: Alignment.centerLeft, child: TextButton(
          onPressed: enabled ? () => _applyLook('') : null, child: const Text('Reset look'))),
      ],
      ..._visibleLooks.map((look) {
        final isFavorite = _favoriteLookIds.contains(look.id);
        return Card(
          color: look.id == lookId ? AppTheme.primary.withValues(alpha: 0.14) : AppTheme.surfaceVariant,
          child: ListTile(
            selected: look.id == lookId,
            leading: Icon(look.id == lookId ? Icons.check_circle : Icons.photo_filter_outlined),
            title: Text(look.name),
            subtitle: Text(look.description),
            trailing: IconButton(
              tooltip: isFavorite ? 'Remove favorite' : 'Favorite',
              icon: Icon(isFavorite ? Icons.star : Icons.star_border, size: 18),
              onPressed: () => setState(() {
                if (isFavorite) {
                  _favoriteLookIds.remove(look.id);
                } else {
                  _favoriteLookIds.add(look.id);
                }
              }),
            ),
            onTap: enabled ? () => _applyLook(look.id, intensity: look.id == lookId ? _intensity : 1) : null,
          ),
        );
      }),
    ]);
  }

  Widget _buildAdjustments(bool enabled, bool supports, String? clipId) {
    final manual = _effects.where((effect) => !effect.id.startsWith('look:')).toList();
    manual.sort((a, b) => a.id == _focusedEffectId ? -1 : b.id == _focusedEffectId ? 1 : 0);
    final visible = _visibleFilters;
    final recents = [
      for (final name in _recentFilterNames)
        ..._filters.where((f) => f.name == name),
    ];
    return ListView(controller: _adjustmentsScroll, padding: const EdgeInsets.only(bottom: 8), children: [
      // Keep the catalog entries at the top of the scrollable list so they are
      // immediately discoverable; context and the applied-look summary follow.
      _buildCategoryChips(),
      if (_visibleFilters.isEmpty)
        const Padding(padding: EdgeInsets.all(16), child: Text('No effects match your search.', style: TextStyle(fontSize: 12)))
      else if (_category == 'All')
        for (final category in _kEffectCategories) ...[
          if (visible.any((f) => f.category == category)) ...[
            Padding(padding: const EdgeInsets.fromLTRB(12, 12, 12, 0), child: Text(category, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12))),
            ...visible.where((f) => f.category == category).map((filter) => _filterTile(filter, enabled)),
          ],
        ]
      else
        ...visible.map((filter) => _filterTile(filter, enabled)),
      _selectionNotice(supports),
      _buildPreviewTile(enabled, clipId),
      if (manual.isNotEmpty) ...[
        const Padding(padding: EdgeInsets.all(8), child: Text('Current adjustments', style: TextStyle(fontWeight: FontWeight.w600))),
        ...manual.map((effect) => _adjustmentCard(effect, enabled, clipId)),
      ],
      if (_effects.isNotEmpty) _buildAppliedLookCard(enabled, clipId),
      _buildCategoryChips(),
      if (_query.isEmpty && !_favoritesOnly && recents.isNotEmpty) ...[
        const Padding(padding: EdgeInsets.fromLTRB(12, 8, 12, 0), child: Text('Recently used', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12))),
        ...recents.map((filter) => _filterTile(filter, enabled)),
      ],
      // Favorites get their own section so starred effects stay one tap away.
      if (!_favoritesOnly && _favoriteFilterNames.isNotEmpty) ...[
        const Padding(padding: EdgeInsets.fromLTRB(12, 8, 12, 0), child: Text('Favorites', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12))),
        ..._filters
            .where((f) => _favoriteFilterNames.contains(f.name))
            .map((filter) => _filterTile(filter, enabled)),
      ],
    ]);
  }

  Widget _adjustmentCard(EffectInfo effect, bool enabled, String? clipId) => Card(child: Padding(
    padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [Expanded(child: Text(effect.name, style: const TextStyle(fontWeight: FontWeight.w600))),
        Switch(value: effect.enabled, onChanged: enabled ? (_) => _mutateEffect(clipId, (editor) => editor.toggleEffect(effect.id)) : null),
        IconButton(tooltip: 'Remove ${effect.name}', icon: const Icon(Icons.close, size: 20),
          onPressed: enabled ? () => _mutateEffect(clipId, (editor) => editor.removeEffect(effect.id)) : null),
      ]),
      if (effect.parameters.where((p) => !p.name.startsWith('__')).isEmpty)
        const Text('This adjustment has no numeric controls.'),
      ...effect.parameters.where((p) => !p.name.startsWith('__') && p.value.isFinite && p.minValue.isFinite && p.maxValue.isFinite && p.maxValue > p.minValue).map((p) {
        final key = '${effect.id}-${p.name}';
        final value = (_draftValues[key] ?? p.value).clamp(p.minValue, p.maxValue);
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            if (p.displayName != effect.name) Expanded(child: Text(p.displayName)),
            Text(value.toStringAsFixed(2), style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
          ]),
          Slider(key: ValueKey('adjustment-$key'), value: value, min: p.minValue, max: p.maxValue,
            onChanged: enabled && effect.enabled ? (value) { if (_sameClip(clipId)) setState(() => _draftValues[key] = value); } : null,
            onChangeEnd: enabled && effect.enabled ? (value) => _mutateEffect(clipId, (editor) => editor.setEffectParameter(effect.id, p.name, value)) : null),
        ]);
      }),
    ])));

  Widget _buildMyLooks(bool enabled, bool supports) => ListView(padding: const EdgeInsets.all(12), children: [
    _selectionNotice(supports),
    const Text('Save an adjustment stack to reuse on another clip. Looks stay on this device; export a recipe to share it.'),
    const SizedBox(height: 8),
    Wrap(spacing: 8, runSpacing: 8, children: [
      OutlinedButton.icon(onPressed: enabled && _effects.isNotEmpty ? _saveCurrentLook : null,
        icon: const Icon(Icons.bookmark_add_outlined, size: 18), label: const Text('Save current look')),
      OutlinedButton.icon(onPressed: _busy ? null : _importLook,
        icon: const Icon(Icons.input, size: 18), label: const Text('Import look')),
    ]),
    if (_libraryError != null) ...[
      Text(_libraryError!), TextButton(onPressed: _loadMyLooks, child: const Text('Retry saved looks')),
    ] else if (_myLooks.isEmpty)
      const Padding(padding: EdgeInsets.symmetric(vertical: 20), child: Text('No saved looks yet.')),
    ..._myLooks.map((look) => ListTile(contentPadding: EdgeInsets.zero,
      title: Text(look.name), subtitle: const Text('Tap to apply to the selected clip'),
      onTap: enabled ? () => _applySavedLook(look) : null,
      trailing: PopupMenuButton<String>(tooltip: 'Look options: ${look.name}',
        onSelected: (action) { if (action == 'delete') _deleteSavedLook(look); else _exportLook(look); },
        itemBuilder: (_) => [const PopupMenuItem(value: 'export', child: Text('Export recipe')),
          const PopupMenuItem(value: 'delete', child: Text('Delete look'))]))),
  ]);
}
