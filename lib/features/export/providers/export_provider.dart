import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;
import 'package:share_plus/share_plus.dart';

import '../../../core/services/engine_service.dart';
import '../../../core/services/export_capability_service.dart';
import '../../../core/services/export_job_journal.dart';
import '../../../core/services/export_service.dart';
import '../../../core/services/export_staging_recovery.dart';
import '../../../src/rust/api/bridge_api.dart';
import '../../projects/providers/project_provider.dart';

/// Export state that tracks the current status, progress, and result.
class ExportState {
  const ExportState({
    this.isExporting = false,
    this.progress = 0,
    this.stageName = '',
    this.currentFrame = 0,
    this.totalFrames = 0,
    this.estimatedSecondsRemaining = 0,
    this.outputPath,
    this.fileSizeHuman,
    this.managesOutput = false,
    this.localCopyRemoved = false,
    this.error,
  });
  final bool isExporting;
  final double progress;
  final String stageName;
  final int currentFrame;
  final int totalFrames;
  final int estimatedSecondsRemaining;
  final String? outputPath;
  final String? fileSizeHuman;
  final bool managesOutput;
  final bool localCopyRemoved;
  final String? error;

  ExportState copyWith({
    bool? isExporting,
    double? progress,
    String? stageName,
    int? currentFrame,
    int? totalFrames,
    int? estimatedSecondsRemaining,
    String? outputPath,
    String? fileSizeHuman,
    String? error,
    bool clearError = false,
  }) {
    return ExportState(
      isExporting: isExporting ?? this.isExporting,
      progress: progress ?? this.progress,
      stageName: stageName ?? this.stageName,
      currentFrame: currentFrame ?? this.currentFrame,
      totalFrames: totalFrames ?? this.totalFrames,
      estimatedSecondsRemaining:
          estimatedSecondsRemaining ?? this.estimatedSecondsRemaining,
      outputPath: outputPath ?? this.outputPath,
      fileSizeHuman: fileSizeHuman ?? this.fileSizeHuman,
      managesOutput: managesOutput,
      localCopyRemoved: localCopyRemoved,
      error: clearError ? null : (error ?? this.error),
    );
  }

  /// Whether the export has completed successfully.
  bool get isComplete =>
      !isExporting &&
      progress >= 1.0 &&
      (outputPath != null || localCopyRemoved) &&
      error == null;

  /// Whether the export failed.
  bool get hasError => error != null && !isExporting;

  /// Formatted progress string (e.g. "45%").
  String get progressText => '${(progress * 100).round()}%';

  /// Formatted remaining time (e.g. "~2m 30s").
  String get estimatedTimeText {
    final secs = estimatedSecondsRemaining;
    if (secs <= 0) return '';
    if (secs < 60) return '~${secs}s remaining';
    final mins = secs ~/ 60;
    final remSecs = secs % 60;
    return '~${mins}m ${remSecs}s remaining';
  }

  /// Formatted frame progress (e.g. "150 / 300 frames").
  String get frameProgressText {
    if (totalFrames <= 0) return '';
    return '$currentFrame / $totalFrames frames';
  }
}

/// State notifier that manages the export pipeline.
///
/// Provides methods to:
/// - Start an export with configurable settings
/// - Cancel an in-progress export
/// - Share the exported file
/// - Track progress in real-time
class ExportNotifier extends StateNotifier<ExportState> {
  ExportNotifier({
    EditorsProEngineApi? engineApi,
    Future<void> Function(BridgeExportSettings)? capabilityChecker,
    ExportJobJournal? journal,
    String? Function()? projectId,
    Future<bool> Function()? saveProject,
    void Function()? onJournalChanged,
  })  : _engineApi = engineApi,
        _capabilityChecker = capabilityChecker,
        _journal = journal,
        _projectId = projectId,
        _saveProject = saveProject,
        _onJournalChanged = onJournalChanged,
        super(const ExportState());

