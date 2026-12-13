import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/extensions/context_extensions.dart';
import '../../../core/services/engine_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/project_model.dart';
import '../../../src/rust/api/bridge_api.dart' show KeyframeInfo;
import '../../projects/providers/project_provider.dart';
import '../providers/editor_provider.dart';
import 'chroma_key_controls.dart';
import 'color_grading_panel.dart';
import 'film_grain_picker.dart';
import 'keyframe_graph_editor.dart';
import 'lens_correction_panel.dart';
import 'noise_reduction_panel.dart';
import 'stabilization_panel.dart';
import 'transition_picker.dart';

/// Inspector panel - Shows properties of the selected clip or track
class InspectorPanel extends ConsumerWidget {
  const InspectorPanel({super.key, this.scrollController, this.onReplaceSource});
  final ScrollController? scrollController;
  final VoidCallback? onReplaceSource;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final editorState = ref.watch(editorProvider);
    final project = ref.watch(currentProjectProvider);

    // Find the selected clip
    ClipModel? selectedClip;
    TrackModel? selectedTrack;
    if (editorState.selectedClipId != null && project != null) {
      for (final track in project.tracks) {
        for (final clip in track.clips) {
          if (clip.id == editorState.selectedClipId) {
            selectedClip = clip;
            selectedTrack = track;
            break;
          }
        }
        if (selectedClip != null) break;
      }
    }

    // If a track is selected (but no clip), show track properties
    if (selectedClip == null &&
        editorState.selectedTrackId != null &&
        project != null) {
      for (final track in project.tracks) {
        if (track.id == editorState.selectedTrackId) {
          return _buildTrackInspector(context, ref, track);
        }
      }
    }

    if (!editorState.showInspector || selectedClip == null) {
      return _buildEmptyInspector(context);
    }

    final clip = selectedClip;
    final track = selectedTrack;
    final asset = project?.mediaAssets
        .where((asset) => asset.id == clip.assetId)
        .firstOrNull;
    final assetType = asset?.mediaType;
    final clipHasAudio = (track?.trackType == TrackType.audio ||
            track?.trackType == TrackType.video) &&
        (assetType == MediaType.audio || assetType == MediaType.video);

    return Container(
      color: AppTheme.surface,
      child: ListView(
        controller: scrollController,
        padding: const EdgeInsets.all(16),
        children: [
          // Header
          Row(
            children: [
              Text('Inspector', style: context.textTheme.titleMedium),
              const Spacer(),
              IconButton(
                onPressed: () =>
                    ref.read(editorProvider.notifier).selectClip(null),
                icon: const Icon(Icons.close, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Clip type badge
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color:
                  _trackColor(selectedTrack?.trackType).withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              _trackTypeName(selectedTrack?.trackType),
              style: context.textTheme.labelMedium?.copyWith(
                color: _trackColor(selectedTrack?.trackType),
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Timing section
          const _SectionHeader(title: 'Timing'),
          const SizedBox(height: 8),
          _PropertyRow(
            label: 'Start',
            value: Duration(milliseconds: clip.startMs).formatted,
          ),
          _PropertyRow(
            label: 'Duration',
            value: Duration(milliseconds: clip.durationMs).formatted,
          ),
          _PropertyRow(label: 'Trim Start', value: '${clip.trimStartMs}ms'),
          _PropertyRow(label: 'Trim End', value: '${clip.trimEndMs}ms'),
          if (onReplaceSource != null &&
              (track?.trackType == TrackType.video || track?.trackType == TrackType.audio))
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: clip.locked || track?.locked == true ||
                        editorState.isImporting || editorState.isExporting
                    ? null
                    : onReplaceSource,
                icon: const Icon(Icons.swap_horiz),
                label: const Text('Replace source'),
              ),
            ),
          const SizedBox(height: 16),

          // Speed section (enhanced with presets and curve editor link)
          const _SectionHeader(title: 'Speed'),
          const SizedBox(height: 8),
          _SpeedSection(
            clipId: clip.id,
            speed: clip.speed,
            durationMs: clip.durationMs,
            onSpeedChanged: (value) {
              ref.read(editorProvider.notifier).setClipSpeed(clip.id, value);
            },
            frameBlendSlowmo: clip.frameBlendSlowmo,
            onFrameBlendChanged: (value) {
              ref
                  .read(editorProvider.notifier)
                  .setClipFrameBlendSlowmo(clip.id, value);
            },
            onOpenCurveEditor: () {
              ref
                  .read(editorProvider.notifier)
                  .setLeftPanelTab(LeftPanelTab.speed);
            },
          ),
          const SizedBox(height: 16),

          // Interpret footage (per-clip overrides for mistagged
          // phone/camera/game files; video clips only)
          if (track?.trackType == TrackType.video &&
              assetType == MediaType.video) ...[
            const _SectionHeader(title: 'Interpret footage'),
            const SizedBox(height: 8),
            _InterpretFootageSection(
              key: ValueKey(clip.id),
              clip: clip,
              asset: asset,
              enabled: !clip.locked &&
                  track?.locked != true &&
                  !editorState.isImporting &&
                  !editorState.isExporting,
              onChanged: (matrix, range, rotation, fps) => ref
                  .read(editorProvider.notifier)
                  .setClipInterpretation(
                    clip.id,
                    matrix: matrix,
                    range: range,
                    rotation: rotation,
                    fps: fps,
                  ),
            ),
            const SizedBox(height: 16),
          ],

          // Opacity control
          const _SectionHeader(title: 'Opacity'),
          const SizedBox(height: 8),
          _OpacityControl(
            key: ValueKey(clip.id),
            clipId: clip.id,
            opacity: clip.opacity,
            onChanged: (value) {
              ref.read(editorProvider.notifier).addKeyframe(
                    clip.id,
                    'opacity',
                    ref.read(editorProvider).currentTimeMs,
                    value,
                    'Linear',
                  );
            },
          ),
          const SizedBox(height: 16),

          // Keyframe section
          const _SectionHeader(title: 'Keyframes'),
          const SizedBox(height: 8),
          _KeyframeSection(
            clipId: clip.id,
            durationMs: clip.durationMs,
            onOpenGraphEditor: () {
              ref
                  .read(editorProvider.notifier)
                  .setLeftPanelTab(LeftPanelTab.keyframes);
            },
          ),
          const SizedBox(height: 16),

          if (clipHasAudio) ...[
            const _SectionHeader(title: 'Clip audio'),
            _ClipAudioControl(
              key: ValueKey(clip.id),
              clip: clip,
              enabled: !clip.locked && track?.locked != true &&
                  !editorState.isImporting && !editorState.isExporting,
              onVolumeChanged: (volume) => ref.read(editorProvider.notifier)
                  .setClipAudio(clip.id, volume: volume),
              onMuteChanged: (muted) => ref.read(editorProvider.notifier)
                  .setClipAudio(clip.id, muted: muted),
              onPitchLockChanged: (pitchLock) => ref.read(editorProvider.notifier)
                  .setClipAudio(clip.id, pitchLock: pitchLock),
            ),
            const SizedBox(height: 16),
          ],

          // Track volume (show for audio and video tracks)
          if (track != null) ...[
            const _SectionHeader(title: 'Track Volume'),
            const SizedBox(height: 8),
            _VolumeControl(
              volume: track.volume,
              isMuted: track.muted,
              onVolumeChanged: (value) {
                ref
                    .read(editorProvider.notifier)
                    .setTrackVolume(track.id, value);
              },
              onMuteToggled: () {
                ref
                    .read(editorProvider.notifier)
                    .setTrackMuted(track.id, !track.muted);
              },
            ),
            const SizedBox(height: 16),

            // Audio ducking (show for audio tracks)
            if (track.trackType == TrackType.audio) ...[
              const _SectionHeader(title: 'Audio Ducking'),
              const SizedBox(height: 8),
              _DuckingControl(key: ValueKey(track.id), trackId: track.id),
              const SizedBox(height: 16),
            ],
          ],

          // Effects section
          const _SectionHeader(title: 'Effects'),
          const SizedBox(height: 8),
          _EffectsSection(clipId: clip.id, initialEffects: clip.effects),
          const SizedBox(height: 16),

          // Crop & Transform section
          const _SectionHeader(
            title: 'Crop & Transform',
            icon: Icons.crop_rotate,
            iconColor: Colors.teal,
          ),
          const SizedBox(height: 8),
          _CropTransformSection(key: ValueKey(clip.id), clipId: clip.id),
          const SizedBox(height: 16),

          // Chroma Key section (show when a ChromaKey effect is applied to the clip)
          Builder(
            builder: (context) {
              // Check if the clip has a ChromaKey effect
              final chromaKeyEffects = clip.effects.where(
                (e) => e.effectType == 'chroma_key' || e.name == 'Chroma Key',
              );
              if (chromaKeyEffects.isNotEmpty) {
                final chromaKeyEffect = chromaKeyEffects.first;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const _SectionHeader(
                      title: 'Chroma Key',
                      icon: Icons.filter_vintage,
                      iconColor: Colors.green,
                    ),
                    const SizedBox(height: 8),
                    ChromaKeyControls(
                      effectId: chromaKeyEffect.id,
                      clipId: clip.id,
                    ),
                    const SizedBox(height: 16),
                  ],
                );
              }
              return const SizedBox.shrink();
            },
          ),

          // Transitions section
          const _SectionHeader(title: 'Transitions'),
          const SizedBox(height: 8),
          _TransitionsSection(clipId: clip.id),

          // Text properties section (show for text track clips)
          if (track?.trackType == TrackType.text) ...[
            const SizedBox(height: 16),
            const _SectionHeader(title: 'Text Properties'),
            const SizedBox(height: 8),
            _TextPropertiesSection(
              key: ValueKey('text-properties-${clip.id}'),
              clip: clip,
            ),
          ],
        ],
      ),
    );
  }

