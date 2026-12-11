import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/openai_edit_client.dart';
import '../../ai/providers/ai_providers.dart';
import '../../projects/providers/project_provider.dart';
import '../providers/editor_provider.dart';
import '../services/openai_smart_edit.dart';
import '../services/smart_edit_plan.dart';

class SmartEditPanel extends ConsumerStatefulWidget {
  const SmartEditPanel({super.key});

  @override
  ConsumerState<SmartEditPanel> createState() => _SmartEditPanelState();
}

class _SmartEditPanelState extends ConsumerState<SmartEditPanel> {
  final _request = TextEditingController();
  final _reviewHeading = GlobalKey();
  SmartEditPlan? _plan;
  String? _status;
  bool _applying = false;
  bool _requesting = false;
  bool _fromOpenAi = false;

  @override
  void dispose() {
    _request.dispose();
    super.dispose();
  }

  void _review(SmartEditTarget target, EditorState editor) {
    FocusScope.of(context).unfocus();
    try {
      final plan = SmartEditPlan.fromRequest(
        _request.text,
        target: target,
        playheadMs: editor.currentTimeMs,
        revision: editor.renderRevision,
      );
      _showPlan(plan);
    } on FormatException catch (error) {
      setState(() {
        _plan = null;
        _status = error.message;
      });
    }
  }

