import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../data/models/project_model.dart';
import '../../projects/providers/project_provider.dart';
import '../providers/editor_provider.dart';

/// Multicam angle switcher.
///
/// Each angle is one video track on the timeline. Tapping an angle makes
/// that track the visible, unmuted one and hides/mutes the other video
/// tracks through the engine's persisted per-track flags (see
/// `EditorNotifier.switchMulticamAngle`), so the choice holds in preview,
/// export and after save/reopen.
///
/// Scope, stated honestly in the UI: the switch applies to the whole
/// timeline. Track visibility/mute are per-track flags in the engine, so
/// this panel does not record time-based live cuts; build those by
/// splitting clips and toggling track visibility by hand. There is also
/// no audio cross-correlation sync here: angles are expected to already
/// sit at the same timeline positions (import them aligned, or slip them
/// into place first).
class MulticamSwitcher extends StatelessWidget {
  const MulticamSwitcher({
    required this.angles,
    required this.activeAngleIndex,
    required this.onSwitchAngle,
    this.isSwitching = false,
    super.key,
  });

  final List<MulticamAngle> angles;

  /// Index of the visible angle track, or -1 when none is visible.
  final int activeAngleIndex;
  final void Function(int angleIndex) onSwitchAngle;

  /// True while a switch is being applied to the engine; tiles are
  /// disabled so rapid taps cannot issue overlapping toggles.
  final bool isSwitching;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              'Multicam angles',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Spacer(),
            if (activeAngleIndex >= 0 && activeAngleIndex < angles.length)
              const Row(
                children: [
                  Icon(Icons.check_circle, color: Colors.green, size: 16),
                  SizedBox(width: 4),
                  Text(
                    'Angle live',
                    style: TextStyle(color: Colors.green, fontSize: 12),
                  ),
                ],
              ),
          ],
        ),
        const SizedBox(height: AppTheme.spacing8),
        Text(
          'Tap an angle to make its video track visible and audible for '
          'the whole timeline. Other video tracks are hidden and muted.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.textSecondary,
              ),
        ),
        const SizedBox(height: AppTheme.spacing16),
        Expanded(
          child: GridView.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: AppTheme.spacing8,
              mainAxisSpacing: AppTheme.spacing8,
              childAspectRatio: 16 / 11,
            ),
            itemCount: angles.length,
            itemBuilder: (context, i) {
              final angle = angles[i];
              final isActive = i == activeAngleIndex;
              return Semantics(
                button: true,
                enabled: !isSwitching,
                label: isActive
                    ? '${angle.label}, active angle'
                    : 'Switch to ${angle.label}',
                child: GestureDetector(
                  onTap: isSwitching || isActive
                      ? null
                      : () => onSwitchAngle(i),
                  child: Container(
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: isActive
                            ? Colors.blue
                            : Colors.grey.withValues(alpha: 0.3),
                        width: isActive ? 3 : 1,
                      ),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Stack(
                      children: [
                        Container(
                          decoration: BoxDecoration(
                            color: Colors.black,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: angle.thumbnail != null
                              ? Image.memory(angle.thumbnail!,
                                  fit: BoxFit.cover)
                              : Center(
                                  child: Icon(
                                    Icons.videocam,
                                    color:
                                        Colors.grey.withValues(alpha: 0.5),
                                  ),
                                ),
                        ),
                        Positioned(
                          top: 4,
                          left: 4,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.7),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              angle.label,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                        if (isActive)
                          Positioned(
                            top: 4,
                            right: 4,
                            child: Container(
                              padding: const EdgeInsets.all(4),
                              decoration: const BoxDecoration(
                                color: Colors.red,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.fiber_manual_record,
                                color: Colors.white,
                                size: 12,
                              ),
                            ),
                          ),
                        if (angle.isAudioSource)
                          Positioned(
                            bottom: 4,
                            right: 4,
                            child: Container(
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: Colors.green.withValues(alpha: 0.8),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Icon(
                                Icons.graphic_eq,
                                color: Colors.white,
                                size: 14,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: AppTheme.spacing8),
        Container(
          padding: const EdgeInsets.all(AppTheme.spacing8),
          decoration: BoxDecoration(
            color: Colors.blue.withValues(alpha: 0.1),
            border: Border.all(color: Colors.blue.withValues(alpha: 0.5)),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              const Icon(Icons.info_outline, color: Colors.blue, size: 20),
              const SizedBox(width: AppTheme.spacing8),
              Expanded(
                child: Text(
                  'Whole-timeline switch: audio follows the active angle. '
                  'For a board feed that plays regardless of angle, keep it '
                  'on a separate audio track. For cuts at specific moments, '
                  'split the clips and toggle tracks by hand.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Panel bound to the open project: one angle per video track that has
/// clips. With fewer than two such tracks it explains what is missing
/// instead of showing inert controls.
class MulticamPanel extends ConsumerStatefulWidget {
  const MulticamPanel({super.key});

  @override
  ConsumerState<MulticamPanel> createState() => _MulticamPanelState();
}

class _MulticamPanelState extends ConsumerState<MulticamPanel> {
  bool _switching = false;

  Future<void> _switchTo(String trackId) async {
    if (_switching) return;
    setState(() => _switching = true);
    final applied =
        await ref.read(editorProvider.notifier).switchMulticamAngle(trackId);
    if (!mounted) return;
    setState(() => _switching = false);
    if (!applied) {
      final error = ref.read(editorProvider).lastError;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error ?? 'Could not switch angle.'),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final project = ref.watch(currentProjectProvider);
    final videoTracks = [
      for (final track in project?.tracks ?? const <TrackModel>[])
        if (track.trackType == TrackType.video && track.clips.isNotEmpty)
          track,
    ];
    if (videoTracks.length < 2) {
      return Padding(
        padding: const EdgeInsets.all(AppTheme.spacing16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Multicam angles',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: AppTheme.spacing8),
            Text(
              videoTracks.isEmpty
                  ? 'Add at least two video tracks with clips to switch '
                      'between camera angles. Each video track becomes '
                      'one angle here.'
                  : 'This timeline has one video track with clips. Add '
                      'another video track (a second angle of the same '
                      'moment) to switch between angles.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: AppTheme.textSecondary,
                  ),
            ),
          ],
        ),
      );
    }
    final activeIndex =
        videoTracks.indexWhere((track) => track.visible);
    final angles = [
      for (var i = 0; i < videoTracks.length; i++)
        MulticamAngle(
          label: videoTracks[i].name,
          trackId: videoTracks[i].id,
          isAudioSource: i == activeIndex,
        ),
    ];
    return Padding(
      padding: const EdgeInsets.all(AppTheme.spacing12),
      child: MulticamSwitcher(
        angles: angles,
        activeAngleIndex: activeIndex,
        isSwitching: _switching,
        onSwitchAngle: (index) => _switchTo(videoTracks[index].id),
      ),
    );
  }
}

/// One camera angle: a video track on the timeline.
class MulticamAngle {
  const MulticamAngle({
    required this.label,
    required this.trackId,
    this.thumbnail,
    this.isAudioSource = false,
  });

  final String label;

  /// The video track that holds this angle's clips.
  final String trackId;
  final Uint8List? thumbnail;

  /// True for the currently audible (visible) angle.
  final bool isAudioSource;
}
