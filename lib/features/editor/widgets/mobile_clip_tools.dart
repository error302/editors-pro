import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../data/models/project_model.dart';
import '../../projects/providers/project_provider.dart';
import '../providers/editor_provider.dart';

/// Contextual controls below the mobile timeline.
class MobileClipTools extends ConsumerWidget {
  const MobileClipTools({
    required this.onOpenTools,
    required this.onInspector,
    required this.onTransition,
    required this.onSmartEdit,
    required this.onSave,
    required this.onAddMedia,
    this.onAddOverlay,
    this.onOverlayLayout,
    this.onSlip,
    this.onReplaceSource,
    this.compact = false,
    super.key,
  });

  final ValueChanged<LeftPanelTab> onOpenTools;
  final VoidCallback onInspector;
  final VoidCallback onTransition;
  final VoidCallback onSmartEdit;
  final VoidCallback onSave;
  final VoidCallback onAddMedia;
  final VoidCallback? onAddOverlay;
  final VoidCallback? onOverlayLayout;
  final VoidCallback? onSlip;
  final VoidCallback? onReplaceSource;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(editorProvider);
    final project = ref.watch(currentProjectProvider);
    final (track, clip) = selectedTimelineClip(project, state.selectedClipId);
    if (track == null || clip == null) return const SizedBox.shrink();

