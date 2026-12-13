import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import '../../../core/constants/app_icons.dart';
import '../../../core/constants/frame_rates.dart';
import '../../../core/extensions/context_extensions.dart';
import '../../../core/services/storage_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../data/models/project_model.dart';
import '../../editor/providers/batch_export_provider.dart';
import '../../editor/providers/editor_provider.dart';
import '../../editor/widgets/batch_export_queue.dart';
import '../../projects/providers/project_provider.dart';
import '../../settings/providers/settings_provider.dart';
import '../providers/export_provider.dart';
import 'social_share_panel.dart';

/// Export screen — Configure and export the final video.

class ExportScreen extends ConsumerStatefulWidget {
  const ExportScreen({required this.projectId, super.key});

  final String projectId;

  @override
  ConsumerState<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends ConsumerState<ExportScreen> {
  static const _paper = Color(0xFFE5E9EF);
  static const _ink = Color(0xFF16191E);
  static const _steel = Color(0xFF46586B);
  static const _mist = Color(0xFFB4C4D4);
  String _selectedPreset = '1080p';
  String _selectedCodec = 'H.264';
  String _selectedFormat = 'MP4';
  String _selectedLoudness = 'off';
  double _selectedFps = 30;
  bool _defaultsLoaded = false;
  bool _reviewingInterruptedExport = false;
  String? _defaultsError;
  bool _isSavingToGallery = false;
  bool _sharingInterchange = false;
  bool _savedToGallery = false;
  bool _removingLocalCopy = false;
  String? _gallerySourcePath;

  @override
  void initState() {
    super.initState();

    unawaited(Future<void>.microtask(_loadDefaults));
  }

  Future<void> _loadDefaults() async {
    if (!mounted) return;
    try {
      await ref.read(settingsProvider.notifier).ensureLoaded();
      if (!mounted) return;
      final interrupted = await ref.read(interruptedExportProvider.future);
      if (!mounted) return;
      final settings = ref.read(settingsProvider);
      final project = ref.read(currentProjectProvider);
      final matching = ExportPreset.all.where((preset) =>
          preset.width == project?.width && preset.height == project?.height);
      setState(() {
        _selectedPreset = project == null
            ? settings.defaultResolution
            : matching.isEmpty
                ? 'Project'
                : matching.first.name;
        _selectedFps = project?.fps ?? settings.defaultFps;
        _selectedCodec = settings.defaultCodec;
        _selectedLoudness =
            _loudnessKeyFor(ref.read(editorProvider).loudnessTargetLufs);
        if (interrupted?.projectId == project?.id &&
            interrupted?.projectId == widget.projectId) {
          final saved = interrupted!;
          if ((project != null && saved.preset == 'Project') ||
              ExportPreset.all.any((preset) => preset.name == saved.preset)) {
            _selectedPreset = saved.preset;
          }
          _selectedFps = saved.fps;
          _selectedCodec = saved.codec;
          _selectedFormat = saved.format;
          _reviewingInterruptedExport = true;
        }
        _defaultsLoaded = true;
      });
    } catch (_) {
      if (mounted)
        setState(() => _defaultsError =
            'Could not load export defaults. Tap Retry to try again.');
    }
  }

  Future<void> _shareInterchange(ProjectModel project, {required bool otio}) async {
    if (_sharingInterchange) return;
    setState(() => _sharingInterchange = true);
    try {
      final notifier = ref.read(projectProvider.notifier);
      if (otio) {
        final path = await notifier.prepareProjectOtioExport(project);
        if (path == null || path.isEmpty) {
          throw StateError('Could not write the OTIO interchange file.');
        }
        if (!mounted) return;
        await Share.shareXFiles(
          [XFile(path, name: '${project.name}.otio')],
          text: 'EDITORS-PRO timeline as OpenTimelineIO for '
              'Premiere/Resolve. Media is referenced by its original '
              'paths — relink it in the target tool.',
          subject: '${project.name} OTIO interchange',
        );
      } else {
        final prepared = await notifier.prepareProjectArchiveExport(project);
        if (prepared == null || prepared.path.isEmpty) {
          throw StateError('Could not write the project archive.');
        }
        if (!mounted) return;
        final missingNote = prepared.missingAssets > 0
            ? ' Note: ${prepared.missingAssets} referenced media '
                'file(s) were missing and are not in this archive.'
            : '';
        await Share.shareXFiles(
          [XFile(prepared.path, name: '${project.name}.ep-archive.zip')],
          text: 'EDITORS-PRO project archive with media.$missingNote '
              'Import this zip in EDITORS-PRO to restore the project.',
          subject: '${project.name} project archive',
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            otio
                ? 'Could not export OTIO interchange: $error'
                : 'Could not share project archive: $error',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _sharingInterchange = false);
    }
  }

  (int, int, int) get _outputSettings {
    if (_selectedPreset == 'Project') {
      final project = ref.read(currentProjectProvider)!;
      return (project.width, project.height, 10000);
    }
    final preset = ExportPreset.all.firstWhere(
        (preset) => preset.name == _selectedPreset,
        orElse: () => ExportPreset.all[1]);
    return (preset.width, preset.height, preset.bitrateKbps);
  }

  @override
  Widget build(BuildContext context) {
    final project = ref.watch(currentProjectProvider);
    final exportState = ref.watch(exportProvider);
    final batchState = ref.watch(batchExportProvider);
    final isAndroid = ref.watch(isAndroidPlatformProvider);
    final presets = ref.watch(exportPresetsProvider);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (exportState.isExporting) {
          _showCancelDialog(context);
        } else {
          context.go('/editor/${widget.projectId}');
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Export Video'),
          leading: IconButton(
            onPressed: exportState.isExporting
                ? null
                : () => context.go('/editor/${widget.projectId}'),
            icon: SvgPicture.asset(
              AppIcons.back,
              width: 22,
              height: 22,
              colorFilter: ColorFilter.mode(
                exportState.isExporting
                    ? AppTheme.textDisabled
                    : AppTheme.textPrimary,
                BlendMode.srcIn,
              ),
            ),
          ),
          actions: [
            if (exportState.isExporting)
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Center(
                  child: Text(
                    exportState.progressText,
                    style: context.textTheme.titleSmall?.copyWith(
                      color: _mist,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            // ── Preview card ─────────────────────────────────────────
            _buildPreviewCard(context, project),
            const SizedBox(height: 24),

            // ── Configuration (hidden while exporting / complete) ────
            if (!exportState.isExporting && !exportState.isComplete) ...[
              if (_reviewingInterruptedExport) ...[
                const Text(
                  'The previous export was interrupted. Review the settings '
                  'and export again.',
                ),
                const SizedBox(height: 16),
              ],
              _buildSectionHeading(context, 'Resolution'),
              const SizedBox(height: 12),
              _buildPresetSelector(context, presets),
              const SizedBox(height: 24),
              _buildSectionHeading(context, 'Frame rate'),
              const SizedBox(height: 12),
              DropdownButton<double>(
                key: const ValueKey('export-frame-rate'),
                isExpanded: true,
                value: _selectedFps,
                items: {...supportedProjectFrameRates, _selectedFps}
                    .map((fps) => DropdownMenuItem(
                        value: fps,
                        child: Text(
                            '${fps.toStringAsFixed(fps % 1 == 0 ? 0 : 2)} fps')))
                    .toList(),
                onChanged: (fps) => setState(() => _selectedFps = fps!),
              ),
              const SizedBox(height: 8),
              Text(
                  'High frame rates depend on the selected resolution and this device. Preview playback uses a lower frame rate.',
                  style: context.textTheme.bodySmall),
              if (_selectedFps > 60) ...[
                const SizedBox(height: 8),
                Text(
                  'For TikTok, export at 60 fps or lower. Keep 120 fps for a high frame rate master or slow-motion editing.',
                  style: context.textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 24),
              _buildSectionHeading(context, 'Codec'),
              const SizedBox(height: 12),
              _buildCodecSelector(),
              const SizedBox(height: 24),
              _buildSectionHeading(context, 'Format'),
              const SizedBox(height: 12),
              _buildFormatSelector(),
              const SizedBox(height: 24),
              _buildExportSummary(context),
              const SizedBox(height: 28),
              if (_defaultsError != null) ...[
                Text(_defaultsError!),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () {
                      setState(() => _defaultsError = null);
                      unawaited(_loadDefaults());
                    },
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Retry loading defaults'),
                  ),
                ),
              ],
              const SizedBox(height: 24),
              _buildSectionHeading(context, 'Loudness'),
              const SizedBox(height: 12),
              _buildLoudnessSelector(),
              const SizedBox(height: 8),
              Text(
                _selectedLoudness == 'off'
                    ? 'No loudness gain is applied; levels stay exactly as mixed on the timeline.'
                    : 'Applied as one gain after the master fader, measured over the full timeline, '
                        'capped to keep peaks at or below -1.5 dBFS and within ±12 dB. '
                        'Also applies to batch-queue exports of this project.',
                style: context.textTheme.bodySmall,
              ),
            ],

            // ── Status section ───────────────────────────────────────
            if (exportState.isExporting)
              _buildExportProgress(context, exportState)
            else if (exportState.isComplete)
              _buildExportComplete(context, exportState, isAndroid)
            else if (exportState.hasError)
              _buildExportError(context, exportState)
            else
              _buildExportButton(context, batchState.isRunning),

            const SizedBox(height: 32),

            // ── Batch queue: more exports of this open project ─────
            _buildSectionHeading(context, 'Batch queue'),
            const SizedBox(height: 12),
            BatchExportPanel(
              expanded: false,
              onAddCurrentJob: _addBatchJob,
            ),

            // ── Interchange: hand the edit to another tool / device ──
            if (project != null && !exportState.isExporting) ...[
              const SizedBox(height: 32),
              _buildSectionHeading(context, 'Interchange'),
              const SizedBox(height: 12),
              Text(
                'OTIO opens in Premiere/Resolve with media referenced by '
                'its original paths. The archive zip carries the project '
                'plus its media for hand-off to another EDITORS-PRO '
                'device (Effects and variable speed ramps travel as '
                'metadata — see the file notes).',
                style: context.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _sharingInterchange
                        ? null
                        : () => unawaited(_shareInterchange(project, otio: true)),
                    icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                    label: const Text('Export OTIO interchange'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _sharingInterchange
                        ? null
                        : () => unawaited(_shareInterchange(project, otio: false)),
                    icon: const Icon(Icons.archive_outlined, size: 18),
                    label: const Text('Archive project + media'),
                  ),
                ],
              ),
            ],

            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  // ── Section heading ─────────────────────────────────────────────

  Widget _buildSectionHeading(BuildContext context, String text) {
    return Text(
      text,
      style: context.textTheme.titleSmall?.copyWith(
        letterSpacing: -0.15,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  // ── Preview Card ────────────────────────────────────────────────

  Widget _buildPreviewCard(BuildContext context, ProjectModel? project) {
    final first = project?.tracks
        .where((t) => t.visible && t.trackType == TrackType.video)
        .expand((t) => t.clips)
        .firstOrNull;
    final path = project?.mediaAssets
        .where((a) => a.id == first?.assetId)
        .firstOrNull
        ?.thumbnailPath;
    const fallback = ColoredBox(
        color: AppTheme.surfaceVariant,
        child: Icon(Icons.movie_outlined, color: _mist, size: 24));
    return Row(children: [
      ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
              width: 80,
              height: 64,
              child: path == null || path.isEmpty
                  ? fallback
                  : Image.file(File(path),
                      fit: BoxFit.cover,
                      cacheWidth: 240,
                      errorBuilder: (_, __, ___) => fallback))),
      const SizedBox(width: 16),
      Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(project?.name ?? 'Untitled',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w600, letterSpacing: -0.3)),
        if (project != null) ...[
          const SizedBox(height: 4),
          Text(
              '${project.width} × ${project.height}  ·  ${project.fps.toStringAsFixed(project.fps % 1 == 0 ? 0 : 2)} fps',
              style: const TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12,
                  fontFeatures: [FontFeature.tabularFigures()])),
        ]
      ])),
    ]);
  }

  Widget _buildPresetSelector(
    BuildContext context,
    List<ExportPreset> presets,
  ) {
    final cardWidth = (MediaQuery.of(context).size.width - 40 - 10) / 2;
    final project = ref.watch(currentProjectProvider);
    final choices = [
      if (project != null &&
          !presets.any((preset) =>
              preset.width == project.width && preset.height == project.height))
        ExportPreset(
            name: 'Project',
            width: project.width,
            height: project.height,
            bitrateKbps: 10000,
            description: 'Keep project dimensions'),
      ...presets,
    ];
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: choices.map((preset) {
        final isSelected = _selectedPreset == preset.name;
        return GestureDetector(
          onTap: () => setState(() => _selectedPreset = preset.name),
          child: Container(
            width: cardWidth,
            padding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 14,
            ),
            decoration: BoxDecoration(
              color: isSelected
                  ? _mist.withValues(alpha: 0.12)
                  : AppTheme.surfaceVariant,
              borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
              border: Border.all(
                color: isSelected ? _mist : AppTheme.border,
                width: isSelected ? 2 : 1,
              ),
            ),
            child: Stack(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      preset.name,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${preset.width} × ${preset.height}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
                if (isSelected)
                  const Positioned(
                    top: 0,
                    right: 0,
                    child: AppIcon(
                      AppIcons.check,
                      size: 16,
                      color: _mist,
                    ),
                  ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  // ── Codec Selector ──────────────────────────────────────────────

  Widget _buildCodecSelector() {
    return SegmentedButton<String>(
      style: _segmentedButtonStyle(),
      segments: const [
        ButtonSegment(
          value: 'H.264',
          label: Text('H.264'),
          tooltip: 'Best compatibility',
        ),
        ButtonSegment(
          value: 'H.265',
          label: Text('H.265'),
          tooltip: 'Better compression',
        ),
      ],
      selected: {_selectedCodec},
      onSelectionChanged: (sel) => setState(() => _selectedCodec = sel.first),
    );
  }

  // ── Format Selector ─────────────────────────────────────────────

  Widget _buildFormatSelector() {
    return SegmentedButton<String>(
      style: _segmentedButtonStyle(),
      segments: const [
        ButtonSegment(value: 'MP4', label: Text('MP4')),
        ButtonSegment(value: 'MOV', label: Text('MOV')),
      ],
      selected: {_selectedFormat},
      onSelectionChanged: (sel) => setState(() => _selectedFormat = sel.first),
    );
  }

  // ── Loudness Selector ─────────────────────────────────────────────
  //
  // The target is a persisted project setting (engine-side), synced
  // through EditorNotifier like the master fader: changing it here
  // rewrites the project setting immediately, so preview, this
  // export and batch exports all hear the same gain.

  static String _loudnessKeyFor(double? targetLufs) {
    if (targetLufs == null) return 'off';
    // Any persisted value round-trips as its own key, so a custom
    // target (e.g. hand-edited into the .epp) shows as Custom below
    // instead of falsely reading as Off while the engine applies it.
    return targetLufs == targetLufs.roundToDouble()
        ? targetLufs.toInt().toString()
        : targetLufs.toString();
  }

  static double? _loudnessValueFor(String key) =>
      key == 'off' ? null : double.tryParse(key);

  String get _loudnessSummaryLabel => switch (_selectedLoudness) {
        'off' => 'Off',
        '-14' => '-14 LUFS (streaming)',
        '-16' => '-16 LUFS (podcast)',
        '-23' => '-23 LUFS (broadcast EBU)',
        _ => '$_selectedLoudness LUFS (custom)',
      };

  Widget _buildLoudnessSelector() {
    return DropdownButton<String>(
      key: const ValueKey('export-loudness-target'),
      isExpanded: true,
      value: _selectedLoudness,
      items: [
        const DropdownMenuItem(
          value: 'off',
          child: Text('Off — keep timeline mix levels'),
        ),
        const DropdownMenuItem(
          value: '-14',
          child: Text('Streaming — -14 LUFS'),
        ),
        const DropdownMenuItem(
          value: '-16',
          child: Text('Podcast — -16 LUFS'),
        ),
        const DropdownMenuItem(
          value: '-23',
          child: Text('Broadcast (EBU R128) — -23 LUFS'),
        ),
        if (!const ['off', '-14', '-16', '-23'].contains(_selectedLoudness))
          DropdownMenuItem(
            value: _selectedLoudness,
            child: Text('Custom — $_selectedLoudness LUFS'),
          ),
      ],
      onChanged: (key) {
        if (key == null) return;
        setState(() => _selectedLoudness = key);
        ref
            .read(editorProvider.notifier)
            .setLoudnessTarget(_loudnessValueFor(key));
      },
    );
  }

  ButtonStyle _segmentedButtonStyle() {
    return ButtonStyle(
      backgroundColor: WidgetStateProperty.resolveWith<Color>((states) {
        if (states.contains(WidgetState.selected)) {
          return _steel;
        }
        return AppTheme.surfaceVariant;
      }),
      foregroundColor: WidgetStateProperty.resolveWith<Color>((states) {
        if (states.contains(WidgetState.selected)) {
          return Colors.white;
        }
        return AppTheme.textSecondary;
      }),
      side: WidgetStateProperty.all(
        const BorderSide(color: AppTheme.border, width: 1),
      ),
      shape: WidgetStateProperty.all(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        ),
      ),
    );
  }

  // ── Export Summary ──────────────────────────────────────────────

  Widget _buildExportSummary(BuildContext context) {
    final (w, h, bitrate) = _outputSettings;
    final estimatedSizeMb = (bitrate * 60 / 8 / 1024).round();

    return Container(
      key: const ValueKey('export-summary'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppTheme.surfaceVariant,
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        border: Border.all(color: AppTheme.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Export Summary',
                style: context.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              const AppIcon(
                AppIcons.info,
                size: 16,
                color: AppTheme.textSecondary,
              ),
            ],
          ),
          const SizedBox(height: 12),
          _SummaryRow(label: 'Resolution', value: '$w × $h'),
          const _SummaryDivider(),
          _SummaryRow(
              label: 'Frame rate',
              value:
                  '${_selectedFps.toStringAsFixed(_selectedFps % 1 == 0 ? 0 : 2)} fps'),
          const _SummaryDivider(),
          _SummaryRow(label: 'Codec', value: _selectedCodec),
          const _SummaryDivider(),
          _SummaryRow(label: 'Format', value: _selectedFormat),
          const _SummaryDivider(),
          _SummaryRow(label: 'Loudness', value: _loudnessSummaryLabel),
          const _SummaryDivider(),
          _SummaryRow(label: 'Bitrate', value: '$bitrate kbps'),
          const _SummaryDivider(),
          _SummaryRow(
            label: 'Est. size (1 min)',
            value: '~$estimatedSizeMb MB',
          ),
        ],
      ),
    );
  }

  // ── Export Button (initial state) ───────────────────────────────

  Widget _buildExportButton(BuildContext context, bool batchRunning) {
    // A batch job uses the same exporter, so the single-export button
    // stays off while the queue is running.
    final enabled = _defaultsLoaded && !batchRunning;
    final button = SizedBox(
      width: double.infinity,
      height: 56,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: enabled ? _paper : AppTheme.surfaceVariant,
          borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: const ValueKey('export-submit'),
            onTap: enabled ? _startExport : null,
            borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon(
                    AppIcons.exportIcon,
                    size: 22,
                    color: enabled ? _ink : AppTheme.textDisabled,
                  ),
                  const SizedBox(width: 10),
                  Text(
                    enabled ? 'Export Video' : 'Loading defaults…',
                    style: TextStyle(
                      color: enabled ? _ink : AppTheme.textDisabled,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.3,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return button;
  }

  // ── Export Progress (when exporting) ────────────────────────────

  Widget _buildExportProgress(BuildContext context, ExportState state) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTheme.surfaceVariant,
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        border: Border.all(color: AppTheme.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 3-stage indicator: Prepare → Encode → Finalize
          Row(
            children: [
              _buildStageIndicator('Prepare', 'Preparing', state.stageName),
              _buildStageConnector('Preparing', state.stageName),
              _buildStageIndicator('Encode', 'Encoding', state.stageName),
              _buildStageConnector('Encoding', state.stageName),
              _buildStageIndicator('Finalize', 'Finalizing', state.stageName),
            ],
          ),
          const SizedBox(height: 24),

          // Large progress bar
          ClipRRect(
            borderRadius: BorderRadius.circular(AppTheme.radiusFull),
            child: LinearProgressIndicator(
              value: state.totalFrames == 0 && state.isExporting
                  ? null
                  : state.progress,
              backgroundColor: AppTheme.border,
              valueColor: const AlwaysStoppedAnimation<Color>(_mist),
              minHeight: 6,
            ),
          ),
          const SizedBox(height: 14),

          // Progress percentage + estimated time
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                state.progressText,
                style: context.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: AppTheme.textPrimary,
                ),
              ),
              if (state.estimatedTimeText.isNotEmpty)
                Text(
                  state.estimatedTimeText,
                  style: context.textTheme.bodySmall?.copyWith(
                    color: AppTheme.textSecondary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),

          // Frame progress text
          if (state.frameProgressText.isNotEmpty)
            Text(
              state.frameProgressText,
              style: context.textTheme.bodySmall?.copyWith(
                color: AppTheme.textSecondary,
              ),
            ),

          const SizedBox(height: 16),

          Row(
            children: [
              Text(
                '${state.stageName}…',
                style: context.textTheme.bodyMedium?.copyWith(
                  color: _mist,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),

          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.surfaceVariant,
              borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
              border: Border.all(color: AppTheme.border),
            ),
            child: Row(
              children: [
                const AppIcon(
                  AppIcons.warning,
                  size: 18,
                  color: _mist,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Do not close the app during export',
                    style: context.textTheme.bodySmall?.copyWith(
                      color: _mist,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          // Cancel button (outlined, red)
          Center(
            child: OutlinedButton.icon(
              onPressed: () => _showCancelDialog(context),
              icon: const AppIcon(
                AppIcons.close,
                size: 16,
                color: AppTheme.error,
              ),
              label: const Text('Cancel Export'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.error,
                side: const BorderSide(color: AppTheme.error, width: 1.5),
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 14,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStageIndicator(
    String label,
    String stageKey,
    String currentStage,
  ) {
    final status = _stageStatus(stageKey, currentStage);
    const size = 32.0;
    return Expanded(
      child: Column(
        children: [
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: status == 'pending' ? AppTheme.surfaceVariant : _steel,
              border: Border.all(
                color: status == 'pending' ? AppTheme.border : _mist,
                width: 2,
              ),
            ),
            child: _buildStageIcon(status),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: status == 'pending' ? AppTheme.textDisabled : _mist,
              fontWeight:
                  status == 'pending' ? FontWeight.w500 : FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Widget? _buildStageIcon(String status) {
    if (status == 'completed') {
      return const Center(
        child: AppIcon(
          AppIcons.check,
          size: 16,
          color: Colors.white,
        ),
      );
    }
    if (status == 'active') {
      return const Center(
        child: SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
          ),
        ),
      );
    }
    return null;
  }

  Widget _buildStageConnector(String stageKey, String currentStage) {
    final completed = _stageStatus(stageKey, currentStage) == 'completed';
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Container(
        width: 20,
        height: 2,
        color: completed ? _mist : AppTheme.border,
      ),
    );
  }

  /// Returns `'completed'`, `'active'`, or `'pending'` for the given stage.
  String _stageStatus(String stage, String currentStage) {
    const order = ['Preparing', 'Encoding', 'Finalizing', 'Complete'];
    final currentIndex = order.indexOf(currentStage);
    final stageIndex = order.indexOf(stage);
    if (currentIndex < 0 || stageIndex < 0) return 'pending';
    if (stageIndex < currentIndex) return 'completed';
    if (stageIndex == currentIndex) return 'active';
    return 'pending';
  }

  // ── Export Complete ─────────────────────────────────────────────

  Widget _buildExportComplete(
    BuildContext context,
    ExportState state,
    bool isAndroid,
  ) {
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: AppTheme.surfaceVariant,
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        border: Border.all(color: AppTheme.border, width: 1),
      ),
      child: Column(
        children: [
          const Icon(Icons.check_circle_outline_rounded,
              size: 46, color: _mist),
          const SizedBox(height: 16),
          Text(
            'Export complete',
            style: context.textTheme.headlineSmall?.copyWith(
              color: _paper,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          if (state.fileSizeHuman != null)
            Text(
              'File size: ${state.fileSizeHuman}',
              style: context.textTheme.bodyMedium?.copyWith(
                color: AppTheme.textSecondary,
              ),
            ),
          const SizedBox(height: 24),

          if (isAndroid &&
              state.outputPath != null &&
              StorageService.videoMimeTypeForPath(state.outputPath!) !=
                  null) ...[
            SizedBox(
              width: double.infinity,
              height: 52,
              child: FilledButton.icon(
                onPressed: _isSavingToGallery || _savedToGallery
                    ? null
                    : () => _saveToGallery(state.outputPath!),
                icon: _isSavingToGallery
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Icon(
                        _savedToGallery
                            ? Icons.check_circle_outline
                            : Icons.photo_library_outlined,
                        size: 20,
                      ),
                label: Text(
                  _isSavingToGallery
                      ? 'Saving to Gallery...'
                      : _savedToGallery
                          ? 'Saved to Gallery'
                          : 'Save to Gallery',
                ),
                style: FilledButton.styleFrom(
                  backgroundColor:
                      _savedToGallery ? AppTheme.surfaceVariant : _steel,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],

          if (state.localCopyRemoved)
            const Text('Saved to Gallery. Local copy removed.'),
          if (state.managesOutput &&
              _savedToGallery &&
              state.outputPath != null &&
              _gallerySourcePath == state.outputPath)
            TextButton.icon(
              onPressed: _removingLocalCopy
                  ? null
                  : () => _discardLocalCopy(state.outputPath!),
              icon: const Icon(Icons.delete_outline),
              label: Text(_removingLocalCopy
                  ? 'Removing local copy…'
                  : 'Remove local copy'),
            ),
          if (state.outputPath != null && !_removingLocalCopy)
            SocialSharePanel(filePath: state.outputPath!),
          const SizedBox(height: 12),

          // Export Again button (outlined, full width)
          SizedBox(
            width: double.infinity,
            height: 52,
            child: OutlinedButton.icon(
              onPressed: _isSavingToGallery || _removingLocalCopy
                  ? null
                  : () {
                      setState(() {
                        _isSavingToGallery = false;
                        _savedToGallery = false;
                        _gallerySourcePath = null;
                      });
                      ref.read(exportProvider.notifier).reset();
                    },
              icon: const Icon(
                Icons.refresh,
                size: 20,
                color: AppTheme.textPrimary,
              ),
              label: const Text('Export Again'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.textPrimary,
                side: const BorderSide(color: AppTheme.borderLight, width: 1.5),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Export Error ────────────────────────────────────────────────

  Widget _buildExportError(BuildContext context, ExportState state) {
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: AppTheme.surfaceVariant,
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        border: Border.all(color: AppTheme.border, width: 1),
      ),
      child: Column(
        children: [
          // Error icon (64px, error color)
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppTheme.error.withValues(alpha: 0.15),
              border: Border.all(color: AppTheme.error, width: 2),
            ),
            child: const Center(
              child: AppIcon(
                AppIcons.error,
                size: 32,
                color: AppTheme.error,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Export Failed',
            style: context.textTheme.headlineSmall?.copyWith(
              color: AppTheme.error,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            state.error ?? 'Unknown error',
            style: context.textTheme.bodyMedium?.copyWith(
              color: AppTheme.textSecondary,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),

          // Try Again button
          _buildActionButton(
            onTap: () => ref.read(exportProvider.notifier).reset(),
            icon: AppIcons.exportIcon,
            label: 'Try Again',
          ),
        ],
      ),
    );
  }

  // ── Shared action button (Share / Try Again) ──────────────────

  Widget _buildActionButton({
    required VoidCallback onTap,
    required String icon,
    required String label,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: _steel,
          borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon(icon, size: 20, color: Colors.white),
                  const SizedBox(width: 10),
                  Text(
                    label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── Helpers ─────────────────────────────────────────────────────

  Future<void> _startExport() async {
    // The loudness picker pushes fire-and-forget; make sure the
    // persisted engine setting has landed before encoding reads it.
    await ref.read(editorProvider.notifier).syncLoudnessTargetToEngine();
    if (!mounted) return;
    setState(() {
      _reviewingInterruptedExport = false;
      _isSavingToGallery = false;
      _savedToGallery = false;
      _gallerySourcePath = null;
    });
    ref.read(exportProvider.notifier).startExport(
          preset: _selectedPreset,
          codec: _selectedCodec,
          format: _selectedFormat,
          fps: _selectedFps,
          customWidth: _outputSettings.$1,
          customHeight: _outputSettings.$2,
        );
  }

  /// Queue the currently selected settings as another export of the open
  /// project. Jobs run sequentially through the same exporter when the
  /// user presses Run queue in the batch panel.
  void _addBatchJob() {
    final job = ref.read(batchExportProvider.notifier).enqueue(
          BatchExportSpec(
            preset: _selectedPreset,
            codec: _selectedCodec,
            format: _selectedFormat,
            fps: _selectedFps,
            customWidth: _outputSettings.$1,
            customHeight: _outputSettings.$2,
          ),
        );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Queued ${job.name} export of this project')),
    );
  }

  Future<void> _saveToGallery(String filePath) async {
    final mimeType = StorageService.videoMimeTypeForPath(filePath);
    if (mimeType == null || _isSavingToGallery || _savedToGallery) return;

    setState(() => _isSavingToGallery = true);
    String? savedUri;
    try {
      savedUri = await StorageService.saveToMediaStore(
        filePath: filePath,
        displayName: p.basename(filePath),
        mimeType: mimeType,
      );
    } catch (_) {
      // Show a stable, user-facing message without exposing platform details.
    }

    if (!mounted) return;
    setState(() {
      _isSavingToGallery = false;
      _savedToGallery = savedUri != null;
      _gallerySourcePath = savedUri == null ? null : filePath;
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            savedUri == null
                ? 'Could not save the video. Check available storage and try again.'
                : 'Video saved to Movies/EDITORS-PRO.',
          ),
        ),
      );
  }

  Future<void> _discardLocalCopy(String filePath) async {
    if (_removingLocalCopy || filePath != _gallerySourcePath) return;
    setState(() => _removingLocalCopy = true);
    var removed = false;
    try {
      removed =
          await ref.read(exportProvider.notifier).discardLocalCopy(filePath);
    } catch (error) {
      // Keep the completed export available if the private copy cannot be removed.
      debugPrint('Could not remove local export copy: ${error.runtimeType}');
    } finally {
      if (mounted) setState(() => _removingLocalCopy = false);
    }
    if (!removed && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not remove the local copy.')),
      );
    }
  }

  Future<void> _showCancelDialog(BuildContext context) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel Export?'),
        content: const Text(
          'The current export will be stopped and the partial file will be deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Continue Export'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Cancel Export'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      if (ref.read(batchExportProvider).isRunning) {
        // Stop the whole queue, not just the job currently encoding;
        // otherwise the next queued job would start right after.
        ref.read(batchExportProvider.notifier).cancelQueue();
      } else {
        unawaited(ref.read(exportProvider.notifier).cancelExport());
      }
    }
  }
}

// ── Summary Row Widget ─────────────────────────────────────────────

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppTheme.textSecondary,
                ),
          ),
          Text(
            value,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                  color: AppTheme.textPrimary,
                ),
          ),
        ],
      ),
    );
  }
}

class _SummaryDivider extends StatelessWidget {
  const _SummaryDivider();

  @override
  Widget build(BuildContext context) {
    return const Divider(color: AppTheme.border, thickness: 1, height: 1);
  }
}
