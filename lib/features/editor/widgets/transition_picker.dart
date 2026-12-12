import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/extensions/context_extensions.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/studio_motion.dart';
import '../../../data/models/project_model.dart';
import '../../../src/rust/api/bridge_api.dart';
import '../../projects/providers/project_provider.dart';
import '../providers/editor_provider.dart';

/// Transition picker — shows available transition types and lets the user
/// apply one to the selected clip's in-point or out-point.
class TransitionPicker extends ConsumerStatefulWidget {
  const TransitionPicker({this.closeOnApply = true, super.key});

  final bool closeOnApply;

  @override
  ConsumerState<TransitionPicker> createState() => _TransitionPickerState();
}

class _TransitionPickerState extends ConsumerState<TransitionPicker> {
  static const _motionOptions = {
    'auto': 'Default',
    'linear': 'Linear',
    'ease_in': 'Ease in',
    'ease_out': 'Ease out',
    'ease_in_out': 'Ease in and out',
  };
  List<TransitionTypeInfo> _transitions = [];
  bool _isApplying = false;
  bool _isLoading = true;
  String _direction = 'out'; // "in" or "out"
  int? _draftDurationMs;
  String? _draftEasing;
  bool _autoTargeted = false;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
    // Same rule as Effects/Speed: with nothing selected, target the
    // clip under the playhead instead of opening a dead panel.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(editorProvider).selectedClipId != null) return;
      final target = _playheadClipId();
      if (target != null) {
        setState(() => _autoTargeted = true);
        ref.read(editorProvider.notifier).selectClip(target);
      }
    });
  }

  String? _playheadClipId() {
    final project = ref.read(currentProjectProvider);
    if (project == null) return null;
    final timeMs = ref.read(editorProvider).currentTimeMs;
    for (final track in project.tracks) {
      if (track.locked || !track.visible) continue;
      if (track.trackType != TrackType.video &&
          track.trackType != TrackType.text) {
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

  Future<void> _loadCatalog() async {
    final notifier = ref.read(editorProvider.notifier);
    final catalog = await notifier.getTransitionCatalog();
    if (mounted) {
      setState(() {
        _transitions = catalog;
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final editorState = ref.watch(editorProvider);
    final project = ref.watch(currentProjectProvider);
    final selectedClip = project?.tracks
        .expand((track) => track.clips)
        .where((clip) => clip.id == editorState.selectedClipId)
        .firstOrNull;
    final selectedTransition = _direction == 'in'
        ? selectedClip?.transitionIn
        : selectedClip?.transitionOut;
    final durationMs =
        _draftDurationMs ?? selectedTransition?.durationMs ?? 500;
    final savedEasing = selectedTransition?.easing ?? 'auto';
    final easing = _draftEasing ??
        (_motionOptions.containsKey(savedEasing) ? savedEasing : 'auto');
    final canApply = selectedClip != null && !_isApplying;

    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      children: [
        if (_autoTargeted && selectedClip != null)
          const Padding(
            padding: EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Text(
              'Applying to the clip under the playhead — tap a clip to choose another.',
              style: TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
            ),
          ),
        // Direction selector
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Cut edge',
                style: context.textTheme.labelMedium?.copyWith(
                  color: AppTheme.textDisabled,
                  letterSpacing: 1,
                ),
              ),
              ChoiceChip(
                label: const Text('Before', style: TextStyle(fontSize: 11)),
                selected: _direction == 'in',
                onSelected: _isApplying ? null : (_) => _selectEdge('in'),
                visualDensity: VisualDensity.compact,
              ),
              ChoiceChip(
                label: const Text('After', style: TextStyle(fontSize: 11)),
                selected: _direction == 'out',
                onSelected: _isApplying ? null : (_) => _selectEdge('out'),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ),

        // Duration slider
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Text('Duration', style: context.textTheme.bodySmall),
              Expanded(
                child: Slider(
                  value: durationMs.clamp(100, 2000).toDouble(),
                  min: 100,
                  max: 2000,
                  divisions: 19,
                  onChanged: canApply
                      ? (v) => setState(() => _draftDurationMs = v.round())
                      : null,
                ),
              ),
              SizedBox(
                width: 50,
                child: Text(
                  '${(durationMs / 1000).toStringAsFixed(1)}s',
                  style: context.textTheme.labelSmall?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                  textAlign: TextAlign.right,
                ),
              ),
            ],
          ),
        ),

        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: DropdownButtonFormField<String>(
            initialValue: easing,
            key: ValueKey((selectedClip?.id, _direction, easing)),
            decoration: const InputDecoration(labelText: 'Motion'),
            isExpanded: true,
            items: [
              for (final option in _motionOptions.entries)
                DropdownMenuItem(value: option.key, child: Text(option.value)),
            ],
            onChanged: canApply
                ? (value) => setState(() => _draftEasing = value)
                : null,
          ),
        ),
        if (selectedTransition != null &&
            (_draftDurationMs != null || _draftEasing != null))
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              onPressed: canApply
                  ? () => _addTransition(
                        selectedTransition.transitionType,
                        durationMs,
                        easing,
                      )
                  : null,
              child: const Text('Apply changes'),
            ),
          ),
        const Divider(height: 1),

        if (_isLoading)
          const LinearProgressIndicator()
        else if (_transitions.isEmpty)
          const ListTile(title: Text('Transitions are unavailable'))
        else
          // Visual tiles like the Effects library: icon, name, and a
          // clear selected state — not a plain text list.
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 118,
              mainAxisExtent: 92,
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
            ),
            itemCount: _transitions.length,
            itemBuilder: (context, index) {
              final transition = _transitions[index];
              final isSelected =
                  selectedTransition?.transitionType.toLowerCase() ==
                      transition.name.replaceAll(' ', '').toLowerCase();
              return StudioPressable(
                enabled: canApply,
                scale: 0.97,
                semanticLabel: transition.displayName,
                onTap: () =>
                    _addTransition(transition.name, durationMs, easing),
                child: Container(
                  decoration: BoxDecoration(
                    color: isSelected
                        ? AppTheme.primary.withValues(alpha: 0.18)
                        : AppTheme.surfaceVariant,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isSelected ? AppTheme.primary : Colors.transparent,
                      width: 1.5,
                    ),
                  ),
                  child: Stack(
                    children: [
                      Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              switch (transition.icon) {
                                'dissolve' => Icons.grain,
                                'wipe_left' || 'wipe_right' => Icons.swap_horiz,
                                'wipe_up' || 'wipe_down' => Icons.swap_vert,
                                'slide_left' => Icons.west,
                                'slide_right' => Icons.east,
                                'circle_wipe' => Icons.circle_outlined,
                                'diagonal_wipe' => Icons.north_east,
                                'clock_wipe' => Icons.schedule,
                                _ => Icons.gradient,
                              },
                              size: 22,
                              color: AppTheme.primaryLight,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              transition.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (isSelected)
                        const Positioned(
                          top: 6,
                          right: 6,
                          child: Icon(
                            Icons.check_circle,
                            size: 16,
                            color: AppTheme.primary,
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        if (selectedTransition != null)
          TextButton(
            onPressed: canApply ? _removeTransition : null,
            child: const Text('Remove transition'),
          ),
      ],
    );
  }

  void _selectEdge(String direction) {
    if (_direction == direction) return;
    setState(() {
      _direction = direction;
      _draftDurationMs = null;
      _draftEasing = null;
    });
  }

  Future<void> _addTransition(
      String typeName, int durationMs, String easing) async {
    setState(() => _isApplying = true);
    final notifier = ref.read(editorProvider.notifier);
    final id = await notifier.addTransition(
      typeName,
      durationMs,
      _direction,
      easing: easing,
    );
    if (!mounted) return;
    setState(() {
      _isApplying = false;
      if (id != null) {
        _draftDurationMs = null;
        _draftEasing = null;
      }
    });
    if (id != null && widget.closeOnApply) Navigator.of(context).pop();
  }

  Future<void> _removeTransition() async {
    setState(() => _isApplying = true);
    await ref.read(editorProvider.notifier).removeTransition(_direction);
    if (mounted) setState(() => _isApplying = false);
  }
}
