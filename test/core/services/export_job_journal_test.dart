import 'dart:io';

import 'package:editors_pro/core/services/export_job_journal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

const job = InterruptedExport(
  projectId: 'test-project',
  outputName: 'export_100.mp4',
  preset: '720p',
  codec: 'H.264',
  format: 'MP4',
  fps: 30,
);

void main() {
  late Directory directory;
  late ExportJobJournal active;
  late ExportJobJournal relaunched;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('export-job-test-');
    active = ExportJobJournal(
      exportsDirectory: () async => directory,
      processId: 11,
    );
    relaunched = ExportJobJournal(
      exportsDirectory: () async => directory,
      processId: 12,
    );
  });

  tearDown(() => directory.delete(recursive: true));

  test('reopens a previous process job with its export settings', () async {
    expect(await active.readInterrupted(), isNull);
    await active.record(job);
    expect(await active.readInterrupted(), isNull);

    final interrupted = (await relaunched.readInterrupted())!;
    expect(interrupted.projectId, job.projectId);
    expect(interrupted.outputName, job.outputName);
    expect(interrupted.preset, job.preset);
    expect(interrupted.codec, job.codec);
    expect(interrupted.format, job.format);
    expect(interrupted.fps, job.fps);
  });

  test('a video published before process exit already counts as finished',
      () async {
    await active.record(job);
    final output = File(path.join(directory.path, job.outputName));
    await output.writeAsString('published video');

    expect(await relaunched.readInterrupted(), isNull);
    expect(await output.readAsString(), 'published video');
  });

  test('a stale dismiss cannot erase a newer attempt', () async {
    const newer = InterruptedExport(
      projectId: 'other-project',
      outputName: 'export_101.mov',
      preset: '1080p',
      codec: 'H.265',
      format: 'MOV',
      fps: 60,
    );
    await active.record(job);
    await relaunched.record(newer);
    await relaunched.clear(job.outputName);

    final nextLaunch = ExportJobJournal(
      exportsDirectory: () async => directory,
      processId: 13,
    );
    expect((await nextLaunch.readInterrupted())?.outputName, newer.outputName);
    await relaunched.clear(newer.outputName);
    expect(await nextLaunch.readInterrupted(), isNull);
  });

  test('ignores a malformed journal without changing it', () async {
    final journal =
        File(path.join(directory.path, '.pending-video-export.json'));
    await journal.writeAsString('{truncated');

    expect(await relaunched.readInterrupted(), isNull);
    expect(await journal.readAsString(), '{truncated');
  });
}
