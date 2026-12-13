import 'package:editors_pro/core/services/engine_service.dart';
import 'package:editors_pro/core/services/project_repository.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/widgets/inspector_panel.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/src/rust/api/bridge_api.dart'
    show FootageInterpretationInfo;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ClipModel interpret overrides', () {
    test('defaults are Auto', () {
      const clip = ClipModel(
        id: 'c1',
        assetId: 'a1',
        startMs: 0,
        durationMs: 1000,
      );
      expect(clip.interpretMatrix, 'auto');
      expect(clip.interpretRange, 'auto');
      expect(clip.interpretRotation, 'auto');
      expect(clip.interpretFps, isNull);
      expect(clip.interpretIsAuto, isTrue);
    });

    test('copyWith round-trips overrides and can clear fps', () {
      const clip = ClipModel(
        id: 'c1',
        assetId: 'a1',
        startMs: 0,
        durationMs: 1000,
        interpretMatrix: 'bt601',
        interpretRange: 'full',
        interpretRotation: '90',
        interpretFps: 59.94,
      );
      expect(clip.interpretIsAuto, isFalse);
      final changed = clip.copyWith(interpretFps: 24.0);
      expect(changed.interpretMatrix, 'bt601');
      expect(changed.interpretFps, 24.0);
      final cleared = changed.copyWith(clearInterpretFps: true);
      expect(cleared.interpretFps, isNull);
      expect(cleared.interpretRange, 'full');
    });

    test('bridge DTO round-trips', () {
      const info = FootageInterpretationInfo(
        colorMatrix: 'bt2020',
        colorRange: 'limited',
        rotation: '270',
        fps: 23.976,
      );
      final back = FootageInterpretationInfo.fromJson(info.toJson());
      expect(back.colorMatrix, 'bt2020');
      expect(back.colorRange, 'limited');
      expect(back.rotation, '270');
      expect(back.fps, 23.976);

      final auto = FootageInterpretationInfo.fromJson(const {});
      expect(auto.colorMatrix, 'auto');
      expect(auto.fps, isNull);
    });
  });

  group('InspectorPanel Interpret footage', () {
    testWidgets('shows detected Auto values and writes overrides through',
        (tester) async {
      EngineService.instance.dispose();
      addTearDown(() => EngineService.instance.dispose());
      final notifierBox = <_RecordingEditorNotifier>[];

      const project = ProjectModel(
        id: 'p1',
        name: 'Test',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30.0,
        tracks: [
          TrackModel(
            id: 'v1',
            name: 'Video 1',
            trackType: TrackType.video,
            clips: [
              ClipModel(
                id: 'clip1',
                assetId: 'asset1',
                startMs: 0,
                durationMs: 5000,
              ),
            ],
          ),
        ],
        mediaAssets: [
          MediaAssetModel(
            id: 'asset1',
            filePath: '/tmp/game.mp4',
            fileName: 'game.mp4',
            mediaType: MediaType.video,
            detectedFps: 60,
            detectedColorMatrix: '709',
            detectedColorRange: 'limited',
            detectedRotationDegrees: 90,
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider
                .overrideWith((ref) => _FakeProjectRepository()),
            editorProvider.overrideWith((ref) {
              final notifier = _RecordingEditorNotifier(
                ref,
                const EditorState(
                  selectedClipId: 'clip1',
                  showInspector: true,
                ),
              );
              notifierBox.add(notifier);
              return notifier;
            }),
            currentProjectProvider.overrideWith((ref) => project),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400,
                height: 800,
                child: InspectorPanel(),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      await tester.scrollUntilVisible(
        find.text('INTERPRET FOOTAGE'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('INTERPRET FOOTAGE'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('interpret-matrix')),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump(const Duration(milliseconds: 100));
      // Auto labels name the detected values from the probe.
      expect(find.text('Auto (709)'), findsOneWidget);
      expect(find.text('Auto (limited)'), findsOneWidget);
      expect(find.text('Auto (90°)'), findsOneWidget);
      expect(find.textContaining('709 · limited'), findsWidgets);

      // Force BT.601 → the provider fake must record the write-through
      // with the other fields preserved at their (Auto) clip values.
      await tester.tap(find.byKey(const ValueKey('interpret-matrix')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('BT.601').last);
      await tester.pumpAndSettle();

      expect(notifierBox, hasLength(1));
      final calls = notifierBox.single.interpretCalls;
      expect(calls, hasLength(1));
      expect(calls.single['matrix'], 'bt601');
      expect(calls.single['range'], 'auto');
      expect(calls.single['rotation'], 'auto');
      expect(calls.single['fps'], isNull);
    });
  });
}

class _RecordingEditorNotifier extends EditorNotifier {
  _RecordingEditorNotifier(super.ref, EditorState initialState) {
    state = initialState;
  }

  final List<Map<String, Object?>> interpretCalls = [];

  @override
  Future<void> initialize() async {}

  @override
  Future<void> setClipInterpretation(
    String clipId, {
    required String matrix,
    required String range,
    required String rotation,
    required double? fps,
  }) async {
    interpretCalls.add({
      'clipId': clipId,
      'matrix': matrix,
      'range': range,
      'rotation': rotation,
      'fps': fps,
    });
  }
}

class _FakeProjectRepository implements ProjectRepository {
  @override
  Future<ProjectModel> createProject(
    String name, {
    int width = 1920,
    int height = 1080,
    double fps = 30.0,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    return ProjectModel(
      id: 'fake',
      name: name,
      createdAt: now,
      updatedAt: now,
      width: width,
      height: height,
      fps: fps,
    );
  }

  @override
  Future<List<ProjectModel>> getAllProjects() async => [];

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
  Future<void> deleteProject(String projectId) async {}
}
