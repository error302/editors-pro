import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart' show XFile;

import '../../../core/services/gallery_picker.dart';
import '../../../core/theme/studio_tokens.dart';
import '../data/photo_look_store.dart';
import '../data/photo_project_repository.dart';
import '../data/photo_render_service.dart';

enum _LibraryFilter { all, edited, raw }

/// Short, human relative time for library cards: "just now", "5 min ago",
/// "2 h ago", "3 d ago", then weeks/months/years for older projects.
///
/// Pure so the card metadata is unit-testable with a fixed [now]. A timestamp
/// in the future (clock skew) reads as "just now" instead of a negative age.
String libraryRelativeTime(int updatedAt, {DateTime? now}) {
  final updated = DateTime.fromMillisecondsSinceEpoch(updatedAt);
  final elapsed = (now ?? DateTime.now()).difference(updated);
  if (elapsed.inSeconds < 60) return 'just now';
  if (elapsed.inMinutes < 60) return '${elapsed.inMinutes} min ago';
  if (elapsed.inHours < 24) return '${elapsed.inHours} h ago';
  if (elapsed.inDays < 7) return '${elapsed.inDays} d ago';
  if (elapsed.inDays < 30) return '${elapsed.inDays ~/ 7} w ago';
  if (elapsed.inDays < 365) return '${elapsed.inDays ~/ 30} mo ago';
  return '${elapsed.inDays ~/ 365} y ago';
}

class PhotoLabScreen extends ConsumerStatefulWidget {
  const PhotoLabScreen({super.key});

  @override
  ConsumerState<PhotoLabScreen> createState() => _PhotoLabScreenState();
}

class _PhotoLabScreenState extends ConsumerState<PhotoLabScreen> {
  late Future<List<PhotoProject>> _projects =
      ref.read(photoProjectsProvider).list();
  bool _importing = false;
  bool _deleting = false;
  bool _applyingPreset = false;
  bool _syncingAdjustments = false;
  double? _syncProgress;
  bool _openingEditor = false;
  Set<String>? _selected;
  bool _grid = true;
  _LibraryFilter _filter = _LibraryFilter.all;
  String _query = '';
  final _search = TextEditingController();

  /// Rendered library thumbnails keyed by `projectId:updatedAt`, so a
  /// saved edit (new updatedAt) re-renders while scrolling never
  /// re-renders the same project. Oldest entries are evicted past the
  /// cap; in-flight renders finish independently.
  final _thumbnails = <String, Future<Uint8List?>>{};
  static const _thumbnailLimit = 60;

  bool get _busy =>
      _importing || _deleting || _applyingPreset || _syncingAdjustments;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<Uint8List?> _thumbnail(PhotoProject project) {
    final key = '${project.id}:${project.updatedAt}';
    final cached = _thumbnails[key];
    if (cached != null) return cached;
    final future = () async {
      try {
        return await ref
            .read(photoRendererProvider)
            .thumbnail(project, project.recipe);
      } catch (_) {
        // A tile that cannot render keeps an honest placeholder.
        return null;
      }
    }();
    _thumbnails[key] = future;
    while (_thumbnails.length > _thumbnailLimit) {
      _thumbnails.remove(_thumbnails.keys.first);
    }
    return future;
  }

  List<PhotoProject> _filtered(List<PhotoProject> projects) {
    final query = _query.trim().toLowerCase();
    return [
      for (final project in projects)
        if ((query.isEmpty || project.name.toLowerCase().contains(query)) &&
            switch (_filter) {
              _LibraryFilter.all => true,
              _LibraryFilter.edited => project.recipe.hasEdits,
              _LibraryFilter.raw => project.isRawPreview,
            })
          project,
    ];
  }

  void _tapTile(PhotoProject project) {
    final selected = _selected;
    if (selected == null) {
      _open(project);
      return;
    }
    setState(() {
      if (!selected.remove(project.id)) selected.add(project.id);
    });
  }

