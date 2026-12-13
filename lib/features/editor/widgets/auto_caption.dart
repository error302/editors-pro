import 'dart:convert' show utf8;
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/extensions/context_extensions.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/project_model.dart';
import '../../projects/providers/project_provider.dart';
import '../providers/transcription_provider.dart';

/// Captions panel: import SRT/VTT, edit cues, add them to the timeline.
///
/// This used to offer microphone "auto transcription". The engine's
/// transcription is a simulation that returns canned phrases, so that
/// button was removed rather than dressed up as a real feature: nothing
/// here claims to recognize speech. Everything below works offline on
/// caption files the user supplies:
///
/// * pick an `.srt`/`.vtt` file (or paste its text),
/// * review/edit/select the imported cues,
/// * add selected cues as text clips on the project's text track
///   (real engine text clips — they preview, export and persist), and
/// * copy the cues back out as SRT or VTT text.
class AutoCaption extends ConsumerStatefulWidget {
  const AutoCaption({super.key, this.trackId});

  /// Text track to add captions to. When null, the project's first text
  /// track is used; when the project has none, adding fails with a
  /// message instead of pretending to succeed.
  final String? trackId;

  @override
  ConsumerState<AutoCaption> createState() => _AutoCaptionState();
}

/// Preferred name for the panel; [AutoCaption] is the historical name.
typedef CaptionsPanel = AutoCaption;

