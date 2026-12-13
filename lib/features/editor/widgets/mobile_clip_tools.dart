import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/studio_tokens.dart';
import '../../../core/widgets/studio_motion.dart';
import '../../../data/models/project_model.dart';
import '../../projects/providers/project_provider.dart';
import '../providers/editor_provider.dart';

/// The single contextual dock under the timeline (master plan §4.4.E).
///
/// Frequent clip actions remain visible alongside the editing tools.
class MobileClipTools extends ConsumerWidget {
  const MobileClipTools({
    required this.onOpenTools,
    required this.onInspector,
    required this.onTransition,
    required this.onSmartEdit,
    required this.onSave,
    required this.onAddMedia,
    this.onOpenAllTools,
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
  final VoidCallback? onOpenAllTools;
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
    final canRoll =
        canEdit && rollCutTarget(project, clip.id, state.currentTimeMs) != null;
    final canSlide = canEdit &&
        slideClipTarget(project, clip.id, state.currentTimeMs) != null;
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
      color: StudioColors.surface,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: StudioColors.hairline)),
        ),
        child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!compact)
            SizedBox(
              height: 44,
              child: Row(
                children: [
                  const SizedBox(width: StudioSpace.x3),
                  Icon(
                    locked ? Icons.lock_outline : Icons.movie_outlined,
                    color: StudioColors.textPrimary,
                    size: 15,
                  ),
                  const SizedBox(width: StudioSpace.x2),
                  Expanded(
                    child: Text(
                      title,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: StudioColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: StudioSpace.x2),
                  Flexible(
                    child: Text(
                      hint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10.5,
                        color: StudioColors.textSecondary,
                      ),
                    ),
                  ),
                  // Video carries its own audio: muting the clip frees the
                  // audio track for a replacement soundtrack.
                  if (track.trackType == TrackType.video ||
                      track.trackType == TrackType.audio)
                    StudioTapTarget(
                      label: clip.muted ? 'Unmute clip' : 'Mute clip',
                      minSize: 40,
                      onTap: canEdit
                          ? () =>
                              editor.setClipAudio(clip.id, muted: !clip.muted)
                          : null,
                      child: Icon(
                        clip.muted
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                        size: 18,
                        color: clip.muted
                            ? StudioColors.textPrimary
                            : StudioColors.textSecondary,
                      ),
                    ),
                  _clipOverflow(
                    context,
                    editor,
                    state,
                    track,
                    asset,
                    canEdit: canEdit,
                    canRoll: canRoll,
                    canSlide: canSlide,
                    inside: inside,
                    clipId: clip.id,
                  ),
                  StudioTapTarget(
                    label: 'Deselect clip',
                    minSize: 40,
                    onTap: () => editor.selectClip(null),
                    child: const Icon(Icons.close, size: 16),
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
            // Scrollable fixed-width items: actions never squeeze below
            // a comfortable touch target; overflow scrolls sideways. The
            // trailing gradient fade advertises the overflow without
            // covering the header row or intercepting taps.
            child: Stack(
              children: [
                SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _dockAction(
                    icon: Icons.content_cut,
                    label: 'Split',
                    highlighted: true,
                    onTap: canEdit && inside ? editor.splitAtPlayhead : null,
                    tooltip: inside
                        ? 'Split at playhead'
                        : 'Move the playhead inside the clip to split',
                  ),
                  _dockAction(
                    icon: Icons.linear_scale,
                    label: 'Trim',
                    menu: _trimMenu(context, editor, canEdit, inside, canRoll),
                  ),
                  _dockAction(
                    icon: Icons.delete_outline_rounded,
                    label: 'Delete',
                    tooltip: 'Delete clip',
                    onTap: canEdit ? editor.deleteSelected : null,
                    destructive: true,
                  ),
                  _dockAction(
                    icon: Icons.auto_fix_high,
                    label: 'Effects',
                    onTap: canEdit
                        ? () => onOpenTools(LeftPanelTab.effects)
                        : null,
                    tooltip: 'Looks, transitions, FX and the effect stack',
                  ),
                  _dockAction(
                    icon: Icons.speed,
                    label: 'Speed',
                    onTap:
                        canEdit ? () => onOpenTools(LeftPanelTab.speed) : null,
                    tooltip: 'Speed curve for this clip',
                  ),
                  _dockAction(
                    icon: Icons.view_agenda_outlined,
                    label: 'Tools',
                    onTap:
                        onOpenAllTools ?? () => onOpenTools(LeftPanelTab.media),
                    tooltip: 'All editor tools',
                  ),
                  const SizedBox(width: 6),
                ],
                ),
                ),
                Positioned(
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
                ),
              ],
            ),
          ),
        ],
        ),
      ),
    );
  }

  Widget _dockAction({
    required IconData icon,
    required String label,
    VoidCallback? onTap,
    String? tooltip,
    bool highlighted = false,
    bool destructive = false,
    PopupMenuButton<String>? menu,
  }) {
    final isAvailable = onTap != null || menu != null;
    final color = !isAvailable
        ? StudioColors.textTertiary
        : destructive
            ? StudioColors.error
            : highlighted
                ? StudioColors.textPrimary
                : StudioColors.textPrimary;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: StudioMotion.fast,
          curve: StudioMotion.snappy,
          width: 34,
          height: 28,
          decoration: BoxDecoration(
            color: highlighted && onTap != null
                ? StudioColors.elevatedHigh
                : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(
            icon,
            size: 19,
            color: color,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 10,
            height: 1.1,
            fontWeight: highlighted && isAvailable
                ? FontWeight.w700
                : FontWeight.w600,
            color: destructive || !isAvailable
                ? color
                : highlighted
                    ? StudioColors.textPrimary
                    : StudioColors.textSecondary,
          ),
        ),
      ],
    );

    // Keep the full slot tappable, including the label.
    final face = SizedBox(
      height: 54,
      width: double.infinity,
      child: Center(child: content),
    );

    final Widget tappable = menu != null
        ? PopupMenuButton<String>(
            tooltip: tooltip ?? label,
            onSelected: menu.onSelected,
            itemBuilder: menu.itemBuilder,
            padding: EdgeInsets.zero,
            child: face,
          )
        : StudioPressable(
            scale: 0.97,
            semanticLabel: tooltip ?? label,
            onTap: onTap,
            child: Tooltip(message: tooltip ?? label, child: face),
          );

    return SizedBox(width: 76, child: tappable);
  }

  PopupMenuButton<String> _trimMenu(BuildContext context, EditorNotifier editor,
      bool canEdit, bool inside, bool canRoll) {
    return PopupMenuButton<String>(
      onSelected: (action) async {
        switch (action) {
          case 'in':
            editor.trimSelectedInAtPlayhead();
          case 'out':
            editor.trimSelectedOutAtPlayhead();
          case 'ripple_trim':
            editor.rippleTrimSelectedOutAtPlayhead();
          case 'roll_cut':
          case 'slide_clip':
            final applied = action == 'roll_cut'
                ? await editor.rollSelectedCutAtPlayhead()
                : await editor.slideSelectedClipToPlayhead();
            if (!applied && context.mounted) {
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                SnackBar(content: Text('Could not apply the clip edit.')),
              );
            }
          case 'slip':
            onSlip?.call();
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(
            value: 'in',
            enabled: canEdit && inside,
            child: const Text('Trim start to playhead')),
        PopupMenuItem(
            value: 'out',
            enabled: canEdit && inside,
            child: const Text('Trim end to playhead')),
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
            enabled: canEdit,
            child: const Text('Slide clip start to playhead')),
        if (onSlip != null)
          const PopupMenuItem(value: 'slip', child: Text('Slip source')),
      ],
    );
  }

  Widget _clipOverflow(
    BuildContext context,
    EditorNotifier editor,
    EditorState state,
    TrackModel track,
    MediaAssetModel? asset, {
    required bool canEdit,
    required bool canRoll,
    required bool canSlide,
    required bool inside,
    required String clipId,
  }) {
    return StudioTapTarget(
      label: 'More clip actions',
      minSize: 40,
      onTap: () => _showClipActions(
        context,
        editor,
        state,
        track,
        asset,
        canEdit: canEdit,
      ),
      child: const Icon(Icons.more_horiz, size: 19),
    );
  }

  /// A fitted bottom sheet instead of a popup menu: the old menu grew taller
  /// than the screen, so Delete and Ripple delete fell below the fold.
  Future<void> _showClipActions(
    BuildContext context,
    EditorNotifier editor,
    EditorState state,
    TrackModel track,
    MediaAssetModel? asset, {
    required bool canEdit,
  }) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      barrierColor: Colors.black54,
      builder: (sheetContext) {
        Widget row(
          IconData icon,
          String label,
          String value, {
          bool enabled = true,
          bool destructive = false,
        }) {
          return StudioPressable(
            semanticLabel: label,
            borderRadius: StudioRadius.control,
            onTap: enabled ? () => Navigator.pop(sheetContext, value) : null,
            child: SizedBox(
              height: 44,
              child: Row(
                children: [
                  const SizedBox(width: 14),
                  Icon(
                    icon,
                    size: 17,
                    color: destructive
                        ? StudioColors.error
                        : StudioColors.textSecondary,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: !enabled
                            ? StudioColors.textTertiary
                            : destructive
                                ? StudioColors.error
                                : StudioColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
              ),
            ),
          );
        }

        return SafeArea(
          top: false,
          child: Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.88,
            ),
            decoration: const BoxDecoration(
              color: StudioColors.surface,
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(StudioRadius.sheet),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const StudioSheetHandle(
                  margin: EdgeInsets.only(top: 10, bottom: 2),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          asset?.fileName ?? track.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: StudioColors.textPrimary,
                          ),
                        ),
                      ),
                      const Text(
                        'Clip actions',
                        style: TextStyle(
                          fontSize: 11,
                          color: StudioColors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: StudioColors.hairline),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    children: [
                      row(Icons.content_copy_rounded, 'Duplicate', 'duplicate',
                          enabled: canEdit),
                      row(Icons.tune_rounded, 'Inspector', 'inspector'),
                      if (track.trackType == TrackType.video)
                        row(Icons.swap_horiz_rounded, 'Transitions',
                            'transition',
                            enabled: canEdit),
                      row(Icons.speed_rounded, 'Clip speed', 'speed',
                          enabled: canEdit),
                      row(Icons.auto_fix_high_rounded, 'SmartEdit',
                          'smart_edit',
                          enabled: canEdit),
                      if (asset != null)
                        row(Icons.find_replace_rounded, 'Replace source',
                            'replace_source',
                            enabled: canEdit),
                      const Divider(height: 10, color: StudioColors.hairline),
                      row(Icons.add_photo_alternate_outlined, 'Add media',
                          'media',
                          enabled: !state.isImporting),
                      row(Icons.layers_outlined, 'Add overlay', 'overlay',
                          enabled: !state.isImporting && !state.isExporting),
                      row(Icons.graphic_eq_rounded, 'Audio tools', 'audio'),
                      row(Icons.save_outlined, 'Save project', 'save',
                          enabled: !state.isImporting),
                      const Divider(height: 10, color: StudioColors.hairline),
                      row(Icons.delete_outline_rounded, 'Ripple delete',
                          'ripple',
                          enabled: canEdit, destructive: true),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (action == null) return;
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
      case 'inspector':
        onInspector();
      case 'speed':
        onOpenTools(LeftPanelTab.speed);
      case 'transition':
        onTransition();
      case 'smart_edit':
        onSmartEdit();
      case 'replace_source':
        onReplaceSource?.call();
      case 'ripple':
        editor.rippleDeleteSelected();
    }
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

/// Retained for other surfaces that build a standalone dock action.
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
    final enabled = onPressed != null;
    return Tooltip(
      message: tooltip ?? label,
      child: StudioPressable(
        scale: 0.97,
        semanticLabel: tooltip ?? label,
        enabled: enabled,
        onTap: onPressed,
        child: SizedBox.expand(
          child: MobileEditActionLabel(
            icon: icon,
            label: label,
            primary: primary,
            enabled: enabled,
          ),
        ),
      ),
    );
  }
}

class MobileEditActionLabel extends StatelessWidget {
  const MobileEditActionLabel({
    required this.icon,
    required this.label,
    this.primary = false,
    this.enabled = true,
    super.key,
  });

  final IconData icon;
  final String label;

  /// Selected/primary slot: blue icon chip, blue label.
  final bool primary;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final iconColor = !enabled
        ? StudioColors.textTertiary
        : primary
            ? StudioColors.textPrimary
            : StudioColors.textPrimary;
    final labelColor = !enabled
        ? StudioColors.textTertiary
        : primary
            ? StudioColors.textPrimary
            : StudioColors.textSecondary;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        AnimatedContainer(
          duration: StudioMotion.fast,
          curve: StudioMotion.snappy,
          width: 42,
          height: 28,
          decoration: BoxDecoration(
            color: primary && enabled
                ? StudioColors.elevatedHigh
                : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(icon, size: 22, color: iconColor),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: 'Inter',
            fontSize: 11.5,
            letterSpacing: -0.12,
            height: 1.1,
            fontWeight: primary && enabled ? FontWeight.w700 : FontWeight.w600,
            color: labelColor,
          ),
        ),
      ],
    );
  }
}
