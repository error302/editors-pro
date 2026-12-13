import 'package:editors_pro/core/widgets/studio_motion.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/widgets/effect_catalog.dart';
import 'package:editors_pro/src/rust/api/bridge_api.dart';
import 'package:editors_pro/src/rust/api/effect_thumbnails.dart';
import 'package:editors_pro/features/onboarding/providers/onboarding_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// 1x1 transparent PNG used as rendered tile artwork in the widget tests.
const _onePixelPng =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmM'
    'IQAAAABJRU5ErkJggg==';

class _FakeThumbnails extends EffectThumbnailService {
  _FakeThumbnails(this.bytes);

  final Uint8List? bytes;
  final List<String> requested = [];

  @override
  Future<Uint8List?> thumbnail({
    required String clipId,
    required EffectThumbnailKind kind,
    required String gradeId,
    required int timeMs,
    double intensity = 1,
    int revision = 0,
  }) async {
    requested.add('${kind.name}:$gradeId');
    return bytes;
  }
}

class _CatalogNotifier extends EditorNotifier {
  _CatalogNotifier(super.ref) {
    state = const EditorState(selectedClipId: 'clip');
  }
  bool unavailable = false;
  bool rejectLook = false;
  final List<String> applied = [];
  final List<String> added = [];
  bool manualAdded = false;
  double hue = 0;
  final List<(String?, double)> parameterCommits = [];
  final List<String> userRecipes = [];
  @override
  Future<String?> addEffect(String filterTypeName) async {
    added.add(filterTypeName);
    manualAdded = true;
    return 'adjustment';
  }

  @override
  Future<bool> setEffectParameter(
      String effectId, String paramName, double value) async {
    parameterCommits.add((state.selectedClipId, value));
    hue = value;
    return true;
  }

  @override
  Future<bool> applyUserLook(String recipeJson) async {
    userRecipes.add(recipeJson);
    return true;
  }

  String? active;
  double amount = 1;
  bool lookEnabled = true;
  @override
  Future<List<FilterTypeInfo>> getFilterCatalog() async {
    if (unavailable) throw StateError('Native catalog unavailable');
    return [
      FilterTypeInfo.fromJson(
          {'name': 'Hue', 'icon': 'hue', 'category': 'Color', 'parameters': []})
    ];
  }

  @override
  Future<List<FilterPresetInfo>> getFilterPresets() async => [
        FilterPresetInfo.fromJson({
          'id': 'warm',
          'name': 'Warm',
          'description': 'Gentle golden warmth'
        })
      ];
  @override
  Future<bool> setFilterLook(String presetId,
      {double intensity = 1, bool enabled = true}) async {
    applied.add(presetId);
    if (rejectLook) {
      state = state.copyWith(lastError: 'Native look rejected');
      return false;
    }
    active = presetId.isEmpty ? null : presetId;
    amount = intensity;
    lookEnabled = enabled;
    return true;
  }

