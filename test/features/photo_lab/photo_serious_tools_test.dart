import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:editors_pro/features/onboarding/providers/onboarding_provider.dart';
import 'package:editors_pro/features/photo_lab/data/photo_project_repository.dart';
import 'package:editors_pro/features/photo_lab/data/photo_recipe.dart';
import 'package:editors_pro/features/photo_lab/data/photo_render_service.dart';
import 'package:editors_pro/features/photo_lab/presentation/photo_editor_screen.dart';
import 'package:editors_pro/features/photo_lab/presentation/photo_lab_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('serious tools in PhotoRecipe', () {
    const full = PhotoRecipe(
      fineRotate: 12.5,
      perspectiveVertical: 0.4,
      perspectiveHorizontal: -0.3,
      temp: 0.35,
      tint: -0.2,
      sharpenAmount: 1.4,
      sharpenRadius: 0.8,
      sharpenThreshold: 0.25,
      luminanceNr: 0.6,
      colorNr: 0.45,
      monoEnabled: true,
      monoWeights: [0.5, -0.2, 0, 0.1, 0, -0.4],
      gradingShadows: [0.3, 0, -0.2],
      gradingMidtones: [0, 0.15, 0],
      gradingHighlights: [0, 0, 0.5],
      masks: [
        PhotoMask(
          shape: PhotoMaskShape.brush,
          size: 0.06,
          feather: 0.4,
          exposure: 0.8,
          strokes: [
            PhotoBrushStroke(points: [
              PhotoBrushPoint(0.2, 0.3),
              PhotoBrushPoint(0.4, 0.35),
            ]),
            PhotoBrushStroke(erase: true, points: [
              PhotoBrushPoint(0.3, 0.33),
            ]),
          ],
        ),
      ],
    );

    test('non-neutral serious-tool values round-trip exactly', () {
      final json = full.toJson();
      for (final key in [
        'fine_rotate',
        'perspective_vertical',
        'perspective_horizontal',
        'temp',
        'tint',
        'sharpen_amount',
        'sharpen_radius',
        'sharpen_threshold',
        'luminance_nr',
        'color_nr',
        'mono_enabled',
        'mono_weights',
        'grading',
        'masks',
      ]) {
        expect(json, contains(key), reason: key);
      }
      final reopened = PhotoRecipe.fromJson(json);
      expect(reopened.toJson(), json);
      expect(reopened.fineRotate, 12.5);
      expect(reopened.monoWeights, full.monoWeights);
      expect(reopened.gradingHighlights, full.gradingHighlights);
      final brush = reopened.masks.single;
      expect(brush.shape, PhotoMaskShape.brush);
      expect(brush.strokes, hasLength(2));
      expect(brush.strokes[1].erase, isTrue);
      expect(brush.strokes[0].points[1], const PhotoBrushPoint(0.4, 0.35));
      expect(reopened.isValid, isTrue);
    });

    test('neutral serious-tool values are omitted and legacy defaults load',
        () {
      final json = const PhotoRecipe().toJson();
      for (final key in [
        'fine_rotate',
        'perspective_vertical',
        'perspective_horizontal',
        'temp',
        'tint',
        'sharpen_amount',
        'sharpen_radius',
        'sharpen_threshold',
        'luminance_nr',
        'color_nr',
        'mono_enabled',
        'mono_weights',
        'grading',
      ]) {
        expect(json.containsKey(key), isFalse, reason: key);
      }
      final reopened = PhotoRecipe.fromJson(json);
      expect(reopened.fineRotate, 0);
      expect(reopened.temp, 0);
      expect(reopened.sharpenAmount, 0);
      expect(reopened.monoEnabled, isFalse);
      expect(reopened.monoWeights, [0, 0, 0, 0, 0, 0]);
      expect(reopened.gradingMidtones, [0, 0, 0]);
      // Legacy brush-free masks still load with no strokes.
      final legacyMask = PhotoMask.fromJson(
          const PhotoMask(shape: PhotoMaskShape.radial).toJson());
      expect(legacyMask.strokes, isEmpty);
    });

    test('invalid serious-tool values are rejected', () {
      final base = const PhotoRecipe().toJson();
      for (final invalid in [
        {...base, 'fine_rotate': 90},
        {...base, 'perspective_vertical': 1.5},
        {...base, 'temp': 2},
        {...base, 'tint': double.nan},
        {...base, 'sharpen_amount': 3},
        {...base, 'sharpen_radius': -1},
        {...base, 'luminance_nr': 1.2},
        {...base, 'mono_enabled': 'yes'},
        {...base, 'mono_weights': [0, 0]},
        {...base, 'mono_weights': [2, 0, 0, 0, 0, 0]},
        {...base, 'grading': {'bogus': [0, 0, 0]}},
        {...base, 'grading': {'shadows': [0, 0]}},
        {...base, 'grading': {'shadows': [0, 0, 9]}},
        {
          ...base,
          'masks': [
            {
              ...const PhotoMask(shape: PhotoMaskShape.brush, size: 0.06)
                  .toJson(),
              'strokes': [
                {
                  'points': [
                    [1.5, 0.5]
                  ]
                }
              ],
            }
          ],
        },
        {
          ...base,
          'masks': [
            {
              ...const PhotoMask(shape: PhotoMaskShape.brush, size: 0.06)
                  .toJson(),
              'strokes': [
                {
                  'points': List.filled(201, [0.5, 0.5]),
                }
              ],
            }
          ],
        },
      ]) {
        expect(() => PhotoRecipe.fromJson(invalid), throwsFormatException);
      }
      expect(const PhotoRecipe(fineRotate: 90).isValid, isFalse);
      expect(const PhotoRecipe(sharpenAmount: 3).isValid, isFalse);
    });

    test('syncAdjustmentsFrom copies grade but keeps image geometry', () {
      const target = PhotoRecipe(
        crop: PhotoCrop(left: 0.1, top: 0.2, width: 0.8, height: 0.7),
        quarterTurns: 2,
        flipHorizontal: true,
        fineRotate: -5,
        perspectiveVertical: 0.2,
        masks: [PhotoMask(shape: PhotoMaskShape.radial)],
        cloneSpots: [
          PhotoCloneSpot(
              sourceX: 0.2, sourceY: 0.3, targetX: 0.4, targetY: 0.5, radius: 0.03),
        ],
      );
      final synced = target.syncAdjustmentsFrom(full);
      // Grade came from the source...
      expect(synced.exposure, full.exposure);
      expect(synced.temp, full.temp);
      expect(synced.sharpenAmount, full.sharpenAmount);
      expect(synced.monoEnabled, isTrue);
      expect(synced.gradingShadows, full.gradingShadows);
      expect(synced.curves, full.curves);
      // ...geometry and image-specific edits stayed with the target.
      expect(synced.crop.toJson(), target.crop.toJson());
      expect(synced.quarterTurns, 2);
      expect(synced.flipHorizontal, isTrue);
      expect(synced.fineRotate, -5);
      expect(synced.perspectiveVertical, 0.2);
      expect(synced.masks, target.masks);
      expect(synced.cloneSpots, target.cloneSpots);
    });
  });

  test('repository sync applies adjustments to latest saved recipes', () async {
    final directory =
        await Directory.systemTemp.createTemp('editors-pro-photo-sync-');
    addTearDown(() => directory.delete(recursive: true));
    final repository =
        PhotoProjectRepository(supportDirectory: () async => directory);
    Future<PhotoProject> create(String name) => repository.create(
          fileName: '$name.png',
          source: Stream.value([8, 6, 7]),
          probe: (_) async =>
              const PhotoProbeResult(width: 1200, height: 1600),
        );
    final source = await create('Source');
    final target = await create('Target');
    const sourceRecipe = PhotoRecipe(
      exposure: 0.9,
      temp: 0.4,
      sharpenAmount: 1.1,
      monoEnabled: true,
      crop: PhotoCrop(left: 0.1, width: 0.8),
      masks: [PhotoMask(shape: PhotoMaskShape.radial)],
    );
    await repository.save(source.id, sourceRecipe);
    const targetRecipe = PhotoRecipe(
      crop: PhotoCrop(top: 0.2, height: 0.6),
      quarterTurns: 1,
    );
    await repository.save(target.id, targetRecipe);

    final progress = <(int, int)>[];
    const missing = '00000000-0000-0000-0000-000000000000';
    final failed = await repository.applySyncedAdjustments(
      [target.id, missing],
      sourceRecipe,
      onProgress: (done, total) => progress.add((done, total)),
    );
    expect(failed, {missing});
    expect(progress, [(1, 2), (2, 2)]);
    final reopened = (await repository.open(target.id)).recipe;
    expect(reopened.exposure, 0.9);
    expect(reopened.temp, 0.4);
    expect(reopened.sharpenAmount, 1.1);
    expect(reopened.monoEnabled, isTrue);
    // Image-specific state is the target's own.
    expect(reopened.crop.toJson(), targetRecipe.crop.toJson());
    expect(reopened.quarterTurns, 1);
    expect(reopened.masks, isEmpty);
  });

  testWidgets('brush stroke, straighten and detail sliders reach the recipe',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repository = _Projects();
    final renderer = _Render();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        photoProjectsProvider.overrideWithValue(repository),
        photoRendererProvider.overrideWithValue(renderer),
      ],
      child: const MaterialApp(home: PhotoEditorScreen(id: 'test')),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();

    Slider sliderFor(String label) => tester.widget<Slider>(find.descendant(
          of: find.byWidgetPredicate(
            (widget) =>
                widget is Semantics && widget.properties.label == label,
          ),
          matching: find.byType(Slider),
        ));

    // Straighten slider in the Crop panel writes fineRotate.
    await tester.tap(find.text('Crop').hitTestable());
    await tester.pumpAndSettle();
    final straighten = sliderFor('Straighten');
    straighten.onChangeStart!(straighten.value);
    straighten.onChanged!(10);
    straighten.onChangeEnd!(10);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe?.fineRotate, 10);

    // Detail sliders in Adjust write sharpen/NR fields.
    await tester.tap(find.text('Adjust').hitTestable());
    await tester.pumpAndSettle();
    // One active tool at a time: Detail holds the sharpen/NR sliders.
    await tester.tap(find.text('Detail').hitTestable());
    await tester.pumpAndSettle();
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.text('Sharpen'), 60,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    final sharpen = sliderFor('Sharpen');
    sharpen.onChangeStart!(sharpen.value);
    sharpen.onChanged!(1.2);
    sharpen.onChangeEnd!(1.2);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe?.sharpenAmount, 1.2);
    expect(renderer.previewedRecipe?.fineRotate, 10);

    // Brush: add a brush mask, paint a stroke across the photo, and
    // the stroke points land in the previewed recipe.
    await tester.tap(find.text('Masks').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add brush').hitTestable());
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe?.masks.single.shape,
        PhotoMaskShape.brush);
    final photo = tester.getRect(find.bySemanticsLabel('Edited photo'));
    final start = photo.topLeft + Offset(photo.width * 0.25, photo.height * 0.5);
    final end = photo.topLeft + Offset(photo.width * 0.75, photo.height * 0.5);
    await tester.dragFrom(start, end - start);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    final brush = renderer.previewedRecipe?.masks.single;
    expect(brush, isNotNull);
    expect(brush!.strokes, hasLength(1));
    expect(brush.strokes.single.erase, isFalse);
    expect(brush.strokes.single.points.length, greaterThan(2));
    expect(brush.strokes.single.points.first.x, closeTo(0.25, 0.06));
    expect(brush.strokes.single.points.last.x, closeTo(0.75, 0.06));
    expect(brush.isValid, isTrue);

    // Undo-stroke removes the painted stroke from the recipe.
    await tester.scrollUntilVisible(find.text('Undo brush stroke'), 60,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo brush stroke').hitTestable());
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe?.masks.single.strokes, isEmpty);

    // Erase mode: the next committed stroke is an erase stroke.
    await tester.scrollUntilVisible(find.byType(Switch), 60,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    final photoAgain = tester.getRect(find.bySemanticsLabel('Edited photo'));
    final eraseStart =
        photoAgain.topLeft + Offset(photoAgain.width * 0.4, photoAgain.height * 0.4);
    await tester.dragFrom(eraseStart, const Offset(30, 10));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    final erased = renderer.previewedRecipe?.masks.single;
    expect(erased?.strokes, hasLength(1));
    expect(erased?.strokes.single.erase, isTrue);

    // Save/reopen round-trip keeps the fine-rotate and sharpen values.
    await tester.tap(find.byTooltip('Save photo project'));
    await tester.pumpAndSettle();
    final reopened = PhotoRecipe.fromJson(repository.saved!.toJson());
    expect(reopened.fineRotate, 10);
    expect(reopened.sharpenAmount, 1.2);
    expect(reopened.masks.single.strokes.single.erase, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('batch sync offers sources and applies to selected projects',
      (tester) async {
    final repository = _SyncProjects();
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(ProviderScope(
      overrides: [
        photoProjectsProvider.overrideWithValue(repository),
      ],
      child: const MaterialApp(home: PhotoLabScreen()),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Select photos for batch editing'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Target'));
    await tester.pumpAndSettle();
    await tester.tap(
        find.widgetWithText(FloatingActionButton, 'Sync adjustments'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.descendant(
      of: find.byType(BottomSheet),
      matching: find.text('Source'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(repository.synced, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'Sync adjustments'));
    await tester.pumpAndSettle();
    expect(repository.synced, {'22222222-2222-2222-2222-222222222222'});
    expect(repository.sourceRecipe?.exposure, 0.9);
    expect(find.text('Adjustments synced to 1 photo.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _Projects extends PhotoProjectRepository {
  PhotoRecipe? saved;

  @override
  Future<PhotoProject> open(String id) async => PhotoProject(
        id: id,
        name: 'An original',
        sourcePath: '/photo.png',
        width: 1200,
        height: 1600,
        updatedAt: 1,
        recipe: const PhotoRecipe(),
      );

  @override
  Future<void> save(String id, PhotoRecipe recipe) async => saved = recipe;
}

class _Render extends PhotoRenderService {
  PhotoRecipe? previewedRecipe;
  PhotoRecipe? exportedRecipe;

  @override
  Future<Uint8List> preview(PhotoProject project, PhotoRecipe recipe) async {
    previewedRecipe = recipe;
    return base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGNgAAIAAAUAAaX4'
      'hQAAAAAASUVORK5CYII=',
    );
  }

  @override
  Future<(int, int)> export(PhotoProject project, PhotoRecipe recipe,
      PhotoExportFormat format) async {
    exportedRecipe = recipe;
    return (1200, 1200);
  }
}

class _SyncProjects extends PhotoProjectRepository {
  Set<String> synced = {};
  PhotoRecipe? sourceRecipe;

  static const _projects = [
    PhotoProject(
      id: '11111111-1111-1111-1111-111111111111',
      name: 'Source',
      sourcePath: 'source.png',
      width: 1200,
      height: 1600,
      updatedAt: 2,
      recipe: PhotoRecipe(exposure: 0.9),
    ),
    PhotoProject(
      id: '22222222-2222-2222-2222-222222222222',
      name: 'Target',
      sourcePath: 'target.png',
      width: 1200,
      height: 1600,
      updatedAt: 1,
      recipe: PhotoRecipe(),
    ),
  ];

  @override
  Future<List<PhotoProject>> list() async => _projects;

  @override
  Future<Set<String>> applySyncedAdjustments(
    Iterable<String> projectIds,
    PhotoRecipe source, {
    void Function(int done, int total)? onProgress,
  }) async {
    synced = projectIds.toSet();
    sourceRecipe = source;
    onProgress?.call(1, synced.length);
    return {};
  }
}
