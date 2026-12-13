import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:editors_pro/core/services/project_repository.dart';
import 'package:editors_pro/data/database/app_database.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Repository-level interchange tests: the native archive importer is
/// replaced with a faithful fake (same result-map contract the Rust
/// restore returns), while project registration, ID collision handling
/// and failure cleanup run for real against Drift.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late AppDatabase db;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('editors-interchange-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => directory.path,
    );
    await Directory(p.join(directory.path, 'projects')).create(recursive: true);
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    await directory.delete(recursive: true);
  });

  const originalId = 'archived-project';
  const originalAssetId = 'asset-1';

  Map<String, dynamic> manifestFor(String projectId) => {
        'format': 'editors-pro-project-archive',
        'version': 1,
        'project': {'id': projectId, 'name': 'Handed Off'},
        'assets': [
          {'asset_id': originalAssetId, 'archive_path': 'media/0-clip.mp4'},
        ],
        'missing_asset_ids': <String>[],
      };

  /// Fake native restore: writes media + epp under the destination and
  /// returns the restored project exactly like the Rust importer —
  /// preserved asset ID when the project ID is the archived one,
  /// remapped asset ID when the caller assigned a replacement ID.
  Future<Map<String, dynamic>> Function({
    required String archivePath,
    required String destinationDir,
    required String projectId,
  }) fakeImporter({bool corruptAssetRow = false, List<String>? seenProjectIds}) {
    return ({
      required String archivePath,
      required String destinationDir,
      required String projectId,
    }) async {
      seenProjectIds?.add(projectId);
      final mediaDir = Directory(p.join(destinationDir, projectId, 'media'));
      await mediaDir.create(recursive: true);
      final restoredMedia = File(p.join(mediaDir.path, '0-clip.mp4'));
      await restoredMedia.writeAsString('restored bytes');
      final eppPath = p.join(destinationDir, '$projectId.epp');
      await File(eppPath).writeAsString('restored epp');
      final remapped = projectId != originalId;
      final assetId = remapped ? 'asset-remapped' : originalAssetId;
      return {
        'epp_path': eppPath,
        'media_dir': mediaDir.path,
        'restored_asset_ids': [assetId],
        'missing_asset_ids': <String>[],
        'project': {
          'id': projectId,
          'name': 'Handed Off',
          'created_at': 10,
          'settings': {'width': 1920, 'height': 1080, 'fps': 30},
          'timeline': {'duration_ms': 4000},
          'media_assets': [
            {
              'id': assetId,
              'file_path': restoredMedia.path,
              'file_name': 'clip.mp4',
              'media_type': 'video',
              'duration_ms': 4000,
              'width': 1920,
              'height': 1080,
              // Corrupt-row variant: null size makes registration fail.
              'file_size_bytes': corruptAssetRow ? null : 9,
              'codec': 'h264',
              'bitrate': 1000,
            },
          ],
        },
      };
    };
  }

  ProjectRepository makeRepo({
    Future<Map<String, dynamic>> Function({
      required String archivePath,
      required String destinationDir,
      required String projectId,
    })? importer,
  }) {
    final provider = Provider<ProjectRepository>(
      (ref) => ProjectRepository(
        db,
        ref,
        archiveInspector: ({required String archivePath}) async =>
            manifestFor(originalId),
        archiveImporter: importer ?? fakeImporter(),
      ),
    );
    final container = ProviderContainer();
    addTearDown(container.dispose);
    return container.read(provider);
  }

  test('fresh-device import preserves project and asset IDs', () async {
    final repo = makeRepo();

    final imported = await repo.importProjectArchive('/tmp/hand-off.zip');

    expect(imported.project.id, originalId);
    expect(imported.missingAssets, 0);
    expect(imported.restoredAssets, 1);
    expect(imported.project.mediaAssets.single.id, originalAssetId);
    expect(
      await File(imported.project.mediaAssets.single.filePath)
          .readAsString(),
      'restored bytes',
    );
    // Registered in the library with the canonical epp path.
    final stored = await db.getProject(originalId);
    expect(stored, isNotNull);
    expect(
      stored!.eppFilePath,
      p.join(directory.path, 'projects', '$originalId.epp'),
    );
    expect(await File(stored.eppFilePath!).exists(), isTrue);
  });

  test('collision import registers a new project without touching the original',
      () async {
    final originalEpp =
        p.join(directory.path, 'projects', '$originalId.epp');
    await File(originalEpp).writeAsString('original epp');
    await db.upsertProject(
      ProjectEntriesCompanion.insert(
        id: originalId,
        createdAt: 1,
        updatedAt: 1,
        name: const Value('Original'),
        eppFilePath: Value(originalEpp),
      ),
    );
    await db.addMediaAssetForTest();
    final seenIds = <String>[];
    final repo = makeRepo(importer: fakeImporter(seenProjectIds: seenIds));

    final imported = await repo.importProjectArchive('/tmp/hand-off.zip');

    expect(imported.project.id, isNot(originalId));
    expect(seenIds, [imported.project.id]);
    // Native restore remapped the asset ID for the replacement project.
    expect(imported.project.mediaAssets.single.id, 'asset-remapped');
    // The pre-existing library entry is untouched.
    expect(await db.getAllProjects(), hasLength(2));
    expect(await File(originalEpp).readAsString(), 'original epp');
    final originalAssets = await db.getAssetsForProject(originalId);
    expect(originalAssets.map((a) => a.id), [originalAssetId]);
  });

  test('registration failure removes restored files and registers nothing',
      () async {
    final seenIds = <String>[];
    final repo = makeRepo(
      importer: fakeImporter(corruptAssetRow: true, seenProjectIds: seenIds),
    );

    await expectLater(
      repo.importProjectArchive('/tmp/hand-off.zip'),
      throwsA(anything),
    );

    final projectId = seenIds.single;
    expect(await db.getProject(projectId), isNull);
    expect(
      await File(p.join(directory.path, 'projects', '$projectId.epp'))
          .exists(),
      isFalse,
    );
    expect(
      await Directory(p.join(directory.path, 'projects', projectId)).exists(),
      isFalse,
    );
  });

  test('archive export surfaces missing-media count from the manifest',
      () async {
    final provider = Provider<ProjectRepository>(
      (ref) => ProjectRepository(
        db,
        ref,
        archiveExporter: ({
          required String eppPath,
          required String outputPath,
        }) async =>
            {
              'missing_asset_ids': ['gone-1', 'gone-2'],
            },
      ),
    );
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final repo = container.read(provider);

    final result =
        await repo.exportArchiveFromEpp('/x/project.epp', '/tmp/out.zip');
    expect(result.path, '/tmp/out.zip');
    expect(result.missingAssets, 2);
  });
}

extension on AppDatabase {
  Future<void> addMediaAssetForTest() => upsertMediaAsset(
        const MediaAssetEntriesCompanion(
          id: const Value('asset-1'),
          projectId: const Value('archived-project'),
          filePath: const Value('/original/clip.mp4'),
          fileName: const Value('clip.mp4'),
          mediaType: const Value('video'),
          importedAt: const Value(1),
        ),
      );
}
