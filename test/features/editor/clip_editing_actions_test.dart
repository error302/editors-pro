import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/services/smart_edit_plan.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/src/rust/api/bridge_api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends EditorsProEngineApi {
  _Api() : super.noOp();
  int splits = 0;
  (String, String, int, int)? roll;
  (String, String, String, int, int, int)? slide;
  (String, int)? addedOverlay;
  @override
  Future<ClipInfo> addOverlay({required String assetId, required int startMs}) async {
    addedOverlay = (assetId, startMs);
    return ClipInfo(id: 'overlay-clip', trackId: 'overlay', assetId: assetId,
      startMs: startMs, durationMs: 2000);
  }
  @override
  Future<void> slideClip({
    required String leftId, required String clipId, required String rightId,
    required int expectedStartMs, required int expectedDurationMs, required int newStartMs,
  }) async {
    slide = (leftId, clipId, rightId, expectedStartMs, expectedDurationMs, newStartMs);
  }
  @override
  Future<void> rollCut({
    required String leftId, required String rightId,
    required int expectedCutMs, required int newCutMs,
  }) async {
    roll = (leftId, rightId, expectedCutMs, newCutMs);
  }
  (String, BigInt)? lastSplit;
  (String, String, BigInt?)? lastTrim;
  ({String projectId, String clipId, List<int> times, ({int startMs, int endMs})? keep})? batch;
  @override
  Future<ProjectInfo?> getProjectInfo() async => const ProjectInfo(
      id: 'native-project', name: 'Editing', width: 1280, height: 720, fps: 30);
  @override
  Future<List<ClipInfo>> splitClipBatch({
    required String projectId,
    required String trackId,
    required String clipId,
    required String assetId,
    required int startMs,
    required int durationMs,
    required int trimStartMs,
    required int trimEndMs,
    required double speed,
    required List<int> timesMs,
    ({int startMs, int endMs})? keep,
  }) async {
    batch = (projectId: projectId, clipId: clipId, times: timesMs, keep: keep);
    final boundaries = [keep?.startMs ?? startMs, ...timesMs, keep?.endMs ?? (startMs + durationMs)];
    return [
      for (var i = 0; i < boundaries.length - 1; i++)
        ClipInfo(id: 'piece-$i', trackId: trackId, assetId: assetId,
          startMs: boundaries[i], durationMs: boundaries[i + 1] - boundaries[i]),
    ];
  }
  @override
  Future<BigInt> getTimelineDuration() async => BigInt.from(5000);
  @override
  Future<(ClipInfo, ClipInfo)> splitClip({required String clipId, required BigInt timeMs}) async {
    splits++;
    lastSplit = (clipId, timeMs);
    return (
      const ClipInfo(id: 'left', trackId: 'v', assetId: 'asset', startMs: 1000, durationMs: 2000),
      const ClipInfo(id: 'right', trackId: 'v', assetId: 'asset', startMs: 3000, durationMs: 2000),
    );
  }
  @override
  Future<ClipInfo?> editClip({required String clipId, required String operation, BigInt? timeMs}) async {
    lastTrim = (clipId, operation, timeMs);
    return const ClipInfo(id: 'clip', trackId: 'v', assetId: 'asset', startMs: 1000, durationMs: 2000);
  }
  @override
  Future<void> trimClip({required String clipId, required BigInt trimStartMs, required BigInt trimEndMs}) async {}
  @override
  Future<void> setFilterLook({required String clipId, required String presetId, double intensity = 1, bool enabled = true}) async {}
}

class _Projects extends ProjectNotifier {
  _Projects(super.ref, {bool locked = false, bool adjoining = false, bool preceding = false, bool overlay = false}) {
    state = ProjectState(currentProject: ProjectModel(
      id: 'project', name: 'Editing', createdAt: 0, updatedAt: 0,
      width: 1280, height: 720, fps: 30,
      tracks: [TrackModel(id: 'v', name: 'Video', trackType: TrackType.video,
        orderIndex: 0, clips: [
          if (preceding) const ClipModel(id: 'before', assetId: 'other', startMs: 0, durationMs: 1000),
          ClipModel(id: 'clip', assetId: 'asset',
          startMs: 1000, durationMs: 4000, locked: locked),
          if (adjoining) const ClipModel(id: 'following', assetId: 'other', startMs: 5000, durationMs: 1000),
        ]),
        if (overlay)
          const TrackModel(id: 'overlay', name: 'Overlay', trackType: TrackType.video,
            orderIndex: 1, clips: [ClipModel(id: 'overlay-clip', assetId: 'other', startMs: 2000, durationMs: 2000)]),
      ],
    ));
  }
  int syncs = 0;
  @override
  Future<void> syncFromEngine() async { syncs++; }
}