  /// Build inspector for a selected track (no clip selected)
  Widget _buildTrackInspector(
    BuildContext context,
    WidgetRef ref,
    TrackModel track,
  ) {
    return Container(
      color: AppTheme.surface,
      child: ListView(
        controller: scrollController,
        padding: const EdgeInsets.all(16),
        children: [
          // Header
          Row(
            children: [
              Text('Track Inspector', style: context.textTheme.titleMedium),
              const Spacer(),
              IconButton(
                onPressed: () =>
                    ref.read(editorProvider.notifier).selectTrack(null),
                icon: const Icon(Icons.close, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Track type badge
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: _trackColor(track.trackType).withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              _trackInspectorTypeName(track.trackType),
              style: context.textTheme.labelMedium?.copyWith(
                color: _trackColor(track.trackType),
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Track name
          const _SectionHeader(title: 'Name'),
          const SizedBox(height: 8),
          Text(track.name, style: context.textTheme.bodyMedium),
          const SizedBox(height: 16),

          // Clip count
          _PropertyRow(label: 'Clips', value: '${track.clips.length}'),
          _PropertyRow(label: 'Locked', value: track.locked ? 'Yes' : 'No'),
          _PropertyRow(label: 'Visible', value: track.visible ? 'Yes' : 'No'),
          const SizedBox(height: 16),

          // Volume control
          const _SectionHeader(title: 'Volume'),
          const SizedBox(height: 8),
          _VolumeControl(
            volume: track.volume,
            isMuted: track.muted,
            onVolumeChanged: (value) {
              ref.read(editorProvider.notifier).setTrackVolume(track.id, value);
            },
            onMuteToggled: () {
              ref
                  .read(editorProvider.notifier)
                  .setTrackMuted(track.id, !track.muted);
            },
          ),
          const SizedBox(height: 16),

          // Audio ducking (for audio tracks)
          if (track.trackType == TrackType.audio) ...[
            const _SectionHeader(title: 'Audio Ducking'),
            const SizedBox(height: 8),
            _DuckingControl(key: ValueKey(track.id), trackId: track.id),
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyInspector(BuildContext context) {
    return Container(
      color: AppTheme.surface,
      child: ListView(
        controller: scrollController,
        padding: const EdgeInsets.all(16),
        children: [
          const SizedBox(height: 32),
          // Empty state message
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.touch_app,
                  size: 48,
                  color: AppTheme.textDisabled,
                ),
                const SizedBox(height: 16),
                Text(
                  'Select a clip',
                  style: context.textTheme.titleSmall?.copyWith(
                    color: AppTheme.textDisabled,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Tap any clip on the timeline\nto view its properties',
                  style: context.textTheme.bodySmall,
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
          const SizedBox(height: 32),

          // GPU Acceleration settings section
          _buildGpuSettingsSection(context),
        ],
      ),
    );
  }

  /// Build the GPU acceleration settings section shown in the empty
  /// inspector panel. Allows users to toggle GPU acceleration and
  /// see GPU adapter info.
  Widget _buildGpuSettingsSection(BuildContext context) {
    return Consumer(
      builder: (context, ref, _) {
        final editorState = ref.watch(editorProvider);
        final gpuAvailable = editorState.gpuAvailable;
        final gpuEnabled = editorState.gpuAccelerationEnabled;
        final gpuInfo = editorState.gpuInfo;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _SectionHeader(title: 'GPU Acceleration'),
            const SizedBox(height: 12),

            // GPU toggle switch
            _SettingsRow(
              label: 'Enable GPU',
              child: Switch(
                value: gpuAvailable && gpuEnabled,
                onChanged: gpuAvailable
                    ? (value) {
                        ref
                            .read(editorProvider.notifier)
                            .toggleGpuAcceleration(value);
                      }
                    : null,
                activeThumbColor: AppTheme.success,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),

            const SizedBox(height: 8),

            // GPU info rows
            if (gpuInfo != null && gpuInfo.available) ...[
              _SettingsRow(
                label: 'Adapter',
                value: gpuInfo.adapterName.isNotEmpty
                    ? gpuInfo.adapterName
                    : 'Unknown',
              ),
              _SettingsRow(
                label: 'Backend',
                value: gpuInfo.backend.isNotEmpty ? gpuInfo.backend : 'Unknown',
              ),
              _SettingsRow(
                label: 'VRAM',
                value: gpuInfo.vramFormatted,
              ),
              _SettingsRow(
                label: 'HW Encoder',
                value: gpuInfo.isHardwareEncoderAvailable
                    ? 'Available'
                    : 'Not available',
              ),
              if (gpuInfo.supportedEffects.isNotEmpty)
                _SettingsRow(
                  label: 'GPU Effects',
                  value: '${gpuInfo.supportedEffects.length} supported',
                ),
            ] else ...[
              const _SettingsRow(
                label: 'Status',
                value: 'No GPU detected',
                valueColor: AppTheme.textDisabled,
              ),
            ],
          ],
        );
      },
    );
  }

  Color _trackColor(TrackType? type) {
    switch (type) {
      case TrackType.video:
        return AppTheme.videoTrackColor;
      case TrackType.audio:
        return AppTheme.audioTrackColor;
      case TrackType.text:
        return AppTheme.textTrackColor;
      case TrackType.effect:
        return AppTheme.effectTrackColor;
      default:
        return AppTheme.textSecondary;
    }
  }

  String _trackTypeName(TrackType? type) {
    switch (type) {
      case TrackType.video:
        return 'VIDEO CLIP';
      case TrackType.audio:
        return 'AUDIO CLIP';
      case TrackType.text:
        return 'TEXT CLIP';
      case TrackType.effect:
        return 'EFFECT';
      default:
        return 'CLIP';
    }
  }

  String _trackInspectorTypeName(TrackType? type) {
    switch (type) {
      case TrackType.video:
        return 'VIDEO TRACK';
      case TrackType.audio:
        return 'AUDIO TRACK';
      case TrackType.text:
        return 'TEXT TRACK';
      case TrackType.effect:
        return 'EFFECT TRACK';
      default:
        return 'TRACK';
    }
  }
}

/// "Interpret footage": per-clip overrides for files whose stream
/// tags are absent or wrong (LOG tagged 2020, full-range BT.601
/// game captures, VFR screen recordings with wrong fps metadata,
/// drone rotation). Auto items name the detected value so the user
/// sees what the engine would do without an override.
class _InterpretFootageSection extends StatelessWidget {
  const _InterpretFootageSection({
    super.key,
    required this.clip,
    required this.asset,
    required this.enabled,
    required this.onChanged,
  });

  final ClipModel clip;
  final MediaAssetModel? asset;
  final bool enabled;
  final void Function(String matrix, String range, String rotation, double? fps)
      onChanged;

  String get _detectedMatrix {
    final value = asset?.detectedColorMatrix ?? '';
    return value.isEmpty ? '709' : value;
  }

  String get _detectedRange {
    final value = asset?.detectedColorRange ?? '';
    return value.isEmpty ? 'limited' : value;
  }

  String _fpsLabel(double? fps) {
    if (fps == null || !fps.isFinite || fps <= 0) return '';
    final text = fps % 1 == 0 ? fps.toInt().toString() : fps.toStringAsFixed(2);
    return '$text fps';
  }

  @override
  Widget build(BuildContext context) {
    final detectedRotation = asset?.detectedRotationDegrees ?? 0;
    final detectedFps = _fpsLabel(asset?.detectedFps);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _PropertyRow(
          label: 'Detected',
          value: '$_detectedMatrix · $_detectedRange'
              '${detectedFps.isEmpty ? '' : ' · $detectedFps'}'
              ' · $detectedRotation°',
        ),
        const SizedBox(height: 4),
        DropdownButtonFormField<String>(
          key: const ValueKey('interpret-matrix'),
          initialValue: clip.interpretMatrix,
          decoration: const InputDecoration(labelText: 'Colour matrix'),
          items: [
            DropdownMenuItem(
              value: 'auto',
              child: Text('Auto ($_detectedMatrix)'),
            ),
            const DropdownMenuItem(value: 'bt709', child: Text('BT.709')),
            const DropdownMenuItem(value: 'bt601', child: Text('BT.601')),
            const DropdownMenuItem(value: 'bt2020', child: Text('BT.2020')),
          ],
          onChanged: enabled
              ? (value) {
                  if (value != null) {
                    onChanged(value, clip.interpretRange,
                        clip.interpretRotation, clip.interpretFps);
                  }
                }
              : null,
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: const ValueKey('interpret-range'),
          initialValue: clip.interpretRange,
          decoration: const InputDecoration(labelText: 'Colour range'),
          items: [
            DropdownMenuItem(
              value: 'auto',
              child: Text('Auto ($_detectedRange)'),
            ),
            const DropdownMenuItem(value: 'limited', child: Text('Limited')),
            const DropdownMenuItem(value: 'full', child: Text('Full')),
          ],
          onChanged: enabled
              ? (value) {
                  if (value != null) {
                    onChanged(clip.interpretMatrix, value,
                        clip.interpretRotation, clip.interpretFps);
                  }
                }
              : null,
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: const ValueKey('interpret-rotation'),
          initialValue: clip.interpretRotation,
          decoration: const InputDecoration(labelText: 'Rotation'),
          items: [
            DropdownMenuItem(
              value: 'auto',
              child: Text('Auto ($detectedRotation°)'),
            ),
            const DropdownMenuItem(value: '0', child: Text('0°')),
            const DropdownMenuItem(value: '90', child: Text('90°')),
            const DropdownMenuItem(value: '180', child: Text('180°')),
            const DropdownMenuItem(value: '270', child: Text('270°')),
          ],
          onChanged: enabled
              ? (value) {
                  if (value != null) {
                    onChanged(clip.interpretMatrix, clip.interpretRange,
                        value, clip.interpretFps);
                  }
                }
              : null,
        ),
        const SizedBox(height: 8),
        TextFormField(
          key: ValueKey('interpret-fps-${clip.interpretFps}'),
          initialValue: clip.interpretFps?.toString() ?? '',
          enabled: enabled,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Frame rate',
            hintText: detectedFps.isEmpty ? 'Auto' : 'Auto ($detectedFps)',
          ),
          onFieldSubmitted: enabled
              ? (text) {
                  final trimmed = text.trim();
                  final parsed =
                      trimmed.isEmpty ? null : double.tryParse(trimmed);
                  if (trimmed.isNotEmpty && parsed == null) return;
                  onChanged(clip.interpretMatrix, clip.interpretRange,
                      clip.interpretRotation, parsed);
                }
              : null,
        ),
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.icon, this.iconColor});
  final String title;
  final IconData? icon;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      children: [
        if (icon != null)
          Icon(icon, size: 14, color: iconColor ?? AppTheme.textDisabled),
        Text(
          title.toUpperCase(),
          softWrap: true,
          style: context.textTheme.labelMedium?.copyWith(
            color: AppTheme.textDisabled,
            letterSpacing: 1,
          ),
        ),
      ],
    );
  }
}

class _PropertyRow extends StatelessWidget {
  const _PropertyRow({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.textTheme.bodySmall,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: context.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
                color: AppTheme.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A settings row that can display a label with either a text value
/// or a custom child widget (e.g., a switch). Used in the GPU settings
/// section of the inspector.
class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.label,
    this.value,
    this.valueColor,
    this.child,
  });
  final String label;
  final String? value;
  final Color? valueColor;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.textTheme.bodySmall,
            ),
          ),
          const SizedBox(width: 8),
          if (child != null)
            child!
          else
            Flexible(
              child: Text(
                value ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: context.textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                  color: valueColor ?? AppTheme.textPrimary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Linear interpolation of keyframed values at [timeMs] for display
/// hydration (rendering uses eased interpolation; this is only for
/// seeding controls with the clip's current values).
double _interpolateKeyframesAt(
    List<KeyframeInfo> points, int timeMs, double fallback) {
  if (points.isEmpty) return fallback;
  final sorted = [...points]..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  if (timeMs <= sorted.first.timeMs) return sorted.first.value;
  if (timeMs >= sorted.last.timeMs) return sorted.last.value;
  for (var i = 0; i < sorted.length - 1; i++) {
    final a = sorted[i];
    final b = sorted[i + 1];
    if (timeMs >= a.timeMs && timeMs <= b.timeMs) {
      final span = b.timeMs - a.timeMs;
      if (span <= 0) return b.value;
      final t = (timeMs - a.timeMs) / span;
      return a.value + (b.value - a.value) * t;
    }
  }
  return fallback;
}

/// Opacity slider with drag state: the thumb follows the finger while
/// dragging and the value commits once on release (one keyframe at the
/// playhead via the parent callback) instead of firing an FFI keyframe
/// write per tick and snapping back to the clip's base opacity — the
/// render interpolates keyframes, so the base value alone never moved.
class _OpacityControl extends ConsumerStatefulWidget {
  const _OpacityControl({
    required this.clipId,
    required this.opacity,
    required this.onChanged,
    super.key,
  });
  final String clipId;
  final double opacity;
  final ValueChanged<double> onChanged;

  @override
  ConsumerState<_OpacityControl> createState() => _OpacityControlState();
}

class _OpacityControlState extends ConsumerState<_OpacityControl> {
  late double _value;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    _value = widget.opacity;
    unawaited(_hydrate());
  }

  Future<void> _hydrate() async {
    if (!EngineService.instance.isInitialized) return;
    try {
      final points = await EngineService.instance.api.getKeyframes(
          clipId: widget.clipId, property: 'opacity');
      if (!mounted || _dragging || points.isEmpty) return;
      final at = ref.read(editorProvider).currentTimeMs;
      setState(() => _value =
          _interpolateKeyframesAt(points, at, widget.opacity).clamp(0, 1).toDouble());
    } catch (_) {
      // Keep the base opacity when keyframes can't be read.
    }
  }

  @override
  void didUpdateWidget(_OpacityControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && widget.opacity != oldWidget.opacity) {
      _value = widget.opacity;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '${(_value * 100).round()}%',
              style: context.textTheme.titleSmall,
            ),
          ],
        ),
        Slider(
          value: _value.clamp(0, 1).toDouble(),
          min: 0.0,
          max: 1.0,
          onChanged: (value) {
            _dragging = true;
            setState(() => _value = value);
          },
          onChangeEnd: (value) {
            _dragging = false;
            widget.onChanged(value);
          },
        ),
      ],
    );
  }
}

/// Volume control widget with mute toggle
class _VolumeControl extends StatelessWidget {
  const _VolumeControl({
    required this.volume,
    required this.isMuted,
    required this.onVolumeChanged,
    required this.onMuteToggled,
  });
  final double volume;
  final bool isMuted;
  final ValueChanged<double> onVolumeChanged;
  final VoidCallback onMuteToggled;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            IconButton(
              onPressed: onMuteToggled,
              icon: Icon(
                isMuted ? Icons.volume_off : Icons.volume_up,
                size: 20,
                color: isMuted ? AppTheme.error : AppTheme.textSecondary,
              ),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Slider(
                value: volume,
                min: 0.0,
                max: 2.0,
                divisions: 20,
                onChanged: onVolumeChanged,
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 48,
              child: Text(
                isMuted ? 'MUTE' : '${(volume * 100).round()}%',
                style: context.textTheme.labelSmall?.copyWith(
                  color: isMuted ? AppTheme.error : AppTheme.textSecondary,
                  fontFamily: 'monospace',
                ),
                textAlign: TextAlign.right,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ClipAudioControl extends StatefulWidget {
  const _ClipAudioControl({
    super.key,
    required this.clip,
    required this.enabled,
    required this.onVolumeChanged,
    required this.onMuteChanged,
    required this.onPitchLockChanged,
  });

  final ClipModel clip;
  final bool enabled;
  final ValueChanged<double> onVolumeChanged;
  final ValueChanged<bool> onMuteChanged;
  final ValueChanged<bool> onPitchLockChanged;

  @override
  State<_ClipAudioControl> createState() => _ClipAudioControlState();
}

class _ClipAudioControlState extends State<_ClipAudioControl> {
  double? _dragVolume;

  @override
  Widget build(BuildContext context) {
    final volume = (_dragVolume ?? widget.clip.volume).clamp(0.0, 2.0).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Material(
          type: MaterialType.transparency,
          child: SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Mute clip audio'),
            value: widget.clip.muted,
            onChanged: widget.enabled ? widget.onMuteChanged : null,
          ),
        ),
        Text('Clip volume ${(volume * 100).round()}%'),
        Slider(
          key: const ValueKey('clip-audio-volume'),
          value: volume,
          max: 2.0,
          divisions: 40,
          semanticFormatterCallback: (value) =>
              'Clip volume ${(value * 100).round()}%',
          onChanged: widget.enabled
              ? (value) => setState(() => _dragVolume = value)
              : null,
          onChangeEnd: widget.enabled
              ? (value) {
                  setState(() => _dragVolume = null);
                  widget.onVolumeChanged(value);
                }
              : null,
        ),
        Material(
          type: MaterialType.transparency,
          child: SwitchListTile(
            key: const ValueKey('clip-audio-pitch-lock'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Keep pitch when slowed'),
            subtitle: const Text(
              'Time-stretch instead of tape pitch-shift at '
              'constant speed (no effect at 1×)',
            ),
            value: widget.clip.pitchLock,
            onChanged: widget.enabled ? widget.onPitchLockChanged : null,
          ),
        ),
      ],
    );
  }
}

final _duckingSettings = FutureProvider.autoDispose.family<
    ({bool enabled, double level}), (String?, String)>((ref, key) {
  return ref.read(editorProvider.notifier).getDucking(key.$2);
});

class _DuckingControl extends ConsumerStatefulWidget {
  const _DuckingControl({super.key, required this.trackId});
  final String trackId;

  @override
  ConsumerState<_DuckingControl> createState() => _DuckingControlState();
}

class _DuckingControlState extends ConsumerState<_DuckingControl> {
  bool _saving = false;
  double? _dragLevel;

  Future<void> _save((String?, String) settingsKey,
      {required bool enabled, required double level}) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(editorProvider.notifier).setDucking(
            widget.trackId,
            enabled: enabled,
            duckLevel: level,
          );
    } finally {
      if (mounted) {
        ref.invalidate(_duckingSettings(settingsKey));
        setState(() {
          _saving = false;
          _dragLevel = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final projectId = ref.watch(currentProjectProvider.select((item) => item?.id));
    final settingsKey = (projectId, widget.trackId);
    return ref.watch(_duckingSettings(settingsKey)).when(
      loading: () => const LinearProgressIndicator(),
      error: (_, __) => TextButton(
        onPressed: () => ref.invalidate(_duckingSettings(settingsKey)),
        child: const Text('Retry loading ducking'),
      ),
      data: (config) {
        final level = (_dragLevel ?? config.level).clamp(0.0, 1.0).toDouble();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Material(
              type: MaterialType.transparency,
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Duck other tracks'),
                value: config.enabled,
                onChanged: _saving
                    ? null
                    : (enabled) =>
                        _save(settingsKey, enabled: enabled, level: level),
              ),
            ),
            if (config.enabled) ...[
              Text('Background volume ${(level * 100).round()}%'),
              Slider(
                key: const ValueKey('ducking-level'),
                value: level,
                divisions: 20,
                semanticFormatterCallback: (value) =>
                    'Background volume ${(value * 100).round()}%',
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _dragLevel = value),
                onChangeEnd: _saving
                    ? null
                    : (value) => _save(settingsKey, enabled: true, level: value),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Effects section — shows applied effects with parameter sliders
class _EffectsSection extends ConsumerStatefulWidget {
  const _EffectsSection({required this.clipId, required this.initialEffects});
  final String clipId;
  final List<EffectModel> initialEffects;

  @override
  ConsumerState<_EffectsSection> createState() => _EffectsSectionState();
}

class _EffectsSectionState extends ConsumerState<_EffectsSection> {
  late List<Map<String, dynamic>> _effects = _effectsFromModels(
    widget.initialEffects,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_updateEffectsFromTimeline());
  }

  @override
  void didUpdateWidget(covariant _EffectsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clipId != widget.clipId ||
        oldWidget.initialEffects != widget.initialEffects) {
      _effects = _effectsFromModels(widget.initialEffects);
      if (oldWidget.clipId != widget.clipId)
        unawaited(_updateEffectsFromTimeline());
    }
  }

  Future<void> _updateEffectsFromTimeline() async {
    if (!EngineService.instance.isInitialized) return;
    final clipId = widget.clipId;
    try {
      final api = EngineService.instance.api;
      final effects = await api.getClipEffects(clipId: clipId);
      if (mounted && widget.clipId == clipId) {
        setState(() {
          _effects = effects
              .map(
                (e) => <String, dynamic>{
                  'id': e.id,
                  'name': e.name,
                  'effect_type': e.effectType,
                  'enabled': e.enabled,
                  'parameters': e.parameters
                      .map(
                        (p) => <String, dynamic>{
                          'name': p.name,
                          'display_name': p.displayName,
                          'value': p.value,
                          'min_value': p.minValue,
                          'max_value': p.maxValue,
                        },
                      )
                      .toList(),
                },
              )
              .toList();
        });
      }
    } catch (e) {
      // Preserve effects restored from the project model if the engine is
      // unavailable; those remain editable in the inspector.
    }
  }

  List<Map<String, dynamic>> _effectsFromModels(List<EffectModel> effects) =>
      effects
          .map(
            (effect) => <String, dynamic>{
              'id': effect.id,
              'name': effect.name,
              'effect_type': effect.effectType,
              'enabled': effect.enabled,
              'parameters': effect.parameters
                  .map(
                    (parameter) => <String, dynamic>{
                      'name': parameter.name,
                      'display_name': parameter.displayName,
                      'value': parameter.value,
                      'min_value': parameter.minValue,
                      'max_value': parameter.maxValue,
                      'step': parameter.step,
                    },
                  )
                  .toList(),
            },
          )
          .toList();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_effects.isEmpty) ...[
          // Phase E.10: improved empty state with icon and guidance.
          // Previously just showed "No effects applied" with no further
          // direction. Now the user sees what to do next.
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppTheme.spacing24),
            child: Column(
              children: [
                const Icon(
                  Icons.auto_fix_high_outlined,
                  size: 48,
                  color: AppTheme.textDisabled,
                ),
                const SizedBox(height: AppTheme.spacing12),
                Text(
                  'No effects applied',
                  style: context.textTheme.bodyMedium?.copyWith(
                    color: AppTheme.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: AppTheme.spacing4),
                Text(
                  'Open the Effects tab in the left panel\nto browse filters, transitions, and more.',
                  textAlign: TextAlign.center,
                  style: context.textTheme.bodySmall?.copyWith(
                    color: AppTheme.textDisabled,
                  ),
                ),
              ],
            ),
          ),
        ],

        if (_effects
            .any((e) => ((e['id'] as String?) ?? '').startsWith('look:')))
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
                'Manage the applied look, intensity and reset in Effects > Looks.'),
          ),

        // Applied effects list
        ..._effects
            .where((e) => !((e['id'] as String?) ?? '').startsWith('look:'))
            .map(
              (effect) => _AppliedEffectCard(
                effect: effect,
                onParameterChanged: (paramName, value) async {
                  final effectId = effect['id'] as String? ?? '';
                  await ref.read(editorProvider.notifier).setEffectParameter(
                        effectId,
                        paramName,
                        value,
                      );
                },
                onToggleEnabled: () async {
                  final effectId = effect['id'] as String? ?? '';
                  setState(() {
                    effect['enabled'] = !(effect['enabled'] as bool? ?? true);
                  });
                  await ref
                      .read(editorProvider.notifier)
                      .toggleEffect(effectId);
                  await _updateEffectsFromTimeline();
                },
                onRemove: () async {
                  final effectId = effect['id'] as String? ?? '';
                  setState(() {
                    _effects.removeWhere((item) => item['id'] == effectId);
                  });
                  await ref
                      .read(editorProvider.notifier)
                      .removeEffect(effectId);
                  await _updateEffectsFromTimeline();
                },
              ),
            ),

        const SizedBox(height: 8),

        // Add Effect button
        OutlinedButton.icon(
          onPressed: () {
            ref
                .read(editorProvider.notifier)
                .setLeftPanelTab(LeftPanelTab.effects);
          },
          icon: const Icon(Icons.add, size: 16),
          label: const Text('Add Effect'),
          style:
              OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(36)),
        ),
      ],
    );
  }
}

