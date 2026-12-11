import 'package:editors_pro/core/theme/app_theme.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/presentation/editor_screen.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

void main() {
  setUpAll(() async {
    if (const bool.fromEnvironment('CAPTURE_UI')) {
      final text = FontLoader('Inter')
        ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Inter-SemiBold.ttf'));
      final icons = FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      // Widget tests have no platform monospace font; keep review timecodes readable.
      final numerals = FontLoader('monospace')
        ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf'));
      await Future.wait([text.load(), icons.load(), numerals.load()]);
    }
  });
  for (final size in [
    const Size(320, 640),
    const Size(393, 852),
    const Size(1440, 900),
    const Size(852, 393),
    const Size(440, 390),
  ]) {
    testWidgets('editor tools fit ${size.width} x ${size.height}',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const project = ProjectModel(
        id: 'visual',
        name: 'Coastal study',
        createdAt: 0,
        updatedAt: 0,
        width: 1080,
        height: 1920,
        fps: 24,
      );
      final router = GoRouter(routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => const EditorScreen(projectId: 'visual'),
        ),
        GoRoute(
          path: '/export/:id',
          builder: (context, state) =>
              Scaffold(body: Text('Exporting ${state.pathParameters['id']}')),
        ),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentProjectProvider.overrideWithValue(project),
            editorProvider.overrideWith((ref) => _Editor(ref)),
          ],
          child: MaterialApp.router(
            theme: AppTheme.darkTheme,
            routerConfig: router,
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      final export = size.width < 360 || (size.width < 480 && size.height < 500)
          ? find.byTooltip('Export')
          : find.text('Export');
      expect(export.hitTestable(), findsOneWidget);
      if (size.height >= 500) {
        expect(find.text('1080 × 1920  ·  24 fps'), findsOneWidget);
      }
      if (size.width < 900) {
        expect(find.byTooltip('Add media').hitTestable(), findsOneWidget);
        expect(find.byTooltip('Add audio').hitTestable(), findsOneWidget);
        // The bottom strip scrolls horizontally; Tools sits at its end.
        await tester.drag(find.text('Add media'), const Offset(-220, 0));
        await tester.pumpAndSettle();
        expect(find.byTooltip('All editor tools').hitTestable(), findsOneWidget);
        expect(find.byTooltip('Previous frame').hitTestable(), findsOneWidget);
        expect(find.byTooltip('Next frame').hitTestable(), findsOneWidget);
        await tester.drag(find.text('Tools'), const Offset(220, 0));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Effects').hitTestable());
        await tester.pumpAndSettle();
        // Portrait phones close panels via the strip's Back action.
        final closeTooltip =
            size.width >= 760 ? 'Close tools' : 'Back to tools';
        expect(find.byTooltip(closeTooltip).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip(closeTooltip));
        await tester.pumpAndSettle();
        if (size.height >= 500) {
          await tester.drag(find.text('Add media'), const Offset(-220, 0));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('All editor tools'));
          await tester.pumpAndSettle();
          expect(find.text('Media').hitTestable(), findsOneWidget);
          await tester.tap(find.text('Media'));
          await tester.pumpAndSettle();
          expect(find.byTooltip(closeTooltip).hitTestable(), findsOneWidget);
          await tester.tap(find.byTooltip(closeTooltip));
          await tester.pumpAndSettle();
        }
      }
      // Opt-in snapshots are design review artifacts, not portable pixel baselines.
      if (size.width != 440 &&
          size.width != 320 &&
          const bool.fromEnvironment('CAPTURE_UI')) {
        await expectLater(
          find.byType(EditorScreen),
          matchesGoldenFile(
            'review/editor-${size.width.toInt()}x${size.height.toInt()}.png',
          ),
        );
      }
      await tester.tap(export);
      await tester.pumpAndSettle();
      expect(find.text('Exporting visual'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('mobile timeline selects and exposes real clip commands',
      (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const project = ProjectModel(
      id: 'clip-project',
      name: 'Day at the coast',
      createdAt: 0,
      updatedAt: 0,
      width: 1920,
      height: 1080,
      fps: 30,
      durationMs: 4400,
      mediaAssets: [
        MediaAssetModel(
          id: 'asset',
          filePath: '/sample.mp4',
          fileName: 'Sample.mp4',
          mediaType: MediaType.video,
          durationMs: 6000,
        ),
        MediaAssetModel(
          id: 'replacement',
          filePath: '/replacement.png',
          fileName: 'Replacement.png',
          mediaType: MediaType.image,
        ),
      ],
      tracks: [
        TrackModel(
            id: 'video',
            name: 'Video',
            trackType: TrackType.video,
            clips: [
              ClipModel(
                  id: 'clip', assetId: 'asset', startMs: 0, durationMs: 4400),
            ]),
      ],
    );
    late _Editor editor;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentProjectProvider.overrideWithValue(project),
          editorProvider
              .overrideWith((ref) => editor = _Editor(ref, duration: 4400)),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const EditorScreen(projectId: 'clip-project'),
        ),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('Add media').hitTestable(), findsOneWidget);
    expect(find.byTooltip('Split video at playhead').hitTestable(), findsOneWidget);
    expect(find.byTooltip('Add overlay at playhead').hitTestable(), findsOneWidget);
    await tester.tapAt(tester.getCenter(find.text('Sample.mp4')));
    await tester.pump();
    expect(editor.selectedClip, 'clip');
    expect(editor.timeMs, inInclusiveRange(1, 4399));
    // The clip dock keeps Delete visible while the tool list scrolls.
    for (final tooltip in [
      'Split at playhead',
      'Trim',
      'Looks, transitions, FX and the effect stack',
      'Delete clip',
    ]) {
      final target = tester.getSize(find.byTooltip(tooltip).hitTestable());
      expect(target.width, greaterThanOrEqualTo(48));
      expect(target.height, greaterThanOrEqualTo(48));
    }
    // Tools sits at the end of the scrollable strip.
    await tester.drag(find.text('Split'), const Offset(-160, 0));
    await tester.pumpAndSettle();
    final toolsTarget =
        tester.getSize(find.byTooltip('All editor tools').hitTestable());
    expect(toolsTarget.width, greaterThanOrEqualTo(48));
    expect(toolsTarget.height, greaterThanOrEqualTo(48));
    await tester.tap(find.byTooltip('All editor tools').hitTestable());
    await tester.pumpAndSettle();
    final tools = find.byKey(const ValueKey('all-tools-list'));
    expect(tools, findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Save project').hitTestable(),
      225,
      scrollable: find.descendant(of: tools, matching: find.byType(Scrollable)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Save project').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('Done').hitTestable());
    await tester.pumpAndSettle();
    // Restore the strip to its start so Split is visible again.
    await tester.drag(find.text('Tools'), const Offset(160, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Split at playhead').hitTestable());
    await tester.pump();
    expect(editor.actions.last, 'split');

    // Trim start/end stay one meaningful action away through the Trim menu.
    for (final (label, command) in [
      ('Trim start to playhead', 'trim-start'),
      ('Trim end to playhead', 'trim-end'),
    ]) {
      await tester.tap(find.byTooltip('Trim').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).hitTestable());
      await tester.pump();
      expect(editor.actions.last, command);
    }
    final handle = find.byTooltip('Drag to trim start');
    expect(handle.hitTestable(), findsOneWidget);
    await tester.timedDrag(
        handle, const Offset(60, 0), const Duration(milliseconds: 350));
    await tester.pump();
    expect(editor.actions.last, 'drag-trim-start');
    expect(editor.trimTimeMs, inInclusiveRange(1, 1000));
    await tester.tap(find.byTooltip('More clip actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Duplicate').hitTestable());
    await tester.pumpAndSettle();
    expect(editor.actions.last, 'duplicate');
    await tester.tap(find.byTooltip('More clip actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ripple delete').hitTestable());
    await tester.pumpAndSettle();
    expect(editor.actions.last, 'ripple-delete');
    await tester.tap(find.byTooltip('Trim').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Slip source').hitTestable());
    await tester.pumpAndSettle();
    expect(find.byTooltip('Next frame').hitTestable(), findsOneWidget);
    expect(find.byTooltip('Timeline zoom').hitTestable(), findsOneWidget);
    await tester.enterText(find.byType(TextField).hitTestable(), '1500');
    await tester.pump();
    await tester.tap(find.text('Apply slip').hitTestable());
    await tester.pumpAndSettle();
    expect(editor.actions.last, 'slip');
    expect(editor.trimTimeMs, 1500);
    await tester.tap(find.byTooltip('More clip actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Replace source').hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Choose from device'), findsOneWidget);
    await tester.tap(find.text('Replacement.png').hitTestable());
    await tester.pumpAndSettle();
    expect(editor.actions.last, 'replace:clip:replacement');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Deselect clip'));
    await tester.pump();
    expect(editor.selectedClip, isNull);
    expect(find.byTooltip('Add media').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}

class _Editor extends EditorNotifier {
  _Editor(super.ref, {int duration = 0}) {
    setDuration(duration);
  }
  final actions = <String>[];
  String? get selectedClip => state.selectedClipId;
  int get timeMs => state.currentTimeMs;
  int? trimTimeMs;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> splitAtPlayhead() async => actions.add('split');

  @override
  Future<void> trimSelectedInAtPlayhead() async => actions.add('trim-start');

  @override
  Future<void> trimSelectedOutAtPlayhead() async => actions.add('trim-end');

  @override
  Future<void> duplicateSelected() async => actions.add('duplicate');

  @override
  Future<void> rippleDeleteSelected() async => actions.add('ripple-delete');

  @override
  Future<bool> replaceClipSource(String clipId, String assetId) async {
    actions.add('replace:$clipId:$assetId');
    return true;
  }

  @override
  Future<bool> slipClip(String clipId, int sourceStartMs) async {
    trimTimeMs = sourceStartMs;
    actions.add('slip');
    return true;
  }

  @override
  Future<void> trimClipTo({
    required String clipId,
    required int timeMs,
    required bool trimStart,
  }) async {
    trimTimeMs = timeMs;
    actions.add(trimStart ? 'drag-trim-start' : 'drag-trim-end');
  }
}
