import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../export/providers/export_provider.dart';
import '../providers/batch_export_provider.dart';

export '../providers/batch_export_provider.dart'
    show BatchJob, BatchJobStatus;

/// Batch export queue panel.
///
/// Presentation only: jobs and callbacks come from
/// `BatchExportNotifier` (see batch_export_provider.dart), which runs
/// each job through the real single-export pipeline. Nothing here starts
/// an export by itself, so every button reflects actual queue state.
class BatchExportQueue extends StatelessWidget {
  const BatchExportQueue({
    required this.jobs,
    required this.onAddJob,
    required this.onCancelJob,
    required this.onClearFinished,
    this.onRunQueue,
    this.isRunning = false,
    this.expanded = true,
    super.key,
  });

  final List<BatchJob> jobs;

  /// Null disables the Add button (e.g. while the exporter is busy).
  final VoidCallback? onAddJob;
  final void Function(String jobId) onCancelJob;
  final VoidCallback onClearFinished;

  /// Null (or [isRunning]) disables the Run button.
  final VoidCallback? onRunQueue;
  final bool isRunning;

  /// True when the panel has a bounded height and the job list should
  /// fill it. Embed in a scrolling parent (e.g. the export screen list)
  /// with `expanded: false`.
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final queued =
        jobs.where((j) => j.status == BatchJobStatus.queued).length;
    final running =
        jobs.where((j) => j.status == BatchJobStatus.running).length;
    final completed =
        jobs.where((j) => j.status == BatchJobStatus.completed).length;
    final failed =
        jobs.where((j) => j.status == BatchJobStatus.failed).length;
    final hasFinished = jobs.any((j) =>
        j.status == BatchJobStatus.completed ||
        j.status == BatchJobStatus.failed ||
        j.status == BatchJobStatus.cancelled);
    final canRun = onRunQueue != null && !isRunning && queued > 0;

    final jobList = jobs.isEmpty
        ? const Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.queue_music_outlined,
                  size: 48,
                  color: AppTheme.textSecondary,
                ),
                SizedBox(height: AppTheme.spacing8),
                Text(
                  'No jobs queued. Add one to start.',
                  style: TextStyle(color: AppTheme.textSecondary),
                ),
              ],
            ),
          )
        : ListView.builder(
            shrinkWrap: !expanded,
            physics: expanded ? null : const NeverScrollableScrollPhysics(),
            itemCount: jobs.length,
            itemBuilder: (context, i) => _JobTile(
              job: jobs[i],
              onCancel: () => onCancelJob(jobs[i].id),
            ),
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
      children: [
        Row(
          children: [
            Text(
              'Batch Export Queue',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Spacer(),
            IconButton(
              icon: const Icon(Icons.cleaning_services_outlined),
              tooltip: 'Clear finished',
              onPressed: hasFinished ? onClearFinished : null,
            ),
            const SizedBox(width: AppTheme.spacing4),
            ElevatedButton.icon(
              onPressed: onAddJob,
              icon: const Icon(Icons.add),
              label: const Text('Add job'),
            ),
          ],
        ),
        const SizedBox(height: AppTheme.spacing8),
        Row(
          children: [
            _StatusChip('Queued', queued, Colors.grey),
            const SizedBox(width: AppTheme.spacing4),
            _StatusChip('Running', running, Colors.blue),
            const SizedBox(width: AppTheme.spacing4),
            _StatusChip('Completed', completed, Colors.green),
            const SizedBox(width: AppTheme.spacing4),
            _StatusChip('Failed', failed, Colors.red),
          ],
        ),
        const SizedBox(height: AppTheme.spacing8),
        Align(
          alignment: Alignment.centerLeft,
          child: ElevatedButton.icon(
            key: const ValueKey('batch-run-queue'),
            onPressed: canRun ? onRunQueue : null,
            icon: const Icon(Icons.play_arrow),
            label: Text(isRunning ? 'Running…' : 'Run queue'),
          ),
        ),
        const SizedBox(height: AppTheme.spacing16),
        if (expanded) Expanded(child: jobList) else jobList,
      ],
    );
  }
}

