import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../export/providers/export_provider.dart';

/// Batch export queue for the *open* project.
///
/// Jobs are exports of the currently open project with different presets /
/// codecs / formats / frame rates, run strictly one at a time through the
/// same [ExportNotifier] pipeline as the single Export button (including
/// its capability preflight, crash-recovery journal and foreground
/// service). Queueing exports of other, closed projects is not offered:
/// the engine exports whichever project is loaded, and switching projects
/// mid-queue would export the wrong timeline. The UI says this openly.

enum BatchJobStatus { queued, running, completed, failed, cancelled }

/// One queued export of the open project.
class BatchJob {
  const BatchJob({
    required this.id,
    required this.name,
    required this.preset,
    this.codec = 'H.264',
    this.format = 'MP4',
    this.fps = 30,
    this.customWidth,
    this.customHeight,
    this.outputPath,
    this.status = BatchJobStatus.queued,
    this.progress = 0,
    this.error,
  });

  final String id;
  final String name;
  final String preset;
  final String codec;
  final String format;
  final double fps;
  final int? customWidth;
  final int? customHeight;

  /// Null means the exporter picks a timestamped file name when the job
  /// runs (the same default the single-export flow uses).
  final String? outputPath;
  final BatchJobStatus status;
  final double progress;
  final String? error;

