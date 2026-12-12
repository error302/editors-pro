import 'dart:async';

import 'package:editors_pro/features/editor/providers/batch_export_provider.dart';
import 'package:editors_pro/features/editor/widgets/batch_export_queue.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BatchExportNotifier', () {
    test('runs jobs sequentially, isolating failures', () async {
      final order = <String>[];
      var active = 0;
      var maxActive = 0;
      final notifier = BatchExportNotifier(
        runner: (job, report) async {
          active++;
          if (active > maxActive) maxActive = active;
          order.add(job.preset);
          report(0.5);
          await Future<void>.delayed(Duration.zero);
          active--;
          if (job.preset == '1080p') {
            return const BatchJobOutcome.failed('encoder stopped');
          }
          return BatchJobOutcome.completed(
              outputPath: '/exports/${job.preset}.mp4');
        },
      );
      addTearDown(notifier.dispose);

      notifier.enqueue(const BatchExportSpec(preset: '720p'));
      notifier.enqueue(const BatchExportSpec(preset: '1080p'));
      notifier.enqueue(const BatchExportSpec(preset: '4K'));
      expect(notifier.state.jobs, hasLength(3));
      expect(
        notifier.state.jobs.every((j) => j.status == BatchJobStatus.queued),
        isTrue,
      );

      await notifier.runQueue();

      expect(order, ['720p', '1080p', '4K']);
      expect(maxActive, 1, reason: 'exports must never overlap');
      expect(notifier.state.isRunning, isFalse);
      expect(
        notifier.state.jobs.map((j) => j.status),
        [
          BatchJobStatus.completed,
          BatchJobStatus.failed,
          BatchJobStatus.completed,
        ],
      );
      expect(notifier.state.jobs[1].error, 'encoder stopped');
      expect(notifier.state.jobs[0].outputPath, '/exports/720p.mp4');
      expect(notifier.state.jobs[0].progress, 1.0);
    });

    test('cancelling a queued job prevents it from running', () async {
      final ran = <String>[];
      final notifier = BatchExportNotifier(
        runner: (job, report) async {
          ran.add(job.preset);
          return const BatchJobOutcome.completed();
        },
      );
      addTearDown(notifier.dispose);

      final first = notifier.enqueue(const BatchExportSpec(preset: '720p'));
      final second = notifier.enqueue(const BatchExportSpec(preset: '4K'));
      notifier.cancelJob(second.id);
      expect(notifier.state.jobs[1].status, BatchJobStatus.cancelled);

      await notifier.runQueue();
      expect(ran, ['720p']);
      expect(notifier.state.jobs[0].status, BatchJobStatus.completed);
      expect(first.id, isNot(second.id));
    });

    test('cancelling the running job settles it as cancelled and the '
        'queue continues', () async {
      final gate = Completer<BatchJobOutcome>();
      var cancelCalls = 0;
      final notifier = BatchExportNotifier(
        runner: (job, report) {
          if (job.preset == '720p') return gate.future;
          return Future.value(const BatchJobOutcome.completed());
        },
        cancelRunning: () async {
          cancelCalls++;
          gate.complete(const BatchJobOutcome.cancelled());
        },
      );
      addTearDown(notifier.dispose);

      final running = notifier.enqueue(const BatchExportSpec(preset: '720p'));
      notifier.enqueue(const BatchExportSpec(preset: '4K'));
      final draining = notifier.runQueue();
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.jobs[0].status, BatchJobStatus.running);
      expect(notifier.state.isRunning, isTrue);

      notifier.cancelJob(running.id);
      await draining;

      expect(cancelCalls, 1);
      expect(
        notifier.state.jobs.map((j) => j.status),
        [BatchJobStatus.cancelled, BatchJobStatus.completed],
      );
    });

    test('cancelQueue cancels queued jobs and stops the running one',
        () async {
      final gate = Completer<BatchJobOutcome>();
      final notifier = BatchExportNotifier(
        runner: (job, report) => gate.future,
        cancelRunning: () async =>
            gate.complete(const BatchJobOutcome.cancelled()),
      );
      addTearDown(notifier.dispose);

      notifier.enqueue(const BatchExportSpec(preset: '720p'));
      notifier.enqueue(const BatchExportSpec(preset: '1080p'));
      final draining = notifier.runQueue();
      await Future<void>.delayed(Duration.zero);

      notifier.cancelQueue();
      await draining;

      expect(
        notifier.state.jobs.map((j) => j.status),
        [BatchJobStatus.cancelled, BatchJobStatus.cancelled],
      );
      expect(notifier.state.isRunning, isFalse);
    });

    test('runner exceptions become failed jobs, queue keeps going',
        () async {
      final notifier = BatchExportNotifier(
        runner: (job, report) async {
          if (job.preset == '720p') throw StateError('boom');
          return const BatchJobOutcome.completed();
        },
      );
      addTearDown(notifier.dispose);
      notifier.enqueue(const BatchExportSpec(preset: '720p'));
      notifier.enqueue(const BatchExportSpec(preset: '4K'));
      await notifier.runQueue();
      expect(notifier.state.jobs[0].status, BatchJobStatus.failed);
      expect(notifier.state.jobs[0].error, contains('boom'));
      expect(notifier.state.jobs[1].status, BatchJobStatus.completed);
    });

    test('clearFinished removes only finished jobs', () async {
      final notifier = BatchExportNotifier(
        runner: (job, report) async =>
            const BatchJobOutcome.completed(),
      );
      addTearDown(notifier.dispose);
      notifier.enqueue(const BatchExportSpec(preset: '720p'));
      await notifier.runQueue();
      notifier.enqueue(const BatchExportSpec(preset: '4K'));
      expect(notifier.state.hasFinished, isTrue);

      notifier.clearFinished();
      expect(
        notifier.state.jobs.map((j) => j.preset),
        ['4K'],
      );
    });

    test('enqueue names jobs from their spec', () async {
      final notifier = BatchExportNotifier(
        runner: (job, report) async =>
            const BatchJobOutcome.completed(),
      );
      addTearDown(notifier.dispose);
      final plain = notifier.enqueue(const BatchExportSpec(preset: '720p'));
      expect(plain.name, '720p');
      expect(plain.codec, 'H.264');
      final fancy = notifier.enqueue(const BatchExportSpec(
        preset: 'Social Vertical',
        codec: 'H.265',
        format: 'MOV',
        fps: 60,
      ));
      expect(fancy.name, contains('Social Vertical'));
      expect(fancy.name, contains('H.265'));
      expect(fancy.name, contains('MOV'));
    });
  });

  group('BatchExportQueue widget', () {
    testWidgets('shows statuses and wires add/run/cancel/clear',
        (tester) async {
      final jobs = [
        BatchJob(
            id: '1',
            name: '720p',
            preset: '720p',
            status: BatchJobStatus.queued,
            progress: 0),
        BatchJob(
            id: '2',
            name: '1080p',
            preset: '1080p',
            status: BatchJobStatus.running,
            progress: 0.4),
        BatchJob(
            id: '3',
            name: '4K',
            preset: '4K',
            status: BatchJobStatus.completed,
            progress: 1),
      ];
      var added = 0;
      var ran = false;
      String? cancelledId;
      var cleared = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 560,
              child: BatchExportQueue(
                jobs: jobs,
                onAddJob: () => added++,
                onCancelJob: (id) => cancelledId = id,
                onClearFinished: () => cleared = true,
                onRunQueue: () => ran = true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Queued/Running/Completed chips each show a count of 1.
      expect(find.text('1'), findsNWidgets(3));
      expect(find.text('Completed'), findsWidgets);
      expect(find.text('Output file is created when this job runs'),
          findsWidgets);
      expect(find.text('40%'), findsOneWidget);

      await tester.tap(find.text('Add job'));
      await tester.pump();
      expect(added, 1);

      await tester.tap(find.byKey(const ValueKey('batch-run-queue')));
      await tester.pump();
      expect(ran, isTrue);

      // Cancel buttons exist on queued + running tiles, not completed.
      expect(find.byIcon(Icons.cancel_outlined), findsNWidgets(2));
      await tester.tap(find.byIcon(Icons.cancel_outlined).first);
      await tester.pump();
      expect(cancelledId, anyOf('1', '2'));

      await tester.tap(find.byTooltip('Clear finished'));
      await tester.pump();
      expect(cleared, isTrue);
    });

    testWidgets('run button is disabled while running or nothing queued',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 360,
              child: BatchExportQueue(
                jobs: const [],
                onAddJob: () {},
                onCancelJob: (_) {},
                onClearFinished: () {},
                onRunQueue: () {},
                isRunning: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final button = tester.widget<ElevatedButton>(
          find.byKey(const ValueKey('batch-run-queue')));
      expect(button.onPressed, isNull);
      expect(find.text('Running…'), findsOneWidget);
      expect(find.text('No jobs queued. Add one to start.'), findsOneWidget);
    });
  });
}