/// Card showing an applied effect with its parameter sliders
class _AppliedEffectCard extends StatelessWidget {
  const _AppliedEffectCard({
    required this.effect,
    required this.onParameterChanged,
    required this.onToggleEnabled,
    required this.onRemove,
  });
  final Map<String, dynamic> effect;
  final void Function(String paramName, double value) onParameterChanged;
  final VoidCallback onToggleEnabled;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final name = effect['name'] as String? ?? 'Unknown';
    final effectType = effect['effect_type'] as String? ?? '';
    final enabled = effect['enabled'] as bool? ?? true;
    final parameters = effect['parameters'] as List<dynamic>? ?? [];
    final effectId = effect['id'] as String? ?? '';
    final isChromaKey = effectType == 'chroma_key' ||
        effectType == 'ChromaKey' ||
        name == 'Chroma Key';
    // Dedicated panels for effects with engine-backed controls beyond the
    // generic parameter sliders (same pattern as ChromaKeyControls).
    final isFilmGrain = name == 'Film Grain';
    final isLensCorrection = effectType == 'lens_correction' ||
        effectType == 'LensCorrection' ||
        name == 'Lens Correction';
    final isNoiseReduction = effectType == 'noise_reduction' ||
        effectType == 'NoiseReduction' ||
        name == 'Noise Reduction';
    final isColorGrading = effectType == 'color_grading' ||
        effectType == 'ColorGrading' ||
        name == 'Color Grading';
    final isStabilization = effectType == 'stabilization' ||
        effectType == 'Stabilization' ||
        name == 'Stabilization';
    final savedParameters = <String, double>{
      for (final param in parameters)
        if (param is Map &&
            param['name'] is String &&
            param['value'] is num)
          param['name'] as String: (param['value'] as num).toDouble(),
    };