  BatchJob copyWith({
    BatchJobStatus? status,
    double? progress,
    String? error,
    bool clearError = false,
    String? outputPath,
  }) {
    return BatchJob(
      id: id,
      name: name,
      preset: preset,
      codec: codec,
      format: format,
      fps: fps,
      customWidth: customWidth,
      customHeight: customHeight,
      outputPath: outputPath ?? this.outputPath,
      status: status ?? this.status,
      progress: progress ?? this.progress,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// What to enqueue: one export variation of the open project.
class BatchExportSpec {
  const BatchExportSpec({
    required this.preset,
    this.codec = 'H.264',
    this.format = 'MP4',
    this.fps = 30,
    this.customWidth,
    this.customHeight,
    this.outputPath,
  });

  final String preset;
  final String codec;
  final String format;
  final double fps;
  final int? customWidth;
  final int? customHeight;
  final String? outputPath;
}

/// Outcome of one job as reported by the runner (the real exporter adapter
/// or a test fake).
class BatchJobOutcome {
  const BatchJobOutcome(this.status, {this.error, this.outputPath});
  const BatchJobOutcome.completed({this.outputPath})
      : status = BatchJobStatus.completed,
        error = null;
  const BatchJobOutcome.failed(String this.error)
      : status = BatchJobStatus.failed,
        outputPath = null;
  const BatchJobOutcome.cancelled()
      : status = BatchJobStatus.cancelled,
        error = null,
        outputPath = null;

  final BatchJobStatus status;
  final String? error;
  final String? outputPath;
}

/// Runs one job to completion. [reportProgress] receives 0..1 updates.
typedef BatchExportRunner = Future<BatchJobOutcome> Function(
  BatchJob job,
  void Function(double progress) reportProgress,
);

class BatchExportState {
  const BatchExportState({this.jobs = const [], this.isRunning = false});

  final List<BatchJob> jobs;

  /// True while the queue loop is draining jobs.
  final bool isRunning;

  bool get hasQueued => jobs.any((j) => j.status == BatchJobStatus.queued);
  bool get hasRunning => jobs.any((j) => j.status == BatchJobStatus.running);
  bool get hasFinished => jobs.any((j) =>
      j.status == BatchJobStatus.completed ||
      j.status == BatchJobStatus.failed ||
      j.status == BatchJobStatus.cancelled);

  BatchExportState copyWith({List<BatchJob>? jobs, bool? isRunning}) {
    return BatchExportState(
      jobs: jobs ?? this.jobs,
      isRunning: isRunning ?? this.isRunning,
    );
  }
}

class BatchExportNotifier extends StateNotifier<BatchExportState> {
  BatchExportNotifier({
    required BatchExportRunner runner,
    Future<void> Function()? cancelRunning,
  })  : _runner = runner,
        _cancelRunning = cancelRunning,
        super(const BatchExportState());

  final BatchExportRunner _runner;
  final Future<void> Function()? _cancelRunning;
  final _uuid = const Uuid();
  bool _draining = false;

  /// Queue one more export of the open project. Returns the created job.
  BatchJob enqueue(BatchExportSpec spec) {
    final label = StringBuffer(spec.preset);
    if (spec.codec != 'H.264') label.write(' · ${spec.codec}');
    if (spec.format.toUpperCase() != 'MP4') {
      label.write(' · ${spec.format.toUpperCase()}');
    }
    if (spec.fps != 30) label.write(' · ${spec.fps.toStringAsFixed(0)}fps');
    final job = BatchJob(
      id: 'batch-${_uuid.v4()}',
      name: label.toString(),
      preset: spec.preset,
      codec: spec.codec,
      format: spec.format,
      fps: spec.fps,
      customWidth: spec.customWidth,
      customHeight: spec.customHeight,
      outputPath: spec.outputPath,
    );
    state = state.copyWith(jobs: [...state.jobs, job]);
    return job;
  }

  /// Cancel a queued job (it will never run) or ask the exporter to stop
  /// the running one (the job settles as cancelled when the runner
  /// reports back; the queue then continues with the next job).
  void cancelJob(String jobId) {
    final jobs = [...state.jobs];
    final index = jobs.indexWhere((j) => j.id == jobId);
    if (index < 0) return;
    final job = jobs[index];
    if (job.status == BatchJobStatus.queued) {
      jobs[index] = job.copyWith(status: BatchJobStatus.cancelled);
      state = state.copyWith(jobs: jobs);
    } else if (job.status == BatchJobStatus.running) {
      unawaited(_cancelRunning?.call() ?? Future<void>.value());
    }
  }

  /// Cancel the running job (if any) and every queued job.
  void cancelQueue() {
    state = state.copyWith(
      jobs: [
        for (final job in state.jobs)
          job.status == BatchJobStatus.queued
              ? job.copyWith(status: BatchJobStatus.cancelled)
              : job,
      ],
    );
    if (state.hasRunning) {
      unawaited(_cancelRunning?.call() ?? Future<void>.value());
    }
  }

  /// Remove completed/failed/cancelled jobs, keeping queued/running ones.
  void clearFinished() {
    state = state.copyWith(
      jobs: [
        for (final job in state.jobs)
          if (job.status == BatchJobStatus.queued ||
              job.status == BatchJobStatus.running)
            job,
      ],
    );
  }

  /// Run queued jobs sequentially until none are left. A failed or
  /// cancelled job does not stop the rest of the queue.
  Future<void> runQueue() async {
    if (_draining) return;
    _draining = true;
    state = state.copyWith(isRunning: true);
    try {
      while (true) {
        final index =
            state.jobs.indexWhere((j) => j.status == BatchJobStatus.queued);
        if (index < 0) break;
        final job = state.jobs[index];
        _updateJob(job.id, (j) => j.copyWith(status: BatchJobStatus.running));
        BatchJobOutcome outcome;
        try {
          outcome = await _runner(job, (progress) {
            _updateJob(
              job.id,
              (j) => j.status == BatchJobStatus.running
                  ? j.copyWith(progress: progress.clamp(0.0, 1.0))
                  : j,
            );
          });
        } catch (e) {
          outcome = BatchJobOutcome.failed('Export error: $e');
        }
        _updateJob(
          job.id,
          (j) => j.copyWith(
            status: outcome.status,
            progress: outcome.status == BatchJobStatus.completed
                ? 1.0
                : j.progress,
            error: outcome.error,
            clearError: outcome.error == null,
            outputPath: outcome.outputPath ?? j.outputPath,
          ),
        );
      }
    } finally {
      _draining = false;
      state = state.copyWith(isRunning: false);
    }
  }

  void _updateJob(String jobId, BatchJob Function(BatchJob job) update) {
    if (!mounted) return;
    state = state.copyWith(
      jobs: [
        for (final job in state.jobs) job.id == jobId ? update(job) : job,
      ],
    );
  }
}

/// Production queue, wired to the real single-export pipeline.
///
/// The runner resets and starts [exportProvider] for each job and mirrors
/// its progress, so a batch job is exactly a normal export — same
/// capability checks, journaling and foreground service. Cancelling a
/// running job calls the same cancel path as the Export screen.
final batchExportProvider =
    StateNotifierProvider<BatchExportNotifier, BatchExportState>((ref) {
  Future<BatchJobOutcome> runJob(
    BatchJob job,
    void Function(double progress) reportProgress,
  ) async {
    try {
      final notifier = ref.read(exportProvider.notifier);
      notifier.reset();
      var finished = false;
      Object? failure;
      final exportFuture = notifier
          .startExport(
            preset: job.preset,
            outputPath: job.outputPath,
            codec: job.codec,
            format: job.format,
            fps: job.fps,
            customWidth: job.customWidth,
            customHeight: job.customHeight,
          )
          .then((_) => finished = true,
              onError: (Object e) {
                failure = e;
                finished = true;
              });
      // Mirror the exporter's progress at the same cadence its own
      // status polling uses; awaiting startExport alone would leave the
      // job tile sitting at 0% until the encode finished.
      while (!finished) {
        final current = ref.read(exportProvider);
        if (current.isExporting) reportProgress(current.progress);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      await exportFuture;
      if (failure != null) {
        return BatchJobOutcome.failed('Export error: $failure');
      }
      final result = ref.read(exportProvider);
      if (result.isComplete) {
        return BatchJobOutcome.completed(outputPath: result.outputPath);
      }
      final error = result.error ?? 'Export failed';
      if (error == 'Export canceled') {
        return const BatchJobOutcome.cancelled();
      }
      return BatchJobOutcome.failed(error);
    } catch (e) {
      return BatchJobOutcome.failed('Export error: $e');
    }
  }

  return BatchExportNotifier(
    runner: runJob,
    cancelRunning: () => ref.read(exportProvider.notifier).cancelExport(),
  );
});
