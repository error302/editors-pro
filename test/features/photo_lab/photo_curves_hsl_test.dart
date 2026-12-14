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

    test(
        'curve evaluation is identity for a straight line and passes '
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
    // One active tool at a time: select Curves before its controls exist.
    await tester.tap(find.text('Curves').hitTestable());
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
    final gesture = await tester
        .startGesture(tester.getCenter(find.byType(PhotoCurveEditor)));
    await tester.pump();
    await gesture.moveBy(const Offset(60, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe!.curves.master[1].x, greaterThan(before));

    // HSL: shift the red band hue with its slider. The tool rail is at
    // the top of the panel, so return there before switching tools.
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(find.text('HSL').hitTestable());
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Red hue'), 40,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    final hueSlider = tester.widget<Slider>(find.descendant(
      of: find
          .ancestor(of: find.text('Red hue'), matching: find.byType(Column))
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

  // ── Gesture-arena regression (device repro) ──────────────────────
  // On device the curve graph lives inside the Adjust panel's vertical
  // ListView. A vertical drag on a point must move the point, not
  // scroll the panel. The original host test only dragged horizontally
  // (+60, 0), which never competes with the vertical scroll recognizer.

  Future<_CurveHarnessState> _pumpCurveHarness(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final key = GlobalKey<_CurveHarnessState>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: _CurveHarness(key: key)),
    ));
    await tester.pumpAndSettle();
    return key.currentState!;
  }

  testWidgets(
      'vertical drag on a point inside a ListView moves the point, '
      'not the panel', (tester) async {
    final state = await _pumpCurveHarness(tester);
    final rect = tester.getRect(find.byType(PhotoCurveEditor));
    final gesture = await tester
        .startGesture(rect.topLeft + Offset(rect.width / 2, rect.height / 2));
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(0, -12));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(state.points[1].y, greaterThan(0.65),
        reason: 'point should follow the finger up (~0.79)');
    expect(state.controller.offset, 0,
        reason: 'panel must not scroll while dragging a curve point');
    expect(state.dragStarts, 1);
    expect(state.dragEnds, 1);
  });

  testWidgets('vertical drag far from the curve still scrolls the panel',
      (tester) async {
    final state = await _pumpCurveHarness(tester);
    final before = [...state.points];
    final rect = tester.getRect(find.byType(PhotoCurveEditor));
    // 25% across, near the top: far from the diagonal and every point.
    final gesture = await tester.startGesture(
        rect.topLeft + Offset(rect.width * 0.25, rect.height * 0.1));
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(0, -15));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(state.controller.offset, greaterThan(0),
        reason: 'empty-space vertical drags belong to the panel scroll');
    expect(state.points, before);
    expect(state.dragStarts, 0);
  });

  testWidgets('tap on empty graph space adds and selects a point',
      (tester) async {
    final state = await _pumpCurveHarness(tester);
    final rect = tester.getRect(find.byType(PhotoCurveEditor));
    await tester
        .tapAt(rect.topLeft + Offset(rect.width * 0.25, rect.height * 0.15));
    await tester.pumpAndSettle();
    expect(state.points, hasLength(4));
    expect(state.points[1].x, closeTo(0.25, 0.02));
    expect(state.points[1].y, closeTo(0.85, 0.02));
    expect(state.selected, 1);
    expect(state.dragStarts, 1);
    expect(state.dragEnds, 1);
  });

  testWidgets('tap near a point selects it without moving it', (tester) async {
    final state = await _pumpCurveHarness(tester);
    final before = [...state.points];
    final rect = tester.getRect(find.byType(PhotoCurveEditor));
    await tester.tapAt(rect.topLeft + Offset(rect.width / 2, rect.height / 2));
    await tester.pumpAndSettle();
    expect(state.selections, contains(1));
    expect(state.points, before);
  });

  testWidgets(
      'vertical curve drag, point sliders and channel switch on '
      'the real screen reach preview JSON', (tester) async {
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
    final scrollable = find.byType(Scrollable).first;

    Slider sliderFor(String label) => tester.widget<Slider>(find.descendant(
          of: find
              .ancestor(of: find.text(label), matching: find.byType(Column))
              .first,
          matching: find.byType(Slider),
        ));

    await tester.scrollUntilVisible(find.text('Curves'), 40,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    // One active tool at a time: select Curves before its controls exist.
    await tester.tap(find.text('Curves').hitTestable());
    await tester.pumpAndSettle();
    final addPoint = find.text('Add point');
    await tester.scrollUntilVisible(addPoint, 40, scrollable: scrollable);
    await tester.pumpAndSettle();
    await tester.tap(addPoint.hitTestable());
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe?.curves.master, hasLength(3));

    // The device repro: vertical drag on the middle point.
    await tester.scrollUntilVisible(find.byType(PhotoCurveEditor), -40,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byType(PhotoCurveEditor));
    final gesture = await tester
        .startGesture(rect.topLeft + Offset(rect.width / 2, rect.height / 2));
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(0, -10));
      await tester.pump();
    }
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe!.curves.master[1].y, greaterThan(0.65),
        reason: 'vertical drag must move the point up');

    // Exactly one undo entry for the whole drag.
    await tester.tap(find.byTooltip('Undo photo edit'));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe!.curves.master[1].y, closeTo(0.5, 0.02));

    // Point output slider → preview recipe → serialized JSON.
    await tester.scrollUntilVisible(find.text('Point output'), 40,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    final outputSlider = sliderFor('Point output');
    outputSlider.onChangeStart!(0);
    outputSlider.onChanged!(0.85);
    outputSlider.onChangeEnd!(0.85);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe!.curves.master[1].y, closeTo(0.85, 0.01));
    final json = renderer.previewedRecipe!.toJson();
    expect(json.keys, contains('curves'));
    final masterJson = (json['curves']! as Map<String, Object>)['master']!
        as List<List<double>>;
    expect(masterJson[1][1], closeTo(0.85, 0.01));

    // HSL band slider → recipe → JSON shape the engine deserializes.
    // One active tool at a time: the band sliders live in the HSL tool.
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(find.text('HSL').hitTestable());
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Red saturation'), 40,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    final saturationSlider = sliderFor('Red saturation');
    saturationSlider.onChangeStart!(0);
    saturationSlider.onChanged!(-0.5);
    saturationSlider.onChangeEnd!(-0.5);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe!.hsl.saturation[0], -0.5);
    final hslJson =
        (renderer.previewedRecipe!.toJson()['hsl']! as Map<String, Object>);
    expect((hslJson['saturation']! as List<double>)[0], -0.5);

    // Channel switch: the point slider must edit the NEW channel only.
    // Jump back to the top first: far offstage the channel chip is not
    // built at all, and the only built "Green" chip is the HSL band
    // chip further down the panel.
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await tester.pumpAndSettle();
    // Back to Curves: its channel chips are what this part edits.
    await tester.tap(find.text('Curves').hitTestable());
    await tester.pumpAndSettle();
    final greenChip = find.widgetWithText(ChoiceChip, 'Green');
    await tester.scrollUntilVisible(greenChip, 40, scrollable: scrollable);
    await tester.pumpAndSettle();
    await tester.tap(greenChip.hitTestable().first);
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(
        find.text('Point output', skipOffstage: false).evaluate().single);
    await tester.pumpAndSettle();
    // Green is a straight 2-point curve; its selected endpoint output
    // is 1.0 (master's middle point is 0.85) — proves the switch took.
    expect(sliderFor('Point output').value, closeTo(1.0, 0.01));
    final greenSlider = sliderFor('Point output');
    greenSlider.onChangeStart!(0);
    greenSlider.onChanged!(0.3);
    greenSlider.onChangeEnd!(0.3);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(renderer.previewedRecipe!.curves.green.last.y, closeTo(0.3, 0.01));
    expect(renderer.previewedRecipe!.curves.master[1].y, closeTo(0.85, 0.01));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _CurveHarness extends StatefulWidget {
  const _CurveHarness({super.key});

  @override
  State<_CurveHarness> createState() => _CurveHarnessState();
}

class _CurveHarnessState extends State<_CurveHarness> {
  List<PhotoCurvePoint> points = const [
    PhotoCurvePoint(0, 0),
    PhotoCurvePoint(0.5, 0.5),
    PhotoCurvePoint(1, 1),
  ];
  int selected = 1;
  final selections = <int>[];
  int dragStarts = 0;
  int dragEnds = 0;
  final controller = ScrollController();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: ListView(
          controller: controller,
          children: [
            PhotoCurveEditor(
              points: points,
              curveColor: Colors.blue,
              selectedIndex: selected,
              onPointSelected: (index) => setState(() {
                selected = index;
                selections.add(index);
              }),
              onChanged: (changed) => setState(() => points = changed),
              onDragStart: () => dragStarts++,
              onDragEnd: () => dragEnds++,
            ),
            for (var i = 0; i < 12; i++)
              SizedBox(height: 90, child: Text('tile $i')),
          ],
        ),
      );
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
