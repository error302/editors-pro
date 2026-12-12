import 'dart:async';

import 'package:editors_pro/app.dart';
import 'package:editors_pro/core/services/engine_service.dart';
import 'package:editors_pro/core/services/project_repository.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/presentation/editor_screen.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/widgets/preview_viewport.dart';
import 'package:editors_pro/features/onboarding/providers/onboarding_provider.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/features/settings/providers/settings_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A lightweight fake that satisfies the [ProjectRepository] interface
/// without touching the filesystem or SQLite.
class _FakeProjectRepository implements ProjectRepository {
  _FakeProjectRepository({List<ProjectModel> projects = const []})
      : projects = List.of(projects);

  final List<ProjectModel> projects;
  final List<String> deletedProjectIds = [];

  @override
  Future<ProjectModel> createProject(
    String name, {
    int width = 1920,
    int height = 1080,
    double fps = 30.0,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    return ProjectModel(
      id: 'fake-${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      createdAt: now,
      updatedAt: now,
      width: width,
      height: height,
      fps: fps,
      tracks: [
        const TrackModel(
          id: 'v1',
          name: 'Video 1',
          trackType: TrackType.video,
          orderIndex: 0,
        ),
        const TrackModel(
          id: 'a1',
          name: 'Audio 1',
          trackType: TrackType.audio,
          orderIndex: 1,
        ),
        const TrackModel(
          id: 't1',
          name: 'Text',
          trackType: TrackType.text,
          orderIndex: 2,
        ),
      ],
    );
  }

  @override
  Future<List<ProjectModel>> getAllProjects() async => List.of(projects);

  @override
  Future<ProjectModel?> getProject(String id) async => null;

  @override
  Future<void> updateProject(ProjectModel project) async {}

  @override
  Future<void> saveProjectToEngine(ProjectModel project) async {}

  @override
  Future<void> loadProjectFromEngine(String eppFilePath) async {}

  @override
  Future<List<int>?> readProjectEppBytes(String projectId) async => null;

  @override
  Future<void> addMediaAsset(String projectId, MediaAssetModel asset) async {}

  @override
  Future<TemplateProjectInstantiation> instantiateTemplateProject({
    required String templateId,
    required Map<String, String> assignments,
  }) async {
    throw UnimplementedError('Template instantiation is not faked here');
  }

  @override
  Future<void> restoreMediaAssetInEngine(MediaAssetModel asset) async {}

  @override
  Future<void> deleteProject(String projectId) async {
    deletedProjectIds.add(projectId);
    projects.removeWhere((project) => project.id == projectId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('EditorsProApp', () {
    setUp(() {
      EngineService.instance.dispose();
    });

    tearDown(() {
      EngineService.instance.dispose();
    });

    /// Pump the app with a fake repository so database calls don't crash.
    Future<void> pumpApp(
      WidgetTester tester, {
      List<ProjectModel> projects = const [],
      Map<String, Object> preferenceValues = const {},
      Future<String?> Function(String)? legacyReader,
    }) async {
      SharedPreferences.setMockInitialValues({
        'onboarding_completed': true,
        'settings_theme_mode': 'dark',
        ...preferenceValues,
      });
      final preferences = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider.overrideWith(
              (ref) => _FakeProjectRepository(projects: projects),
            ),
            sharedPreferencesProvider.overrideWithValue(preferences),
            settingsProvider.overrideWith((ref) => SettingsNotifier(
              preferences, readLegacyPreference: legacyReader,
            )),
          ],
          child: const EditorsProApp(),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('renders MaterialApp without crashing', (tester) async {
      await pumpApp(tester);
      expect(find.byType(MaterialApp), findsOneWidget);
    });

    testWidgets('shows the project home screen', (tester) async {
      await pumpApp(tester);
      // The home screen shows the app title in the header.
      expect(find.text('EDITORS PRO'), findsOneWidget);
    });

    testWidgets('dark theme is applied', (tester) async {
      await pumpApp(tester);

      final materialApp = tester.widget<MaterialApp>(
        find.byType(MaterialApp),
      );

      expect(materialApp.themeMode, ThemeMode.dark);
      expect(materialApp.darkTheme?.brightness, Brightness.dark);
    });

    testWidgets('settings button navigates to settings route', (tester) async {
      await pumpApp(tester);

      // Settings lives in the bottom capsule navigation; the header no longer
      // duplicates it.
      final settingsButton = find.text('Settings');
      expect(settingsButton, findsOneWidget);

      await tester.tap(settingsButton);
      await tester.pumpAndSettle(const Duration(seconds: 2));

      // The SettingsScreen AppBar title is "Settings".
      expect(find.text('Settings'), findsWidgets);
    });

    testWidgets('navigating to editor route does not crash', (tester) async {
      await pumpApp(tester);

      // Push the editor route programmatically via GoRouter.
      final element = tester.element(find.byType(MaterialApp).first);
      final container = ProviderScope.containerOf(element);
      final router = container.read(routerProvider);

      router.go('/editor/test-project-id');
      await tester.pumpAndSettle(const Duration(seconds: 2));

      // Even without the engine the editor screen should render a Scaffold.
      expect(find.byType(Scaffold), findsWidgets);
    });

    testWidgets('app title is EDITORS-PRO', (tester) async {
      await pumpApp(tester);

      final materialApp = tester.widget<MaterialApp>(
        find.byType(MaterialApp),
      );
      expect(materialApp.title, equals('EDITORS-PRO'));
    });

    testWidgets('debug banner is hidden', (tester) async {
      await pumpApp(tester);

      final materialApp = tester.widget<MaterialApp>(
        find.byType(MaterialApp),
      );
      expect(materialApp.debugShowCheckedModeBanner, isFalse);
    });

    testWidgets('home screen shows the Studio library and bottom navigation',
        (tester) async {
      await pumpApp(tester);

      expect(find.text('Your Projects'), findsOneWidget);
      expect(find.text('Studio'), findsOneWidget);
      expect(find.text('Exports'), findsOneWidget);
      expect(find.text('Settings'), findsWidgets);
    });

    testWidgets('home screen shows empty state when no projects',
        (tester) async {
      await pumpApp(tester);

      expect(find.text('A new story starts here'), findsOneWidget);
      expect(
        find.text(
          'Create a project, then bring in your videos, photos and audio. Your edits stay on this device.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('home screen has a New Project action', (tester) async {
      await pumpApp(tester);

      expect(find.text('New Project'), findsOneWidget);
    });

    testWidgets('repeated taps while settings load open one project dialog',
        (tester) async {
      final loading = Completer<String?>();
      await pumpApp(tester, legacyReader: (_) => loading.future);
      await tester.tap(find.text('New Project'));
      await tester.tap(find.text('New Project'));
      loading.complete(null);
      await tester.pumpAndSettle();
      // The create flow is a rounded modal sheet now, not an AlertDialog.
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('Create'), findsOneWidget);
    });

    testWidgets('Android Back returns from Settings to projects', (tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('New video'), findsOneWidget);
    });

    testWidgets('bottom nav switches between Studio and Projects',
        (tester) async {
      await pumpApp(tester);

      // Studio shows the creation surface.
      expect(find.text('New video'), findsOneWidget);

      await tester.tap(find.text('Projects'));
      await tester.pumpAndSettle();

      // Projects is the library: no creation tiles, search always available.
      expect(find.text('New video'), findsNothing);
      expect(find.text('Search projects'), findsOneWidget);
      expect(find.text('Your Projects'), findsOneWidget);

      await tester.tap(find.text('Studio'));
      await tester.pumpAndSettle();
      expect(find.text('New video'), findsOneWidget);
    });

    testWidgets('Studio and editor remain reachable at three screen sizes',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(740, 360);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pumpApp(tester);

      await tester.scrollUntilVisible(
        find.text('New Project'),
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('New Project'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New Project'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      expect(tester.takeException(), isNull);

      final preview = tester.state(find.byType(PreviewViewport));
      for (final size in [const Size(800, 1024), const Size(1440, 900)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(find.byType(EditorScreen), findsOneWidget);
        expect(tester.state(find.byType(PreviewViewport)), same(preview));
        expect(find.text('Export'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('new project uses saved resolution and 120 fps defaults',
        (tester) async {
      await pumpApp(tester, preferenceValues: {
        'settings_default_resolution': '720p',
        'settings_default_fps': 120.0,
      });
      await tester.tap(find.text('New Project'));
      await tester.pumpAndSettle();
      expect(find.text('1280 x 720  ·  120 fps'), findsOneWidget);
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
          tester.element(find.byType(MaterialApp).first));
      final project = container.read(projectProvider).currentProject!;
      expect((project.width, project.height, project.fps), (1280, 720, 120));
    });

    testWidgets('project setup fits a phone and creates the chosen format',
        (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await pumpApp(tester);
      await tester.tap(find.text('New Project'));
      await tester.pumpAndSettle();

      expect(find.text('Canvas'), findsOneWidget);
      expect(find.text('Resolution'), findsOneWidget);
      expect(find.text('Frame rate'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('9:16'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('720p'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('new-project-fps')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('60 fps').last);
      await tester.pumpAndSettle();

      expect(find.text('720 x 1280  ·  60 fps'), findsOneWidget);
      await tester.tap(find.text('Create'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final element = tester.element(find.byType(MaterialApp).first);
      final container = ProviderScope.containerOf(element);
      final project = container.read(projectProvider).currentProject;
      expect(project, isNotNull);
      expect(project!.width, 720);
      expect(project.height, 1280);
      expect(project.fps, 60);
      expect(tester.takeException(), isNull);
    });

    testWidgets('recent project card has no phone-width overflow',
        (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await pumpApp(
        tester,
        projects: [
          const ProjectModel(
            id: 'phone-project',
            name: 'Mobile edit',
            createdAt: 1,
            updatedAt: 1,
            width: 1920,
            height: 1080,
            fps: 30,
          ),
        ],
      );

      expect(find.text('Mobile edit'), findsOneWidget);
      expect(find.text('Edit photo'), findsOneWidget);
      expect(find.byTooltip('Show as grid'), findsOneWidget);
      await tester.tap(find.byTooltip('Show as grid'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Show as list'), findsOneWidget);
      expect(find.text('Mobile edit'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('search filters saved projects and clearing restores the list',
        (tester) async {
      await pumpApp(
        tester,
        projects: [
          for (final name in ['Coastal study', 'Portrait session'])
            ProjectModel(
              id: name,
              name: name,
              createdAt: 1,
              updatedAt: 1,
              width: 1920,
              height: 1080,
              fps: 30,
            ),
        ],
      );
      await tester.tap(find.byTooltip('Search projects'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'COAST');
      await tester.pumpAndSettle();
      expect(find.text('Coastal study'), findsOneWidget);
      expect(find.text('Portrait session'), findsNothing);
      await tester.enterText(find.byType(TextField), 'missing');
      await tester.pumpAndSettle();
      expect(find.text('No projects match your search'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pumpAndSettle();
      expect(find.text('Portrait session'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  test('delete all projects clears saved projects and the open project',
      () async {
    final projects = [
      const ProjectModel(
        id: 'project-1',
        name: 'First',
        createdAt: 1,
        updatedAt: 1,
        width: 1920,
        height: 1080,
        fps: 30,
      ),
      const ProjectModel(
        id: 'project-2',
        name: 'Second',
        createdAt: 2,
        updatedAt: 2,
        width: 1920,
        height: 1080,
        fps: 30,
      ),
    ];
    final repository = _FakeProjectRepository(projects: projects);
    final container = ProviderContainer(
      overrides: [
        projectRepositoryProvider.overrideWith((ref) => repository),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(projectProvider.notifier);
    await notifier.loadProjects();
    await notifier.openProject(projects.first);
    final deletedCount = await notifier.deleteAllProjects();

    expect(deletedCount, 2);
    expect(repository.deletedProjectIds, ['project-1', 'project-2']);
    expect(container.read(projectProvider).recentProjects, isEmpty);
    expect(container.read(projectProvider).currentProject, isNull);
  });

  testWidgets('shows editor errors through the root scaffold messenger',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    late _TestEditorNotifier editorNotifier;
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(body: Text('Editor')),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            (ref) => SettingsNotifier(preferences),
          ),
          editorProvider.overrideWith(
            (ref) => editorNotifier = _TestEditorNotifier(ref),
          ),
          routerProvider.overrideWithValue(router),
        ],
        child: const EditorsProApp(),
      ),
    );
    await tester.pumpAndSettle();

    editorNotifier.emitError('Import failed: test failure');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Import failed: test failure'), findsOneWidget);
  });
}

class _TestEditorNotifier extends EditorNotifier {
  _TestEditorNotifier(super.ref);

  void emitError(String message) {
    state = state.copyWith(lastError: message);
  }
}
