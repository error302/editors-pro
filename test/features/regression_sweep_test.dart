import 'dart:io';

import 'package:editors_pro/app.dart';
import 'package:editors_pro/core/services/export_job_journal.dart';
import 'package:editors_pro/core/services/project_preview_service.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/onboarding/presentation/onboarding_screen.dart';
import 'package:editors_pro/features/onboarding/providers/onboarding_provider.dart';
import 'package:editors_pro/features/photo_lab/data/photo_project_repository.dart';
import 'package:editors_pro/features/export/providers/export_provider.dart';
import 'package:editors_pro/features/photo_lab/data/photo_render_service.dart';
import 'package:editors_pro/features/photo_lab/data/photo_recipe.dart';
import 'package:editors_pro/features/photo_lab/presentation/photo_lab_screen.dart';
import 'package:editors_pro/features/projects/presentation/project_home_screen.dart';
import 'package:editors_pro/features/projects/presentation/project_preview_dialog.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/features/settings/providers/settings_provider.dart';
import 'package:editors_pro/src/rust/api/bridge_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('router stability', () {
    test('toggling the cloud flag does not recreate the router', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        settingsProvider.overrideWith((ref) => SettingsNotifier(prefs)),
      ]);
      addTearDown(container.dispose);

      final first = container.read(routerProvider);
      addTearDown(first.dispose);
      await container
          .read(settingsProvider.notifier)
          .setExperimentalCloudSync(true);
      final second = container.read(routerProvider);
      expect(identical(first, second), isTrue,
          reason:
              'a recreated GoRouter resets navigation to /splash mid-session');
    });
  });

  group('editor track ops sync the project model', () {
    ({EditorNotifier editor, _CountingProjects projects}) setup() {
      final api = _TrackApi();
      late _CountingProjects projects;
      final container = ProviderContainer(overrides: [
        projectProvider
            .overrideWith((ref) => projects = _CountingProjects(ref)),
        editorProvider
            .overrideWith((ref) => EditorNotifier(ref, engineApi: api)),
      ]);
      addTearDown(container.dispose);
      container.read(projectProvider);
      return (
        editor: container.read(editorProvider.notifier),
        projects: projects,
      );
    }

    test('setTrackMuted syncs the project after the engine call', () async {
      final h = setup();
      await h.editor.setTrackMuted('a1', true);
      expect(h.projects.syncs, greaterThanOrEqualTo(1));
    });

    test('setTrackVolume syncs the project after the engine call', () async {
      final h = setup();
      await h.editor.setTrackVolume('a1', 0.5);
      expect(h.projects.syncs, greaterThanOrEqualTo(1));
    });

    test('setTrackLocked syncs the project after the engine call', () async {
      final h = setup();
      await h.editor.setTrackLocked('a1', true);
      expect(h.projects.syncs, greaterThanOrEqualTo(1));
    });

    test('toggleTrackVisibility syncs the project after the engine call',
        () async {
      final h = setup();
      await h.editor.toggleTrackVisibility('a1');
      expect(h.projects.syncs, greaterThanOrEqualTo(1));
    });
  });

  group('home navigation', () {
    Future<GoRouter> pumpHome(
      WidgetTester tester, {
      List<ProjectModel> projects = const [],
      InterruptedExport? interrupted,
      Map<String, Object> prefs = const {},
      List<Override> extraOverrides = const [],
    }) async {
      SharedPreferences.setMockInitialValues(prefs);
      final router = GoRouter(routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => const ProjectHomeScreen(),
        ),
        GoRoute(
          path: '/photo-lab',
          builder: (_, __) => const Scaffold(body: Text('PhotoLab stub')),
          routes: [
            GoRoute(
              path: ':id',
              builder: (_, state) => Scaffold(
                body: Text('Photo editor ${state.pathParameters['id']}'),
              ),
            ),
          ],
        ),
        GoRoute(
          path: '/editor/:projectId',
          builder: (_, state) => Scaffold(
            body: Text('Editor ${state.pathParameters['projectId']}'),
          ),
        ),
        GoRoute(
          path: '/export/:projectId',
          builder: (_, state) => Scaffold(
            body: Text('Export ${state.pathParameters['projectId']}'),
          ),
        ),
        GoRoute(
          path: '/settings',
          builder: (_, __) => const Scaffold(body: Text('Settings stub')),
        ),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          projectProvider.overrideWith((ref) => _StubProjects(ref, projects)),
          if (interrupted != null)
            interruptedExportProvider.overrideWith((ref) async => interrupted),
          ...extraOverrides,
        ],
        child: MaterialApp.router(routerConfig: router),
      ));
      await tester.pumpAndSettle();
      return router;
    }

    testWidgets('Templates back button returns to Studio section',
        (tester) async {
      await pumpHome(tester);
      await tester.tap(find.text('Templates'));
      await tester.pumpAndSettle();
      expect(find.text('Social Intro'), findsWidgets);
      await tester.tap(find.byIcon(Icons.arrow_back).first);
      await tester.pumpAndSettle();
      expect(find.text('New video'), findsOneWidget,
          reason: 'embedded Templates back must not pop the home route');
      expect(tester.takeException(), isNull);
    });

    testWidgets('Android back from Templates section returns to Studio',
        (tester) async {
      await pumpHome(tester);
      await tester.tap(find.text('Templates'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('New video'), findsOneWidget);
    });

    testWidgets('double-tap Edit photo pushes PhotoLab once', (tester) async {
      await pumpHome(tester);
      await tester.tap(find.text('Edit photo'));
      await tester.tap(find.text('Edit photo'));
      await tester.pumpAndSettle();
      expect(find.text('PhotoLab stub'), findsOneWidget);
    });

    testWidgets('exports sheet omits interrupted review for a deleted project',
        (tester) async {
      await pumpHome(
        tester,
        interrupted: const InterruptedExport(
          projectId: 'gone',
          outputName: 'export_1.mp4',
          preset: '720p',
          codec: 'H.264',
          format: 'MP4',
          fps: 30,
        ),
      );
      await tester.tap(find.text('Exports'));
      await tester.pumpAndSettle();
      expect(find.text('Review interrupted export'), findsNothing);
    });

    testWidgets('persisted grid view is restored on launch', (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const project = ProjectModel(
        id: 'p1',
        name: 'Gridded',
        createdAt: 1,
        updatedAt: 1,
        width: 1920,
        height: 1080,
        fps: 30,
      );
      await pumpHome(
        tester,
        projects: const [project],
        prefs: {'home_project_grid_view': true},
      );
      // A phone defaults to list; restored grid override shows list toggle.
      expect(find.byTooltip('Show as list'), findsOneWidget);
    });
  });

  group('PhotoLab navigation', () {
    testWidgets('double-tap a photo project opens its editor once',
        (tester) async {
      final router = GoRouter(initialLocation: '/photo-lab', routes: [
        GoRoute(
          path: '/photo-lab',
          builder: (_, __) => const PhotoLabScreen(),
          routes: [
            GoRoute(
              path: ':id',
              builder: (_, state) => Scaffold(
                body: Text('Photo editor ${state.pathParameters['id']}'),
              ),
            ),
          ],
        ),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          photoProjectsProvider.overrideWithValue(_PhotoProjects()),
        ],
        child: MaterialApp.router(routerConfig: router),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('First'));
      await tester.tap(find.text('First'));
      await tester.pumpAndSettle();
      expect(find.text('Photo editor first-id'), findsOneWidget);
    });
  });

  group('ProjectCover', () {
    testWidgets('fresh empty verdict replaces a persisted instant cover',
        (tester) async {
      final dir = Directory.systemTemp.createTempSync('cover-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final cover = File('${dir.path}/cover.png')
        ..writeAsBytesSync(const [1, 2, 3]);
      final project = ProjectModel(
        id: 'empty-project',
        name: 'Empty',
        createdAt: 1,
        updatedAt: 1,
        width: 1920,
        height: 1080,
        fps: 30,
        thumbnailPath: cover.path,
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [
          projectPreviewServiceProvider
              .overrideWithValue(_EmptyPreviewService()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              height: 200,
              child: ProjectCover(project: project),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Empty timeline'), findsOneWidget);
    });
  });

  group('onboarding', () {
    testWidgets('Skip persists completion and navigates home', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final router = GoRouter(
        initialLocation: '/onboarding',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, __) => const Scaffold(body: Text('Home stub')),
          ),
          GoRoute(
            path: '/onboarding',
            builder: (_, __) => const OnboardingScreen(),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp.router(routerConfig: router),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Skip'));
      await tester.pumpAndSettle();
      expect(prefs.getBool('onboarding_completed'), isTrue);
      expect(find.text('Home stub'), findsOneWidget);
    });
  });
}

class _TrackApi extends EditorsProEngineApi {
  _TrackApi() : super.noOp();

  @override
  Future<void> setTrackVolume(
      {required String trackId, required double volume}) async {}

  @override
  Future<void> setTrackMuted(
      {required String trackId, required bool muted}) async {}

  @override
  Future<void> setTrackLocked(
      {required String trackId, required bool locked}) async {}

  @override
  Future<void> toggleTrackVisibility({required String trackId}) async {}
}

class _CountingProjects extends ProjectNotifier {
  _CountingProjects(super.ref) {
    state = const ProjectState();
  }

  int syncs = 0;

  @override
  Future<void> syncFromEngine() async => syncs++;
}

class _StubProjects extends ProjectNotifier {
  _StubProjects(super.ref, List<ProjectModel> projects) {
    state = ProjectState(recentProjects: projects);
  }

  @override
  Future<void> loadProjects() async {}
}

class _PhotoProjects extends PhotoProjectRepository {
  static const _project = PhotoProject(
    id: 'first-id',
    name: 'First',
    sourcePath: '/first.png',
    width: 100,
    height: 80,
    updatedAt: 1,
    recipe: PhotoRecipe(),
  );

  @override
  Future<List<PhotoProject>> list() async => const [_project];
}

class _EmptyPreviewService extends ProjectPreviewService {
  @override
  Future<ProjectPreview> ensure(
    ProjectModel project, {
    bool playable = false,
    void Function(ProjectPreview)? onCover,
  }) async =>
      const ProjectPreview(key: 'k', durationMs: 0, previewDurationMs: 0);
}
