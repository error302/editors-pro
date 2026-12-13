import 'package:editors_pro/core/services/engine_service.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/widgets/inspector_panel.dart';
import 'package:editors_pro/features/editor/widgets/multicam_switcher.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/src/rust/api/bridge_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Fake bridge recording the motion-quality calls.
class _Api extends EditorsProEngineApi {
  _Api() : super.noOp();

  final frameBlendCalls = <(String, bool)>[];
  final estimateCalls = <(String, String)>[];
  final shiftCalls = <(String, int)>[];
  MulticamAudioSyncEstimate estimate = const MulticamAudioSyncEstimate(
    offsetMs: -1240,
    shiftMs: 1240,
    confidence: 0.97,
  );

  @override
  Future<void> setClipFrameBlendSlowmo({
    required String clipId,
    required bool enabled,
  }) async {
    frameBlendCalls.add((clipId, enabled));
  }

  @override
  Future<MulticamAudioSyncEstimate> estimateMulticamAudioSync({
    required String referenceTrackId,
    required String targetTrackId,
  }) async {
    estimateCalls.add((referenceTrackId, targetTrackId));
    return estimate;
  }

  @override
  Future<void> shiftTrackClips({
    required String trackId,
    required int shiftMs,
  }) async {
    shiftCalls.add((trackId, shiftMs));
  }
}

class _Projects extends ProjectNotifier {
  _Projects(super.ref, ProjectModel project) {
    state = ProjectState(currentProject: project);
  }

  int syncs = 0;

  @override
  Future<void> syncFromEngine() async {
    syncs++;
  }
}

ProjectModel _project() {
  return const ProjectModel(
    id: 'project',
    name: 'Concert',
    createdAt: 0,
    updatedAt: 0,
    width: 1920,
    height: 1080,
    fps: 30,
    tracks: [
      TrackModel(
        id: 'cam1',
        name: 'Cam 1',
        trackType: TrackType.video,
        orderIndex: 0,
        visible: true,
        clips: [
          ClipModel(id: 'c1', assetId: 'a1', startMs: 0, durationMs: 60000),
        ],
      ),
      TrackModel(
        id: 'cam2',
        name: 'Cam 2',
        trackType: TrackType.video,
        orderIndex: 1,
        visible: false,
        muted: true,
        clips: [
          ClipModel(id: 'c2', assetId: 'a2', startMs: 0, durationMs: 60000),
        ],
      ),
    ],
  );
}

