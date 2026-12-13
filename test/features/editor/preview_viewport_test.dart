import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:editors_pro/core/services/engine_service.dart';
import 'package:editors_pro/core/services/project_repository.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/widgets/preview_viewport.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('preview resolution policy', () {
    test('flagship phone landscape is not capped at a soft 720', () {
      // S22 logical landscape ~890x411 @ dpr 2.63, 1080p canvas:
      // displayed image is ~731 logical px wide = ~1920 physical.
      // The old hard 720 long-edge upscaled >2.6x during playback.
      expect(
        previewLongEdgeForDisplay(
          viewportWidth: 890,
          viewportHeight: 411,
          devicePixelRatio: 2.63,
          canvasWidth: 1920,
          canvasHeight: 1080,
        ),
        previewMaxLongEdge,
      );
    });

    test('portrait canvas on a portrait phone tracks displayed height', () {
      // Viewport 411x400 (preview pane in the portrait editor),
      // 1080x1920 canvas: height-constrained, long edge = 400*2.63.
      expect(
        previewLongEdgeForDisplay(
          viewportWidth: 411,
          viewportHeight: 400,
          devicePixelRatio: 2.63,
          canvasWidth: 1080,
          canvasHeight: 1920,
        ),
        1052,
      );
    });

    test('small windows keep the historical 720 floor', () {
      expect(
        previewLongEdgeForDisplay(
          viewportWidth: 640,
          viewportHeight: 480,
          devicePixelRatio: 1,
          canvasWidth: 1920,
          canvasHeight: 1080,
        ),
        previewMinLongEdge,
      );
    });

    test('unknown viewport falls back to the floor', () {
      expect(
        previewLongEdgeForDisplay(
          viewportWidth: 0,
          viewportHeight: 0,
          devicePixelRatio: 3,
          canvasWidth: 1920,
          canvasHeight: 1080,
        ),
        previewMinLongEdge,
      );
    });

    test('width arg converts long edge through canvas aspect', () {
      expect(previewWidthArgForLongEdge(1280, 1920, 1080), 1280);
      expect(previewWidthArgForLongEdge(1280, 1080, 1920), 720);
      expect(previewWidthArgForLongEdge(720, 1920, 1080), 720);
      // Never asks the encoder to upscale a small canvas.
      expect(previewWidthArgForLongEdge(1280, 640, 360), 640);
    });
  });

  group('PreviewViewport', () {
    setUp(() {
      EngineService.instance.dispose();
    });

    tearDown(() {
      EngineService.instance.dispose();
    });

    /// Build the PreviewViewport wrapped in a MaterialApp + ProviderScope
    /// with all required providers overridden for testing.
    Future<void> pumpViewport(
      WidgetTester tester, {
      EditorState editorState = const EditorState(),
      ProjectModel? project,
      Future<Uint8List> Function(int timeMs)? frameLoader,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            // Provide a fake project repository so database isn't needed.
            projectRepositoryProvider
                .overrideWith((ref) => _FakeProjectRepository()),
            currentProjectProvider.overrideWithValue(project),

            // Override the editor provider so we control the state.
            editorProvider.overrideWith((ref) {
              return _TestEditorNotifier(ref, editorState);
            }),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: SizedBox(
                width: 800,
                height: 600,
                child: PreviewViewport(frameLoader: frameLoader),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('120 frame steps advance exactly one second without drift',
        (tester) async {
      const project = ProjectModel(
          id: '120',
          name: '120 fps',
          createdAt: 0,
          updatedAt: 0,
          width: 1280,
          height: 720,
          fps: 120);
      await pumpViewport(tester,
          project: project, editorState: const EditorState(durationMs: 10000));
      for (var index = 0; index < 120; index++) {
        await tester.tap(find.byTooltip('Next frame'));
        await tester.pump();
      }
      final container = ProviderScope.containerOf(
          tester.element(find.byType(PreviewViewport)));
      expect(container.read(editorProvider).currentTimeMs, 1000);
      for (var index = 0; index < 120; index++) {
        await tester.tap(find.byTooltip('Previous frame'));
        await tester.pump();
      }
      expect(container.read(editorProvider).currentTimeMs, 0);
    });

    testWidgets('renders without crashing', (tester) async {
      await pumpViewport(tester);
      expect(find.byType(PreviewViewport), findsOneWidget);
    });

    testWidgets('a viewport mounted during playback starts decoding',
        (tester) async {
      final requested = <int>[];
      await pumpViewport(
        tester,
        project: const ProjectModel(
          id: 'resize',
          name: 'Resize',
          createdAt: 0,
          updatedAt: 0,
          width: 1280,
          height: 720,
          fps: 30,
        ),
        editorState: const EditorState(isPlaying: true, durationMs: 6000),
        frameLoader: (timeMs) async {
          requested.add(timeMs);
          return Uint8List(0);
        },
      );
      final view = tester.element(find.byType(PreviewViewport));
      ProviderScope.containerOf(view).read(editorProvider.notifier).seekTo(500);
      await tester.pump(const Duration(milliseconds: 32));
      expect(requested, contains(500));
    });

    testWidgets('shows placeholder when no frame data', (tester) async {
      await pumpViewport(tester);

      // The placeholder shows a movie icon and "Preview" text.
      expect(find.byIcon(Icons.movie_creation_outlined), findsOneWidget);
      expect(find.text('Preview'), findsOneWidget);
    });

    testWidgets('retries once when the first decode throws', (tester) async {
      final frame = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAD0lEQVR4nGNg+I8GSRcAACxQH+H81I9XAAAAAElFTkSuQmCC',
      );
      var calls = 0;
      await pumpViewport(
        tester,
        editorState: const EditorState(durationMs: 10000),
        frameLoader: (timeMs) async {
          calls++;
          if (calls == 1) throw StateError('transient decode failure');
          return frame;
        },
      );
      await tester.pumpAndSettle();
      expect(calls, 2, reason: 'a failed decode must be retried once');
      final image = tester.widget<Image>(find.byType(Image));
      expect((image.image as MemoryImage).bytes, frame);
      expect(find.text('Frame unavailable'), findsNothing);
    });

    testWidgets(
        'playback with unknown fps recovers after an in-flight frame is '
        'discarded for a far seek', (tester) async {
      final first = Completer<Uint8List>();
      final frame = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAD0lEQVR4nGNg+I8GSRcAACxQH+H81I9XAAAAAElFTkSuQmCC',
      );
      final requested = <int>[];
      const project = ProjectModel(
        id: 'unknown-fps',
        name: 'Unknown fps',
        createdAt: 0,
        updatedAt: 0,
        width: 1280,
        height: 720,
        fps: 0,
      );
      await pumpViewport(
        tester,
        project: project,
        editorState: const EditorState(isPlaying: true, durationMs: 10000),
        frameLoader: (timeMs) {
          requested.add(timeMs);
          return requested.length == 1 ? first.future : Future.value(frame);
        },
      );
      expect(
        requested,
        contains(0),
        reason: 'the playback timer issues a first frame',
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PreviewViewport)),
      );
      container.read(editorProvider.notifier).seekTo(5000);
      await tester.pump(const Duration(milliseconds: 20));
      first.complete(frame);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.pump();
      expect(
        requested,
        contains(5000),
        reason: 'a discarded in-flight frame must not strand the '
            'placeholder when nothing was queued',
      );
      final image = tester.widget<Image>(find.byType(Image));
      expect((image.image as MemoryImage).bytes, frame);
    });

    testWidgets('shows the composed engine frame for an active still image',
        (tester) async {
      const imagePath = '/media/project/photo.jpg';
      const project = ProjectModel(
        id: 'project-1',
        name: 'Image preview test',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30,
        tracks: [
          TrackModel(
            id: 'video-1',
            name: 'Video 1',
            trackType: TrackType.video,
            clips: [
              ClipModel(
                id: 'clip-1',
                assetId: 'asset-1',
                startMs: 1000,
                durationMs: 5000,
              ),
            ],
          ),
        ],
        mediaAssets: [
          MediaAssetModel(
            id: 'asset-1',
            filePath: imagePath,
            fileName: 'photo.jpg',
            mediaType: MediaType.image,
          ),
        ],
      );

      final nativeFrame = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAD0lEQVR4nGNg+I8GSRcAACxQH+H81I9XAAAAAElFTkSuQmCC',
      );
      final requestedTimes = <int>[];
      await pumpViewport(
        tester,
        editorState: const EditorState(currentTimeMs: 2500),
        project: project,
        frameLoader: (timeMs) async {
          requestedTimes.add(timeMs);
          return nativeFrame;
        },
      );

      final image = tester.widget<Image>(find.byType(Image));
      expect(image.image, isA<MemoryImage>());
      expect((image.image as MemoryImage).bytes, nativeFrame);
      expect(requestedTimes, [2500]);
      expect(find.text('Preview'), findsNothing);
    });

    testWidgets('shows play button when not playing', (tester) async {
      await pumpViewport(
        tester,
        editorState: const EditorState(isPlaying: false),
      );

      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    });

    testWidgets('does not show play button when playing', (tester) async {
      await pumpViewport(
        tester,
        editorState: const EditorState(isPlaying: true),
      );

      expect(find.byIcon(Icons.play_arrow), findsNothing);
    });

    testWidgets('shows playback speed indicator when speed != 1.0',
        (tester) async {
      await pumpViewport(
        tester,
        editorState: const EditorState(playbackSpeed: 2.0),
      );

      expect(find.text('2.0x'), findsOneWidget);
    });

    testWidgets('does not show speed indicator when speed is 1.0',
        (tester) async {
      await pumpViewport(
        tester,
        editorState: const EditorState(playbackSpeed: 1.0),
      );

      expect(find.text('1.0x'), findsNothing);
    });

    testWidgets('shows current time in scrub bar', (tester) async {
      await pumpViewport(
        tester,
        editorState: const EditorState(currentTimeMs: 5000, durationMs: 30000),
      );

      // 5000ms → 00:05.00
      expect(find.textContaining('00:05'), findsWidgets);
    });

    testWidgets('shows duration in scrub bar', (tester) async {
      await pumpViewport(
        tester,
        editorState: const EditorState(currentTimeMs: 0, durationMs: 30000),
      );

      // 30000ms → 00:30.00
      expect(find.textContaining('00:30'), findsWidgets);
    });

    testWidgets('tapping play button triggers playback toggle', (tester) async {
      await pumpViewport(
        tester,
        editorState: const EditorState(isPlaying: false),
      );

      final playButton = find.byIcon(Icons.play_arrow);
      expect(playButton, findsOneWidget);

      await tester.tap(playButton);
      // The tap should be handled without throwing.
    });

    testWidgets('placeholder displays formatted time', (tester) async {
      await pumpViewport(
        tester,
        editorState: const EditorState(currentTimeMs: 65000),
      );

      // 65000ms → 01:05.00
      expect(find.textContaining('01:05'), findsWidgets);
    });
  });
}

/// A [EditorNotifier] that starts with a given [EditorState] and does
/// not try to initialize the Rust engine.
class _TestEditorNotifier extends EditorNotifier {
  _TestEditorNotifier(super.ref, EditorState initialState) {
    state = initialState;
  }

  @override
  Future<void> initialize() async {
    // No-op in tests
  }

  @override
  void togglePlayback() {
    state = state.copyWith(isPlaying: !state.isPlaying);
  }
}

/// A lightweight fake repository that satisfies [ProjectRepository].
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
