import 'dart:convert';
import 'dart:typed_data';

import 'package:editors_pro/features/onboarding/providers/onboarding_provider.dart';
import 'package:editors_pro/features/photo_lab/data/photo_project_repository.dart';
import 'package:editors_pro/features/photo_lab/data/photo_recipe.dart';
import 'package:editors_pro/features/photo_lab/data/photo_render_service.dart';
import 'package:editors_pro/features/photo_lab/presentation/photo_curve_editor.dart';
import 'package:editors_pro/features/photo_lab/presentation/photo_editor_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('PhotoCurves / PhotoHsl model', () {
    test('round-trip through recipe JSON', () {
      const recipe = PhotoRecipe(
        curves: PhotoCurves(
          master: [
            PhotoCurvePoint(0, 0),
            PhotoCurvePoint(0.5, 0.25),
            PhotoCurvePoint(1, 1),
          ],
          red: [
            PhotoCurvePoint(0, 0.1),
            PhotoCurvePoint(1, 0.9),
          ],
        ),
        hsl: PhotoHsl(
          hue: [60, 0, 0, 0, 0, 0, 0, 0],
          saturation: [0, 0, 0, 0, 0, -0.5, 0, 0],
          luminance: [0, 0, 0, 0.25, 0, 0, 0, 0],
        ),
      );
      final reopened = PhotoRecipe.fromJson(recipe.toJson());
      expect(reopened.curves.master, recipe.curves.master);
      expect(reopened.curves.red, recipe.curves.red);
      expect(reopened.curves.green, straightCurve);
      expect(reopened.hsl.hue, recipe.hsl.hue);
      expect(reopened.hsl.saturation, recipe.hsl.saturation);
      expect(reopened.hsl.luminance, recipe.hsl.luminance);
      expect(reopened.isValid, isTrue);
    });

    test('legacy recipes without curves/hsl get identity defaults', () {
      final legacy = const PhotoRecipe().toJson();
      expect(legacy.containsKey('curves'), isFalse);
      expect(legacy.containsKey('hsl'), isFalse);
      final reopened = PhotoRecipe.fromJson(legacy);
      expect(reopened.curves.isIdentity, isTrue);
      expect(reopened.hsl.isNeutral, isTrue);
    });

    test('invalid curve and HSL data is rejected', () {
      final base = const PhotoRecipe().toJson();
      expect(
        () => PhotoRecipe.fromJson({
          ...base,
          'curves': {
            'master': [
              [0, 0],
              [0.7, 0.5],
              [0.4, 0.8],
              [1, 1],
            ],
          },
        }),
        throwsFormatException,
      );
      expect(
        () => PhotoRecipe.fromJson({
          ...base,
          'curves': {
            'red': [
              [0, 0],
              [0.5, 0.9],
            ],
          },
        }),
        throwsFormatException,
      );
      expect(
        () => PhotoRecipe.fromJson({
          ...base,
          'hsl': {
            'hue': [0, 0, 0, 0, 0, 0, 0],
          },
        }),
        throwsFormatException,
      );
      expect(
        () => PhotoRecipe.fromJson({
          ...base,
          'hsl': {
            'hue': [200, 0, 0, 0, 0, 0, 0, 0],
          },
        }),
        throwsFormatException,
      );
    });

    test('curve evaluation is identity for a straight line and passes '
        'through control points', () {
      expect(evaluatePhotoCurve(straightCurve, 0.37), closeTo(0.37, 0.001));
      const points = [
        PhotoCurvePoint(0, 0),
        PhotoCurvePoint(0.5, 0.25),
        PhotoCurvePoint(1, 1),
      ];
      expect(evaluatePhotoCurve(points, 0.5), closeTo(0.25, 0.001));
      expect(evaluatePhotoCurve(points, 0), 0);
      expect(evaluatePhotoCurve(points, 1), 1);
    });
  });

  testWidgets('curves and HSL edits reach preview, save, export and undo',
      (tester) async {
    tester.view.physicalSize = const Size(720, 900);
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
    expect(find.bySemanticsLabel('Edited photo'), findsOneWidget);

    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.text('Curves'), 40,
        scrollable: scrollable);
    await tester.pumpAndSettle();

    // Add a point with the accessible button.
    final addPoint = find.text('Add point');
    await tester.scrollUntilVisible(addPoint, 40, scrollable: scrollable);
    await tester.pumpAndSettle();
    await tester.tap(addPoint.hitTestable());
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe?.curves.master, hasLength(3));

    // Dragging the graph moves the selected point horizontally.
    final before = renderer.previewedRecipe!.curves.master[1].x;
    await tester.scrollUntilVisible(find.byType(PhotoCurveEditor), -40,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    expect(find.byType(PhotoCurveEditor), findsOneWidget);
    final gesture = await tester.startGesture(
        tester.getCenter(find.byType(PhotoCurveEditor)));
    await tester.pump();
    await gesture.moveBy(const Offset(60, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(
        renderer.previewedRecipe!.curves.master[1].x, greaterThan(before));

    // HSL: shift the red band hue with its slider.
    await tester.scrollUntilVisible(find.text('Red hue'), 40,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    final hueSlider = tester.widget<Slider>(find.descendant(
      of: find
          .ancestor(
              of: find.text('Red hue'), matching: find.byType(Column))
          .first,
      matching: find.byType(Slider),
    ));
    hueSlider.onChangeStart!(0);
    hueSlider.onChanged!(60);
    hueSlider.onChangeEnd!(60);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe?.hsl.hue[0], 60);

    await tester.tap(find.byTooltip('Save photo project'));
    await tester.pumpAndSettle();
    expect(repository.saved?.curves.master, hasLength(3));
    expect(repository.saved?.hsl.hue[0], 60);
    final reopened = PhotoRecipe.fromJson(repository.saved!.toJson());
    expect(reopened.curves.master, repository.saved!.curves.master);
    expect(reopened.hsl.hue, repository.saved!.hsl.hue);

    await tester.tap(find.byTooltip('Export photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save PNG to Gallery'));
    await tester.pumpAndSettle();
    expect(renderer.exportedRecipe?.curves.master,
        repository.saved!.curves.master);
    expect(renderer.exportedRecipe?.hsl.hue, repository.saved!.hsl.hue);

    // One undo returns the HSL gesture, leaving the curve edit intact.
    await tester.tap(find.byTooltip('Undo photo edit'));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe?.hsl.isNeutral, isTrue);
    expect(renderer.previewedRecipe?.curves.master, hasLength(3));
    expect(tester.takeException(), isNull);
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
  Future<(int, int)> export(
      PhotoProject project, PhotoRecipe recipe, PhotoExportFormat format) async {
    exportedRecipe = recipe;
    return (1200, 1200);
  }
}