  final EditorsProEngineApi? _engineApi;
  final Future<void> Function(BridgeExportSettings)? _capabilityChecker;
  final ExportJobJournal? _journal;
  final String? Function()? _projectId;
  final Future<bool> Function()? _saveProject;
  final void Function()? _onJournalChanged;
  Timer? _progressTimer;
  bool _cancelRequested = false;
  bool _nativePrepared = false;
  bool _removingLocalCopy = false;

  EditorsProEngineApi get _api => _engineApi ?? EngineService.instance.api;

  @override
  void dispose() {
    _progressTimer?.cancel();
    super.dispose();
  }

  /// Start exporting the project with the given settings.
  ///
  /// The export runs on the native dispatch isolate; progress is read from
  /// the lock-free status snapshot while the UI isolate remains responsive.
  Future<void> startExport({
    required String preset,
    String? outputPath,
    String codec = 'H.264',
    String format = 'MP4',
    double fps = 30,
    int? customWidth,
    int? customHeight,
    int? customBitrate,
  }) async {
    if (state.isExporting || _removingLocalCopy) return;
    _cancelRequested = false;

    // Reset state
    state = const ExportState(
      isExporting: true,
      stageName: 'Preparing',
    );

    final projectId = _projectId?.call();
    String? recordedOutput;
    try {
      final settings = _buildSettings(
        preset: preset,
        codec: codec,
        format: format,
        fps: fps,
        customWidth: customWidth,
        customHeight: customHeight,
        customBitrate: customBitrate,
      );
      if (!fps.isFinite ||
          fps <= 0 ||
          fps > 240 ||
          fps != fps.roundToDouble()) {
        throw ArgumentError(
            'Choose a whole-number frame rate from 1 to 240 fps.');
      }
      // The current native audio encoder is AAC, which WebM cannot contain.
      if (format.toUpperCase() == 'WEBM') {
        throw ArgumentError(
            'WebM export is unavailable with AAC audio. Choose MP4 or MOV.');
      }
      if (codec != 'H.264' && codec != 'H.265') {
        throw ArgumentError('Choose H.264 or H.265 for MP4/MOV export.');
      }
      if (_capabilityChecker != null) await _capabilityChecker!(settings);
      if (_cancelRequested) throw StateError('Export canceled');
      final outPath = outputPath ?? await _defaultOutputPath(format);
      final journal = _journal;
      if (outputPath == null && journal != null && projectId != null) {
        final saveProject = _saveProject;
        if (saveProject != null && !await saveProject()) {
          throw StateError(
              'Could not save the project before export. Try again.');
        }
        if (_cancelRequested) throw StateError('Export canceled');
        final job = InterruptedExport(
          projectId: projectId,
          outputName: path.basename(outPath),
          preset: preset,
          codec: codec,
          format: format.toUpperCase(),
          fps: fps,
        );
        await journal.record(job);
        recordedOutput = job.outputName;
        _onJournalChanged?.call();
      }
      if (_cancelRequested) throw StateError('Export canceled');
      final api = _api;
      api.prepareExport();
      _nativePrepared = true;

      // Start the Android foreground service so export continues
      // when the app is minimized.
      await ExportForegroundService.instance.start();

      _startProgressPolling(api);
      final result = await api.exportVideoWithCallback(
        outputPath: outPath,
        settings: settings,
      );

      if (recordedOutput != null) {
        await _finishRecordedExport(recordedOutput);
        recordedOutput = null;
      }
      if (result.success) {
        _progressTimer?.cancel();
        // Stop foreground service and show completion notification
        await ExportForegroundService.instance.complete(
          result.outputPath,
          result.fileSizeHuman,
        );
        state = ExportState(
          isExporting: false,
          progress: 1.0,
          stageName: 'Complete',
          outputPath: result.outputPath,
          fileSizeHuman: result.fileSizeHuman,
          managesOutput:
              outputPath == null && path.equals(outPath, result.outputPath),
        );
      } else {
        _progressTimer?.cancel();
        await _reportUnfinishedExport(result.errorMessage ?? 'Export failed');
      }
    } catch (e) {
      _progressTimer?.cancel();
      if (recordedOutput != null) await _finishRecordedExport(recordedOutput);
      await _reportUnfinishedExport('Export error: $e');
    } finally {
      _cancelRequested = false;
      _nativePrepared = false;
    }
  }