    return Card(
      key: ValueKey('effect-$effectId'),
      color: AppTheme.surfaceVariant,
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Effect header
            Row(
              children: [
                Icon(
                  isChromaKey ? Icons.colorize : Icons.auto_fix_high,
                  size: 16,
                  color: enabled ? AppTheme.primary : AppTheme.textDisabled,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    name,
                    style: context.textTheme.bodyMedium?.copyWith(
                      color: enabled
                          ? AppTheme.textPrimary
                          : AppTheme.textDisabled,
                    ),
                  ),
                ),
                // Toggle enabled
                IconButton(
                  onPressed: onToggleEnabled,
                  icon: Icon(
                    enabled ? Icons.visibility : Icons.visibility_off,
                    size: 16,
                    color: enabled
                        ? AppTheme.textSecondary
                        : AppTheme.textDisabled,
                  ),
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 24, minHeight: 24),
                ),
                // Remove
                IconButton(
                  onPressed: onRemove,
                  icon: Icon(
                    Icons.delete_outline,
                    size: 16,
                    color: AppTheme.error.withValues(alpha: 0.7),
                  ),
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 24, minHeight: 24),
                ),
              ],
            ),

            // Parameter sliders (or a dedicated controls panel)
            if (enabled && parameters.isNotEmpty) ...[
              const SizedBox(height: 4),
              if (isFilmGrain) ...[
                FilmGrainPicker(
                  key: ValueKey('film-grain-controls-$effectId'),
                  initialValues:
                      FilmGrainValues.fromParameters(savedParameters),
                  onChanged: (values) {
                    for (final entry in values.toParameters().entries) {
                      onParameterChanged(entry.key, entry.value);
                    }
                  },
                ),
              ] else if (isLensCorrection) ...[
                LensCorrectionPanel(
                  key: ValueKey('lens-correction-controls-$effectId'),
                  initialValues:
                      LensCorrectionValues.fromParameters(savedParameters),
                  onChanged: (values) {
                    for (final entry in values.toParameters().entries) {
                      onParameterChanged(entry.key, entry.value);
                    }
                  },
                ),
              ] else if (isNoiseReduction) ...[
                NoiseReductionPanel(
                  key: ValueKey('noise-reduction-controls-$effectId'),
                  initialValues:
                      NoiseReductionValues.fromParameters(savedParameters),
                  onChanged: (values) {
                    for (final entry in values.toParameters().entries) {
                      onParameterChanged(entry.key, entry.value);
                    }
                  },
                ),
              ] else if (isColorGrading) ...[
                ColorGradingPanel(
                  key: ValueKey('color-grading-controls-$effectId'),
                  initialValues:
                      ColorGradeValues.fromParameters(savedParameters),
                  onChanged: (values) {
                    for (final entry in values.toParameters().entries) {
                      onParameterChanged(entry.key, entry.value);
                    }
                  },
                ),
              ] else if (isStabilization) ...[
                Consumer(
                  builder: (context, ref, _) {
                    final clipId =
                        ref.watch(editorProvider).selectedClipId ?? '';
                    return StabilizationPanel(
                      key: ValueKey('stabilization-controls-$effectId'),
                      initialValues: StabilizationValues.fromParameters(
                          savedParameters),
                      onChanged: (values) {
                        for (final entry in values.toParameters().entries) {
                          onParameterChanged(entry.key, entry.value);
                        }
                      },
                      onAnalyzeRequested: clipId.isEmpty
                          ? null
                          : () => ref
                              .read(editorProvider.notifier)
                              .analyzeStabilizationForClip(clipId),
                    );
                  },
                ),
              ] else if (isChromaKey) ...[
                // Use dedicated ChromaKey controls widget
                Consumer(
                  builder: (context, ref, _) {
                    // Find the clip ID from the editor state
                    final editorState = ref.watch(editorProvider);
                    final clipId = editorState.selectedClipId ?? '';
                    return ChromaKeyControls(
                      effectId: effectId,
                      clipId: clipId,
                      initialParameters: {
                        for (final param in parameters)
                          if (param is Map &&
                              param['name'] is String &&
                              param['value'] is num)
                            param['name'] as String:
                                (param['value'] as num).toDouble(),
                      },
                    );
                  },
                ),
              ] else ...[
                ...parameters
                    .where((p) => !((p as Map)['name'] as String? ?? '')
                        .startsWith('__look_'))
                    .map((param) {
                  final p = param as Map<dynamic, dynamic>;
                  final paramName = p['name'] as String? ?? '';
                  final displayName = p['display_name'] as String? ?? paramName;
                  final value = (p['value'] as num?)?.toDouble() ?? 0.0;
                  final minVal = (p['min_value'] as num?)?.toDouble() ?? 0.0;
                  final maxVal = (p['max_value'] as num?)?.toDouble() ?? 1.0;
                  final step = (p['step'] as num?)?.toDouble() ?? 0.01;

                  return _EffectParameterSlider(
                    name: displayName,
                    value: value,
                    min: minVal,
                    max: maxVal,
                    step: step,
                    onChanged: (v) => onParameterChanged(paramName, v),
                  );
                }),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// Single parameter slider for an effect
class _EffectParameterSlider extends StatelessWidget {
  const _EffectParameterSlider({
    required this.name,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.onChanged,
  });
  final String name;
  final double value;
  final double min;
  final double max;
  final double step;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    // Format display value
    String displayValue;
    if (step >= 1.0) {
      displayValue = value.round().toString();
    } else if (step >= 0.1) {
      displayValue = value.toStringAsFixed(1);
    } else {
      displayValue = value.toStringAsFixed(2);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: Text(
              name,
              style: context.textTheme.labelSmall?.copyWith(
                color: AppTheme.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              onChanged: onChanged,
            ),
          ),
          SizedBox(
            width: 40,
            child: Text(
              displayValue,
              style: context.textTheme.labelSmall?.copyWith(
                fontFamily: 'monospace',
                color: AppTheme.textPrimary,
              ),
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );
  }
}

/// Transitions section — shows applied transitions and add button
class _TransitionsSection extends ConsumerWidget {
  const _TransitionsSection({required this.clipId});
  final String clipId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Center(
          child: Text(
            'Add transitions between clips',
            style: context.textTheme.bodySmall?.copyWith(
              color: AppTheme.textDisabled,
            ),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () {
            _showTransitionPicker(context, ref);
          },
          icon: const Icon(Icons.swap_horiz, size: 16),
          label: const Text('Add Transition'),
          style:
              OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(36)),
        ),
      ],
    );
  }

  void _showTransitionPicker(BuildContext context, WidgetRef ref) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.3,
        maxChildSize: 0.9,
        expand: false,
        builder: (context, scrollController) => Column(
          children: [
            // Handle
            Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.textDisabled,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Text('Transitions', style: context.textTheme.titleMedium),
                  const Spacer(),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            // Transition picker content
            const Expanded(
              child: TransitionPicker(),
            ),
          ],
        ),
      ),
    );
  }
}

