import 'dart:ui' as ui;

import 'package:editors_pro/core/services/gallery_picker.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/widgets/transition_picker.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/src/rust/api/bridge_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

void main() {
  test('Gallery cancellation does not open another picker', () async {
    expect(
        await pickGallery(
            gallery: () async => [],
            documents: () async => fail('unexpected fallback')),
        isEmpty);
  });
  test('Gallery failure falls back to mixed media in selection order',
      () async {
    final files = [XFile('shot.mp4'), XFile('still.jpg')];
    expect(
        await pickGallery(
            gallery: () async =>
                throw PlatformException(code: 'no_available_camera'),
            documents: () async => files),
        files);
  });
  test('Only touching and unlocked video edges can take a transition', () {
    const a =
        ClipModel(id: 'a', assetId: 'video', startMs: 0, durationMs: 1000);
    const b =
        ClipModel(id: 'b', assetId: 'video', startMs: 1000, durationMs: 1000);
    const track = TrackModel(
        id: 'v', name: 'Video', trackType: TrackType.video, clips: [a, b]);
    expect(transitionEdges(track, a), (before: false, after: true, hint: null));
    expect(transitionEdges(track, b), (before: true, after: false, hint: null));
    for (final invalid in [
      track.copyWith(locked: true),
      track.copyWith(clips: [a]),
      track.copyWith(clips: [a, b.copyWith(startMs: 1001)]),
      track.copyWith(clips: [a, b.copyWith(locked: true)])
    ]) {
      expect(transitionEdges(invalid, a).hint, isNotNull);
      expect(transitionEdges(invalid, a).after, isFalse);
    }
  });

  testWidgets('picker lists every catalogued type with a_painting diagram',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    const a =
        ClipModel(id: 'a', assetId: 'video', startMs: 0, durationMs: 1000);
    const b = ClipModel(
        id: 'b', assetId: 'video', startMs: 1000, durationMs: 1000);
    const project = ProjectModel(
      id: 'p',
      name: 'P',
      createdAt: 0,
      updatedAt: 0,
      width: 1920,
      height: 1080,
      fps: 30,
      tracks: [
        TrackModel(
            id: 'v',
            name: 'Video',
            trackType: TrackType.video,
            clips: [a, b])
      ],
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [
        editorProvider.overrideWith((ref) => _CatalogEditorNotifier(ref)),
        currentProjectProvider.overrideWithValue(project),
      ],
      child: const MaterialApp(
        home: Scaffold(body: TransitionPicker(closeOnApply: false)),
      ),
    ));
    // Not pumpAndSettle: the picker's loading indicator is indeterminate
    // until the catalog future lands, and we only need a few frames.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();

    for (final (name, _) in _catalogEntries) {
      expect(find.text(name), findsOneWidget, reason: name);
    }

    final diagrams = tester
        .widgetList<CustomPaint>(find.byWidgetPredicate(
            (widget) => widget is CustomPaint && widget.size == const Size(54, 32)))
        .toList();
    expect(diagrams.length, _catalogEntries.length,
        reason: 'every catalogued type needs its diagram tile');

    // Picture rasterisation (toImage) deadlocks inside the fake-async
    // test zone, so capture the painted pixels in runAsync.
    final painted = await tester.runAsync(() async {
      final results = <(String, double, double, double)>[];
      for (final diagram in diagrams) {
        final dynamic painter = diagram.painter;
        final kind = painter.kind as String;
        final recorder = ui.PictureRecorder();
        painter.paint(Canvas(recorder), const Size(54, 32));
        final image = await recorder.endRecording().toImage(54, 32);
        final bytes =
            (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
                .buffer
                .asUint8List();
        image.dispose();
        var light = 0, black = 0, white = 0;
        final total = bytes.length ~/ 4;
        for (var i = 0; i < bytes.length; i += 4) {
          final r = bytes[i], g = bytes[i + 1], b = bytes[i + 2];
          if (r + g + b > 600) light++;
          if (r < 10 && g < 10 && b < 10) black++;
          if (r > 250 && g > 250 && b > 250) white++;
        }
        results.add((kind, light / total, black / total, white / total));
      }
      return results;
    });
    expect(painted, hasLength(_catalogEntries.length));
    for (final (kind, light, black, white) in painted!) {
      if (kind == 'dip_black') {
        expect(black, greaterThan(.9), reason: kind);
      } else if (kind == 'dip_white') {
        expect(white, greaterThan(.9), reason: kind);
      } else {
        // A missing mask branch paints only the grey outgoing fill.
        expect(light, greaterThan(.05),
            reason: '$kind diagram must paint an incoming region');
      }
    }
  });
}

/// The full engine catalog (all transition types except Cut, which the
/// engine filters out of the catalog) as (display name, icon id).
const _catalogEntries = <(String, String)>[
  ('Fade', 'fade'),
  ('Dissolve', 'dissolve'),
  ('Wipe Left', 'wipe_left'),
  ('Wipe Right', 'wipe_right'),
  ('Wipe Up', 'wipe_up'),
  ('Wipe Down', 'wipe_down'),
  ('Slide Left', 'slide_left'),
  ('Slide Right', 'slide_right'),
  ('Zoom In', 'zoom_in'),
  ('Zoom Out', 'zoom_out'),
  ('Spin', 'spin'),
  ('Spin Reverse', 'spin_reverse'),
  ('Split Close', 'split_close'),
  ('Split Open', 'split_open'),
  ('Mosaic', 'mosaic'),
  ('Dip White', 'dip_white'),
  ('Dip Black', 'dip_black'),
  ('Cover Down', 'cover_down'),
  ('Cover Up', 'cover_up'),
  ('Cover Right', 'cover_right'),
  ('Cover Left', 'cover_left'),
  ('Slide Down', 'slide_down'),
  ('Slide Up', 'slide_up'),
  ('Circle Wipe', 'circle_wipe'),
  ('Diagonal Wipe', 'diagonal_wipe'),
  ('Clock Wipe', 'clock_wipe'),
  ('Barn Doors', 'barn_doors'),
  ('Letterbox', 'letterbox'),
  ('Diamond', 'diamond'),
  ('Blinds', 'blinds'),
  ('Checkerboard', 'checkerboard'),
  ('Cross Iris', 'cross_iris'),
];

class _CatalogEditorNotifier extends EditorNotifier {
  _CatalogEditorNotifier(super.ref) {
    state = const EditorState(
      selectedClipId: 'a',
      durationMs: 2000,
      currentTimeMs: 0,
    );
  }

  @override
  Future<List<TransitionTypeInfo>> getTransitionCatalog() async => [
        for (final (name, icon) in _catalogEntries)
          TransitionTypeInfo(
            name: name.replaceAll(' ', ''),
            displayName: name,
            category: 'Basic',
            icon: icon,
          ),
      ];
}
