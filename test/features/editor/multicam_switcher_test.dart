import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/widgets/multicam_switcher.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/src/rust/api/bridge_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends EditorsProEngineApi {
  _Api() : super.noOp();

  final visibilityToggles = <String>[];
  final muteCalls = <(String, bool)>[];

  @override
  Future<void> toggleTrackVisibility({required String trackId}) async {
    visibilityToggles.add(trackId);
  }

  @override
  Future<void> setTrackMuted(
      {required String trackId, required bool muted}) async {
    muteCalls.add((trackId, muted));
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

ProjectModel _project({
  bool cam1Visible = true,
  bool cam1Muted = false,
  bool cam2Visible = false,
  bool cam2Muted = true,
}) {
  return ProjectModel(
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
        visible: cam1Visible,
        muted: cam1Muted,
        clips: const [
          ClipModel(id: 'c1', assetId: 'a1', startMs: 0, durationMs: 60000),
        ],
      ),
      TrackModel(
        id: 'cam2',
        name: 'Cam 2',
        trackType: TrackType.video,
        orderIndex: 1,
        visible: cam2Visible,
        muted: cam2Muted,
        clips: const [
          ClipModel(id: 'c2', assetId: 'a2', startMs: 0, durationMs: 60000),
        ],
      ),
      const TrackModel(
        id: 'board',
        name: 'Board feed',
        trackType: TrackType.audio,
        orderIndex: 2,
        clips: [
          ClipModel(id: 'c3', assetId: 'a3', startMs: 0, durationMs: 60000),
        ],
      ),
    ],
  );
}

({ProviderContainer container, EditorNotifier editor, _Api api, _Projects projects})
    setup(ProjectModel project) {
  final api = _Api();
  late _Projects projects;
  final container = ProviderContainer(overrides: [
    projectProvider.overrideWith((ref) => projects = _Projects(ref, project)),
    editorProvider.overrideWith((ref) => EditorNotifier(ref, engineApi: api)),
  ]);
  container.read(projectProvider);
  final editor = container.read(editorProvider.notifier);
  addTearDown(container.dispose);
  return (container: container, editor: editor, api: api, projects: projects);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('EditorNotifier.switchMulticamAngle', () {
    test('shows and unmutes the target, hides and mutes the other angle',
        () async {
      final h = setup(_project());
      final applied = await h.editor.switchMulticamAngle('cam2');
      expect(applied, isTrue);
      // cam1 was visible+unmuted, cam2 hidden+muted: both flip visibility,
      // cam1 gains mute, cam2 loses it. The audio track is untouched.
      expect(h.api.visibilityToggles, ['cam1', 'cam2']);
      expect(h.api.muteCalls, [('cam1', true), ('cam2', false)]);
      expect(h.projects.syncs, greaterThanOrEqualTo(1));
      expect(h.container.read(editorProvider).lastError, isNull);
    });

    test('switching to the already-live angle issues no bridge calls',
        () async {
      final h = setup(_project());
      final applied = await h.editor.switchMulticamAngle('cam1');
      expect(applied, isTrue);
      expect(h.api.visibilityToggles, isEmpty);
      expect(h.api.muteCalls, isEmpty);
    });

    test('unknown track fails with an error and no bridge calls', () async {
      final h = setup(_project());
      final applied = await h.editor.switchMulticamAngle('nope');
      expect(applied, isFalse);
      expect(h.api.visibilityToggles, isEmpty);
      expect(
        h.container.read(editorProvider).lastError,
        contains('no longer on the timeline'),
      );
    });

    test('a track with no clips is not treated as an angle', () async {
      final project = _project().copyWith(tracks: [
        ..._project().tracks,
        const TrackModel(
          id: 'empty',
          name: 'Empty V3',
          trackType: TrackType.video,
          orderIndex: 3,
        ),
      ]);
      final h = setup(project);
      expect(await h.editor.switchMulticamAngle('empty'), isFalse);
      expect(h.api.visibilityToggles, isNot(contains('empty')));
    });
  });

  group('MulticamSwitcher widget', () {
    testWidgets('tapping an angle reports its index', (tester) async {
      int? tapped;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 420,
              child: MulticamSwitcher(
                angles: [
                  MulticamAngle(label: 'Cam 1', trackId: 'cam1'),
                  MulticamAngle(label: 'Cam 2', trackId: 'cam2'),
                ],
                activeAngleIndex: 0,
                onSwitchAngle: (i) => tapped = i,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // The whole-timeline scope is stated, and the live angle is marked.
      expect(find.textContaining('whole timeline'), findsWidgets);
      expect(find.text('Cam 2'), findsOneWidget);

      await tester.tap(find.text('Cam 2'));
      await tester.pump();
      expect(tapped, 1);
    });

    testWidgets('panel explains itself with fewer than two video tracks',
        (tester) async {
      final project = _project().copyWith(tracks: [
        _project().tracks.first,
      ]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [currentProjectProvider.overrideWithValue(project)],
          child: const MaterialApp(
            home: Scaffold(body: MulticamPanel()),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.textContaining('one video track with clips'),
        findsOneWidget,
      );
    });

    testWidgets('panel lists both angles and switches through the editor',
        (tester) async {
      final api = _Api();
      late _Projects projects;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectProvider.overrideWith(
                (ref) => projects = _Projects(ref, _project())),
            editorProvider
                .overrideWith((ref) => EditorNotifier(ref, engineApi: api)),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SizedBox(height: 480, child: MulticamPanel()),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Cam 1'), findsOneWidget);
      expect(find.text('Cam 2'), findsOneWidget);
      expect(find.text('Angle live'), findsOneWidget);

      await tester.tap(find.text('Cam 2'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(api.visibilityToggles, ['cam1', 'cam2']);
      expect(api.muteCalls, [('cam1', true), ('cam2', false)]);
      expect(projects.syncs, greaterThanOrEqualTo(1));
    });
  });
}