  Future<void> _toggleSelectAll() async {
    List<PhotoProject> projects;
    try {
      projects = _filtered(await _projects);
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final ids = projects.map((project) => project.id).toSet();
    setState(() {
      final selected = _selected;
      if (selected == null) return;
      if (ids.isNotEmpty && selected.containsAll(ids)) {
        selected.removeAll(ids);
      } else {
        selected.addAll(ids);
      }
    });
  }

  Future<void> _batchPreset() async {
    final ids = _selected?.toSet();
    if (_busy || ids == null || ids.isEmpty) return;
    final repository = ref.read(photoProjectsProvider);
    setState(() => _applyingPreset = true);
    try {
      List<PhotoLook> saved = [];
      try {
        saved = await ref.read(photoLookStoreProvider).load();
      } on FormatException {
        // The built-in looks remain available if the saved library is damaged.
      }
      if (!mounted) return;
      final look = await showModalBottomSheet<PhotoLook>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (sheet) => ListView(
          children: [
            const ListTile(
              title: Text('Choose a color preset'),
              subtitle: Text('The preset replaces its color grade on each '
                  'selected photo. Crop, masks and retouching stay.'),
            ),
            for (final look in PhotoLook.builtIn)
              ListTile(
                title: Text(look.name),
                onTap: () => Navigator.pop(sheet, look),
              ),
            if (saved.isNotEmpty) const Divider(),
            for (final look in saved)
              ListTile(
                title: Text(look.name),
                subtitle: const Text('Saved preset'),
                onTap: () => Navigator.pop(sheet, look),
              ),
          ],
        ),
      );
      if (look == null || !mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text('Apply ${look.name}?'),
          content: Text('Apply this preset to ${ids.length} selected '
              '${ids.length == 1 ? 'photo project' : 'photo projects'}?'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('Apply preset')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final failed = await repository.applyColorPreset(ids, look);
      if (!mounted) return;
      final refreshed = await repository.list();
      if (!mounted) return;
      final retry =
          failed.intersection(refreshed.map((photo) => photo.id).toSet());
      setState(() {
        _selected = retry.isEmpty ? null : retry;
        _projects = Future.value(refreshed);
      });
      final remaining = ids.length - failed.length;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(failed.isEmpty
            ? 'Preset saved on $remaining ${remaining == 1 ? 'photo' : 'photos'}.'
            : 'Preset saved on $remaining. Could not update ${failed.length}.'
                '${retry.isEmpty ? '' : ' Retry the selected projects.'}'),
      ));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not apply the preset.')),
        );
      }
    } finally {
      if (mounted) setState(() => _applyingPreset = false);
    }
  }

  /// "Apply current edit to…": copies the chosen source photo's
  /// adjustments (tone/WB/detail/B&W/grading/curves/HSL only — crop,
  /// geometry, masks and clone spots stay per-photo) onto the
  /// selected projects, with progress and per-file failures leaving
  /// the failed projects selected for retry.
  Future<void> _syncAdjustments() async {
    final ids = _selected?.toSet();
    if (_busy || ids == null || ids.isEmpty) return;
    final repository = ref.read(photoProjectsProvider);
    List<PhotoProject> projects;
    try {
      projects = await _projects;
    } catch (_) {
      return;
    }
    if (!mounted || projects.isEmpty) return;
    final source = await showModalBottomSheet<PhotoProject>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheet) => ListView(
        children: [
          const ListTile(
            title: Text('Sync adjustments from…'),
            subtitle:
                Text('Copies color and detail settings only. Crop, rotation, '
                    'masks and retouching stay on each photo.'),
          ),
          for (final project in projects)
            ListTile(
              title: Text(project.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: const Text('Use adjustments from this photo'),
              onTap: () => Navigator.pop(sheet, project),
            ),
        ],
      ),
    );
    if (source == null || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Sync adjustments from ${source.name}?'),
        content: Text('Apply its color and detail settings to '
            '${ids.length} selected '
            '${ids.length == 1 ? 'photo project' : 'photo projects'}? '
            'Crop, rotation, masks and retouching are unchanged.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Sync adjustments')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _syncingAdjustments = true;
      _syncProgress = 0;
    });
    try {
      final failed = await repository.applySyncedAdjustments(
        ids,
        source.recipe,
        onProgress: (done, total) {
          if (mounted) {
            setState(() => _syncProgress = total == 0 ? null : done / total);
          }
        },
      );
      if (!mounted) return;
      final refreshed = await repository.list();
      if (!mounted) return;
      final retry =
          failed.intersection(refreshed.map((photo) => photo.id).toSet());
      setState(() {
        _selected = retry.isEmpty ? null : retry;
        _projects = Future.value(refreshed);
      });
      final remaining = ids.length - failed.length;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(failed.isEmpty
            ? 'Adjustments synced to $remaining '
                '${remaining == 1 ? 'photo' : 'photos'}.'
            : 'Adjustments synced to $remaining. Could not update '
                '${failed.length}.'
                '${retry.isEmpty ? '' : ' Retry the selected projects.'}'),
      ));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not sync adjustments.')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _syncingAdjustments = false;
          _syncProgress = null;
        });
      }
    }
  }

  Future<void> _open(PhotoProject project) async {
    // Rapid double-taps must not stack duplicate editor routes.
    if (_openingEditor) return;
    _openingEditor = true;
    try {
      await context.push('/photo-lab/${project.id}');
    } finally {
      _openingEditor = false;
    }
    if (mounted)
      setState(() => _projects = ref.read(photoProjectsProvider).list());
  }

  Future<void> _import() async {
    if (_busy) return;
    XFile? captured;
    if (mediaCaptureSupported) {
      final choice = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (sheet) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Take photo'),
              subtitle: const Text('Opens the camera, then edits the shot'),
              onTap: () => Navigator.pop(sheet, 'camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.pop(sheet, 'gallery'),
            ),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      if (choice == 'camera') {
        setState(() => _importing = true);
        try {
          captured = await captureMedia();
        } on PlatformException catch (error) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(error.message ?? 'Could not open the camera.'),
            ));
          }
          return;
        } finally {
          if (mounted) setState(() => _importing = false);
        }
        if (!mounted || captured == null) return;
      }
    }
    setState(() => _importing = true);
    try {
      final picked =
          captured ?? (await pickGallery(photosOnly: true)).singleOrNull;
      if (!mounted || picked == null) return;
      final project = await ref.read(photoProjectsProvider).create(
            fileName: picked.name,
            source: picked.openRead(),
            probe: ref.read(photoRendererProvider).probe,
          );
      if (mounted) await _open(project);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not import photo. $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _delete(PhotoProject project) async {
    if (_busy) return;
    setState(() => _deleting = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Delete photo project?'),
          content: Text(
            'Delete ${project.name} and its saved edits from PhotoLab. The original file in your library stays there.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Delete project'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      await ref.read(photoProjectsProvider).delete(project.id);
      _thumbnails.removeWhere((key, _) => key.startsWith('${project.id}:'));
      if (mounted) {
        setState(() {
          _selected?.remove(project.id);
          _projects = ref.read(photoProjectsProvider).list();
        });
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not delete the photo project.')),
        );
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    return Scaffold(
      appBar: AppBar(
        title:
            Text(selected == null ? 'PhotoLab' : '${selected.length} selected'),
        leading: selected == null
            ? null
            : IconButton(
                tooltip: 'Close photo selection',
                icon: const Icon(Icons.close),
                onPressed:
                    _busy ? null : () => setState(() => _selected = null),
              ),
        actions: [
          if (selected == null)
            FutureBuilder<List<PhotoProject>>(
              future: _projects,
              builder: (_, snapshot) => IconButton(
                tooltip: 'Select photos for batch editing',
                icon: const Icon(Icons.checklist),
                onPressed: _busy || snapshot.data?.isNotEmpty != true
                    ? null
                    : () => setState(() => _selected = {}),
              ),
            )
          else
            IconButton(
              tooltip: 'Select all shown photos',
              icon: const Icon(Icons.select_all),
              onPressed: _busy ? null : _toggleSelectAll,
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_importing || _applyingPreset || _syncingAdjustments)
              LinearProgressIndicator(value: _syncProgress),
            if (selected == null) _libraryHeader(),
            Expanded(
              child: FutureBuilder<List<PhotoProject>>(
                future: _projects,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Center(
                        child: TextButton(
                      onPressed: () => setState(() =>
                          _projects = ref.read(photoProjectsProvider).list()),
                      child: const Text('Retry loading photo projects'),
                    ));
                  }
                  final projects = snapshot.data;
                  if (projects == null)
                    return const Center(child: CircularProgressIndicator());
                  if (projects.isEmpty) return _emptyLibrary();
                  final visible = _filtered(projects);
                  return Column(
                    children: [
                      if (selected == null)
                        _projectsHeader(
                            shown: visible.length, total: projects.length),
                      Expanded(
                        child: visible.isEmpty
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.filter_alt_off_outlined,
                                          size: 30,
                                          color: StudioColors.textTertiary),
                                      const SizedBox(height: StudioSpace.x3),
                                      const Text('No photos match',
                                          style: TextStyle(
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w600,
                                              color:
                                                  StudioColors.textPrimary)),
                                      const SizedBox(height: StudioSpace.x1),
                                      TextButton(
                                        onPressed: () {
                                          _search.clear();
                                          setState(() {
                                            _query = '';
                                            _filter = _LibraryFilter.all;
                                          });
                                        },
                                        child: const Text(
                                            'Clear search and filters'),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            : _grid
                                ? _gridView(visible)
                                : _listView(visible),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
      floatingActionButton: selected == null
          ? FloatingActionButton.extended(
              onPressed: _busy ? null : _import,
              icon: const Icon(Icons.add),
              label: const Text('Import photo'),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FloatingActionButton.extended(
                  onPressed:
                      _busy || selected.isEmpty ? null : _syncAdjustments,
                  icon: const Icon(Icons.sync_alt),
                  label: const Text('Sync adjustments'),
                ),
                const SizedBox(height: 8),
                FloatingActionButton.extended(
                  onPressed: _busy || selected.isEmpty ? null : _batchPreset,
                  icon: const Icon(Icons.palette_outlined),
                  label: const Text('Apply preset'),
                ),
              ],
            ),
    );
  }

  Widget _libraryHeader() => Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
        child: Column(
          children: [
            TextField(
              controller: _search,
              onChanged: (value) => setState(() => _query = value),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search photos',
                hintStyle: const TextStyle(
                    fontSize: 13, color: StudioColors.textTertiary),
                prefixIcon: const Icon(Icons.search,
                    size: 20, color: StudioColors.textSecondary),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          _search.clear();
                          setState(() => _query = '');
                        },
                      ),
                filled: true,
                fillColor: StudioColors.surface,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(StudioRadius.control),
                  borderSide: const BorderSide(color: StudioColors.hairline),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(StudioRadius.control),
                  borderSide: const BorderSide(color: StudioColors.hairline),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(StudioRadius.control),
                  borderSide:
                      const BorderSide(color: StudioColors.controlBorder),
                ),
              ),
            ),
            const SizedBox(height: StudioSpace.x2),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final (filter, label, icon) in [
                    (_LibraryFilter.all, 'All', Icons.photo_library_outlined),
                    (_LibraryFilter.edited, 'Edited', Icons.auto_fix_high),
                    (_LibraryFilter.raw, 'RAW', Icons.camera_outlined),
                  ]) ...[
                    if (filter != _LibraryFilter.all) const SizedBox(width: 6),
                    FilterChip(
                      showCheckmark: false,
                      avatar: Icon(icon,
                          size: 15,
                          color: _filter == filter
                              ? StudioColors.control
                              : StudioColors.textSecondary),
                      label: Text(label),
                      selected: _filter == filter,
                      onSelected: (_) => setState(() => _filter = filter),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );

  /// Editorial section header over the library: uppercase label, count of
  /// what is shown, and the grid/list toggle as a hairline pill.
  Widget _projectsHeader({required int shown, required int total}) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 2),
        child: Row(
          children: [
            const Text(
              'PROJECTS',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.8,
                color: StudioColors.textSecondary,
              ),
            ),
            const SizedBox(width: StudioSpace.x2),
            Text(
              shown == total ? '$total' : '$shown / $total',
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: StudioColors.textTertiary,
                fontFeatures: StudioText.tabular,
              ),
            ),
            const Spacer(),
            Material(
              color: StudioColors.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(StudioRadius.capsule),
                side: const BorderSide(color: StudioColors.hairline),
              ),
              clipBehavior: Clip.antiAlias,
              child: IconButton(
                tooltip: _grid ? 'Show as list' : 'Show as grid',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => _grid = !_grid),
                icon: Icon(
                  _grid ? Icons.view_list_outlined : Icons.grid_view_outlined,
                  size: 20,
                  color: StudioColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _emptyLibrary() => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: StudioColors.controlSoft,
                  border: Border.all(color: StudioColors.controlBorder),
                ),
                child: const Icon(Icons.photo_camera_back_outlined,
                    size: 34, color: StudioColors.control),
              ),
              const SizedBox(height: StudioSpace.x4),
              const Text('Start your first edit',
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: StudioColors.textPrimary)),
              const SizedBox(height: StudioSpace.x2),
              const Text(
                'Import a JPEG, PNG, WebP, BMP or camera RAW photo. '
                'Every edit stays on this device.',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: StudioColors.textSecondary),
              ),
              const SizedBox(height: StudioSpace.x4),
              FilledButton.icon(
                onPressed: _importing ? null : _import,
                icon: const Icon(Icons.add_photo_alternate_outlined),
                label: const Text('Import your first photo'),
              ),
            ],
          ),
        ),
      );

  Widget _gridView(List<PhotoProject> projects) =>
      LayoutBuilder(builder: (context, constraints) {
        final columns = constraints.maxWidth >= 840
            ? 4
            : constraints.maxWidth >= 560
                ? 3
                : 2;
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 96),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 0.78,
          ),
          itemCount: projects.length + 1,
          itemBuilder: (_, index) {
            if (index == 0) {
              return _NewPhotoTile(
                enabled: !_busy && _selected == null,
                onTap: _import,
              );
            }
            final project = projects[index - 1];
            return _PhotoTile(
              project: project,
              thumbnail: _thumbnail(project),
              selecting: _selected != null,
              selected: _selected?.contains(project.id) == true,
              onTap: () => _tapTile(project),
              onLongPress: _selected == null && !_busy
                  ? () => setState(() => _selected = {project.id})
                  : null,
              onDelete: () => _delete(project),
            );
          },
        );
      });

  Widget _listView(List<PhotoProject> projects) {
    final selected = _selected;
    if (selected != null) {
      return ListView.builder(
        padding: const EdgeInsets.fromLTRB(0, 4, 0, 96),
        itemCount: projects.length,
        itemBuilder: (_, index) {
          final project = projects[index];
          return CheckboxListTile(
            value: selected.contains(project.id),
            secondary: _ListThumbnail(
                thumbnail: _thumbnail(project), raw: project.isRawPreview),
            title: Text(project.name,
                maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(_subtitle(project)),
            onChanged: _busy
                ? null
                : (checked) => setState(() {
                      if (checked == true) {
                        selected.add(project.id);
                      } else {
                        selected.remove(project.id);
                      }
                    }),
          );
        },
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
      itemCount: projects.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (_, index) {
        final project = projects[index];
        return ListTile(
          leading: _ListThumbnail(
              thumbnail: _thumbnail(project), raw: project.isRawPreview),
          title:
              Text(project.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(_subtitle(project)),
          trailing: PopupMenuButton<String>(
            tooltip: 'Photo project options',
            enabled: !_busy,
            onSelected: (_) => _delete(project),
            itemBuilder: (_) => const [
              PopupMenuItem(
                  value: 'delete', child: Text('Delete photo project')),
            ],
          ),
          onTap: _busy ? null : () => _open(project),
        );
      },
    );
  }

  static String _subtitle(PhotoProject project) =>
      '${project.width} × ${project.height}'
      '${project.isRawPreview ? ' · RAW preview${project.rawFormat == null ? '' : ' (${project.rawFormat})'}' : ''}'
      '${project.recipe.hasEdits ? ' · Edited' : ''}';
}

class _PhotoTile extends StatelessWidget {
  const _PhotoTile({
    required this.project,
    required this.thumbnail,
    required this.selecting,
    required this.selected,
    required this.onTap,
    required this.onDelete,
    this.onLongPress,
  });

  final PhotoProject project;
  final Future<Uint8List?> thumbnail;
  final bool selecting;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: StudioColors.surface,
      borderRadius: BorderRadius.circular(StudioRadius.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(StudioRadius.card),
            border: Border.all(
                color: selected ? StudioColors.control : StudioColors.hairline,
                width: selected ? 1.5 : 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    FutureBuilder<Uint8List?>(
                      future: thumbnail,
                      builder: (_, snapshot) {
                        final bytes = snapshot.data;
                        if (bytes == null) {
                          return Container(
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  StudioColors.elevated,
                                  StudioColors.surface
                                ],
                              ),
                            ),
                            child: const Center(
                                child: Icon(Icons.image_outlined,
                                    size: 28,
                                    color: StudioColors.textTertiary)),
                          );
                        }
                        return Image.memory(
                          bytes,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          filterQuality: FilterQuality.medium,
                          errorBuilder: (_, __, ___) => const Center(
                              child: Icon(Icons.broken_image_outlined,
                                  size: 26, color: StudioColors.textTertiary)),
                        );
                      },
                    ),
                    if (project.isRawPreview)
                      const Positioned(
                          left: 6, top: 6, child: _TileBadge('RAW')),
                    if (project.recipe.hasEdits)
                      const Positioned(
                          left: 6, bottom: 6, child: _TileBadge('Edited')),
                    if (!selecting)
                      Positioned(
                        right: 0,
                        top: 0,
                        child: PopupMenuButton<String>(
                          tooltip: 'Photo project options',
                          icon: const Icon(Icons.more_horiz,
                              size: 18, color: Colors.white),
                          padding: EdgeInsets.zero,
                          onSelected: (_) => onDelete(),
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                                value: 'delete',
                                child: Text('Delete photo project')),
                          ],
                        ),
                      ),
                    if (selecting)
                      Positioned(
                        right: 6,
                        top: 6,
                        child: _SelectionBadge(selected: selected),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      project.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: StudioColors.textPrimary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${project.width} × ${project.height}'
                      ' · ${libraryRelativeTime(project.updatedAt)}'
                      '${project.recipe.hasEdits ? ' · Edited' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 10.5,
                          color: StudioColors.textSecondary,
                          fontFeatures: StudioText.tabular),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TileBadge extends StatelessWidget {
  const _TileBadge(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(StudioRadius.capsule),
        ),
        child: Text(
          label,
          style: const TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w600,
              color: Colors.white,
              letterSpacing: 0.2),
        ),
      );
}

