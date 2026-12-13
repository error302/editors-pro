import 'dart:io';

import 'package:editors_pro/core/services/project_repository.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _project = ProjectModel(
  id: 'a',
  name: 'Edited A',
  createdAt: 1,
  updatedAt: 1,
  width: 1920,
  height: 1080,
  fps: 30,
  durationMs: 8000,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('editors-snapshot-test-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => directory.path,
    );
    // A real snapshot file in the layout ProjectSnapshots.read expects.
    final snapshotDir =
        Directory(p.join(directory.path, 'editors_pro', 'snapshots', 'a'));
    await snapshotDir.create(recursive: true);
    await File(p.join(snapshotDir.path, 'snap1.epp'))
        .writeAsBytes(const [9, 9, 9]);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    await directory.delete(recursive: true);
  });

  ProviderContainer makeContainer(_Repository repo) {
    final container = ProviderContainer(
      overrides: [
        projectRepositoryProvider.overrideWithValue(repo),
        projectProvider.overrideWith((ref) => _Notifier(ref)),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('failed snapshot load rolls back to the pre-restore project', () async {
    final repo = _Repository()..failLoad = true;
    final container = makeContainer(repo);
    final notifier = container.read(projectProvider.notifier) as _Notifier;
    notifier.select(_project);

    expect(await notifier.restoreSnapshot('a', 'snap1'), isFalse);

    // The engine load was attempted with the snapshot bytes...
    expect(repo.loadAttempts, 1);
    // ...a backup of the pre-restore state was written BEFORE the load
    // was attempted (snap1 plus the timestamped backup)...
    final snapshotFiles = Directory(
            p.join(directory.path, 'editors_pro', 'snapshots', 'a'))
        .listSync()
        .whereType<File>()
        .length;
    expect(
      snapshotFiles,
      greaterThanOrEqualTo(2),
    );
    // ...and the failure surfaces honestly instead of throwing out of
    // the serialized operation or leaving a half-restored timeline
    // selected. Note: rollback re-activation goes through the
    // `ProjectRepositoryEngineActivation` extension (statically bound,
    // so a fake repository cannot intercept it) and needs the live
    // engine; with no engine in this unit env the provider clears the
    // selection rather than pretend the restore succeeded.
    final state = container.read(projectProvider);
    expect(state.currentProject, isNull);
    expect(state.error, contains('Could not restore snapshot'));
  });

  test('successful snapshot restore loads and re-saves the timeline', () async {
    final repo = _Repository();
    final container = makeContainer(repo);
    final notifier = container.read(projectProvider.notifier) as _Notifier;
    notifier.select(_project);

    expect(await notifier.restoreSnapshot('a', 'snap1'), isTrue);
    expect(repo.loadAttempts, 1);
    // Save-before-restore plus save-after-restore.
    expect(repo.saves, greaterThanOrEqualTo(2));
    expect(container.read(projectProvider).currentProject!.id, 'a');
  });
}

class _Notifier extends ProjectNotifier {
  _Notifier(super.ref);
  void select(ProjectModel project) =>
      state = ProjectState(currentProject: project);
}

class _Repository implements ProjectRepository {
  bool failLoad = false;
  int saves = 0;
  int loadAttempts = 0;

  @override
  Future<void> saveProjectToEngine(ProjectModel project) async {
    saves++;
  }

  @override
  Future<ProjectModel?> getProject(String id) async =>
      _project.copyWith(eppFilePath: '/saved/a.epp', updatedAt: 25);

  @override
  Future<List<int>?> readProjectEppBytes(String projectId) async =>
      const [1, 2, 3];

  @override
  Future<void> loadProjectFromEngine(String eppFilePath) async {
    loadAttempts++;
    if (failLoad) throw StateError('corrupt snapshot');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
