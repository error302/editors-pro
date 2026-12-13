import 'dart:async';

import 'package:editors_pro/core/services/engine_service.dart';
import 'package:editors_pro/core/services/export_job_journal.dart';
import 'package:editors_pro/features/export/providers/export_provider.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/projects/presentation/project_home_screen.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

const _savedProject = ProjectModel(
  id: 'saved-project',
  name: 'Saved edit',
  createdAt: 1,
  updatedAt: 1,
  width: 1920,
  height: 1080,
  fps: 30,
  durationMs: 6000,
  eppFilePath: '/saved/project.epp',
);

void main() {
  testWidgets('recovery opens export only after loading the owning project',
      (tester) async {
    EngineService.instance.dispose();
    late _DelayedProjectNotifier notifier;
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const ProjectHomeScreen()),
      GoRoute(
        path: '/export/:projectId',
        builder: (_, state) => Scaffold(
          body: Text('Export ${state.pathParameters['projectId']}'),
        ),
      ),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        projectProvider.overrideWith((ref) => notifier = _DelayedProjectNotifier(ref)),
        interruptedExportProvider.overrideWith((ref) => const InterruptedExport(
          projectId: 'saved-project',
          outputName: 'export_100.mp4',
          preset: '720p',
          codec: 'H.264',
          format: 'MP4',
          fps: 30,
        )),
      ],
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review'));
    await tester.pump();
    expect(find.byType(ProjectHomeScreen), findsOneWidget);
    notifier.opened.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('Export saved-project'), findsOneWidget);
  });

  testWidgets('Edit navigates after loading disposes the tapped project card', (tester) async {
    EngineService.instance.dispose();
    late _DelayedProjectNotifier notifier;
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const ProjectHomeScreen()),
      GoRoute(path: '/editor/:projectId', builder: (_, state) => Scaffold(
        body: Text('Editor ${state.pathParameters['projectId']}'),
      )),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [projectProvider.overrideWith((ref) => notifier = _DelayedProjectNotifier(ref))],
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pumpAndSettle();
    // Tapping the card opens the project; there is no separate Edit button.
    await tester.tap(find.text('Saved edit'));
    await tester.pump();
    // The loading frame removes the LayoutBuilder/card BuildContext that
    // handled the tap, while the home screen's State remains mounted.
    expect(find.text('Saved edit'), findsNothing);
    expect(find.byType(ProjectHomeScreen), findsOneWidget);
    notifier.opened.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('Editor saved-project'), findsOneWidget);
    expect(find.byType(ProjectHomeScreen), findsNothing);
  });

  testWidgets('archive import runs once, shows progress and reports success',
      (tester) async {
    EngineService.instance.dispose();
    final picker = _ArchivePicker();
    FilePicker? previous;
    try {
      previous = FilePicker.platform;
    } catch (_) {
      previous = null;
    }
    FilePicker.platform = picker;
    addTearDown(() {
      if (previous != null) FilePicker.platform = previous;
    });

    late _ArchiveProjectNotifier notifier;
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const ProjectHomeScreen()),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        projectProvider.overrideWith(
          (ref) => notifier = _ArchiveProjectNotifier(ref),
        ),
      ],
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Import project archive'));
    await tester.pump();
    expect(find.text('Importing…'), findsOneWidget);

    // A rapid second tap while the picker is open must not start another import.
    await tester.tap(find.text('Importing…'));
    await tester.pump();
    expect(picker.pickCalls, 1);

    picker.result.complete(FilePickerResult([
      PlatformFile(name: 'hand-off.zip', size: 1, path: '/tmp/hand-off.zip'),
    ]));
    await tester.pump();
    expect(notifier.importCalls, 1);

    notifier.imported.complete((
      project: _savedProject,
      missingAssets: 0,
      restoredAssets: 0,
    ));
    await tester.pumpAndSettle();

    expect(find.text('Importing…'), findsNothing);
    expect(find.textContaining('"Saved edit" imported.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('archive import failure is reported and clears the busy state',
      (tester) async {
    EngineService.instance.dispose();
    final picker = _ArchivePicker();
    FilePicker? previous;
    try {
      previous = FilePicker.platform;
    } catch (_) {
      previous = null;
    }
    FilePicker.platform = picker;
    addTearDown(() {
      if (previous != null) FilePicker.platform = previous;
    });

    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const ProjectHomeScreen()),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        projectProvider.overrideWith((ref) => _ArchiveProjectNotifier(ref)),
      ],
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Import project archive'));
    await tester.pump();
    picker.result.completeError(StateError('picker crashed'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Could not import the project archive'),
      findsOneWidget,
    );
    expect(find.text('Import project archive'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _DelayedProjectNotifier extends ProjectNotifier {
  _DelayedProjectNotifier(super.ref) {
    state = const ProjectState(recentProjects: [_savedProject]);
  }
  final opened = Completer<bool>();
  @override
  Future<void> loadProjects() async {}
  @override
  Future<bool> openProject(ProjectModel project) async {
    state = state.copyWith(isLoading: true);
    final result = await opened.future;
    state = state.copyWith(isLoading: false, currentProject: result ? project : null);
    return result;
  }
}

class _ArchiveProjectNotifier extends ProjectNotifier {
  _ArchiveProjectNotifier(super.ref);

  int importCalls = 0;
  final imported =
      Completer<({ProjectModel project, int missingAssets, int restoredAssets})?>();

  @override
  Future<void> loadProjects() async {}

  @override
  Future<({ProjectModel project, int missingAssets, int restoredAssets})?>
      importProjectArchive(String archivePath) {
    importCalls++;
    return imported.future;
  }
}

class _ArchivePicker extends FilePicker {
  final result = Completer<FilePickerResult?>();
  int pickCalls = 0;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) {
    pickCalls++;
    return result.future;
  }
}