({ProviderContainer container, EditorNotifier editor, _Api api, _Projects projects})
    setup() {
  final api = _Api();
  late _Projects projects;
  final container = ProviderContainer(
    overrides: [
      projectProvider
          .overrideWith((ref) => projects = _Projects(ref, _project())),
      editorProvider
          .overrideWith((ref) => EditorNotifier(ref, engineApi: api)),
    ],
  );
  container.read(projectProvider);
  final editor = container.read(editorProvider.notifier);
  addTearDown(container.dispose);
  return (container: container, editor: editor, api: api, projects: projects);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ClipModel frameBlendSlowmo', () {
    test('defaults off and copyWith preserves/sets it', () {
      const clip = ClipModel(
        id: 'c',
        assetId: 'a',
        startMs: 0,
        durationMs: 1000,
        speed: 0.5,
      );
      expect(clip.frameBlendSlowmo, isFalse);
      expect(clip.copyWith().frameBlendSlowmo, isFalse);
      expect(clip.copyWith(frameBlendSlowmo: true).frameBlendSlowmo, isTrue);
      expect(
        clip.copyWith(frameBlendSlowmo: true).copyWith().frameBlendSlowmo,
        isTrue,
      );
    });

    test('bridge DTOs parse the field and default it when absent', () {
      final base = <String, dynamic>{
        'id': 'c1',
        'asset_id': 'a1',
        'start_ms': 0,
        'duration_ms': 5000,
        'trim_start_ms': 0,
        'trim_end_ms': 0,
        'speed': 0.5,
        'opacity': 1.0,
        'volume': 1.0,
        'muted': false,
        'properties': <String, dynamic>{},
        'effects': <dynamic>[],
        'transition_in': null,
        'transition_out': null,
      };
      expect(ClipStateInfo.fromJson(base).frameBlendSlowmo, isFalse);
      expect(
        ClipStateInfo.fromJson({...base, 'frame_blend_slowmo': true})
            .frameBlendSlowmo,
        isTrue,
      );
      final info = ClipInfo.fromJson({
        ...base,
        'track_id': 'cam1',
      });
      expect(info.frameBlendSlowmo, isFalse);
    });
  });

  group('EditorNotifier motion quality', () {
    test('setClipFrameBlendSlowmo writes through the bridge', () async {
      final h = setup();
      final ok = await h.editor.setClipFrameBlendSlowmo('c1', true);
      expect(ok, isTrue);
      expect(h.api.frameBlendCalls, [('c1', true)]);
    });

    test('confident audio sync shifts the target track once', () async {
      final h = setup();
      final message = await h.editor.syncMulticamByAudio(
        referenceTrackId: 'cam1',
        targetTrackId: 'cam2',
      );
      expect(h.api.estimateCalls, [('cam1', 'cam2')]);
      expect(h.api.shiftCalls, [('cam2', 1240)]);
      expect(message, contains('1.240s'));
      expect(message, contains('later'));
      expect(h.container.read(editorProvider).lastError, isNull);
    });

    test('low confidence refuses without shifting', () async {
      final h = setup();
      h.api.estimate = const MulticamAudioSyncEstimate(
        offsetMs: 900,
        shiftMs: -900,
        confidence: 0.1,
      );
      final message = await h.editor.syncMulticamByAudio(
        referenceTrackId: 'cam1',
        targetTrackId: 'cam2',
      );
      expect(message, isNull);
      expect(h.api.shiftCalls, isEmpty);
      expect(
        h.container.read(editorProvider).lastError,
        contains('refused'),
      );
    });
  });

  group('MulticamSwitcher sync button', () {
    testWidgets('button reports the sync action', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 560,
              child: MulticamSwitcher(
                angles: const [
                  MulticamAngle(label: 'Cam 1', trackId: 'cam1'),
                  MulticamAngle(label: 'Cam 2', trackId: 'cam2'),
                ],
                activeAngleIndex: 0,
                onSwitchAngle: (_) {},
                onSyncByAudio: () => tapped = true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Sync angles by audio'), findsOneWidget);
      await tester.tap(find.text('Sync angles by audio'));
      await tester.pump();
      expect(tapped, isTrue);
    });

    testWidgets('panel syncs the non-live angle to the live one',
        (tester) async {
      final api = _Api();
      late _Projects projects;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectProvider.overrideWith(
              (ref) => projects = _Projects(ref, _project()),
            ),
            editorProvider
                .overrideWith((ref) => EditorNotifier(ref, engineApi: api)),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SizedBox(height: 560, child: MulticamPanel()),
            ),
          ),
        ),
      );
      await tester.pump();
      final button = find.text('Sync angles by audio');
      expect(button, findsOneWidget);
      await tester.ensureVisible(button);
      await tester.pump();
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // Reference is the live angle (cam1), target the other (cam2).
      expect(api.estimateCalls, [('cam1', 'cam2')]);
      expect(api.shiftCalls, [('cam2', 1240)]);
      expect(projects.syncs, greaterThanOrEqualTo(1));
      expect(find.textContaining('1.240s'), findsOneWidget);
    });
  });

  group('InspectorPanel slow-motion toggle', () {
    testWidgets('toggle writes the frame-blend flag', (tester) async {
      EngineService.instance.dispose();
      addTearDown(() => EngineService.instance.dispose());
      late _RecordingEditor recording;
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
            orderIndex: 0,
            clips: [
              ClipModel(
                id: 'clip1',
                assetId: 'asset1',
                startMs: 0,
                durationMs: 5000,
                speed: 0.5,
              ),
            ],
          ),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            editorProvider.overrideWith(
              (ref) => recording = _RecordingEditor(
                ref,
                const EditorState(
                  selectedClipId: 'clip1',
                  showInspector: true,
                ),
              ),
            ),
            currentProjectProvider.overrideWith((ref) => project),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const Scaffold(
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
      expect(find.text('Smooth slow motion (frame blend)'), findsOneWidget);
      // Honest copy: plain blend, may ghost — no motion-estimation claim.
      expect(find.textContaining('may ghost'), findsWidgets);

      final toggle = find.byType(Switch).first;
      await tester.ensureVisible(toggle);
      await tester.pump();
      await tester.tap(toggle);
      await tester.pump();
      expect(recording.frameBlendCalls, [('clip1', true)]);
    });
  });
}

/// Editor notifier that records frame-blend writes without touching
/// the engine (mirrors inspector_panel_test's _TestEditorNotifier).
class _RecordingEditor extends EditorNotifier {
  _RecordingEditor(super.ref, EditorState initialState) {
    state = initialState;
  }

  final frameBlendCalls = <(String, bool)>[];

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> setClipFrameBlendSlowmo(String clipId, bool enabled) async {
    frameBlendCalls.add((clipId, enabled));
    return true;
  }
}