/// Consumer panel bound to [batchExportProvider].
///
/// [onAddCurrentJob] is supplied by the host screen (the export screen
/// enqueues its currently selected preset/codec/format). Adding and
/// running are disabled while a single export (or the queue itself) is
/// using the shared exporter.
class BatchExportPanel extends ConsumerWidget {
  const BatchExportPanel({
    required this.onAddCurrentJob,
    this.expanded = true,
    super.key,
  });

  final VoidCallback onAddCurrentJob;
  final bool expanded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final batchState = ref.watch(batchExportProvider);
    final singleExporting =
        ref.watch(exportProvider.select((s) => s.isExporting));
    final exporterBusy = batchState.isRunning || singleExporting;
    final notifier = ref.read(batchExportProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Exports of the open project run one at a time with the same '
          'exporter as Export Video. Queue several presets, then run '
          'the queue.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.textSecondary,
              ),
        ),
        const SizedBox(height: AppTheme.spacing12),
        BatchExportQueue(
          jobs: batchState.jobs,
          expanded: expanded,
          isRunning: batchState.isRunning,
          onAddJob: exporterBusy ? null : onAddCurrentJob,
          onRunQueue: exporterBusy
              ? null
              : () => notifier.runQueue(),
          onCancelJob: notifier.cancelJob,
          onClearFinished: notifier.clearFinished,
        ),
      ],
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip(this.label, this.count, this.color);
  final String label;
  final int count;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        border: Border.all(color: color.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$count',
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(color: color, fontSize: 12)),
        ],
      ),
    );
  }
}

class _JobTile extends StatelessWidget {
  const _JobTile({required this.job, required this.onCancel});
  final BatchJob job;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final status = _statusInfo(job.status);
    final fpsText = job.fps % 1 == 0
        ? job.fps.toStringAsFixed(0)
        : job.fps.toStringAsFixed(2);
    return Card(
      child: ListTile(
        leading: Icon(status.icon, color: status.color),
        title: Text(job.name),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${job.preset} • ${job.codec} • ${job.format} • $fpsText fps',
              style: const TextStyle(fontSize: 11),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              job.outputPath == null
                  ? 'Output file is created when this job runs'
                  : job.outputPath!,
              style: const TextStyle(fontSize: 11),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              status.label,
              style: TextStyle(fontSize: 11, color: status.color),
            ),
            if (job.status == BatchJobStatus.running) ...[
              const SizedBox(height: 4),
              LinearProgressIndicator(
                value: job.progress > 0 ? job.progress : null,
              ),
              const SizedBox(height: 2),
              Text(
                '${(job.progress * 100).round()}%',
                style: const TextStyle(fontSize: 11),
              ),
            ] else if (job.status == BatchJobStatus.failed) ...[
              const SizedBox(height: 4),
              Text(
                job.error ?? 'Unknown error',
                style: TextStyle(fontSize: 11, color: status.color),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
        trailing: (job.status == BatchJobStatus.queued ||
                job.status == BatchJobStatus.running)
            ? IconButton(
                icon: const Icon(Icons.cancel_outlined),
                onPressed: onCancel,
                tooltip: 'Cancel',
              )
            : null,
      ),
    );
  }

  _StatusInfo _statusInfo(BatchJobStatus s) {
    switch (s) {
      case BatchJobStatus.queued:
        return const _StatusInfo(Icons.schedule, Colors.grey, 'Queued');
      case BatchJobStatus.running:
        return const _StatusInfo(Icons.play_arrow, Colors.blue, 'Running');
      case BatchJobStatus.completed:
        return const _StatusInfo(
            Icons.check_circle, Colors.green, 'Completed');
      case BatchJobStatus.failed:
        return const _StatusInfo(Icons.error, Colors.red, 'Failed');
      case BatchJobStatus.cancelled:
        return const _StatusInfo(Icons.cancel, Colors.grey, 'Cancelled');
    }
  }
}

class _StatusInfo {
  const _StatusInfo(this.icon, this.color, this.label);
  final IconData icon;
  final Color color;
  final String label;
}
