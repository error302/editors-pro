import 'dart:convert';
import 'dart:io';

import 'package:editors_pro/core/services/engine_service.dart';
import 'package:editors_pro/core/services/project_repository.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/widgets/timeline_panel.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TimelinePanel', () {
    setUp(() {
      EngineService.instance.dispose();
    });

    tearDown(() {
      EngineService.instance.dispose();
    });

    /// Helper to build the TimelinePanel with controlled state.
    Future<void> pumpTimeline(
      WidgetTester tester, {
      EditorState editorState = const EditorState(),
      ProjectModel? project,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider
                .overrideWith((ref) => _FakeProjectRepository()),
            editorProvider.overrideWith((ref) {
              return _TestEditorNotifier(ref, editorState);
            }),
            // Override currentProjectProvider if a project is given
            if (project != null)
              currentProjectProvider.overrideWith((ref) => project),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const Scaffold(
              body: SizedBox(
                width: 1200,
                height: 400,
                child: TimelinePanel(),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets(
        'portrait filmstrip covers the track with contiguous full-height tiles',
        (tester) async {
      const project = ProjectModel(
        id: 'strip',
        name: 'Strip',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30,
        durationMs: 3000,
        mediaAssets: [
          MediaAssetModel(
              id: 'media',
              filePath: 'portrait.mp4',
              fileName: 'portrait.mp4',
              mediaType: MediaType.video,
              durationMs: 3000,
              width: 1080,
              height: 1920,
              thumbnailPath: 'stub.jpg')
        ],
        tracks: [
          TrackModel(
              id: 'video',
              name: 'Video',
              trackType: TrackType.video,
              orderIndex: 0,
              clips: [
                ClipModel(
                    id: 'clip', assetId: 'media', startMs: 0, durationMs: 3000)
              ])
        ],
      );
      await pumpTimeline(tester,
          project: project, editorState: const EditorState(zoomLevel: 1));
      final images = find.byType(Image);
      expect(images.evaluate().length, greaterThan(2));
      final first = tester.getRect(images.first);
      expect(first.height, greaterThan(30));
      expect(tester.getRect(images.last).right - first.left, closeTo(300, 4));
      for (var i = 1; i < images.evaluate().length; i++) {
        expect(tester.getRect(images.at(i)).left,
            closeTo(tester.getRect(images.at(i - 1)).right, .01));
        expect(tester.widget<Image>(images.at(i)).fit, BoxFit.cover);
      }
    });

    testWidgets('filmstrip tiles arriving later refresh into the clip',
        (tester) async {
      final dir = Directory.systemTemp.createTempSync('filmstrip_test_');
      addTearDown(() {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
        filmstripReady.value = null;
      });
      final bytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');
      final thumb = File(p.join(dir.path, 'thumb.jpg'))
        ..writeAsBytesSync(bytes);
      final tile0 = File(p.join(dir.path, 'media_tile0.jpg'))
        ..writeAsBytesSync(bytes);
      final tile1 = File(p.join(dir.path, 'media_tile1.jpg'));
      final project = ProjectModel(
        id: 'strip2',
        name: 'Strip2',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30,
        durationMs: 3000,
        mediaAssets: [
          MediaAssetModel(
              id: 'media',
              filePath: 'portrait.mp4',
              fileName: 'portrait.mp4',
              mediaType: MediaType.video,
              durationMs: 3000,
              width: 1080,
              height: 1920,
              thumbnailPath: thumb.path)
        ],
        tracks: const [
          TrackModel(
              id: 'video',
              name: 'Video',
              trackType: TrackType.video,
              orderIndex: 0,
              clips: [
                ClipModel(
                    id: 'clip', assetId: 'media', startMs: 0, durationMs: 3000)
              ])
        ],
      );
      await pumpTimeline(tester,
          project: project, editorState: const EditorState(zoomLevel: 1));

      List<String> imagePaths() => tester
          .widgetList<Image>(find.byType(Image))
          .map((image) {
            var provider = image.image;
            if (provider is ResizeImage) provider = provider.imageProvider;
            return (provider as FileImage).file.path;
          })
          .toList();
      expect(imagePaths(), contains(tile0.path));
      expect(imagePaths(), isNot(contains(tile1.path)));

      // The thumbnail worker writes another tile and signals readiness,
      // the same notification the editor screen sends after backfill.
      tile1.writeAsBytesSync(bytes);
      filmstripReady.value = 'media';
      await tester.pump(const Duration(milliseconds: 100));
      filmstripReady.value = null;
      await tester.pump(const Duration(milliseconds: 100));

      expect(imagePaths(), contains(tile1.path),
          reason: 'a late tile must appear without reopening the project');
    });

    testWidgets('renders without crashing', (tester) async {
      await pumpTimeline(tester);
      expect(find.byType(TimelinePanel), findsOneWidget);
    });

    testWidgets('shows zoom controls', (tester) async {
      await pumpTimeline(tester);

      expect(find.byTooltip('Zoom out'), findsOneWidget);
      expect(find.byTooltip('Zoom in'), findsOneWidget);
    });

    testWidgets('shows zoom percentage', (tester) async {
      await pumpTimeline(
        tester,
        editorState: const EditorState(zoomLevel: 1.0),
      );

      expect(find.text('100%'), findsOneWidget);
    });

    testWidgets('shows zoom percentage at different level', (tester) async {
      await pumpTimeline(
        tester,
        editorState: const EditorState(zoomLevel: 2.0),
      );

      expect(find.text('200%'), findsOneWidget);
    });

    testWidgets('shows track headers when project has tracks', (tester) async {
      const project = ProjectModel(
        id: 'p1',
        name: 'Test Project',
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
          ),
          TrackModel(
            id: 'a1',
            name: 'Audio 1',
            trackType: TrackType.audio,
            orderIndex: 1,
          ),
        ],
      );

      await pumpTimeline(tester, project: project);

      // Track names should appear in the headers.
      expect(find.text('Video 1'), findsOneWidget);
      expect(find.text('Audio 1'), findsOneWidget);
    });

    testWidgets('shows track type icons', (tester) async {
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
          ),
          TrackModel(
            id: 'a1',
            name: 'Audio 1',
            trackType: TrackType.audio,
            orderIndex: 1,
          ),
          TrackModel(
            id: 't1',
            name: 'Text 1',
            trackType: TrackType.text,
            orderIndex: 2,
          ),
          TrackModel(
            id: 'e1',
            name: 'Effect 1',
            trackType: TrackType.effect,
            orderIndex: 3,
          ),
        ],
      );

      await pumpTimeline(tester, project: project);

      for (final label in [
        'Video track',
        'Audio track',
        'Text track',
        'Effect track',
      ]) {
        expect(
          find.byWidgetPredicate(
            (widget) => widget is Semantics && widget.properties.label == label,
          ),
          findsOneWidget,
        );
      }
    });

    testWidgets('shows clips on tracks', (tester) async {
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
            orderIndex: 0,
          ),
        ],
      );

      await pumpTimeline(
        tester,
        editorState: const EditorState(durationMs: 10000, zoomLevel: 1.0),
        project: project,
      );

      // A clip with sufficient width should show "Video" label
      expect(find.text('Video'), findsOneWidget);
    });

    testWidgets('shows audio volume icon for audio tracks', (tester) async {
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
            id: 'a1',
            name: 'Audio 1',
            trackType: TrackType.audio,
            visible: true,
            orderIndex: 0,
          ),
        ],
      );

      await pumpTimeline(tester, project: project);

      expect(find.byTooltip('Mute audio track'), findsOneWidget);
    });

    testWidgets('shows muted icon for muted audio tracks', (tester) async {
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
            id: 'a1',
            name: 'Audio 1',
            trackType: TrackType.audio,
            // Mute is its own flag now (not volume==0 / hidden): the
            // icon reflects `muted` while volume stays at unity.
            muted: true,
            orderIndex: 0,
          ),
        ],
      );

      await pumpTimeline(tester, project: project);

      expect(find.byTooltip('Unmute audio track'), findsOneWidget);
    });

    testWidgets('shows locked icon for locked tracks', (tester) async {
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
            locked: true,
            orderIndex: 0,
          ),
        ],
      );

      await pumpTimeline(tester, project: project);

      expect(find.byTooltip('Unlock track'), findsOneWidget);
    });

    testWidgets('dragging a clip requests a move', (tester) async {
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
              ),
            ],
          ),
        ],
      );

      late _RecordingEditorNotifier notifier;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider
                .overrideWith((ref) => _FakeProjectRepository()),
            editorProvider.overrideWith((ref) {
              notifier = _RecordingEditorNotifier(
                ref,
                const EditorState(
                  durationMs: 10000,
                  zoomLevel: 1.0,
                  selectedClipId: 'clip1',
                ),
              );
              return notifier;
            }),
            currentProjectProvider.overrideWith((ref) => project),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const Scaffold(
              body: SizedBox(
                width: 1200,
                height: 400,
                child: TimelinePanel(),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      await tester.drag(find.text('Video'), const Offset(120, 0));
      await tester.pumpAndSettle();

      expect(notifier.moves, isNotEmpty,
          reason: 'clip drag should reach moveClip');
      expect(notifier.moves.single.$1, 'clip1');
      expect(notifier.moves.single.$2, greaterThan(0));
    });

    testWidgets('compact: dragging a selected clip requests a move',
        (tester) async {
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
              ),
            ],
          ),
        ],
      );

      late _RecordingEditorNotifier notifier;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider
                .overrideWith((ref) => _FakeProjectRepository()),
            editorProvider.overrideWith((ref) {
              notifier = _RecordingEditorNotifier(
                ref,
                const EditorState(
                  durationMs: 10000,
                  zoomLevel: 1.0,
                  selectedClipId: 'clip1',
                ),
              );
              return notifier;
            }),
            currentProjectProvider.overrideWith((ref) => project),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const Scaffold(
              body: SizedBox(
                width: 400,
                height: 400,
                child: TimelinePanel(compact: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      await tester.drag(find.text('Video'), const Offset(80, 0));
      await tester.pumpAndSettle();

      expect(notifier.moves, isNotEmpty,
          reason: 'selected clip drag should reach moveClip on compact');
      expect(notifier.moves.single.$2, greaterThan(0));
    });

    testWidgets('empty audio track drag scrubs when timeline is zoomed in',
        (tester) async {
      tester.view.physicalSize = const Size(2400, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      const project = ProjectModel(
        id: 'p1',
        name: 'Test',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30.0,
        durationMs: 18000,
        tracks: [
          TrackModel(
            id: 'v1',
            name: 'Video 1',
            trackType: TrackType.video,
            orderIndex: 0,
            clips: [
              ClipModel(id: 'c1', assetId: 'a1', startMs: 0, durationMs: 6000),
              ClipModel(
                  id: 'c2', assetId: 'a2', startMs: 6000, durationMs: 6000),
              ClipModel(
                  id: 'c3', assetId: 'a3', startMs: 12000, durationMs: 6000),
            ],
          ),
          TrackModel(
            id: 'a1',
            name: 'Audio 1',
            trackType: TrackType.audio,
            orderIndex: 1,
          ),
        ],
      );

      late _RecordingEditorNotifier notifier;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider
                .overrideWith((ref) => _FakeProjectRepository()),
            editorProvider.overrideWith((ref) {
              notifier = _RecordingEditorNotifier(
                ref,
                const EditorState(durationMs: 18000, zoomLevel: 1.0),
              );
              return notifier;
            }),
            currentProjectProvider.overrideWith((ref) => project),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const Scaffold(
              body: SizedBox(
                width: 1200,
                height: 400,
                child: TimelinePanel(),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Audio row (y=124) at a point inside the video clips' x-range
      // (content x=980px at zoom 1.0 = 9.8s). The content overflows
      // the viewport, so this used to scroll instead of scrubbing.
      await _slowDrag(tester, const Offset(1100, 124), const Offset(-600, 0));

      expect(notifier.seeks, isNotEmpty,
          reason: 'empty-track drag should seek');
      expect(notifier.seeks.last, equals(3800));
      expect(notifier.moves, isEmpty);
    });

    testWidgets('empty track drag with vertical drift still scrubs',
        (tester) async {
      tester.view.physicalSize = const Size(2400, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      const project = ProjectModel(
        id: 'p1',
        name: 'Test',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30.0,
        durationMs: 18000,
        tracks: [
          TrackModel(
            id: 'v1',
            name: 'Video 1',
            trackType: TrackType.video,
            orderIndex: 0,
            clips: [
              ClipModel(id: 'c1', assetId: 'a1', startMs: 0, durationMs: 6000),
              ClipModel(
                  id: 'c2', assetId: 'a2', startMs: 6000, durationMs: 6000),
              ClipModel(
                  id: 'c3', assetId: 'a3', startMs: 12000, durationMs: 6000),
            ],
          ),
          TrackModel(
            id: 'a1',
            name: 'Audio 1',
            trackType: TrackType.audio,
            orderIndex: 1,
          ),
          TrackModel(
            id: 't1',
            name: 'Text 1',
            trackType: TrackType.text,
            orderIndex: 2,
          ),
        ],
      );

      late _RecordingEditorNotifier notifier;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider
                .overrideWith((ref) => _FakeProjectRepository()),
            editorProvider.overrideWith((ref) {
              notifier = _RecordingEditorNotifier(
                ref,
                const EditorState(durationMs: 18000, zoomLevel: 0.111),
              );
              return notifier;
            }),
            currentProjectProvider.overrideWith((ref) => project),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const Scaffold(
              // Short panel: the three track rows overflow, so vertical
              // scrolling is active and used to steal slow drags.
              body: SizedBox(
                width: 1200,
                height: 180,
                child: TimelinePanel(),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Slow audio-row drag with early vertical drift: horizontal
      // travel crosses the scrub threshold while vertical travel is
      // still building toward the vertical-scroll threshold.
      final gesture = await tester.startGesture(const Offset(270, 124));
      await gesture.moveBy(const Offset(-10, 0));
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 0; i < 3; i++) {
        await gesture.moveBy(const Offset(-2, 7));
        await tester.pump(const Duration(milliseconds: 100));
      }
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(-14, 0));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 100));

      expect(notifier.seeks, isNotEmpty,
          reason: 'drifting empty-track drag should seek, not scroll');
      expect(notifier.seeks.last, closeTo(4505, 100));
      expect(notifier.moves, isEmpty);
    });

    testWidgets('dragging a clip still moves it when zoomed in',
        (tester) async {
      tester.view.physicalSize = const Size(2400, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      const project = ProjectModel(
        id: 'p1',
        name: 'Test',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30.0,
        durationMs: 18000,
        tracks: [
          TrackModel(
            id: 'v1',
            name: 'Video 1',
            trackType: TrackType.video,
            orderIndex: 0,
            clips: [
              ClipModel(id: 'c1', assetId: 'a1', startMs: 0, durationMs: 6000),
              ClipModel(
                  id: 'c2', assetId: 'a2', startMs: 6000, durationMs: 6000),
              ClipModel(
                  id: 'c3', assetId: 'a3', startMs: 12000, durationMs: 6000),
            ],
          ),
          TrackModel(
            id: 'a1',
            name: 'Audio 1',
            trackType: TrackType.audio,
            orderIndex: 1,
          ),
        ],
      );

      late _RecordingEditorNotifier notifier;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider
                .overrideWith((ref) => _FakeProjectRepository()),
            editorProvider.overrideWith((ref) {
              notifier = _RecordingEditorNotifier(
                ref,
                const EditorState(
                  durationMs: 18000,
                  zoomLevel: 1.0,
                  selectedClipId: 'c1',
                ),
              );
              return notifier;
            }),
            currentProjectProvider.overrideWith((ref) => project),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const Scaffold(
              body: SizedBox(
                width: 1200,
                height: 400,
                child: TimelinePanel(),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Centre of clip 2 (content 600..1200px at zoom 1.0), video row.
      await _slowDrag(tester, const Offset(1020, 68), const Offset(-300, 0));

      expect(notifier.moves, isNotEmpty,
          reason: 'clip drag should reach moveClip when zoomed in');
      expect(notifier.moves.single.$1, 'c2');
      expect(notifier.moves.single.$2, lessThan(6000));
      expect(notifier.seeks, isEmpty, reason: 'clip drags must not scrub');
    });

    testWidgets('pinch on track area zooms without seeking', (tester) async {
      tester.view.physicalSize = const Size(2400, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      const project = ProjectModel(
        id: 'p1',
        name: 'Test',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30.0,
        durationMs: 18000,
        tracks: [
          TrackModel(
            id: 'v1',
            name: 'Video 1',
            trackType: TrackType.video,
            orderIndex: 0,
            clips: [
              ClipModel(id: 'c1', assetId: 'a1', startMs: 0, durationMs: 6000),
            ],
          ),
          TrackModel(
            id: 'a1',
            name: 'Audio 1',
            trackType: TrackType.audio,
            orderIndex: 1,
          ),
        ],
      );

      late _RecordingEditorNotifier notifier;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider
                .overrideWith((ref) => _FakeProjectRepository()),
            editorProvider.overrideWith((ref) {
              notifier = _RecordingEditorNotifier(
                ref,
                const EditorState(durationMs: 18000, zoomLevel: 1.0),
              );
              return notifier;
            }),
            currentProjectProvider.overrideWith((ref) => project),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const Scaffold(
              body: SizedBox(
                width: 1200,
                height: 400,
                child: TimelinePanel(),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      final first = await tester.startGesture(const Offset(600, 124));
      final second = await tester.startGesture(const Offset(700, 124));
      await tester.pump(const Duration(milliseconds: 50));
      await first.moveBy(const Offset(-60, 0));
      await second.moveBy(const Offset(60, 0));
      await tester.pump(const Duration(milliseconds: 100));

      expect(notifier.state.zoomLevel, greaterThan(1.0),
          reason: 'pinch should zoom');
      expect(notifier.seeks, isEmpty, reason: 'pinch must not scrub');

      await first.up();
      await second.up();
      await tester.pump(const Duration(milliseconds: 100));
    });

    testWidgets('tap at retimed clips end seeks there despite stale duration',
        (tester) async {
      // Post-retime timeline: clip 1 slowed to 0.5x (12s), later clips
      // rippled right; the clips now end at 23s while the cached editor
      // duration still says 18s.
      const project = ProjectModel(
        id: 'p1',
        name: 'Test',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30.0,
        durationMs: 18000,
        tracks: [
          TrackModel(
            id: 'v1',
            name: 'Video 1',
            trackType: TrackType.video,
            orderIndex: 0,
            clips: [
              ClipModel(id: 'c1', assetId: 'a1', startMs: 0, durationMs: 12000),
              ClipModel(
                  id: 'c2', assetId: 'a2', startMs: 12000, durationMs: 6000),
              ClipModel(
                  id: 'c3', assetId: 'a3', startMs: 18000, durationMs: 5000),
            ],
          ),
          TrackModel(
            id: 'a1',
            name: 'Audio 1',
            trackType: TrackType.audio,
            orderIndex: 1,
          ),
        ],
      );

      late _RecordingEditorNotifier notifier;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider
                .overrideWith((ref) => _FakeProjectRepository()),
            editorProvider.overrideWith((ref) {
              notifier = _RecordingEditorNotifier(
                ref,
                const EditorState(durationMs: 18000, zoomLevel: 0.2),
              );
              return notifier;
            }),
            currentProjectProvider.overrideWith((ref) => project),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const Scaffold(
              body: SizedBox(
                width: 1200,
                height: 400,
                child: TimelinePanel(),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Audio row tap at the visual end of the retimed clips:
      // header 120 + 23000ms * 0.02px/ms = x=580.
      await tester.tapAt(const Offset(580, 124));
      await tester.pump(const Duration(milliseconds: 100));

      expect(notifier.seeks, isNotEmpty);
      expect(notifier.seeks.last, equals(23000),
          reason: 'clamp must follow the retimed clips end (23s), '
              'not the stale cached duration (18s)');
    });

    testWidgets('zoom in button tap works', (tester) async {
      await pumpTimeline(
        tester,
        editorState: const EditorState(zoomLevel: 1.0),
      );

      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pump();

      // The zoom level should have increased (120%)
      expect(find.text('120%'), findsOneWidget);
    });

    testWidgets('zoom out button tap works', (tester) async {
      await pumpTimeline(
        tester,
        editorState: const EditorState(zoomLevel: 1.0),
      );

      await tester.tap(find.byTooltip('Zoom out'));
      await tester.pump();

      // The zoom level should have decreased (83% → 0.833 * 100 = 83)
      // Exact value depends on 1.0/1.2 ≈ 0.833 → 83%
      expect(find.textContaining('%'), findsOneWidget);
    });

    testWidgets('trimming a selected clip handle requests a trim',
        (tester) async {
      const project = ProjectModel(
        id: 'p1',
        name: 'Trim',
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
              ),
            ],
          ),
        ],
      );

      late _RecordingEditorNotifier notifier;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider
                .overrideWith((ref) => _FakeProjectRepository()),
            editorProvider.overrideWith((ref) {
              notifier = _RecordingEditorNotifier(
                ref,
                const EditorState(
                  durationMs: 10000,
                  zoomLevel: 1.0,
                  selectedClipId: 'clip1',
                ),
              );
              return notifier;
            }),
            currentProjectProvider.overrideWith((ref) => project),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const Scaffold(
              body: SizedBox(
                width: 1200,
                height: 400,
                child: TimelinePanel(),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Park the playhead mid-clip first: at 0ms its grab strip sits
      // exactly over the start trim handle and owns the drag (scrubbing
      // to 200/600ms) instead of trimming.
      notifier.seekTo(2500);
      notifier.seeks.clear();
      await tester.pump(const Duration(milliseconds: 100));

      // Start handle: +60px at 0.1px/ms trims the in-point to ~600ms
      // (minus arena slop, hence the tolerance).
      await _slowDrag(
          tester,
          tester.getCenter(find.byTooltip('Drag to trim start')),
          const Offset(60, 0));
      await tester.pumpAndSettle();
      expect(notifier.trims, isNotEmpty,
          reason: 'start-handle drag should reach trimClipTo');
      expect(notifier.trims.single.$1, 'clip1');
      expect(notifier.trims.single.$2, closeTo(600, 250));
      expect(notifier.trims.single.$3, isTrue);
      expect(notifier.moves, isEmpty, reason: 'trim drags must not move');
      expect(notifier.seeks, isEmpty, reason: 'trim drags must not scrub');

      notifier.trims.clear();

      // End handle: -60px trims the out-point back from 5000ms.
      await _slowDrag(
          tester,
          tester.getCenter(find.byTooltip('Drag to trim end')),
          const Offset(-60, 0));
      await tester.pumpAndSettle();
      expect(notifier.trims, isNotEmpty,
          reason: 'end-handle drag should reach trimClipTo');
      expect(notifier.trims.single.$2, closeTo(4400, 250));
      expect(notifier.trims.single.$3, isFalse);
      expect(notifier.moves, isEmpty, reason: 'trim drags must not move');
      expect(notifier.seeks, isEmpty, reason: 'trim drags must not scrub');
    });

    testWidgets('compact playback keeps the playhead at the 30% anchor',
        (tester) async {
      tester.view.physicalSize = const Size(2400, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      const project = ProjectModel(
        id: 'p1',
        name: 'Follow',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30.0,
        durationMs: 18000,
        tracks: [
          TrackModel(
            id: 'v1',
            name: 'Video 1',
            trackType: TrackType.video,
            orderIndex: 0,
            clips: [
              ClipModel(id: 'c1', assetId: 'a1', startMs: 0, durationMs: 18000),
            ],
          ),
        ],
      );

      late _RecordingEditorNotifier notifier;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectRepositoryProvider
                .overrideWith((ref) => _FakeProjectRepository()),
            editorProvider.overrideWith((ref) {
              notifier = _RecordingEditorNotifier(
                ref,
                const EditorState(
                  durationMs: 18000,
                  zoomLevel: 1.0,
                  isPlaying: true,
                ),
              );
              return notifier;
            }),
            currentProjectProvider.overrideWith((ref) => project),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const Scaffold(
              body: SizedBox(
                width: 400,
                height: 400,
                child: TimelinePanel(compact: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      final horizontal = find.byWidgetPredicate((widget) =>
          widget is SingleChildScrollView &&
          widget.scrollDirection == Axis.horizontal);
      expect(horizontal, findsOneWidget);
      final controller =
          tester.widget<SingleChildScrollView>(horizontal).controller!;
      expect(controller.hasClients, isTrue);
      final viewport = controller.position.viewportDimension;
      expect(viewport, greaterThan(0));

      notifier.seekTo(10000);
      await tester.pump(const Duration(milliseconds: 100));

      // 10000ms * 0.1px/ms = 1000px content x; scroll so it sits at 30%
      // of the viewport width.
      expect(controller.offset, closeTo(1000 - viewport * 0.3, 1.0),
          reason: 'playback follow must anchor at 30%');
    });
  });
}

/// Slow multi-step drag (like a finger scrub): ~8px moves with
/// pumped time between them. Fine steps matter: accepting past a
/// slop threshold must happen several events before the competing
/// recognizer's larger threshold, as with a real finger.
Future<void> _slowDrag(
  WidgetTester tester,
  Offset start,
  Offset totalDelta,
) async {
  final steps = (totalDelta.distance / 8).round().clamp(12, 200);
  final gesture = await tester.startGesture(start);
  for (var i = 0; i < steps; i++) {
    await gesture.moveBy(totalDelta / steps.toDouble());
    await tester.pump(const Duration(milliseconds: 100));
  }
  await gesture.up();
  await tester.pump(const Duration(milliseconds: 100));
}

/// Records clip moves without touching the Rust engine.
class _RecordingEditorNotifier extends _TestEditorNotifier {
  _RecordingEditorNotifier(Ref ref, EditorState initialState)
      : super(ref, initialState);

  final List<(String, int)> moves = [];
  final List<int> seeks = [];
  final List<(String, int, bool)> trims = [];

  @override
  Future<void> trimClipTo({
    required String clipId,
    required int timeMs,
    required bool trimStart,
  }) async {
    trims.add((clipId, timeMs, trimStart));
  }

  @override
  void seekTo(int timeMs) {
    seeks.add(timeMs);
    super.seekTo(timeMs);
  }

  @override
  Future<void> moveClip({
    required String clipId,
    required int newStartMs,
    String? newTrackId,
  }) async {
    moves.add((clipId, newStartMs));
  }
}

/// A [EditorNotifier] that starts with a given state and does not access
/// the Rust engine.
class _TestEditorNotifier extends EditorNotifier {
  _TestEditorNotifier(super.ref, EditorState initialState) {
    state = initialState;
  }

  @override
  Future<void> initialize() async {}

  @override
  void togglePlayback() {
    state = state.copyWith(isPlaying: !state.isPlaying);
  }

  @override
  void seekTo(int timeMs) {
    state = state.copyWith(currentTimeMs: timeMs);
  }

  @override
  void selectClip(String? clipId) {
    state = state.copyWith(
      selectedClipId: clipId,
      showInspector: clipId != null,
    );
  }

  @override
  void selectTrack(String? trackId) {
    state = state.copyWith(
      selectedTrackId: trackId,
      showInspector: trackId != null,
    );
  }

  @override
  void zoomIn() {
    final newZoom = (state.zoomLevel * 1.2).clamp(0.1, 10.0);
    state = state.copyWith(zoomLevel: double.parse(newZoom.toStringAsFixed(3)));
  }

  @override
  void zoomOut() {
    final newZoom = (state.zoomLevel / 1.2).clamp(0.1, 10.0);
    state = state.copyWith(zoomLevel: double.parse(newZoom.toStringAsFixed(3)));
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
  Future<void> restoreMediaAssetInEngine(MediaAssetModel asset) async {}

  @override
  Future<void> deleteProject(String projectId) async {}

  @override
  Future<TemplateProjectInstantiation> instantiateTemplateProject({
    required String templateId,
    required Map<String, String> assignments,
  }) =>
      throw UnimplementedError();
}
