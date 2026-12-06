import 'dart:io';

import 'package:editors_pro/core/services/export_staging_recovery.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  late Directory exports;

  setUp(() async {
    exports = await Directory.systemTemp.createTemp('export-recovery-test-');
  });

  tearDown(() async {
    await exports.delete(recursive: true);
  });

  Future<Directory> stage(String name, {String? file}) async {
    final directory = await Directory(path.join(exports.path, name)).create();
    if (file != null) {
      await File(path.join(directory.path, file)).writeAsString('partial');
    }
    return directory;
  }

  test('removes partial files and empty stages from earlier processes',
      () async {
    final partial = await stage(
      '.editors-pro-export-103-ABCDE123',
      file: 'export_1720000000000.mp4',
    );
    final empty = await stage('.editors-pro-export-104-FGHIJ456');

    await removeAbandonedExportStages(exports, currentProcessId: 500);

    expect(await partial.exists(), isFalse);
    expect(await empty.exists(), isFalse);
  });

  test('preserves the current process, published media and unknown files',
      () async {
    final active = await stage(
      '.editors-pro-export-500-ABCDE123',
      file: 'export_1720000000000.mp4',
    );
    final legacy = await stage(
      '.editors-pro-export-ABC123',
      file: 'export_1720000000001.mp4',
    );
    final unmatched = await stage(
      '.editors-pro-export-103-FGHIJ456',
      file: 'private-recording.mp4',
    );
    final extra = await stage(
      '.editors-pro-export-103-ABCDE123',
      file: 'export_1720000000002.mov',
    );
    await Directory(path.join(extra.path, 'user-data')).create();
    final finished =
        await File(path.join(exports.path, 'export_1720000000003.mp4'))
            .writeAsString('published');

    await removeAbandonedExportStages(exports, currentProcessId: 500);

    expect(await active.exists(), isTrue);
    expect(await legacy.exists(), isTrue);
    expect(await unmatched.exists(), isTrue);
    expect(await extra.list().length, 2);
    expect(await finished.readAsString(), 'published');
  });

  test('leaves a missing exports directory absent', () async {
    final missing = Directory(path.join(exports.path, 'missing'));

    await removeAbandonedExportStages(missing, currentProcessId: 500);

    expect(await missing.exists(), isFalse);
  });

  test('removing one local copy preserves sibling and published files',
      () async {
    final local = await File(path.join(exports.path, 'export_123.mp4'))
        .writeAsString('generated');
    final sibling = await File(path.join(exports.path, 'export_124.mp4'))
        .writeAsString('another export');
    final gallery =
        await Directory(path.join(exports.path, 'gallery')).create();
    final published =
        await local.copy(path.join(gallery.path, 'export_123.mp4'));
    final userFile = await File(path.join(exports.path, 'personal.mp4'))
        .writeAsString('personal recording');
    final directory =
        await Directory(path.join(exports.path, 'export_125.mp4')).create();

    expect(await removeLocalExportCopy(exports, published.path), isFalse);
    expect(await removeLocalExportCopy(exports, userFile.path), isFalse);
    expect(await removeLocalExportCopy(exports, directory.path), isFalse);
    expect(await removeLocalExportCopy(exports, local.path), isTrue);
    expect(await removeLocalExportCopy(exports, local.path), isTrue);
    expect(await local.exists(), isFalse);
    expect(await published.readAsString(), 'generated');
    expect(await sibling.readAsString(), 'another export');
    expect(await userFile.readAsString(), 'personal recording');
    expect(await directory.exists(), isTrue);
  });
}