/// Edits the selected clip's authoritative native text properties.
class _TextPropertiesSection extends ConsumerStatefulWidget {
  const _TextPropertiesSection({required this.clip, super.key});
  final ClipModel clip;

  @override
  ConsumerState<_TextPropertiesSection> createState() =>
      _TextPropertiesSectionState();
}

class _TextPropertiesSectionState
    extends ConsumerState<_TextPropertiesSection> {
  late final TextEditingController _textController;
  late String _selectedFont;
  late double _fontSize;
  late String _selectedColor;
  late double _positionX;
  late double _positionY;
  int _pendingUpdates = 0;

  static const _colors = [
    '#FFFFFF',
    '#000000',
    '#FF0000',
    '#00FF00',
    '#0000FF',
    '#FFFF00',
    '#00FFFF',
    '#FF00FF',
    '#FF8800',
    '#8800FF',
  ];

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController();
    _hydrate();
  }

  void _hydrate() {
    final text = widget.clip.textProperties;
    if (_textController.text != text.content) {
      _textController.value = TextEditingValue(
        text: text.content,
        selection: TextSelection.collapsed(offset: text.content.length),
      );
    }
    _selectedFont = text.fontFamily;
    _fontSize = text.fontSize;
    _selectedColor = text.colorHex;
    _positionX = text.positionX;
    _positionY = text.positionY;
  }

  @override
  void didUpdateWidget(covariant _TextPropertiesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_pendingUpdates == 0 &&
        oldWidget.clip.properties != widget.clip.properties) {
      _hydrate();
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  Future<void> _save({bool positionOnly = false}) async {
    _pendingUpdates++;
    final success = await ref.read(editorProvider.notifier).updateTextOverlay(
          clipId: widget.clip.id,
          content: positionOnly ? null : _textController.text,
          fontFamily: positionOnly ? null : _selectedFont,
          fontSize: positionOnly ? null : _fontSize,
          colorHex: positionOnly ? null : _selectedColor,
          positionX: positionOnly ? _positionX : null,
          positionY: positionOnly ? _positionY : null,
        );
    _pendingUpdates--;
    if (!mounted) return;
    if (!success) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Text changes could not be saved.')),
      );
    }
  }

  Widget _slider(String label, double value, double min, double max,
      ValueChanged<double> change) {
    return Row(children: [
      SizedBox(
          width: 60, child: Text(label, style: context.textTheme.bodySmall)),
      Expanded(
          child: Slider(
        key: ValueKey('text-$label'),
        value: value,
        min: min,
        max: max,
        onChanged: change,
      )),
      SizedBox(
          width: 40,
          child: Text(
            label == 'Size'
                ? value.round().toString()
                : value.toStringAsFixed(2),
            style: context.textTheme.labelSmall,
            textAlign: TextAlign.right,
          )),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      TextField(
        key: const ValueKey('text-content'),
        controller: _textController,
        maxLines: 4,
        minLines: 1,
        maxLength: 16000,
        style: context.textTheme.bodyMedium,
        decoration:
            const InputDecoration(labelText: 'Text content', counterText: ''),
        onChanged: (_) => _save(),
      ),
      const SizedBox(height: 10),
      DropdownButton<String>(
        key: const ValueKey('text-font'),
        value: _selectedFont,
        isExpanded: true,
        dropdownColor: AppTheme.surfaceVariant,
        items: TextClipProperties.supportedFonts
            .map((font) => DropdownMenuItem(
                  value: font['family'],
                  child: Text(font['name']!),
                ))
            .toList(),
        onChanged: (font) {
          if (font == null) return;
          setState(() => _selectedFont = font);
          _save();
        },
      ),
      _slider('Size', _fontSize, 8, 512, (size) {
        setState(() => _fontSize = size);
        _save();
      }),
      const SizedBox(height: 8),
      Wrap(
          spacing: 5,
          runSpacing: 5,
          children: _colors.map((hex) {
            final selected = _selectedColor == hex;
            return Semantics(
              label: 'Text color $hex',
              selected: selected,
              button: true,
              child: GestureDetector(
                key: ValueKey('text-color-$hex'),
                onTap: () {
                  setState(() => _selectedColor = hex);
                  _save();
                },
                child: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color:
                          Color(int.parse('FF${hex.substring(1)}', radix: 16)),
                      borderRadius: BorderRadius.circular(3),
                      border: Border.all(
                          color: selected ? AppTheme.primary : AppTheme.border,
                          width: selected ? 2 : 1),
                    )),
              ),
            );
          }).toList()),
      const SizedBox(height: 8),
      _slider('Pos X', _positionX, 0, 1, (value) {
        setState(() => _positionX = value);
        _save(positionOnly: true);
      }),
      _slider('Pos Y', _positionY, 0, 1, (value) {
        setState(() => _positionY = value);
        _save(positionOnly: true);
      }),
    ]);
  }
}