  @override
  Future<List<EffectInfo>> getSelectedClipEffects() async => [
        if (manualAdded)
          EffectInfo(
              id: 'adjustment',
              name: 'Hue',
              effectType: 'Filter',
              enabled: true,
              parameters: [
                EffectParameterInfo(
                    name: 'degrees',
                    displayName: 'Hue angle',
                    value: hue,
                    minValue: -180,
                    maxValue: 180,
                    defaultValue: 0),
              ]),
        if (active != null)
          EffectInfo(
              id: 'look:$active:fixture',
              name: 'Temperature',
              effectType: 'Filter',
              enabled: lookEnabled,
              parameters: [
                EffectParameterInfo(
                    name: '__look_intensity',
                    displayName: 'Look intensity',
                    value: amount,
                    minValue: 0,
                    maxValue: 1,
                    defaultValue: 1)
              ])
      ];
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('rejected unavailable-engine edit retains the selected clip', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(editorProvider.notifier);
    notifier.selectClip('clip');
    expect(await notifier.setFilterLook('warm'), isFalse);
    expect(container.read(editorProvider).selectedClipId, 'clip');
    expect(container.read(editorProvider).lastError, isNotNull);
  });

  test('native filter payload parses without invented display_name/category',
      () {
    final filter = FilterTypeInfo.fromJson(
        {'name': 'Hue', 'icon': 'hue', 'parameters': []});
    expect(filter.name, 'Hue');
    expect(filter.displayName, 'Hue');
    expect(filter.icon, 'hue');
    expect(filter.category, 'Color');
  });

  Future<_CatalogNotifier> pump(WidgetTester tester,
      {bool unavailable = false,
      bool reject = false,
      TrackType trackType = TrackType.video,
      bool initialLook = false,
      double panelWidth = 400,
      double panelHeight = 700,
      EffectThumbnailService? thumbnails}) async {
    late _CatalogNotifier notifier;
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          currentProjectProvider.overrideWith((ref) => ProjectModel(
                id: 'project',
                name: 'Catalog fixture',
                createdAt: 0,
                updatedAt: 0,
                width: 1920,
                height: 1080,
                fps: 30,
                tracks: [
                  TrackModel(
                      id: 'track',
                      name: 'Selected track',
                      trackType: trackType,
                      orderIndex: 0,
                      clips: const [
                        ClipModel(
                            id: 'clip',
                            assetId: 'media',
                            startMs: 0,
                            durationMs: 1000)
                      ])
                ],
              )),
          effectThumbnailServiceProvider
              .overrideWithValue(thumbnails ?? EffectThumbnailService()),
          editorProvider.overrideWith((ref) {
            notifier = _CatalogNotifier(ref)
              ..unavailable = unavailable
              ..rejectLook = reject
              ..active = initialLook ? 'warm' : null;
            return notifier;
          })
        ],
        child: MaterialApp(
            home: Scaffold(
                body: SizedBox(
                    width: panelWidth,
                    height: panelHeight,
                    child: const EffectCatalog())))));
    await tester.pumpAndSettle();
    return notifier;
  }

  testWidgets('tiles show the native graded artwork when it renders',
      (tester) async {
    final thumbnails = _FakeThumbnails(base64Decode(_onePixelPng));
    await pump(tester, thumbnails: thumbnails);
    await tester.pumpAndSettle();

    expect(thumbnails.requested, isNotEmpty);
    expect(
      find.byWidgetPredicate(
          (widget) => widget is Image && widget.image is MemoryImage),
      findsWidgets,
    );
  });

  testWidgets('tiles fall back to the ungraded frame when no grade renders',
      (tester) async {
    final thumbnails = _FakeThumbnails(null);
    await pump(tester, thumbnails: thumbnails);
    await tester.pumpAndSettle();

    expect(thumbnails.requested, isNotEmpty);
    expect(
      find.byWidgetPredicate(
          (widget) => widget is Image && widget.image is MemoryImage),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact Effects keeps active look controls and search usable',
      (tester) async {
    final notifier = await pump(tester,
        initialLook: true, panelWidth: 320, panelHeight: 180);

    expect(tester.takeException(), isNull);
    final warm = find.byKey(const ValueKey('look-warm'));
    expect(find.text('Adjust current look').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Adjust current look'));
    await tester.pumpAndSettle();
    final controls = find.text('Intensity');
    expect(controls, findsOneWidget);
    await Scrollable.ensureVisible(tester.element(find.byType(Slider)),
        alignment: 0.5);
    await tester.pumpAndSettle();
    expect(find.byType(Slider).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('Search effects'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('effect-search')), 'golden');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Adjust current look'), findsNothing);
    await Scrollable.ensureVisible(tester.element(warm), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(warm.hitTestable(), findsOneWidget);
    expect(notifier.applied, isEmpty, reason: 'Browsing must not alter a look');
  });

  for (final type in [TrackType.audio, TrackType.text]) {
    testWidgets('looks and adjustments are disabled for ${type.name} clips',
        (tester) async {
      final notifier = await pump(tester, trackType: type, initialLook: true);
      // The library is visible but inert: tiles keep their labels and never
      // pretend to accept an edit on a track that cannot carry video.
      expect(find.textContaining('Move the playhead over a video clip'),
          findsOneWidget);
      expect(find.byKey(const ValueKey('look-warm')), findsOneWidget);
      expect(
          tester
              .widget<StudioPressable>(find.byKey(const ValueKey('look-warm')))
              .onTap,
          isNull);
      // No intensity controls are offered for an unsupported clip.
      expect(find.text('Intensity'), findsNothing);
      await tester.tap(find.text('FX'));
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();
      final adjustment =
          tester.widget<StudioPressable>(find.byKey(const ValueKey('fx-Hue')));
      expect(adjustment.onTap, isNull);
      expect(notifier.applied, isEmpty);
      expect(notifier.added, isEmpty);
    });
  }

  testWidgets(
      'video-track clips support adjustments and unknown selections fail closed',
      (tester) async {
    final notifier = await pump(tester);
    await tester.tap(find.text('FX'));
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('fx-Hue')),
        matching: find.byTooltip('Add Hue')));
    await tester.pumpAndSettle();
    expect(notifier.added, ['Hue']);
    notifier.selectClip('missing-clip');
    await tester.pumpAndSettle();
    final adjustment =
        tester.widget<StudioPressable>(find.byKey(const ValueKey('fx-Hue')));
    expect(adjustment.onTap, isNull);
    expect(find.textContaining('Move the playhead over a video clip'),
        findsOneWidget);
  });

  testWidgets('look collections keep native looks and effects separate',
      (tester) async {
    final thumbnails = _FakeThumbnails(null);
    await pump(tester, thumbnails: thumbnails);
    await tester.pumpAndSettle();
    expect(thumbnails.requested, ['look:warm']);

    await tester.tap(find.text('Cinema'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('look-warm')), findsNothing);

    await tester.tap(find.text('Everyday'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('look-warm')), findsOneWidget);

    await tester.tap(find.text('FX'));
    await tester.pumpAndSettle();
    expect(thumbnails.requested, ['look:warm', 'effect:Hue']);
  });

  testWidgets(
      'neutral adjustment opens real controls in the same dock and commits once',
      (tester) async {
    final notifier = await pump(tester);
    await tester.tap(find.text('FX'));
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('fx-Hue')));
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('fx-Hue')),
        matching: find.byTooltip('Add Hue')));
    await tester.pumpAndSettle();
    final slider = tester.widget<Slider>(
        find.byKey(const ValueKey('adjustment-adjustment-degrees')));
    expect(find.text('Hue angle'), findsOneWidget);
    expect(slider.value, 0);
    slider.onChanged!(20);
    slider.onChanged!(40);
    expect(notifier.parameterCommits, isEmpty);
    slider.onChangeEnd!(40);
    await tester.pumpAndSettle();
    expect(notifier.parameterCommits, [('clip', 40.0)]);
    expect(
        tester
            .widget<Slider>(
                find.byKey(const ValueKey('adjustment-adjustment-degrees')))
            .value,
        40);
  });

  testWidgets('an old slider gesture cannot edit a newly selected clip',
      (tester) async {
    final notifier = await pump(tester);
    await tester.tap(find.text('FX'));
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('fx-Hue')));
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('fx-Hue')),
        matching: find.byTooltip('Add Hue')));
    await tester.pumpAndSettle();
    final slider = tester.widget<Slider>(
        find.byKey(const ValueKey('adjustment-adjustment-degrees')));
    notifier.selectClip('missing-clip');
    await tester.pumpAndSettle();
    slider.onChangeEnd!(50);
    await tester.pumpAndSettle();
    expect(notifier.parameterCommits, isEmpty);
  });

  testWidgets('a named current stack can be saved, applied and deleted locally',
      (tester) async {
    final notifier = await pump(tester);
    await tester.tap(find.text('FX'));
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('fx-Hue')));
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('fx-Hue')),
        matching: find.byTooltip('Add Hue')));
    await tester.pumpAndSettle();
    // The segmented control carries every section without horizontal hunting.
    await tester.tap(find.text('Saved'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Save current look'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save current look'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('look-name')), 'My warm evening');
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();
    expect(find.text('My warm evening'), findsOneWidget);
    await tester.tap(find.text('My warm evening'));
    await tester.pumpAndSettle();
    expect(notifier.userRecipes, hasLength(1));
    expect(notifier.userRecipes.single, contains('Hue'));
    await tester.tap(find.byTooltip('Look options: My warm evening'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete look'));
    await tester.pumpAndSettle();
    expect(find.text('My warm evening'), findsNothing);
  });

  testWidgets('preview can be dismissed without adding an effect',
      (tester) async {
    final notifier = await pump(tester);
    await tester.tap(find.text('FX'));
    await tester.pumpAndSettle();
    final tile = find.byKey(const ValueKey('fx-Hue'));
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('Apply effect'), findsOneWidget);
    await tester.tap(find.byType(CloseButton).last);
    await tester.pumpAndSettle();
    expect(notifier.added, isEmpty);
  });

  testWidgets('adding an effect records it in recently used', (tester) async {
    await pump(tester);
    await tester.tap(find.text('FX'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('fx-Hue')));
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('fx-Hue')),
        matching: find.byTooltip('Add Hue')));
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('effects.recents.v1'), contains('Hue'));
  });

  testWidgets('unavailable engine offers retry without fake presets',
      (tester) async {
    final notifier = await pump(tester, unavailable: true);
    expect(find.textContaining('Effects unavailable'), findsOneWidget);
    expect(find.text('Warm'), findsNothing);
    expect(find.text('Teal & Orange'), findsNothing);
    notifier.unavailable = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Warm'), findsOneWidget);
  });

  testWidgets('native rejection never claims the look was applied',
      (tester) async {
    final notifier = await pump(tester, reject: true);
    await tester.tap(find.text('Warm'));
    await tester.pumpAndSettle();
    expect(notifier.applied, ['warm']);
    expect(find.text('Native look rejected'), findsOneWidget);
    expect(find.text('Intensity'), findsNothing);
    expect(find.textContaining('Applied top to bottom'), findsNothing);
  });

  testWidgets(
      'successful native look supports bypass reset and one commit per slider gesture',
      (tester) async {
    final notifier = await pump(tester);
    await tester.tap(find.text('Warm'));
    await tester.pumpAndSettle();
    expect(find.text('Intensity'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChanged!(0.3);
    slider.onChanged!(0.5);
    expect(notifier.applied.length, 1);
    slider.onChangeEnd!(0.5);
    await tester.pumpAndSettle();
    expect(notifier.applied.length, 2);
    expect(notifier.amount, 0.5);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(notifier.lookEnabled, isFalse);
    await tester.tap(find.text('Remove look'));
    await tester.pumpAndSettle();
    expect(notifier.active, isNull);
    expect(find.text('Intensity'), findsNothing);
  });
}