    final editor = ref.read(editorProvider.notifier);
    final locked = track.locked || clip.locked;
    final canEdit = !locked && !state.isImporting && !state.isExporting;
    final canRoll = canEdit && rollCutTarget(project, clip.id, state.currentTimeMs) != null;
    final canSlide = canEdit && slideClipTarget(project, clip.id, state.currentTimeMs) != null;
    final inside = state.currentTimeMs > clip.startMs &&
        state.currentTimeMs < clip.startMs + clip.durationMs;
    final asset = project?.mediaAssets
        .where((asset) => asset.id == clip.assetId)
        .firstOrNull;
    final title = asset?.fileName ?? track.name;
    final hint = locked
        ? 'Locked'
        : inside
            ? 'Cut at playhead'
            : 'Move playhead inside clip';
    return Material(
      color: AppTheme.surface,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!compact) Container(
            height: 48,
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: AppTheme.borderLight)),
            ),
            padding: const EdgeInsets.only(left: 12, right: 4),
            child: Row(
              children: [
                Icon(
                  locked ? Icons.lock_outline : Icons.movie_outlined,
                  color: AppTheme.primaryLight,
                  size: 15,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    hint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: AppTheme.textSecondary,
                        ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Deselect clip',
                  onPressed: () => editor.selectClip(null),
                  icon: const Icon(Icons.close, size: 18),
                  constraints:
                      const BoxConstraints(minWidth: 48, minHeight: 48),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 54,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: MobileEditAction(
                    icon: Icons.content_cut,
                    label: 'Split',
                    tooltip: 'Split at playhead',
                    primary: true,
                    onPressed:
                        canEdit && inside ? editor.splitAtPlayhead : null,
                  ),
                ),
                Expanded(
                  child: MobileEditAction(
                    icon: Icons.align_horizontal_left,
                    label: 'Trim start',
                    tooltip: 'Trim start to playhead',
                    onPressed: canEdit && inside
                        ? editor.trimSelectedInAtPlayhead
                        : null,
                  ),
                ),
                Expanded(
                  child: MobileEditAction(
                    icon: Icons.align_horizontal_right,
                    label: 'Trim end',
                    tooltip: 'Trim end to playhead',
                    onPressed: canEdit && inside
                        ? editor.trimSelectedOutAtPlayhead
                        : null,
                  ),
                ),
                Expanded(
                  child: onOverlayLayout == null
                      ? MobileEditAction(
                          icon: Icons.content_copy_outlined,
                          label: 'Duplicate',
                          onPressed: canEdit ? editor.duplicateSelected : null,
                        )
                      : MobileEditAction(
                          icon: Icons.open_with,
                          label: 'Layout',
                          tooltip: 'Overlay layout',
                          onPressed: canEdit ? onOverlayLayout : null,
                        ),
                ),
                Expanded(
                  child: PopupMenuButton<String>(
                    tooltip: 'More clip actions',
                    onSelected: (action) async {
                      switch (action) {
                        case 'save':
                          onSave();
                        case 'media':
                          onAddMedia();
                        case 'overlay':
                          onAddOverlay?.call();
                        case 'duplicate':
                          editor.duplicateSelected();
                        case 'audio':
                          onOpenTools(LeftPanelTab.audio);
                        case 'text':
                          onOpenTools(LeftPanelTab.text);
                        case 'inspector':
                          onInspector();
                        case 'speed':
                          onOpenTools(LeftPanelTab.speed);
                        case 'effects':
                          onOpenTools(LeftPanelTab.effects);
                        case 'transition':
                          onTransition();
                        case 'smart_edit':
                          onSmartEdit();
                        case 'replace_source':
                          onReplaceSource?.call();
                        case 'slip':
                          onSlip?.call();
                        case 'delete':
                          editor.deleteSelected();
                        case 'ripple':
                          editor.rippleDeleteSelected();
                        case 'ripple_trim':
                          editor.rippleTrimSelectedOutAtPlayhead();
                        case 'roll_cut':
                        case 'slide_clip':
                          final applied = action == 'roll_cut'
                              ? await editor.rollSelectedCutAtPlayhead()
                              : await editor.slideSelectedClipToPlayhead();
                          if (!applied && context.mounted) {
                            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                              SnackBar(content: Text(ref.read(editorProvider).lastError ?? 'Could not apply the clip edit.')),
                            );
                          }
                      }
                    },
                    itemBuilder: (_) => [
                      if (onOverlayLayout != null)
                        PopupMenuItem(
                          value: 'duplicate',
                          enabled: canEdit,
                          child: const Text('Duplicate'),
                        ),
                      const PopupMenuItem(
                          value: 'inspector', child: Text('Inspector')),
                      PopupMenuItem(
                          value: 'save',
                          enabled: !state.isImporting,
                          child: const Text('Save project')),
                      if (track.trackType == TrackType.video) ...[
                        PopupMenuItem(
                            value: 'effects',
                            enabled: canEdit,
                            child: const Text('Effects')),
                        PopupMenuItem(
                            value: 'transition',
                            enabled: canEdit,
                            child: const Text('Transitions')),
                      ],
                      if (track.trackType == TrackType.video ||
                          track.trackType == TrackType.audio) ...[
                        PopupMenuItem(
                            value: 'speed',
                            enabled: canEdit,
                            child: const Text('Clip speed')),
                        PopupMenuItem(
                            value: 'smart_edit',
                            enabled: canEdit,
                            child: const Text('SmartEdit')),
                      ],
                      if (onReplaceSource != null && asset != null &&
                          (track.trackType == TrackType.video ||
                              track.trackType == TrackType.audio))
                        PopupMenuItem(
                          value: 'replace_source',
                          enabled: canEdit,
                          child: const Text('Replace source'),
                        ),
                      if (onSlip != null)
                        PopupMenuItem(
                          value: 'slip',
                          enabled: canEdit,
                          child: const Text('Slip source'),
                        ),
                      const PopupMenuDivider(),
                      PopupMenuItem(
                          value: 'delete',
                          enabled: canEdit,
                          child: const Text('Delete clip')),
                      PopupMenuItem(
                          value: 'ripple',
                          enabled: canEdit,
                          child: const Text('Ripple delete')),
                      PopupMenuItem(
                          value: 'ripple_trim',
                          enabled: canEdit && inside,
                          child: const Text('Ripple trim end')),
                      PopupMenuItem(
                          value: 'roll_cut',
                          enabled: canRoll,
                          child: const Text('Roll next cut to playhead')),
                      PopupMenuItem(
                          value: 'slide_clip',
                          enabled: canSlide,
                          child: const Text('Slide clip start to playhead')),
                      const PopupMenuDivider(),
                      PopupMenuItem(
                        value: 'media',
                        enabled: !state.isImporting,
                        child: const Text('Add media'),
                      ),
                      if (onAddOverlay != null)
                        PopupMenuItem(
                          value: 'overlay',
                          enabled: !state.isImporting && !state.isExporting,
                          child: const Text('Add overlay'),
                        ),
                      const PopupMenuItem(
                          value: 'audio', child: Text('Audio tools')),
                      const PopupMenuItem(
                          value: 'text', child: Text('Text tools')),
                    ],
                    child: const MobileEditActionLabel(
                      icon: Icons.more_horiz,
                      label: 'More',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

(TrackModel?, ClipModel?) selectedTimelineClip(
    ProjectModel? project, String? id) {
  if (project != null && id != null) {
    for (final track in project.tracks) {
      for (final clip in track.clips) {
        if (clip.id == id) return (track, clip);
      }
    }
  }
  return (null, null);
}

class MobileEditAction extends StatelessWidget {
  const MobileEditAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.tooltip,
    this.primary = false,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final String? tooltip;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip ?? label,
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          foregroundColor:
              primary ? AppTheme.primaryLight : AppTheme.textPrimary,
          padding: EdgeInsets.zero,
          shape: const RoundedRectangleBorder(),
        ),
        child: MobileEditActionLabel(icon: icon, label: label),
      ),
    );
  }
}

class MobileEditActionLabel extends StatelessWidget {
  const MobileEditActionLabel({
    required this.icon,
    required this.label,
    super.key,
  });

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 20),
          const SizedBox(height: 4),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ],
      );
}