  Future<void> _reportUnfinishedExport(String failure) async {
    final service = ExportForegroundService.instance;
    final canceled = _cancelRequested;
    if (canceled) {
      await service.cancel();
    } else {
      await service.fail();
    }
    state = ExportState(error: canceled ? 'Export canceled' : failure);
  }

  Future<void> _finishRecordedExport(String? outputName) async {
    if (outputName == null) return;
    try {
      await _journal!.clear(outputName);
      _onJournalChanged?.call();
    } on FileSystemException {
      developer.log('Could not clear export recovery status.', name: 'Export');
    }
  }

  /// Cancel an in-progress export.
  Future<void> cancelExport() async {
    if (!state.isExporting) return;

    _cancelRequested = true;
    try {
      if (_nativePrepared) await _api.cancelExport();
      state = state.copyWith(stageName: 'Canceling');
    } catch (e) {
      _cancelRequested = false;
      state = state.copyWith(error: 'Cancel request failed: $e');
    }
  }

  void _startProgressPolling(EditorsProEngineApi api) {
    _progressTimer?.cancel();
    _progressTimer = Timer.periodic(const Duration(milliseconds: 300), (_) {
      if (!state.isExporting) return;
      try {
        final progress = api.getExportProgress();
        state = state.copyWith(
          progress: progress.progress,
          currentFrame: progress.currentFrame,
          totalFrames: progress.totalFrames,
          estimatedSecondsRemaining: progress.estimatedSecondsRemaining,
          stageName: _cancelRequested ? 'Canceling' : progress.stageName,
        );
      } catch (_) {
        // Keep the export running if the optional status symbol is missing.
      }
    });
  }

  /// Share the exported video file using the Android share sheet.
  Future<void> shareExportedFile() async {
    final path = state.outputPath;
    if (path == null) return;

    final file = File(path);
    if (!await file.exists()) return;

    await Share.shareXFiles(
      [XFile(path)],
      text: 'Video exported from EDITORS-PRO',
      subject: 'EDITORS-PRO Export',
    );
  }

  Future<bool> discardLocalCopy(String expectedPath) async {
    final completed = state;
    if (_removingLocalCopy ||
        !completed.isComplete ||
        !completed.managesOutput ||
        completed.outputPath != expectedPath) return false;
    _removingLocalCopy = true;
    try {
      final directory =
          await (_journal?.exportsDirectory() ?? defaultExportsDirectory());
      if (!await removeLocalExportCopy(directory, expectedPath)) return false;
      if (mounted) {
        state = const ExportState(
          progress: 1,
          stageName: 'Complete',
          localCopyRemoved: true,
        );
      }
      return true;
    } finally {
      _removingLocalCopy = false;
    }
  }

  /// Reset the export state.
  void reset() {
    if (_removingLocalCopy) return;
    state = const ExportState();
  }

  // ─── Internal helpers ────────────────────────────────────────

  /// Generate a default output path for the export.
  Future<String> _defaultOutputPath(String format) async {
    final exportsDir =
        await (_journal?.exportsDirectory() ?? defaultExportsDirectory());
    if (!await exportsDir.exists()) {
      await exportsDir.create(recursive: true);
    }
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final ext = _formatExtension(format);
    return '${exportsDir.path}/export_$timestamp$ext';
  }

  /// Get the file extension for a format name.
  String _formatExtension(String format) {
    switch (format.toUpperCase()) {
      case 'WEBM':
        return '.webm';
      case 'MOV':
        return '.mov';
      case 'AVI':
        return '.avi';
      case 'GIF':
        return '.gif';
      case 'MP4':
      default:
        return '.mp4';
    }
  }