class _AutoCaptionState extends ConsumerState<AutoCaption> {
  String? _editingSegmentId;
  late TextEditingController _editController;
  late FocusNode _editFocusNode;
  final TextEditingController _pasteController = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _editController = TextEditingController();
    _editFocusNode = FocusNode();
  }

  @override
  void dispose() {
    _editController.dispose();
    _editFocusNode.dispose();
    _pasteController.dispose();
    super.dispose();
  }

  bool _looksLikeVtt(String content) {
    final trimmed = content.trimLeft();
    return trimmed.startsWith('WEBVTT') ||
        trimmed.contains('-->') && trimmed.contains('.000');
  }

  Future<void> _importFromFile() async {
    setState(() => _busy = true);
    try {
      // FileType.any (not custom extensions): file_picker's Android side
      // throws "Unsupported filter" for extension lists with no MIME
      // mapping (device-verified for .cube LUTs). The .srt/.vtt name
      // check below enforces the format instead.
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withReadStream: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.single;
      final lowerName = file.name.toLowerCase();
      final isVtt = lowerName.endsWith('.vtt');
      if (!isVtt && !lowerName.endsWith('.srt')) {
        throw const FormatException(
            'Please choose an SRT (.srt) or WebVTT (.vtt) caption file.');
      }
      final String content;
      if (file.readStream != null) {
        final bytes = await file.readStream!
            .fold<List<int>>(<int>[], (a, b) => a..addAll(b));
        content = utf8.decode(bytes);
      } else if (file.path != null) {
        content = await File(file.path!).readAsString();
      } else {
        throw const FormatException('The selected caption file could not be read.');
      }
      if (!mounted) return;
      ref.read(transcriptionProvider.notifier).importCaptions(
            content,
            isVtt: isVtt,
            sourceName: file.name,
          );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Caption import failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _importPasted() {
    final content = _pasteController.text.trim();
    if (content.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Paste SRT or VTT text first.')),
      );
      return;
    }
    ref.read(transcriptionProvider.notifier).importCaptions(
          content,
          isVtt: _looksLikeVtt(content),
          sourceName: 'Pasted captions',
        );
    final error = ref.read(transcriptionProvider).errorMessage;
    if (error != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error)),
      );
    }
  }

  Future<void> _addToTimeline() async {
    final state = ref.read(transcriptionProvider);
    if (state.selectedCount == 0) return;
    final trackId = widget.trackId ??
        ref
            .read(currentProjectProvider)
            ?.tracks
            .where((t) => t.trackType == TrackType.text)
            .firstOrNull
            ?.id;
    if (trackId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
              'No text track on this timeline, so captions were not added.'),
        ),
      );
      return;
    }
    setState(() => _busy = true);
    final total = state.selectedCount;
    final added =
        await ref.read(transcriptionProvider.notifier).addSelectedToTimeline(
              trackId: trackId,
            );
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added > 0
              ? 'Added $added of $total captions to the timeline'
              : 'No captions were added (the editing engine may not be ready).',
        ),
      ),
    );
  }

  Future<void> _showGeneratedCaptions({
    required String title,
    required String content,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(
              content,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: content));
              if (!dialogContext.mounted) return;
              Navigator.pop(dialogContext);
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('$title copied to clipboard')),
              );
            },
            child: const Text('Copy'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(transcriptionProvider);

    return Container(
      padding: const EdgeInsets.all(AppTheme.spacing12),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        border: Border.all(
          color: AppTheme.textDisabled.withValues(alpha: 0.1),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(
                Icons.closed_caption_outlined,
                size: 20,
                color: AppTheme.secondary,
              ),
              const SizedBox(width: 8),
              Text(
                'Captions',
                style: context.textTheme.titleSmall?.copyWith(
                  color: AppTheme.textPrimary,
                ),
              ),
              const Spacer(),
              if (state.hasSegments)
                Text(
                  '${state.selectedCount}/${state.segments.length} cues',
                  style: context.textTheme.bodySmall?.copyWith(
                    color: AppTheme.textSecondary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppTheme.spacing8),
          Text(
            'Import an SRT or VTT file to add its cues as text clips. '
            'Automatic speech recognition is not built into this app, so '
            'no transcription button is offered.',
            style: context.textTheme.bodySmall?.copyWith(
              color: AppTheme.textSecondary,
            ),
          ),
          const SizedBox(height: AppTheme.spacing12),
          SizedBox(
            width: double.infinity,
            height: 40,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : _importFromFile,
              icon: _busy
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.file_upload_outlined, size: 16),
              label: const Text('Import SRT/VTT file'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.secondary,
                side: const BorderSide(color: AppTheme.secondary, width: 1.5),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                ),
              ),
            ),
          ),
          const SizedBox(height: AppTheme.spacing8),
          TextField(
            key: const ValueKey('caption-paste-input'),
            controller: _pasteController,
            minLines: 2,
            maxLines: 4,
            style: context.textTheme.bodySmall,
            decoration: InputDecoration(
              hintText: '…or paste SRT/VTT text here',
              hintStyle: const TextStyle(color: AppTheme.textDisabled),
              filled: true,
              fillColor: AppTheme.surfaceVariant,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                borderSide: BorderSide.none,
              ),
              contentPadding: const EdgeInsets.all(12),
            ),
          ),
          const SizedBox(height: AppTheme.spacing8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('caption-import-pasted'),
              onPressed: _busy ? null : _importPasted,
              icon: const Icon(Icons.content_paste, size: 16),
              label: const Text('Import pasted captions'),
            ),
          ),
          if (state.errorMessage != null) ...[
            const SizedBox(height: AppTheme.spacing8),
            _buildErrorMessage(state),
          ],
          if (state.hasSegments) ...[
            const SizedBox(height: AppTheme.spacing16),
            _buildSegmentControls(state),
            const SizedBox(height: AppTheme.spacing8),
            _buildSegmentsPreview(state),
            const SizedBox(height: AppTheme.spacing12),
            _buildExportButtons(state),
            const SizedBox(height: AppTheme.spacing8),
            _buildAddToTimelineButton(state),
            const SizedBox(height: AppTheme.spacing12),
            _buildCaptionStyleRow(state),
          ],
        ],
      ),
    );
  }

  Widget _buildErrorMessage(TranscriptionState state) {
    return Container(
      padding: const EdgeInsets.all(AppTheme.spacing8),
      decoration: BoxDecoration(
        color: AppTheme.error.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
        border: Border.all(
          color: AppTheme.error.withValues(alpha: 0.3),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, size: 16, color: AppTheme.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              state.errorMessage!,
              style: context.textTheme.bodySmall?.copyWith(
                color: AppTheme.error,
              ),
            ),
          ),
          InkWell(
            onTap: () =>
                ref.read(transcriptionProvider.notifier).clearErrorMessage(),
            child: const Icon(Icons.close, size: 14, color: AppTheme.error),
          ),
        ],
      ),
    );
  }

  Widget _buildSegmentControls(TranscriptionState state) {
    final allSelected = state.allSelected;
    return Row(
      children: [
        Text(
          'CAPTION CUES${state.sourceName != null ? ' · ${state.sourceName}' : ''}',
          style: context.textTheme.labelMedium?.copyWith(
            color: AppTheme.textDisabled,
            letterSpacing: 1,
          ),
        ),
        const Spacer(),
        InkWell(
          onTap: () =>
              ref.read(transcriptionProvider.notifier).toggleSelectAll(),
          borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: allSelected
                  ? AppTheme.secondary.withValues(alpha: 0.1)
                  : AppTheme.surfaceVariant,
              borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
              border: Border.all(
                color: allSelected
                    ? AppTheme.secondary.withValues(alpha: 0.3)
                    : Colors.transparent,
                width: 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  allSelected ? Icons.deselect : Icons.select_all,
                  size: 14,
                  color: allSelected
                      ? AppTheme.secondary
                      : AppTheme.textSecondary,
                ),
                const SizedBox(width: 4),
                Text(
                  allSelected ? 'Deselect All' : 'Select All',
                  style: context.textTheme.bodySmall?.copyWith(
                    color: allSelected
                        ? AppTheme.secondary
                        : AppTheme.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSegmentsPreview(TranscriptionState state) {
    return Container(
      constraints: const BoxConstraints(maxHeight: 240),
      decoration: BoxDecoration(
        color: AppTheme.surfaceVariant.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
      ),
      child: ListView.separated(
        shrinkWrap: true,
        padding: const EdgeInsets.all(8),
        itemCount: state.segments.length,
        separatorBuilder: (_, __) => const SizedBox(height: 4),
        itemBuilder: (context, index) {
          final seg = state.segments[index];
          return _SegmentPreviewItem(
            segment: seg,
            isEditing: _editingSegmentId == seg.id,
            editController: _editController,
            editFocusNode: _editFocusNode,
            onTap: () => _onSegmentTap(seg),
            onSelectionToggle: () {
              ref
                  .read(transcriptionProvider.notifier)
                  .toggleSegmentSelection(seg.id);
            },
            onEditSubmit: (newText) {
              ref
                  .read(transcriptionProvider.notifier)
                  .updateSegmentText(seg.id, newText);
              setState(() => _editingSegmentId = null);
            },
            onEditCancel: () {
              setState(() => _editingSegmentId = null);
            },
          );
        },
      ),
    );
  }

  void _onSegmentTap(TranscriptionSegmentData segment) {
    setState(() {
      _editingSegmentId = segment.id;
      _editController.text = segment.text;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _editFocusNode.requestFocus();
    });
  }

  Widget _buildExportButtons(TranscriptionState state) {
    final hasSelected = state.selectedCount > 0;
    return Row(
      children: [
        Expanded(
          child: SizedBox(
            height: 32,
            child: OutlinedButton.icon(
              key: const ValueKey('caption-copy-srt'),
              onPressed: hasSelected
                  ? () => _showGeneratedCaptions(
                        title: 'SRT captions',
                        content: state.toSrt(),
                      )
                  : null,
              icon: const Icon(Icons.subtitles, size: 14),
              label: const Text('Copy SRT', style: TextStyle(fontSize: 11)),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.secondary,
                side: BorderSide(
                  color:
                      hasSelected ? AppTheme.secondary : AppTheme.textDisabled,
                  width: 1,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: SizedBox(
            height: 32,
            child: OutlinedButton.icon(
              key: const ValueKey('caption-copy-vtt'),
              onPressed: hasSelected
                  ? () => _showGeneratedCaptions(
                        title: 'VTT captions',
                        content: state.toVtt(),
                      )
                  : null,
              icon: const Icon(Icons.closed_caption, size: 14),
              label: const Text('Copy VTT', style: TextStyle(fontSize: 11)),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.secondary,
                side: BorderSide(
                  color:
                      hasSelected ? AppTheme.secondary : AppTheme.textDisabled,
                  width: 1,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Caption look applied to cues added to the timeline (same preset
  /// definitions as the Text panel's style row).
  Widget _buildCaptionStyleRow(TranscriptionState state) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'CAPTION STYLE',
          style: context.textTheme.labelMedium?.copyWith(
            color: AppTheme.textDisabled,
            letterSpacing: 1,
          ),
        ),
        const SizedBox(height: AppTheme.spacing8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: captionStylePresets.map((preset) {
            final isSelected = state.captionStyleId == preset.id;
            return InkWell(
              key: ValueKey('caption-style-${preset.id}'),
              onTap: () => ref
                  .read(transcriptionProvider.notifier)
                  .selectCaptionStyle(preset.id),
              borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: isSelected
                      ? AppTheme.secondary.withValues(alpha: 0.15)
                      : AppTheme.surfaceVariant,
                  borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                  border: Border.all(
                    color: isSelected
                        ? AppTheme.secondary
                        : AppTheme.textDisabled.withValues(alpha: 0.3),
                    width: 1,
                  ),
                ),
                child: Text(
                  preset.name,
                  style: context.textTheme.bodySmall?.copyWith(
                    color: isSelected
                        ? AppTheme.secondary
                        : AppTheme.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildAddToTimelineButton(TranscriptionState state) {
    final selectedCount = state.selectedCount;
    return SizedBox(
      width: double.infinity,
      height: 40,
      child: ElevatedButton.icon(
        key: const ValueKey('caption-add-to-timeline'),
        onPressed: selectedCount > 0 && !_busy ? _addToTimeline : null,
        icon: const Icon(Icons.subtitles, size: 16),
        label: Text(
          'Add $selectedCount Caption${selectedCount == 1 ? '' : 's'} to Timeline',
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: AppTheme.secondary,
          foregroundColor: Colors.white,
          disabledBackgroundColor: AppTheme.textDisabled.withValues(alpha: 0.3),
          disabledForegroundColor: AppTheme.textDisabled,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
          ),
        ),
      ),
    );
  }
}

/// Individual cue preview item with editing and selection support.
class _SegmentPreviewItem extends StatelessWidget {
  const _SegmentPreviewItem({
    required this.segment,
    required this.isEditing,
    required this.editController,
    required this.editFocusNode,
    required this.onTap,
    required this.onSelectionToggle,
    required this.onEditSubmit,
    required this.onEditCancel,
  });
  final TranscriptionSegmentData segment;
  final bool isEditing;
  final TextEditingController editController;
  final FocusNode editFocusNode;
  final VoidCallback onTap;
  final VoidCallback onSelectionToggle;
  final ValueChanged<String> onEditSubmit;
  final VoidCallback onEditCancel;

  @override
  Widget build(BuildContext context) {
    final dimmed = !segment.selected && !isEditing;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: dimmed
            ? AppTheme.cardColor.withValues(alpha: 0.5)
            : isEditing
                ? AppTheme.secondary.withValues(alpha: 0.08)
                : AppTheme.success.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(4),
        border: isEditing
            ? Border.all(
                color: AppTheme.secondary.withValues(alpha: 0.4),
                width: 1,
              )
            : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: onSelectionToggle,
            child: Padding(
              padding: const EdgeInsets.only(top: 2, right: 6),
              child: Icon(
                segment.selected
                    ? Icons.check_box
                    : Icons.check_box_outline_blank,
                size: 16,
                color: segment.selected
                    ? AppTheme.secondary
                    : AppTheme.textDisabled,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            decoration: BoxDecoration(
              color: AppTheme.secondary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(3),
            ),
            child: Text(
              segment.startTimeFormatted,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                fontFamily: 'monospace',
                color: dimmed ? AppTheme.textDisabled : AppTheme.secondary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: isEditing
                ? TextField(
                    controller: editController,
                    focusNode: editFocusNode,
                    style: context.textTheme.bodySmall?.copyWith(
                      color: AppTheme.textPrimary,
                      fontSize: 12,
                    ),
                    decoration: const InputDecoration(
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                      border: InputBorder.none,
                    ),
                    onSubmitted: onEditSubmit,
                  )
                : GestureDetector(
                    onTap: onTap,
                    child: Text(
                      segment.text,
                      style: context.textTheme.bodySmall?.copyWith(
                        color: dimmed
                            ? AppTheme.textDisabled
                            : AppTheme.textPrimary,
                        fontSize: 12,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
          ),
          if (isEditing)
            GestureDetector(
              onTap: () => onEditSubmit(editController.text),
              child: const Padding(
                padding: EdgeInsets.only(top: 2, left: 4),
                child: Icon(
                  Icons.check,
                  size: 14,
                  color: AppTheme.secondary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