class _SelectionBadge extends StatelessWidget {
  const _SelectionBadge({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) => Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected ? StudioColors.control : Colors.black54,
          border: Border.all(color: Colors.white70),
        ),
        child: selected
            ? const Icon(Icons.check, size: 15, color: StudioColors.canvas)
            : null,
      );
}

class _ListThumbnail extends StatelessWidget {
  const _ListThumbnail({required this.thumbnail, required this.raw});

  final Future<Uint8List?> thumbnail;
  final bool raw;

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(7),
        child: SizedBox(
          width: 44,
          height: 44,
          child: Stack(
            fit: StackFit.expand,
            children: [
              FutureBuilder<Uint8List?>(
                future: thumbnail,
                builder: (_, snapshot) {
                  final bytes = snapshot.data;
                  if (bytes == null) {
                    return const ColoredBox(
                      color: StudioColors.elevated,
                      child: Icon(Icons.image_outlined,
                          size: 18, color: StudioColors.textTertiary),
                    );
                  }
                  return Image.memory(bytes,
                      fit: BoxFit.cover, gaplessPlayback: true);
                },
              ),
              if (raw)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: Container(
                    width: double.infinity,
                    color: Colors.black54,
                    child: const Text('RAW',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 7.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white)),
                  ),
                ),
            ],
          ),
        ),
      );
}

