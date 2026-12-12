import 'dart:convert';
import 'dart:typed_data';

import 'package:editors_pro/features/onboarding/providers/onboarding_provider.dart';
import 'package:editors_pro/features/photo_lab/data/photo_project_repository.dart';
import 'package:editors_pro/features/photo_lab/data/photo_recipe.dart';
import 'package:editors_pro/features/photo_lab/data/photo_render_service.dart';
import 'package:editors_pro/features/photo_lab/presentation/photo_editor_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('tone controls in PhotoRecipe', () {
    const toned = PhotoRecipe(
      highlights: 0.6,
      shadows: -0.4,
      whites: 0.25,
      blacks: -0.75,
      vibrance: 0.8,
      clarity: 0.3,
      texture: -0.2,
      vignette: 0.55,
      grain: 0.35,
    );

    test('non-neutral tone values round-trip through recipe JSON', () {
      final json = toned.toJson();
      for (final name in PhotoToneControls.names) {
        expect(json, contains(name), reason: name);
      }
      final reopened = PhotoRecipe.fromJson(json);
      expect(PhotoToneControls.capture(reopened),
          PhotoToneControls.capture(toned));
      expect(reopened.isValid, isTrue);
      final copied = reopened.copyWith(shadows: 0.1, grain: 0);
      expect(copied.shadows, 0.1);
      expect(copied.grain, 0);
      expect(copied.highlights, toned.highlights);
    });

    test('neutral tone values are omitted and legacy recipes load at 0', () {
      final json = const PhotoRecipe().toJson();
      for (final name in PhotoToneControls.names) {
        expect(json.containsKey(name), isFalse, reason: name);
      }
      final reopened = PhotoRecipe.fromJson(json);
      expect(PhotoToneControls.capture(reopened).isNeutral, isTrue);
      expect(reopened.grain, 0);
    });

    test('invalid tone values are rejected', () {
      final base = const PhotoRecipe().toJson();
      for (final invalid in [
        {...base, 'highlights': 1.5},
        {...base, 'clarity': -2},
        {...base, 'vignette': double.nan},
        {...base, 'grain': -0.1},
        {...base, 'grain': 1.1},
        {...base, 'vibrance': 'high'},
      ]) {
        expect(() => PhotoRecipe.fromJson(invalid), throwsFormatException);
      }
      expect(const PhotoRecipe(highlights: 2).isValid, isFalse);
      expect(const PhotoRecipe(grain: -0.5).isValid, isFalse);
      expect(() => PhotoToneControls.fromJson({'bogus': 1}),
          throwsFormatException);
      expect(() => PhotoToneControls.fromJson({'grain': 2}),
          throwsFormatException);
    });
  });

  testWidgets('tone sliders reach preview, save, export and undo',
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
    Slider sliderFor(String label) => tester.widget<Slider>(find.descendant(
          of: find
              .ancestor(of: find.text(label), matching: find.byType(Column))
              .first,
          matching: find.byType(Slider),
        ));
    Future<void> drag(String label, double value) async {
      await tester.scrollUntilVisible(find.text(label), 40,
          scrollable: scrollable);
      await tester.pumpAndSettle();
      final slider = sliderFor(label);
      slider.onChangeStart!(slider.value);
      slider.onChanged!(value);
      slider.onChangeEnd!(value);
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
    }

    await drag('Highlights', 0.6);
    expect(renderer.previewedRecipe?.highlights, 0.6);
    await drag('Grain', 0.5);
    expect(renderer.previewedRecipe?.grain, 0.5);
    expect(renderer.previewedRecipe?.highlights, 0.6);

    await tester.tap(find.byTooltip('Save photo project'));
    await tester.pumpAndSettle();
    expect(repository.saved?.highlights, 0.6);
    expect(repository.saved?.grain, 0.5);
    final reopened = PhotoRecipe.fromJson(repository.saved!.toJson());
    expect(reopened.highlights, 0.6);
    expect(reopened.grain, 0.5);

    await tester.tap(find.byTooltip('Export photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save PNG to Gallery'));
    await tester.pumpAndSettle();
    expect(renderer.exportedRecipe?.highlights, 0.6);
    expect(renderer.exportedRecipe?.grain, 0.5);

    // One undo returns the Grain gesture, leaving Highlights intact.
    await tester.tap(find.byTooltip('Undo photo edit'));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe?.grain, 0);
    expect(renderer.previewedRecipe?.highlights, 0.6);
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
  Future<(int, int)> export(PhotoProject project, PhotoRecipe recipe,
      PhotoExportFormat format) async {
    exportedRecipe = recipe;
    return (1200, 1200);
  }
}