/// Speed section — shows current speed, presets, and link to curve editor
class _SpeedSection extends ConsumerStatefulWidget {
  const _SpeedSection({
    required this.clipId,
    required this.speed,
    required this.durationMs,
    required this.onSpeedChanged,
    required this.onOpenCurveEditor,
    this.frameBlendSlowmo = false,
    required this.onFrameBlendChanged,
  });
  final String clipId;
  final double speed;
  final int durationMs;
  final ValueChanged<double> onSpeedChanged;
  final VoidCallback onOpenCurveEditor;

  /// Frame-blend slow-motion toggle state (constant speed < 1× only;
  /// a plain crossfade of neighbouring frames, not motion estimation).
  final bool frameBlendSlowmo;
  final ValueChanged<bool> onFrameBlendChanged;

  @override
  ConsumerState<_SpeedSection> createState() => _SpeedSectionState();
}

class _SpeedSectionState extends ConsumerState<_SpeedSection> {
  late double _speed;

  static const List<double> _speedPresets = [0.25, 0.5, 1.0, 2.0, 4.0];

  @override
  void initState() {
    super.initState();
    _speed = widget.speed;
  }

  @override
  void didUpdateWidget(covariant _SpeedSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.speed != widget.speed) {
      _speed = widget.speed;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Current speed display + presets
        Row(
          children: [
            Text(
              '${_speed.toStringAsFixed(1)}x',
              style: context.textTheme.titleSmall?.copyWith(
                color: _speed == 1.0 ? AppTheme.textPrimary : AppTheme.primary,
              ),
            ),
            // Speed presets
            const SizedBox(width: 8),
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 4,
                runSpacing: 2,
                children: _speedPresets.map((s) {
                  final isSelected = (_speed - s).abs() < 0.01;
                  return ChoiceChip(
                    label: Text('${s}x', style: const TextStyle(fontSize: 9)),
                    selected: isSelected,
                    onSelected: (_) {
                      setState(() => _speed = s);
                      widget.onSpeedChanged(s);
                    },
                    visualDensity: VisualDensity.compact,
                    selectedColor: AppTheme.primary,
                  );
                }).toList(),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),

        // Speed slider
        Slider(
          value: _speed,
          min: 0.1,
          max: 8.0,
          divisions: 79,
          onChanged: (value) {
            setState(() => _speed = value);
          },
          onChangeEnd: (value) {
            widget.onSpeedChanged(value);
          },
        ),

        // Smooth slow motion: frame blend (constant speed < 1x only).
        // Honest copy: this crossfades neighbouring source frames; it
        // is not optical-flow interpolation and can ghost on fast motion.
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Smooth slow motion (frame blend)',
                    style: TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _speed < 1.0
                        ? 'Blends neighbouring frames for smoother slow motion. '
                            'A plain blend, not motion estimation — fast motion '
                            'may ghost.'
                        : 'Applies at a constant speed below 1×. A plain blend '
                            'of neighbouring frames, not motion estimation — '
                            'fast motion may ghost.',
                    style: const TextStyle(fontSize: 10),
                  ),
                ],
              ),
            ),
            Switch(
              value: widget.frameBlendSlowmo,
              onChanged: widget.onFrameBlendChanged,
            ),
          ],
        ),

        // Open Speed Curve Editor button
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: widget.onOpenCurveEditor,
            icon: const Icon(Icons.show_chart, size: 14),
            label: const Text(
              'Speed Curve Editor',
              style: TextStyle(fontSize: 11),
            ),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppTheme.primary,
              side: const BorderSide(color: Color(0xFF2A2A3E)),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            ),
          ),
        ),

        const SizedBox(height: 6),
      ],
    );
  }

  /// Show a dialog explaining the Freeze Frame feature and optionally
  /// perform the split + speed change.

  /// Apply freeze frame: split at playhead and set the second clip's
  /// speed to a very high value.
}

