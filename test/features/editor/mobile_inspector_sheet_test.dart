import 'package:editors_pro/core/services/engine_service.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/presentation/editor_screen.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/widgets/inspector_panel.dart';
import 'package:editors_pro/features/editor/widgets/timeline_panel.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _project = ProjectModel(
  id: 'phone',
  name: 'Phone inspector',
  createdAt: 0,
  updatedAt: 0,
  width: 1920,
  height: 1080,
  fps: 30,
  tracks: [
    TrackModel(id: 'titles', name: 'Titles', trackType: TrackType.text, clips: [
      ClipModel(
        id: 'title',
        assetId: '__text__',
        startMs: 0,
        durationMs: 1000,
        properties: {
          'text_type': 'text_overlay',
          'content': 'Phone title persisted',
          'font_family': 'Inter-Bold',
          'font_size': 64.0,
          'color_hex': '#FF0000'
        },
      ),
    ])
  ],
);

void main() {
  testWidgets(
      'audio inspector reads saved ducking and refreshes after a toggle',
      (tester) async {
    final project = _project.copyWith(tracks: [
      const TrackModel(id: 'voice', name: 'Voice', trackType: TrackType.audio),
    ]);
    late _Editor editor;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        currentProjectProvider.overrideWithValue(project),
        editorProvider.overrideWith((ref) => editor = _Editor(
              ref,
              const EditorState(selectedTrackId: 'voice', showInspector: true),
            )),
      ],
      child: const MaterialApp(home: Scaffold(body: InspectorPanel())),
    ));
    await tester.pumpAndSettle();
    final control = find.byType(SwitchListTile);
    expect(tester.widget<SwitchListTile>(control).value, isTrue);
    expect(find.text('Background volume 25%'), findsOneWidget);

    await tester.tap(find.text('Duck other tracks'));
    await tester.pumpAndSettle();
    expect(editor.duckingTrack, 'voice');
    expect(editor.ducking, (enabled: false, level: 0.25));
    expect(tester.widget<SwitchListTile>(control).value, isFalse);
    expect(find.text('Background volume 25%'), findsNothing);

    await tester.tap(find.text('Duck other tracks'));
    await tester.pumpAndSettle();
    expect(editor.ducking, (enabled: true, level: 0.25));
    expect(find.text('Background volume 25%'), findsOneWidget);

    final slider = find.byKey(const ValueKey('ducking-level'));
    await tester.ensureVisible(slider);
    await tester.tapAt(tester.getCenter(slider));
    await tester.pumpAndSettle();
    expect(editor.ducking, (enabled: true, level: 0.5));
    expect(find.text('Background volume 50%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the inspector addresses audio edits to the selected clip',
      (tester) async {
    final project = _project.copyWith(
      mediaAssets: const [
        MediaAssetModel(
          id: 'piano',
          filePath: 'piano.wav',
          fileName: 'Piano.wav',
          mediaType: MediaType.audio,
        ),
      ],
      tracks: const [
        TrackModel(
            id: 'audio',
            name: 'Music',
            trackType: TrackType.audio,
            clips: [
              ClipModel(
                id: 'music',
                assetId: 'piano',
                startMs: 0,
                durationMs: 1000,
                volume: 0.6,
                muted: true,
              ),
            ]),
      ],
    );
    late _Editor editor;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        currentProjectProvider.overrideWithValue(project),
        editorProvider.overrideWith((ref) => editor = _Editor(
              ref,
              const EditorState(selectedClipId: 'music', showInspector: true),
            )),
      ],
      child: const MaterialApp(home: Scaffold(body: InspectorPanel())),
    ));
    await tester.pumpAndSettle();
    final label = find.text('Mute clip audio');
    final scrollable = find
        .descendant(
          of: find.byType(InspectorPanel),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(label, 180, scrollable: scrollable);
    expect(
        tester
            .widget<SwitchListTile>(
              find.ancestor(of: label, matching: find.byType(SwitchListTile)),
            )
            .value,
        isTrue);
    await tester.tap(label.hitTestable());
    expect(editor.changedAudioClip, 'music');
    expect(editor.changedMute, false);
    final slider = find.byKey(const ValueKey('clip-audio-volume'));
    // Scroll the slider fully into the viewport: ensureVisible only
    // brings its leading edge in, which can leave the centre (the tap
    // target below) below the fold as the section grows.
    await tester.scrollUntilVisible(slider, 120, scrollable: scrollable);
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(slider).value, 0.6);
    await tester.tapAt(tester.getCenter(slider));
    await tester.pumpAndSettle();
    expect(editor.changedVolume, 1.0);
    final pitchToggle = find.byKey(const ValueKey('clip-audio-pitch-lock'));
    await tester.scrollUntilVisible(pitchToggle, 120, scrollable: scrollable);
    await tester.pumpAndSettle();
    expect(
        tester.widget<SwitchListTile>(pitchToggle).value, isFalse);
    await tester.tap(find.text('Keep pitch when slowed').hitTestable());
    await tester.pumpAndSettle();
    expect(editor.changedPitchLock, true);
    expect(tester.takeException(), isNull);
  });

  for (final selection in ['text', 'track', 'empty']) {
    testWidgets(
        'phone inspector dock scrolls $selection properties alongside the timeline',
        (tester) async {
      EngineService.instance.dispose();
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late _Editor editor;
      await tester.pumpWidget(ProviderScope(overrides: [
        currentProjectProvider.overrideWithValue(_project),
        editorProvider.overrideWith((ref) => editor = _Editor(
            ref,
            EditorState(
              selectedClipId: selection == 'text' ? 'title' : null,
              selectedTrackId: selection == 'track' ? 'titles' : null,
              showInspector: selection != 'empty',
            ))),
      ], child: const MaterialApp(home: EditorScreen(projectId: 'phone'))));
      await tester.pump();
      if (selection == 'text') {
        await tester.tap(find.bySemanticsLabel('More clip actions'));
      } else {
        // Tools sits at the end of the scrollable bottom strip.
        await tester.drag(find.text('Add media'), const Offset(-160, 0));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('All editor tools').hitTestable());
        await tester.pumpAndSettle();
      }
      await tester.pumpAndSettle();
      await tester.tap(find.text('Inspector').hitTestable());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(TimelinePanel), findsOneWidget);
      expect(find.byTooltip('Timeline zoom').hitTestable(), findsOneWidget);
      final panel = find.byType(InspectorPanel);
      expect(panel, findsOneWidget);
      final scrollable =
          find.descendant(of: panel, matching: find.byType(Scrollable)).first;
      if (selection == 'text') {
        final content = find.byKey(const ValueKey('text-content'));
        await tester.scrollUntilVisible(content, 220, scrollable: scrollable);
        expect(tester.widget<TextField>(content).controller!.text,
            'Phone title persisted');
        expect(
            tester
                .widget<Slider>(find.byKey(const ValueKey('text-Size')))
                .value,
            64);
        final blue = find.byKey(const ValueKey('text-color-#0000FF'));
        await tester.scrollUntilVisible(blue, 100, scrollable: scrollable);
        // The dock is shorter than the inspector's content, so scrollUntilVisible
        // alone can leave the swatch built but below the phone viewport.
        await tester.ensureVisible(blue);
        await tester.pumpAndSettle();
        await tester.tap(blue);
        await tester.pump();
        expect(editor.savedColor, '#0000FF');
        expect(editor.savedContent, 'Phone title persisted');
        expect(editor.savedSize, 64);
      } else if (selection == 'track') {
        expect(find.text('Track Inspector'), findsOneWidget);
        await tester.scrollUntilVisible(find.text('VOLUME'), 100,
            scrollable: scrollable);
      } else {
        expect(find.text('Select a clip'), findsOneWidget);
        await tester.scrollUntilVisible(find.text('GPU ACCELERATION'), 100,
            scrollable: scrollable);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

class _Editor extends EditorNotifier {
  _Editor(super.ref, EditorState initial) {
    state = initial;
  }
  String? savedColor;
  String? savedContent;
  double? savedSize;
  String? changedAudioClip;
  double? changedVolume;
  bool? changedMute;
  bool? changedPitchLock;

  @override
  Future<void> setClipAudio(
    String clipId, {
    double? volume,
    bool? muted,
    bool? pitchLock,
  }) async {
    changedAudioClip = clipId;
    changedVolume = volume ?? changedVolume;
    changedMute = muted ?? changedMute;
    changedPitchLock = pitchLock ?? changedPitchLock;
  }

  String? duckingTrack;
  ({bool enabled, double level}) ducking = (enabled: true, level: 0.25);

  @override
  Future<({bool enabled, double level})> getDucking(String trackId) async =>
      ducking;

  @override
  Future<void> setDucking(
    String trackId, {
    required bool enabled,
    double duckLevel = 0.3,
  }) async {
    duckingTrack = trackId;
    ducking = (enabled: enabled, level: duckLevel);
  }

  @override
  Future<void> initialize() async {}
  @override
  Future<bool> updateTextOverlay({
    required String clipId,
    String? content,
    String? fontFamily,
    double? fontSize,
    String? colorHex,
    double? positionX,
    double? positionY,
    Map<String, dynamic>? styleExtras,
  }) async {
    // The overlay update is a partial patch: omitted fields keep their value,
    // so the fake must not clear what an earlier call saved.
    savedColor = colorHex ?? savedColor;
    savedContent = content ?? savedContent;
    savedSize = fontSize ?? savedSize;
    return true;
  }
}