  /// Build BridgeExportSettings from the UI parameters.
  BridgeExportSettings _buildSettings({
    required String preset,
    required String codec,
    required String format,
    required double fps,
    int? customWidth,
    int? customHeight,
    int? customBitrate,
  }) {
    // Get the preset values. ExportPreset.all is the single source of
    // truth so the picker, the batch queue and this resolver cannot
    // drift apart; unknown names (e.g. the synthetic 'Project' preset,
    // which passes custom dimensions) fall back to 1080p as before.
    final resolved = ExportPreset.all.firstWhere(
      (candidate) => candidate.name == preset,
      orElse: () => ExportPreset.all[1],
    );

    final (width, height, bitrate) =
        (resolved.width, resolved.height, resolved.bitrateKbps);

    return BridgeExportSettings(
      width: customWidth ?? width,
      height: customHeight ?? height,
      fps: fps,
      bitrateKbps: customBitrate ?? bitrate,
      codec: codec,
      format: format,
      audioBitrateKbps: 128,
      audioSampleRate: 44100,
      audioChannels: 2,
      includeAudio: true,
      twoPass: false,
    );
  }
}

final exportJobJournalProvider = Provider<ExportJobJournal?>(
  (ref) => Platform.isAndroid ? ExportJobJournal() : null,
);

final interruptedExportProvider =
    FutureProvider<InterruptedExport?>((ref) async {
  final journal = ref.watch(exportJobJournalProvider);
  try {
    return await journal?.readInterrupted();
  } catch (error) {
    developer.log('Could not read export recovery status.', name: 'Export');
    return null;
  }
});

/// Provider for export state
final exportProvider =
    StateNotifierProvider<ExportNotifier, ExportState>((ref) {
  return ExportNotifier(
    capabilityChecker: ExportCapabilityService.validate,
    journal: ref.watch(exportJobJournalProvider),
    projectId: () => ref.read(currentProjectProvider)?.id,
    saveProject: () => ref.read(projectProvider.notifier).saveCurrentProject(),
    onJournalChanged: () => ref.invalidate(interruptedExportProvider),
  );
});

final isAndroidPlatformProvider = Provider<bool>((ref) => Platform.isAndroid);

/// Provider for the list of available export presets
final exportPresetsProvider = Provider<List<ExportPreset>>((ref) {
  return ExportPreset.all;
});

/// A single export preset with display info
class ExportPreset {
  const ExportPreset({
    required this.name,
    required this.width,
    required this.height,
    required this.bitrateKbps,
    required this.description,
  });
  final String name;
  final int width;
  final int height;
  final int bitrateKbps;
  final String description;

  static const all = [
    ExportPreset(
      name: '720p',
      width: 1280,
      height: 720,
      bitrateKbps: 5000,
      description: 'HD 720p — Small file, fast export',
    ),
    ExportPreset(
      name: '1080p',
      width: 1920,
      height: 1080,
      bitrateKbps: 10000,
      description: 'Full HD — Best balance of quality and size',
    ),
    ExportPreset(
      name: '4K',
      width: 3840,
      height: 2160,
      bitrateKbps: 40000,
      description: 'Ultra HD — Maximum quality, large file',
    ),
    ExportPreset(
      name: 'Social Vertical',
      width: 1080,
      height: 1920,
      bitrateKbps: 8000,
      description: '9:16 — TikTok, Reels, Shorts',
    ),
    ExportPreset(
      name: 'Social Square',
      width: 1080,
      height: 1080,
      bitrateKbps: 6000,
      description: '1:1 — Instagram posts',
    ),
    ExportPreset(
      name: 'Social Portrait',
      width: 1080,
      height: 1350,
      bitrateKbps: 7000,
      description: '4:5 — Instagram portrait',
    ),
  ];
}