/// The prominent "new item" affordance that leads the library grid: a
/// dashed-outline tile with a dashed circle and a plus, mirroring the
/// "NEW PROJECT" card from the reference. It shares the import flow with
/// the floating action button and is disabled while the library is busy
/// or a selection is in progress.
class _NewPhotoTile extends StatelessWidget {
  const _NewPhotoTile({required this.enabled, required this.onTap});

  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: Material(
        color: StudioColors.surface.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(StudioRadius.card),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? onTap : null,
          child: const CustomPaint(
            painter: _DashedBorderPainter(color: StudioColors.hairline),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 46,
                  height: 46,
                  child: CustomPaint(
                    painter: _DashedBorderPainter(
                      color: StudioColors.controlBorder,
                      circle: true,
                      dash: 4,
                      gap: 3,
                    ),
                    child:
                        Icon(Icons.add, size: 22, color: StudioColors.control),
                  ),
                ),
                SizedBox(height: StudioSpace.x2),
                Text(
                  'New photo',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: StudioColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Hairline dashed outline for the new-item tile and its circle. Flutter
/// has no dashed border, so the path is walked and alternating segments
/// are stroked.
class _DashedBorderPainter extends CustomPainter {
  const _DashedBorderPainter({
    required this.color,
    this.circle = false,
    this.dash = 6,
    this.gap = 4,
  });

  final Color color;
  final bool circle;
  final double dash;
  final double gap;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final path = circle
        ? (Path()..addOval(rect))
        : (Path()
          ..addRRect(RRect.fromRectAndRadius(
              rect, const Radius.circular(StudioRadius.card))));
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = math.min(distance + dash, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance = end + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.circle != circle ||
      oldDelegate.dash != dash ||
      oldDelegate.gap != gap;
}