void main() {
  ({ProviderContainer container, EditorNotifier editor, _Api api, _Projects projects}) setup({bool locked = false, bool adjoining = false, bool preceding = false, bool overlay = false}) {
    final api = _Api();
    late _Projects projects;
    final container = ProviderContainer(overrides: [
      projectProvider.overrideWith((ref) => projects = _Projects(ref, locked: locked, adjoining: adjoining, preceding: preceding, overlay: overlay)),
      editorProvider.overrideWith((ref) => EditorNotifier(ref, engineApi: api)),
    ]);
    container.read(projectProvider);
    final editor = container.read(editorProvider.notifier)..selectClip('clip')..setDuration(5000);
    addTearDown(container.dispose);
    return (container: container, editor: editor, api: api, projects: projects);
  }

  test('split selects the actual right-hand clip so subsequent effects have a valid target', () async {
    final h = setup();
    h.editor.seekTo(3000);
    await h.editor.splitAtPlayhead();
    expect(h.container.read(editorProvider).selectedClipId, 'right');
    expect(h.projects.syncs, 1);
    expect(h.container.read(editorProvider).renderRevision, greaterThan(0));
  });

  test('trim synchronizes the durable project model and invalidates the preview', () async {
    final h = setup();
    await h.editor.trimClip(clipId: 'clip', trimStartMs: 500, trimEndMs: 500);
    expect(h.projects.syncs, 1);
    expect(h.container.read(editorProvider).renderRevision, greaterThan(0));
  });

  test('adding an overlay selects the native clip and updates the preview', () async {
    final h = setup();
    expect(await h.editor.addOverlay('asset', 1250), isTrue);
    expect(h.api.addedOverlay, ('asset', 1250));
    expect(h.projects.syncs, 1);
    expect(h.container.read(editorProvider).selectedClipId, 'overlay-clip');
    expect(h.container.read(editorProvider).renderRevision, greaterThan(0));
  });

  test('quick split finds a single video at the playhead without selection', () async {
    final h = setup();
    h.editor.selectClip(null);
    expect(await h.editor.splitVideoAtPlayhead(), isFalse);
    expect(h.api.splits, 0);
    h.editor.seekTo(3000);
    expect(await h.editor.splitVideoAtPlayhead(), isTrue);
    expect(h.api.lastSplit, ('clip', BigInt.from(3000)));
    expect(h.container.read(editorProvider).selectedClipId, 'right');
  });

  test('quick split asks for the target when video layers overlap', () async {
    final h = setup(overlay: true);
    h.editor.selectClip(null);
    h.editor.seekTo(3000);
    expect(await h.editor.splitVideoAtPlayhead(), isFalse);
    expect(h.api.splits, 0);
    expect(h.container.read(editorProvider).lastError, contains('Select the video layer'));
  });

  test('applying a look brings an offscreen selected clip into the viewer', () async {
    final h = setup();
    expect(h.container.read(editorProvider).currentTimeMs, 0);
    expect(await h.editor.setFilterLook('warm'), isTrue);
    expect(h.container.read(editorProvider).currentTimeMs, 1000);
  });

  test('a locked clip cannot be split by invoking the action directly', () async {
    final h = setup(locked: true);
    h.editor.seekTo(3000);
    await h.editor.splitAtPlayhead();
    expect(h.api.splits, 0);
    expect(h.container.read(editorProvider).lastError, contains('locked'));
  });

  test('rolls the following cut at the playhead as one native command', () async {
    final h = setup(adjoining: true);
    h.editor.seekTo(4500);
    await h.editor.rollSelectedCutAtPlayhead();
    expect(h.api.roll, ('clip', 'following', 5000, 4500));
    expect(h.projects.syncs, 1);
    expect(h.container.read(editorProvider).selectedClipId, 'clip');
  });

  test('slides one clip between its neighbors as one native command', () async {
    final h = setup(adjoining: true, preceding: true);
    h.editor.seekTo(1250);
    expect(await h.editor.slideSelectedClipToPlayhead(), isTrue);
    expect(h.api.slide, ('before', 'clip', 'following', 1000, 4000, 1250));
    expect(h.projects.syncs, 1);
    expect(h.container.read(editorProvider).selectedClipId, 'clip');
  });

  test('SmartEdit sends the approved split even after the playhead moves', () async {
    final h = setup();
    final target = smartEditTarget(h.container.read(currentProjectProvider), 'clip')!;
    h.editor.seekTo(3000);
    final plan = SmartEditPlan.fromRequest('Split selected clip at playhead',
      target: target, playheadMs: 3000, revision: 0);
    h.editor.seekTo(4000);
    expect(h.api.splits, 0);
    expect(await h.editor.applySmartEdit(plan), isTrue);
    expect(h.api.lastSplit, ('clip', BigInt.from(3000)));
    expect(h.projects.syncs, 1);
    expect(h.container.read(editorProvider).currentTimeMs, 3000);
    expect(await h.editor.applySmartEdit(plan), isFalse);
    expect(h.api.splits, 1);
  });

  test('trim plan rejects a changed timeline and reuses the normal trim command', () async {
    final h = setup();
    final target = smartEditTarget(h.container.read(currentProjectProvider), 'clip')!;
    SmartEditPlan draft(int revision) => SmartEditPlan.fromRequest(
      'Trim end to 00:03.500', target: target, playheadMs: 2000, revision: revision);
    h.editor.notifyRenderChanged();
    expect(await h.editor.applySmartEdit(draft(0)), isFalse);
    expect(h.api.lastTrim, isNull);
    final plan = draft(h.container.read(editorProvider).renderRevision);
    expect(plan.removedMs, 1500);
    expect(await h.editor.applySmartEdit(plan), isTrue);
    expect(h.api.lastTrim, ('clip', 'trim_out', BigInt.from(3500)));
    expect(h.projects.syncs, 1);
  });

  test('understands one bounded edit and rejects compound, invalid or out-of-range requests', () {
    final h = setup();
    final target = smartEditTarget(h.container.read(currentProjectProvider), 'clip')!;
    SmartEditPlan parse(String text) => SmartEditPlan.fromRequest(text,
      target: target, playheadMs: 3000, revision: 0);
    expect(parse('trim start to 2.25 seconds').removedMs, 1250);
    expect(parse('cut at 00:00:03.5').timeMs, 3500);
    for (final text in ['split at 1s', 'trim end to 5s', 'split at 00:59',
      'split at 3s then export', 'delete this clip', 'split at 3s\nexport']) {
      expect(() => parse(text), throwsFormatException);
    }
  });

  test('submits a reviewed multi-cut plan as one native command', () async {
    final h = setup();
    final target = smartEditTarget(h.container.read(currentProjectProvider), 'clip')!;
    final plan = SmartEditPlan.fromRequest('Split at 4s, 2s and 3s',
      target: target, playheadMs: 0, revision: 0);
    expect(plan.timesMs, [2000, 3000, 4000]);
    expect(h.api.batch, isNull);
    expect(await h.editor.applySmartEdit(plan), isTrue);
    expect(h.api.batch?.projectId, 'native-project');
    expect(h.api.batch?.clipId, 'clip');
    expect(h.api.batch?.times, [2000, 3000, 4000]);
    expect(h.api.splits, 0);
    expect(h.projects.syncs, 1);
    expect(h.container.read(editorProvider).selectedClipId, 'piece-1');
  });

  test('keeps and splits a reviewed range in one dispatch', () async {
    final h = setup();
    final target = smartEditTarget(h.container.read(currentProjectProvider), 'clip')!;
    SmartEditPlan parse(String request) =>
        SmartEditPlan.fromRequest(request, target: target, playheadMs: 3000, revision: 0);
    final plan = parse('Keep from 2s to 4.5s and split at 3s and 4s');
    expect(parse('Keep from playhead to clip end').keep, (startMs: 3000, endMs: 5000));
    expect(plan.keep, (startMs: 2000, endMs: 4500));
    expect(plan.removedMs, 1500);
    expect(await h.editor.applySmartEdit(plan), isTrue);
    expect(h.api.batch?.times, [3000, 4000]);
    expect(h.api.batch?.keep, plan.keep);
    expect(h.api.lastTrim, isNull);
    expect(h.api.splits, 0);
    expect(h.projects.syncs, 1);
    for (final invalid in ['keep 1s to 5s', 'keep 3s to 2s', 'keep 2s to 4s and split at 4s']) {
      expect(() => parse(invalid), throwsFormatException);
    }
  });
}