/// Keyframe section — shows keyframe indicators and graph editor link
class _KeyframeSection extends ConsumerStatefulWidget {
  const _KeyframeSection({
    required this.clipId,
    required this.durationMs,
    required this.onOpenGraphEditor,
  });
  final String clipId;
  final int durationMs;
  final VoidCallback onOpenGraphEditor;

  @override
  ConsumerState<_KeyframeSection> createState() => _KeyframeSectionState();
}

class _KeyframeSectionState extends ConsumerState<_KeyframeSection> {
  String _selectedProperty = 'position_x';
  final Map<String, List<KeyframePoint>> _keyframeData = {};
  String? _selectedKeyframeId;

  static const Map<String, _KeyframePropertyConfig> _propertyConfigs = {
    'position_x': _KeyframePropertyConfig(label: 'Pos X', color: Colors.blue),
    'position_y': _KeyframePropertyConfig(label: 'Pos Y', color: Colors.green),
    'scale': _KeyframePropertyConfig(label: 'Scale', color: Colors.orange),
    'rotation':
        _KeyframePropertyConfig(label: 'Rotation', color: Colors.purple),
    'opacity': _KeyframePropertyConfig(label: 'Opacity', color: Colors.red),
  };

  static const List<String> _easingTypes = [
    'linear',
    'ease_in',
    'ease_out',
    'ease_in_out',
  ];

  @override
  void initState() {
    super.initState();
    for (final prop in _propertyConfigs.keys) {
      _keyframeData[prop] = [];
    }
    _loadKeyframesFromEngine();
  }

  void _loadKeyframesFromEngine() async {
    if (!EngineService.instance.isInitialized) return;
    try {
      final api = EngineService.instance.api;
      final loaded = <String, List<KeyframePoint>>{};
      for (final prop in _propertyConfigs.keys) {
        final keyframes = await api.getKeyframes(
          clipId: widget.clipId,
          property: prop,
        );
        loaded[prop] = keyframes
            .map(
              (k) => KeyframePoint(
                id: k.id,
                timeMs: k.timeMs,
                value: k.value,
                easingName: k.easingName,
              ),
            )
            .toList();
      }
      if (mounted) {
        setState(() {
          for (final prop in _propertyConfigs.keys) {
            _keyframeData[prop] = loaded[prop] ?? [];
          }
        });
      }
    } catch (e) {
      // Engine not ready or clip has no keyframes yet
    }
  }

  @override
  Widget build(BuildContext context) {
    final keyframes = _keyframeData[_selectedProperty] ?? [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Property selector
        Row(
          children: [
            const Text(
              'Property: ',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
            ),
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceVariant,
                  borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: _selectedProperty,
                    isDense: true,
                    isExpanded: true,
                    dropdownColor: AppTheme.surfaceVariant,
                    style: const TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 11,
                    ),
                    items: _propertyConfigs.entries.map((entry) {
                      return DropdownMenuItem(
                        value: entry.key,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: entry.value.color,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Text(entry.value.label),
                          ],
                        ),
                      );
                    }).toList(),
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => _selectedProperty = value);
                        _loadKeyframesFromEngine();
                      }
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        // Add keyframe button
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _addKeyframeAtPlayhead,
                icon: const Icon(Icons.add_circle_outline, size: 14),
                label:
                    const Text('Add Keyframe', style: TextStyle(fontSize: 11)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.primary,
                  side: const BorderSide(color: Color(0xFF2A2A3E)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                ),
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              onPressed: _deleteSelectedKeyframe,
              icon: Icon(
                Icons.remove_circle_outline,
                size: 18,
                color: _selectedKeyframeId != null
                    ? Colors.redAccent
                    : AppTheme.textDisabled,
              ),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              tooltip: 'Delete keyframe',
            ),
          ],
        ),
        const SizedBox(height: 6),

        // Keyframe list
        if (keyframes.isNotEmpty) ...[
          Container(
            constraints: const BoxConstraints(maxHeight: 120),
            child: ListView.builder(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: keyframes.length,
              itemBuilder: (context, index) {
                final kf = keyframes[index];
                final isSelected = kf.id == _selectedKeyframeId;
                final config = _propertyConfigs[_selectedProperty]!;

                return GestureDetector(
                  onTap: () {
                    setState(() => _selectedKeyframeId = kf.id);
                  },
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? AppTheme.primary.withValues(alpha: 0.15)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(4),
                      border: isSelected
                          ? Border.all(
                              color: AppTheme.primary.withValues(alpha: 0.3),
                            )
                          : null,
                    ),
                    child: Row(
                      children: [
                        // Diamond icon
                        Icon(
                          Icons.diamond,
                          size: 10,
                          color: config.color,
                        ),
                        const SizedBox(width: 6),
                        // Time
                        Text(
                          '${(kf.timeMs / 1000.0).toStringAsFixed(2)}s',
                          style: TextStyle(
                            color: isSelected
                                ? AppTheme.textPrimary
                                : AppTheme.textSecondary,
                            fontSize: 10,
                            fontFamily: 'monospace',
                          ),
                        ),
                        const SizedBox(width: 8),
                        // Value
                        Expanded(
                          child: Text(
                            kf.value.toStringAsFixed(1),
                            style: TextStyle(
                              color: config.color,
                              fontSize: 10,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                        // Easing indicator
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.surfaceVariant,
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Text(
                            kf.easingName.replaceAll('_', ' ').toUpperCase(),
                            style: const TextStyle(
                              color: AppTheme.textDisabled,
                              fontSize: 8,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ] else ...[
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No keyframes yet',
                style: context.textTheme.bodySmall?.copyWith(
                  color: AppTheme.textDisabled,
                ),
              ),
            ),
          ),
        ],

        // Easing selector for selected keyframe
        if (_selectedKeyframeId != null) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              const Text(
                'Easing: ',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 10),
              ),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceVariant,
                    borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _getSelectedKeyframe()?.easingName ?? 'linear',
                      isDense: true,
                      isExpanded: true,
                      dropdownColor: AppTheme.surfaceVariant,
                      style: const TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 10,
                      ),
                      items: _easingTypes.map((easing) {
                        return DropdownMenuItem(
                          value: easing,
                          child:
                              Text(easing.replaceAll('_', ' ').toUpperCase()),
                        );
                      }).toList(),
                      onChanged: (value) {
                        if (value != null) {
                          _updateKeyframeEasing(value);
                        }
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],

        const SizedBox(height: 6),

        // Open Graph Editor button
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: widget.onOpenGraphEditor,
            icon: const Icon(Icons.timeline, size: 14),
            label:
                const Text('Open Graph Editor', style: TextStyle(fontSize: 11)),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppTheme.primary,
              side: const BorderSide(color: Color(0xFF2A2A3E)),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            ),
          ),
        ),
      ],
    );
  }

  KeyframePoint? _getSelectedKeyframe() {
    if (_selectedKeyframeId == null) return null;
    final keyframes = _keyframeData[_selectedProperty] ?? [];
    return keyframes.where((kf) => kf.id == _selectedKeyframeId).firstOrNull;
  }

  void _addKeyframeAtPlayhead() {
    final timeMs = ref.read(editorProvider).currentTimeMs;
    final newId = 'kf_${DateTime.now().millisecondsSinceEpoch}';

    setState(() {
      _keyframeData[_selectedProperty]!.add(
        KeyframePoint(
          id: newId,
          timeMs: timeMs,
          value: 0.0,
          easingName: 'linear',
        ),
      );
      _keyframeData[_selectedProperty]!
          .sort((a, b) => a.timeMs.compareTo(b.timeMs));
      _selectedKeyframeId = newId;
    });

    ref.read(editorProvider.notifier).addKeyframe(
          widget.clipId,
          _selectedProperty,
          timeMs,
          0.0,
          'linear',
        );
  }

  void _deleteSelectedKeyframe() {
    if (_selectedKeyframeId == null) return;
    final keyframes = _keyframeData[_selectedProperty];
    if (keyframes == null) return;

    final toRemove =
        keyframes.where((kf) => kf.id == _selectedKeyframeId).firstOrNull;
    if (toRemove != null) {
      setState(() {
        keyframes.remove(toRemove);
        _selectedKeyframeId = null;
      });
      ref.read(editorProvider.notifier).removeKeyframe(
            widget.clipId,
            _selectedProperty,
            toRemove.id,
          );
    }
  }

  void _updateKeyframeEasing(String easingName) {
    if (_selectedKeyframeId == null) return;
    final keyframes = _keyframeData[_selectedProperty];
    if (keyframes == null) return;

    final idx = keyframes.indexWhere((kf) => kf.id == _selectedKeyframeId);
    if (idx < 0) return;

    setState(() {
      keyframes[idx] = keyframes[idx].copyWith(easingName: easingName);
    });

    ref.read(editorProvider.notifier).updateKeyframe(
          widget.clipId,
          _selectedProperty,
          _selectedKeyframeId!,
          value: keyframes[idx].value,
          easing: easingName,
        );
  }
}

