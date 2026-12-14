import 'dart:convert';
import 'dart:typed_data';

import 'package:editors_pro/features/onboarding/providers/onboarding_provider.dart';
import 'package:editors_pro/features/photo_lab/data/photo_project_repository.dart';
import 'package:editors_pro/features/photo_lab/data/photo_look_store.dart';
import 'package:editors_pro/features/photo_lab/data/photo_recipe.dart';
import 'package:editors_pro/features/photo_lab/data/photo_render_service.dart';
import 'package:editors_pro/features/photo_lab/presentation/photo_editor_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final size in [const Size(360, 640), const Size(720, 360)]) {
    testWidgets('PhotoLab keeps the preview beside working tools at $size',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _Projects();
      final renderer = _Render();
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final presets = PhotoLookStore(prefs);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          photoProjectsProvider.overrideWithValue(repository),
          photoRendererProvider.overrideWithValue(renderer),
          photoLookStoreProvider.overrideWithValue(presets),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: const PhotoEditorScreen(id: 'test'),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Edited photo'), findsOneWidget);
      final exposure = tester.widget<Slider>(find.byType(Slider).first);
      exposure.onChangeStart!(0);
      exposure.onChanged!(0.8);
      exposure.onChangeEnd!(0.8);
      await tester.pump();
      await tester.tap(find.byTooltip('Save photo project'));
      await tester.pumpAndSettle();
      expect(repository.saved?.exposure, 0.8);
      await tester.tap(find.text('Crop').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text('1:1').hitTestable());
      await tester.pumpAndSettle();
      final preview = find.bySemanticsLabel('Edited photo');
      expect(preview, findsOneWidget);
      expect(tester.getRect(preview).overlaps(tester.getRect(find.text('1:1'))),
          isFalse);
      await tester.tap(find.text('Presets').hitTestable());
      await tester.pumpAndSettle();
      // The look strip is a lazy horizontal list: scroll it until the
      // requested look card is built.
      final strip = find.byKey(const ValueKey('photo-look-strip'));
      await tester.scrollUntilVisible(
        find.text('Black & white'),
        80,
        scrollable: find.descendant(
          of: strip,
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Black & white').hitTestable());
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(renderer.previewedRecipe?.saturation, -1);
      expect(renderer.previewedRecipe?.crop.height, closeTo(0.75, 0.001));
      if (size.width < size.height) {
        final savePreset = find.text('Save current color');
        await tester.scrollUntilVisible(savePreset, 40,
            scrollable: find.byType(Scrollable).first);
        await tester.pumpAndSettle();
        await tester.tap(savePreset.hitTestable());
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Soft monochrome');
        await tester.tap(find.text('Save').hitTestable());
        await tester.pumpAndSettle();
        expect((await presets.load()).single.name, 'Soft monochrome');
      }
      await tester.tap(find.byTooltip('Export photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save PNG to Gallery'));
      await tester.pumpAndSettle();
      expect(renderer.exported, PhotoExportFormat.png);
      expect(renderer.exportedRecipe?.saturation, -1);
      expect(repository.saved?.crop.height, closeTo(0.75, 0.001));
      await tester.tap(find.byTooltip('Undo photo edit'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Save photo project'));
      await tester.pumpAndSettle();
      expect(repository.saved?.saturation, 0);
      expect(repository.saved?.exposure, 0.8);
      await tester.tap(find.text('Suggest').hitTestable());
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byType(TextField), 'Make it brighter and warmer');
      await tester.scrollUntilVisible(
        find.text('Preview changes'),
        50,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Preview changes').hitTestable());
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Proposed photo edit'), findsOneWidget);
      expect(repository.saved?.warmth, 0);
      await tester.tap(find.byTooltip('Apply changes').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Save photo project'));
      await tester.pumpAndSettle();
      expect(repository.saved?.warmth, 0.3);
      expect(repository.saved?.exposure, 1.3);
      await tester.tap(find.byTooltip('Undo photo edit'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Save photo project'));
      await tester.pumpAndSettle();
      expect(repository.saved?.warmth, 0);
      expect(repository.saved?.exposure, 0.8);
      await tester.tap(find.text('Masks').hitTestable());
      await tester.pumpAndSettle();
      final radial = size.width < size.height;
      final add = find.text(radial ? 'Add radial' : 'Add linear');
      final addOther = find.text(radial ? 'Add linear' : 'Add radial');
      await tester.tap(add.hitTestable());
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      final photo = tester.getRect(find.bySemanticsLabel('Edited photo'));
      await tester
          .tapAt(photo.topLeft + Offset(photo.width / 4, photo.height / 4));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      final placed = renderer.previewedRecipe?.masks.single;
      expect(placed?.shape,
          radial ? PhotoMaskShape.radial : PhotoMaskShape.linear);
      expect(placed?.centerX, closeTo(0.25, 0.01));
      expect(placed?.centerY, closeTo(0.3125, 0.01));
      await tester.tap(addOther.hitTestable());
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(renderer.previewedRecipe?.masks, hasLength(2));
      final first =
          find.widgetWithText(ChoiceChip, radial ? 'Radial 1' : 'Linear 1');
      await tester.tap(first.hitTestable());
      await tester.pumpAndSettle();
      await tester
          .tapAt(photo.topLeft + Offset(photo.width * 0.75, photo.height / 4));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      final stack = renderer.previewedRecipe!.masks;
      expect(stack.first.centerX, closeTo(0.75, 0.01));
      expect(stack.last.centerX, 0.5);
      await tester.tap(find.byTooltip('Export photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save PNG to Gallery'));
      await tester.pumpAndSettle();
      expect(renderer.exportedRecipe?.masks.map((mask) => mask.toJson()),
          stack.map((mask) => mask.toJson()));
      await tester.tap(find.byTooltip('Undo photo edit'));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(
          renderer.previewedRecipe?.masks.first.centerX, closeTo(0.25, 0.01));
      expect(renderer.previewedRecipe?.masks.last.centerX, 0.5);
      await tester.tap(find.text('Retouch').hitTestable());
      await tester.pumpAndSettle();
      final retouchPhoto =
          tester.getRect(find.bySemanticsLabel('Edited photo'));
      await tester.tapAt(retouchPhoto.topLeft +
          Offset(retouchPhoto.width * .25, retouchPhoto.height * .5));
      await tester.pumpAndSettle();
      expect(find.text('Tap the spot you want to cover.'), findsOneWidget);
      await tester.tapAt(retouchPhoto.topLeft +
          Offset(retouchPhoto.width * .75, retouchPhoto.height * .5));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      final spot = renderer.previewedRecipe!.cloneSpots.single;
      expect(spot.sourceX, closeTo(.25, .01));
      expect(spot.targetX, closeTo(.75, .01));
      await tester.tap(find.byTooltip('Save photo project'));
      await tester.pumpAndSettle();
      final reopened = PhotoRecipe.fromJson(repository.saved!.toJson());
      expect(reopened.cloneSpots.single.toJson(), spot.toJson());
      await tester.tap(find.byTooltip('Export photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save PNG to Gallery'));
      await tester.pumpAndSettle();
      expect(
          renderer.exportedRecipe!.cloneSpots.single.toJson(), spot.toJson());
      await tester.tap(find.byTooltip('Undo photo edit'));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(renderer.previewedRecipe!.cloneSpots, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  group('centeredCropForAspectRatio', () {
    const ratios = {
      '1:1': 1.0,
      '4:5': 0.8,
      '5:4': 1.25,
      '3:2': 1.5,
      '2:3': 2 / 3,
      '4:3': 4 / 3,
      '3:4': 0.75,
      '16:9': 16 / 9,
      '9:16': 9 / 16,
    };
    const sources = [(1200, 1600), (1600, 1200), (1000, 1000), (4000, 3000)];

    test('displayed ratio matches the chip for every source, ratio and turn',
        () {
      for (final (sourceWidth, sourceHeight) in sources) {
        for (final entry in ratios.entries) {
          final label = entry.key;
          final ratio = entry.value;
          for (var turns = 0; turns < 4; turns++) {
            final crop = centeredCropForAspectRatio(
              sourceWidth: sourceWidth,
              sourceHeight: sourceHeight,
              ratio: ratio,
              quarterTurns: turns,
            );
            final reason =
                '$label on ${sourceWidth}x$sourceHeight at $turns turns';
            expect(crop.isValid, isTrue, reason: reason);
            // Stored in original orientation: odd turns store the
            // reciprocal, which rotates back to the tapped ratio.
            final stored =
                (sourceWidth * crop.width) / (sourceHeight * crop.height);
            final displayed = turns.isOdd ? 1 / stored : stored;
            expect(displayed, closeTo(ratio, 1e-9), reason: reason);
            expect(crop.left, closeTo((1 - crop.width) / 2, 1e-12),
                reason: reason);
            expect(crop.top, closeTo((1 - crop.height) / 2, 1e-12),
                reason: reason);
            final spanning =
                crop.width > crop.height ? crop.width : crop.height;
            expect(spanning, closeTo(1.0, 1e-12), reason: reason);
          }
        }
      }
    });

    test('ratio survives clamping when the chip exceeds the source', () {
      // Portrait source, landscape chip: width formula is 2.37, clamps to
      // the full source width and height derives from the ratio.
      final wide = centeredCropForAspectRatio(
        sourceWidth: 1200,
        sourceHeight: 1600,
        ratio: 16 / 9,
      );
      expect(wide.width, 1.0);
      expect(wide.height, closeTo(0.421875, 1e-12));
      expect((1200 * wide.width) / (1600 * wide.height), closeTo(16 / 9, 1e-9));

      // Landscape source, portrait chip: the reciprocal clamp.
      final tall = centeredCropForAspectRatio(
        sourceWidth: 1600,
        sourceHeight: 1200,
        ratio: 9 / 16,
      );
      expect(tall.height, 1.0);
      expect(tall.width, closeTo(0.421875, 1e-12));
      expect((1600 * tall.width) / (1200 * tall.height), closeTo(9 / 16, 1e-9));
    });

    test('3:2 on the 1200x1600 fake project is a 1200x800 pixel crop', () {
      final crop = centeredCropForAspectRatio(
        sourceWidth: 1200,
        sourceHeight: 1600,
        ratio: 3 / 2,
      );
      expect(crop.width, 1.0);
      expect(crop.height, closeTo(0.5, 1e-12));
      expect(crop.left, 0.0);
      expect(crop.top, closeTo(0.25, 1e-12));
    });

    test('rejects invalid inputs', () {
      expect(
        () => centeredCropForAspectRatio(
            sourceWidth: 0, sourceHeight: 100, ratio: 1.5),
        throwsArgumentError,
      );
      for (final ratio in [0.0, -1.5, double.nan, double.infinity]) {
        expect(
          () => centeredCropForAspectRatio(
              sourceWidth: 100, sourceHeight: 100, ratio: ratio),
          throwsArgumentError,
        );
      }
    });
  });

  testWidgets('PhotoLab mask saturation slider reaches the previewed recipe',
      (tester) async {
    // Wide-and-tall viewport: the extra height keeps every mask
    // slider built and visible, so no scrolling is needed to drive it.
    tester.view.physicalSize = const Size(1000, 700);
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
        photoLookStoreProvider.overrideWithValue(PhotoLookStore(prefs)),
      ],
      child: const MaterialApp(home: PhotoEditorScreen(id: 'test')),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Masks').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add radial').hitTestable());
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe?.masks.single.saturation, 0);

    // Drive the 'Mask saturation' slider the same way the existing
    // editor test drives the exposure slider.
    final saturation = find.descendant(
      of: find.byWidgetPredicate(
        (widget) =>
            widget is Semantics && widget.properties.label == 'Mask saturation',
      ),
      matching: find.byType(Slider),
    );
    expect(saturation, findsOneWidget);
    final slider = tester.widget<Slider>(saturation);
    slider.onChangeStart!(0);
    slider.onChanged!(0.5);
    slider.onChangeEnd!(0.5);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();

    expect(renderer.previewedRecipe?.masks.single.saturation, 0.5);
    expect(renderer.previewedRecipe?.masks.single.toJson()['saturation'], 0.5);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('PhotoLab 3:2 crop chip yields a 3:2 pixel crop', (tester) async {
    tester.view.physicalSize = const Size(720, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repository = _Projects(); // 1200x1600 portrait fake project.
    final renderer = _Render();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        photoProjectsProvider.overrideWithValue(repository),
        photoRendererProvider.overrideWithValue(renderer),
        photoLookStoreProvider.overrideWithValue(PhotoLookStore(prefs)),
      ],
      child: const MaterialApp(home: PhotoEditorScreen(id: 'test')),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();

    double pixelRatio(PhotoRecipe recipe) =>
        (1200 * recipe.crop.width) / (1600 * recipe.crop.height);

    await tester.tap(find.text('Crop').hitTestable());
    await tester.pumpAndSettle();
    final chip = find.text('3:2');
    await tester.scrollUntilVisible(
      chip,
      40,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(chip.hitTestable());
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();

    final unrotated = renderer.previewedRecipe!;
    expect(pixelRatio(unrotated), closeTo(1.5, 0.001));
    expect(unrotated.crop.left, closeTo((1 - unrotated.crop.width) / 2, 1e-9));
    expect(unrotated.crop.top, closeTo((1 - unrotated.crop.height) / 2, 1e-9));
    expect(unrotated.crop.isValid, isTrue);

    // The crop is stored in original orientation and rotated afterwards,
    // so after a 90-degree turn the same chip stores a 2:3 pixel crop
    // that displays and exports as 3:2.
    // The crop panel scrolled down to reach the chip; the rotate row is
    // above it. Tap the icon itself (always built with the row) rather
    // than depending on its tooltip wrapper.
    await tester.scrollUntilVisible(
      find.byIcon(Icons.rotate_right),
      -60,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.rotate_right));
    await tester.pumpAndSettle();
    // The rotate row sits above the ratio chips; scroll back up to them.
    await tester.scrollUntilVisible(
      chip,
      -40,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(chip.hitTestable());
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();

    final rotated = renderer.previewedRecipe!;
    expect(rotated.quarterTurns, 1);
    expect(pixelRatio(rotated), closeTo(2 / 3, 0.001));
    expect(1 / pixelRatio(rotated), closeTo(1.5, 0.001));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('PhotoLab auto tone measures the photo and is one undo step',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 700);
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
        photoLookStoreProvider.overrideWithValue(PhotoLookStore(prefs)),
      ],
      child: const MaterialApp(home: PhotoEditorScreen(id: 'test')),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();

    // The fake preview is a 1x1 PNG: auto tone still measures a real
    // histogram from the original render and proposes a change. The
    // decode is real async work, so let it run outside fake time; the
    // preview image itself is pre-cached so no image decode is pending
    // across the zone switch.
    await tester.runAsync(() => precacheImage(
        MemoryImage(_Render.previewPng),
        tester.element(find.byType(MaterialApp))));
    await tester.tap(find.text('Auto tone').hitTestable());
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    final toned = renderer.previewedRecipe!;
    final magnitude = toned.exposure.abs() +
        toned.contrast.abs() +
        toned.highlights.abs() +
        toned.shadows.abs() +
        toned.whites.abs() +
        toned.blacks.abs();
    expect(magnitude, greaterThan(0));

    // One undo returns to the untouched recipe.
    await tester.tap(find.byTooltip('Undo photo edit'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe!.exposure, 0);
    expect(renderer.previewedRecipe!.contrast, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('PhotoLab lens correction sliders reach the previewed recipe',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 700);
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
        photoLookStoreProvider.overrideWithValue(PhotoLookStore(prefs)),
      ],
      child: const MaterialApp(home: PhotoEditorScreen(id: 'test')),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Crop').hitTestable());
    await tester.pumpAndSettle();
    final distortion = find.descendant(
      of: find.byWidgetPredicate((widget) =>
          widget is Semantics &&
          widget.properties.label == 'Lens distortion'),
      matching: find.byType(Slider),
    );
    await tester.scrollUntilVisible(distortion, 60,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    final slider = tester.widget<Slider>(distortion);
    slider.onChangeStart!(0);
    slider.onChanged!(50);
    slider.onChangeEnd!(50);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    final previewed = renderer.previewedRecipe!;
    expect(previewed.lensDistortion, 0.5);
    // Persists through the recipe JSON and counts as a real edit.
    final reopened = PhotoRecipe.fromJson(previewed.toJson());
    expect(reopened.lensDistortion, 0.5);
    expect(reopened.hasEdits, isTrue);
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
  PhotoExportFormat? exported;
  PhotoRecipe? previewedRecipe;
  PhotoRecipe? exportedRecipe;

  /// A 1x1 PNG Flutter's test codec decodes (shared with the
  /// pre-cached copy in the auto-tone test).
  static final previewPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6'
    'kgAAAABJRU5ErkJggg==',
  );

  @override
  Future<Uint8List> preview(PhotoProject project, PhotoRecipe recipe) async {
    previewedRecipe = recipe;
    return previewPng;
  }

  @override
  Future<(int, int)> export(PhotoProject project, PhotoRecipe recipe,
      PhotoExportFormat format) async {
    exported = format;
    exportedRecipe = recipe;
    return (1200, 1200);
  }
}