  void _showPlan(SmartEditPlan plan, {bool fromOpenAi = false}) {
    setState(() {
      _plan = plan;
      _fromOpenAi = fromOpenAi;
      _status = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_reviewHeading.currentContext case final heading?) {
        Scrollable.ensureVisible(heading,
            duration: const Duration(milliseconds: 180));
      }
    });
  }

  bool _sameTimeline(SmartEditTarget target, int revision) {
    final state = ref.read(editorProvider);
    return state.renderRevision == revision &&
        !state.isImporting &&
        !state.isExporting &&
        smartEditTarget(
                ref.read(currentProjectProvider), state.selectedClipId) ==
            target;
  }

  Future<void> _reviewWithOpenAi(
      SmartEditTarget target, EditorState editor) async {
    if (_requesting ||
        _applying ||
        !ref.read(aiExecutionModeProvider).allowsConnected) return;
    FocusScope.of(context).unfocus();
    final prompt = _request.text.trim();
    if (prompt.isEmpty) {
      setState(() => _status = 'Describe one edit first.');
      return;
    }
    setState(() {
      _requesting = true;
      _status = null;
    });
    try {
      final service = ref.read(openAiSmartEditProvider);
      final model = await service.configuredModel();
      if (!mounted) return;
      if (model == null) {
        setState(() =>
            _status = 'Add your model and API key in SmartEdit settings.');
        return;
      }
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Ask OpenAI to suggest an edit?'),
          content: Text(
            'Send your request, the selected clip’s timeline bounds, and the playhead time to $model. '
            'Your media stays on this device. Your OpenAI account may be charged.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Send request'),
            ),
          ],
        ),
      );
      if (!mounted ||
          approved != true ||
          !ref.read(aiExecutionModeProvider).allowsConnected) return;
      final revision = editor.renderRevision;
      if (!_sameTimeline(target, revision)) {
        setState(
            () => _status = 'The clip or timeline changed. Review a new plan.');
        return;
      }
      setState(() => _plan = null);
      final plan = await service.propose(
        prompt: prompt,
        target: target,
        revision: revision,
        playheadMs: editor.currentTimeMs,
        confirmedModel: model,
      );
      if (!mounted) return;
      if (!_sameTimeline(target, revision)) {
        setState(() => _status =
            'The clip or timeline changed while waiting. Review a new plan.');
        return;
      }
      _showPlan(plan, fromOpenAi: true);
    } on OpenAiEditException catch (error) {
      if (mounted) setState(() => _status = error.message);
    } on FormatException catch (error) {
      if (mounted) setState(() => _status = error.message);
    } catch (_) {
      if (mounted)
        setState(() => _status = 'Could not request an OpenAI proposal.');
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }

  Future<void> _apply(SmartEditPlan plan) async {
    if (_applying) return;
    setState(() => _applying = true);
    final applied =
        await ref.read(editorProvider.notifier).applySmartEdit(plan);
    if (!mounted) return;
    setState(() {
      _applying = false;
      if (applied) _plan = null;
      _status = applied
          ? 'Edit applied. You can undo it from the timeline.'
          : ref.read(editorProvider).lastError ?? 'Could not apply this edit.';
    });
  }

  Future<void> _analyzeAudio(SmartEditTarget target, int revision,
      {required bool beats}) async {
    FocusScope.of(context).unfocus();
    setState(() {
      _requesting = true;
      _plan = null;
      _status = null;
    });
    try {
      final plan = await ref.read(editorProvider.notifier).analyzeClipAudio(
            target,
            revision,
            beats: beats,
          );
      if (!mounted) return;
      if (!_sameTimeline(target, revision)) {
        setState(
            () => _status = 'The clip or timeline changed. Analyze it again.');
      } else if (plan == null) {
        setState(() => _status = beats
            ? 'No clear beats found in the selected clip.'
            : 'No safe trim found at the clip edges.');
      } else {
        _showPlan(plan);
      }
    } catch (error) {
      if (mounted) setState(() => _status = error.toString());
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final editor = ref.watch(editorProvider);
    final mode = ref.watch(aiExecutionModeProvider);
    final project = ref.watch(currentProjectProvider);
    final target = smartEditTarget(project, editor.selectedClipId);
    final name = project?.mediaAssets
        .where((asset) => asset.id == target?.assetId)
        .firstOrNull
        ?.fileName;
    final trackName = project?.tracks
        .where((track) => track.id == target?.trackId)
        .firstOrNull
        ?.name;
    final plan = _plan;
    final ready = !_applying &&
        !_requesting &&
        !editor.isImporting &&
        !editor.isExporting;
    final currentPlan = plan?.matches(target, editor.renderRevision) ?? false;

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
      children: [
        Text(target == null
            ? 'Select an unlocked video or audio clip.'
            : '${name ?? trackName ?? 'Selected clip'} · ${_time(target.startMs)} to ${_time(target.startMs + target.durationMs)}'),
        const SizedBox(height: 8),
        TextField(
          controller: _request,
          enabled: target != null && ready,
          maxLength: 160,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(
            labelText: 'Describe a cut or trim',
            hintText: 'Split at 3s and 8s',
          ),
          onChanged: (_) => setState(() {
            _plan = null;
            _status = null;
          }),
          onSubmitted:
              target == null || !ready ? null : (_) => _review(target, editor),
        ),
        Wrap(
          spacing: 8,
          children: [
            if (mode.offersLocal)
              OutlinedButton(
                onPressed: target == null || !ready
                    ? null
                    : () => _analyzeAudio(target, editor.renderRevision,
                        beats: false),
                child: const Text('Trim silent edges'),
              ),
            if (mode.offersLocal)
              OutlinedButton(
                onPressed: target == null || !ready
                    ? null
                    : () => _analyzeAudio(target, editor.renderRevision,
                        beats: true),
                child: const Text('Find beat cuts'),
              ),
            OutlinedButton(
              onPressed: target == null || !ready
                  ? null
                  : () => _review(target, editor),
              child: const Text('Review edit'),
            ),
            if (mode.allowsConnected)
              OutlinedButton(
                onPressed: target == null || !ready
                    ? null
                    : () => _reviewWithOpenAi(target, editor),
                child: const Text('Review with OpenAI'),
              ),
          ],
        ),
        // Status near the top: at the end of the list it fell below
        // the fold in short panels and errors looked like nothing
        // happened.
        if (_status case final message?)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(liveRegion: true, child: Text(message)),
          ),
        if (_requesting) const LinearProgressIndicator(),
        if (plan != null) ...[
          const Divider(),
          Text(
            currentPlan
                ? '${_fromOpenAi ? 'OpenAI proposal: ' : ''}${_summary(plan)}'
                : 'The clip or timeline changed. Review a new plan.',
            key: _reviewHeading,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          if (currentPlan)
            Wrap(
              spacing: 8,
              children: [
                for (final (time, label) in _previewPoints(plan))
                  TextButton(
                    onPressed: ready
                        ? () {
                            final notifier = ref.read(editorProvider.notifier);
                            if (ref.read(editorProvider).isPlaying) {
                              notifier.togglePlayback();
                            }
                            notifier.seekTo(time);
                          }
                        : null,
                    child: Text(label),
                  ),
                FilledButton(
                  onPressed: ready ? () => _apply(plan) : null,
                  child: const Text('Apply edit'),
                ),
                TextButton(
                  onPressed: ready
                      ? () => setState(() {
                            _plan = null;
                            _status = null;
                          })
                      : null,
                  child: const Text('Cancel'),
                ),
              ],
            ),
        ],
      ],
    );
  }

  static String _summary(SmartEditPlan plan) => switch (plan.command) {
        SmartEditCommand.split => plan.timesMs.length == 1
            ? 'Split at ${_time(plan.timeMs)} into two clips.'
            : '${plan.timesMs.length} cuts make ${plan.timesMs.length + 1} clips. Undo restores the original clip.',
        SmartEditCommand.trimStart =>
          'Trim start to ${_time(plan.timeMs)}. Remove ${_time(plan.removedMs)} from this clip.',
        SmartEditCommand.trimEnd =>
          'Trim end to ${_time(plan.timeMs)}. Remove ${_time(plan.removedMs)} from this clip.',
        SmartEditCommand.keepRange =>
          'Keep ${_time(plan.keep!.startMs)} to ${_time(plan.keep!.endMs)} in ${plan.timesMs.length + 1} ${plan.timesMs.isEmpty ? 'clip' : 'clips'}. Remove ${_time(plan.removedMs)} from the edges.',
      };

  static Iterable<(int, String)> _previewPoints(SmartEditPlan plan) sync* {
    final keep = plan.keep;
    if (keep != null) yield (keep.startMs, 'View retained start');
    for (final time in plan.timesMs) {
      yield (
        time,
        keep == null && plan.timesMs.length == 1
            ? 'View edit point'
            : 'View ${_time(time)}'
      );
    }
    if (keep != null) yield (keep.endMs - 1, 'View retained end');
  }

  static String _time(int ms) {
    final seconds = ms ~/ 1000;
    final hours = seconds ~/ 3600;
    final minutes = hours == 0 ? seconds ~/ 60 : seconds ~/ 60 % 60;
    final fraction = ms % 1000;
    return '${hours == 0 ? '' : '$hours:'}'
        '${minutes.toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}'
        '${fraction == 0 ? '' : '.${fraction.toString().padLeft(3, '0')}'}';
  }
}