/// Configuration for a keyframe property in the inspector
class _KeyframePropertyConfig {
  const _KeyframePropertyConfig({
    required this.label,
    required this.color,
  });
  final String label;
  final Color color;
}

// ─── Color Grading Section ──────────────────────────────────────────────

/// Inspector section for crop and transform operations.
///
/// Provides buttons for rotation, flipping, and resetting transforms.
/// Each operation applies a keyframe at the current playhead time so
/// the transform can be animated over time.
class _CropTransformSection extends ConsumerStatefulWidget {
  const _CropTransformSection({required this.clipId, super.key});
  final String clipId;

  @override
  ConsumerState<_CropTransformSection> createState() =>
      _CropTransformSectionState();
}

class _CropTransformSectionState extends ConsumerState<_CropTransformSection> {
  /// Current cumulative rotation in degrees (tracks state for UI display).
  double _rotation = 0.0;

  /// Flip state: -1.0 = flipped, 1.0 = normal.
  double _scaleX = 1.0;
  double _scaleY = 1.0;

  @override
  void initState() {
    super.initState();
    unawaited(_hydrate());
  }

  /// Seed the cumulative values from this clip's saved keyframes at the
  /// playhead, so Rotate/Flip write correct absolute values for this
  /// clip instead of starting from another clip's leftovers.
  Future<void> _hydrate() async {
    if (!EngineService.instance.isInitialized) return;
    try {
      final api = EngineService.instance.api;
      final at = ref.read(editorProvider).currentTimeMs;
      final rotation = await api.getKeyframes(
          clipId: widget.clipId, property: 'rotation');
      final scaleX = await api.getKeyframes(
          clipId: widget.clipId, property: 'scale_x');
      final scaleY = await api.getKeyframes(
          clipId: widget.clipId, property: 'scale_y');
      if (!mounted) return;
      setState(() {
        _rotation = _interpolateKeyframesAt(rotation, at, _rotation);
        _scaleX = _interpolateKeyframesAt(scaleX, at, _scaleX);
        _scaleY = _interpolateKeyframesAt(scaleY, at, _scaleY);
      });
    } catch (_) {
      // Keep neutral defaults when keyframes can't be read.
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Current transform summary
        Text(
          'Rotation: ${_rotation.round()}°   '
          'Flip H: ${_scaleX < 0 ? "Yes" : "No"}   '
          'Flip V: ${_scaleY < 0 ? "Yes" : "No"}',
          style: context.textTheme.bodySmall?.copyWith(
            fontFamily: 'monospace',
            color: AppTheme.textSecondary,
          ),
        ),
        const SizedBox(height: 8),

        // Transform buttons grid
        Row(
          children: [
            Expanded(
              child: _TransformButton(
                icon: Icons.rotate_left,
                label: 'Rotate Left',
                onTap: _rotateLeft,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _TransformButton(
                icon: Icons.rotate_right,
                label: 'Rotate Right',
                onTap: _rotateRight,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: _TransformButton(
                icon: Icons.flip,
                label: 'Flip Horiz',
                onTap: _flipHorizontal,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _TransformButton(
                icon: Icons.flip,
                label: 'Flip Vert',
                onTap: _flipVertical,
                rotation: 90,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),

        // Reset transform button
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: _resetTransform,
            icon: const Icon(Icons.refresh, size: 14),
            label:
                const Text('Reset Transform', style: TextStyle(fontSize: 11)),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppTheme.textSecondary,
              side: const BorderSide(color: Color(0xFF2A2A3E)),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            ),
          ),
        ),
      ],
    );
  }

  void _rotateLeft() {
    setState(() => _rotation -= 90);
    final timeMs = ref.read(editorProvider).currentTimeMs;
    ref.read(editorProvider.notifier).addKeyframe(
          widget.clipId,
          'rotation',
          timeMs,
          _rotation,
          'linear',
        );
  }

  void _rotateRight() {
    setState(() => _rotation += 90);
    final timeMs = ref.read(editorProvider).currentTimeMs;
    ref.read(editorProvider.notifier).addKeyframe(
          widget.clipId,
          'rotation',
          timeMs,
          _rotation,
          'linear',
        );
  }

  void _flipHorizontal() {
    setState(() => _scaleX *= -1);
    final timeMs = ref.read(editorProvider).currentTimeMs;
    ref.read(editorProvider.notifier).addKeyframe(
          widget.clipId,
          'scale_x',
          timeMs,
          _scaleX,
          'linear',
        );
  }

  void _flipVertical() {
    setState(() => _scaleY *= -1);
    final timeMs = ref.read(editorProvider).currentTimeMs;
    ref.read(editorProvider.notifier).addKeyframe(
          widget.clipId,
          'scale_y',
          timeMs,
          _scaleY,
          'linear',
        );
  }

  void _resetTransform() {
    setState(() {
      _rotation = 0.0;
      _scaleX = 1.0;
      _scaleY = 1.0;
    });
    final timeMs = ref.read(editorProvider).currentTimeMs;
    ref.read(editorProvider.notifier).addKeyframe(
          widget.clipId,
          'rotation',
          timeMs,
          0.0,
          'linear',
        );
    ref.read(editorProvider.notifier).addKeyframe(
          widget.clipId,
          'scale_x',
          timeMs,
          1.0,
          'linear',
        );
    ref.read(editorProvider.notifier).addKeyframe(
          widget.clipId,
          'scale_y',
          timeMs,
          1.0,
          'linear',
        );
  }
}

/// A small button used in the Crop & Transform section.
class _TransformButton extends StatelessWidget {
  const _TransformButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.rotation = 0,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final double rotation;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: AppTheme.textPrimary,
        side: const BorderSide(color: Color(0xFF2A2A3E)),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          RotatedBox(
            quarterTurns: (rotation / 90).round(),
            child: Icon(icon, size: 18, color: Colors.teal),
          ),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(fontSize: 9)),
        ],
      ),
    );
  }
}
