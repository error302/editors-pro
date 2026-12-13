import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/services/gallery_picker.dart';
import '../data/photo_look_store.dart';
import '../data/photo_project_repository.dart';
import '../data/photo_render_service.dart';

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
  bool get _busy =>
      _importing || _deleting || _applyingPreset || _syncingAdjustments;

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
              subtitle: Text(
                  'The preset replaces its color settings on each selected photo.'),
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
          content: Text('Save this color preset to ${ids.length} selected '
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
      final failed = await repository.applyColorPreset(ids, look.adjustments);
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
            subtitle: Text(
                'Copies color and detail settings only. Crop, rotation, '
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
    setState(() => _importing = true);
    try {
      final picked = (await pickGallery(photosOnly: true)).singleOrNull;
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
      if (mounted)
        setState(() => _projects = ref.read(photoProjectsProvider).list());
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
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_importing || _applyingPreset || _syncingAdjustments)
              LinearProgressIndicator(value: _syncProgress),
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
                  if (projects.isEmpty) {
                    return Center(
                      child: OutlinedButton.icon(
                        onPressed: _importing ? null : _import,
                        icon: const Icon(Icons.add_photo_alternate_outlined),
                        label: const Text('Import your first photo'),
                      ),
                    );
                  }
                  return ListView.separated(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 88),
                    itemCount: projects.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, index) {
                      final project = projects[index];
                      if (selected != null) {
                        return CheckboxListTile(
                          value: selected.contains(project.id),
                          title: Text(project.name,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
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
                      }
                      return ListTile(
                        leading: const Icon(Icons.photo_outlined),
                        title: Text(project.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                            '${project.width} × ${project.height}'
                            '${project.isRawPreview ? ' · RAW preview${project.rawFormat == null ? '' : ' (${project.rawFormat})'}' : ''}'),
                        trailing: PopupMenuButton<String>(
                          tooltip: 'Photo project options',
                          enabled: !_busy,
                          onSelected: (_) => _delete(project),
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                                value: 'delete',
                                child: Text('Delete photo project')),
                          ],
                        ),
                        onTap: _busy ? null : () => _open(project),
                      );
                    },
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
}
