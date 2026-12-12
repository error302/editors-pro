import 'dart:convert';

import 'package:editors_pro/core/services/engine_service.dart';
import 'package:editors_pro/core/services/profiling_service.dart';
import 'package:editors_pro/core/services/project_repository.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/widgets/color_grading_panel.dart';
import 'package:editors_pro/features/editor/widgets/film_grain_picker.dart';
import 'package:editors_pro/features/editor/widgets/inspector_panel.dart';
import 'package:editors_pro/features/editor/widgets/lens_correction_panel.dart';
import 'package:editors_pro/features/editor/widgets/noise_reduction_panel.dart';
import 'package:editors_pro/features/editor/widgets/stabilization_panel.dart';
import 'package:editors_pro/features/editor/widgets/performance_overlay.dart';
import 'package:editors_pro/features/editor/widgets/preview_viewport.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _greenPng =
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAD0lEQVR4nGNg+I8GSRcAACxQH+H81I9XAAAAAElFTkSuQmCC';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FilmGrainPicker', () {
    testWidgets('hydrates from saved grain params and detects the stock',
        (tester) async {
      FilmGrainValues? captured;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: FilmGrainPicker(
            initialValues: FilmGrainValues.fromParameters(
                const {'grain': 0.28, 'grain_size': 1.7}),
            onChanged: (v) => captured = v,
          ),
        ),
      ));

      final dropdown = tester.widget<DropdownButton<String>>(
          find.byKey(const ValueKey('film-grain-stock')));
      expect(dropdown.value, 'ilford_hp5',
          reason: '0.28/1.7 are the engine Ilford HP5 stock params');
      final intensity = tester
          .widget<Slider>(find.byKey(const ValueKey('film-grain-intensity')));
      expect(intensity.value, closeTo(0.28, 1e-9));

      intensity.onChanged!(0.5);
      await tester.pump();
      expect(captured, isNotNull);
      expect(captured!.intensity, 0.5);
      expect(captured!.grainSize, 1.7);
      expect(captured!.stockPreset, 'custom');
      expect(captured!.toParameters(), {'grain': 0.5, 'grain_size': 1.7});
    });

    testWidgets('picking a stock writes its engine intensity and size',
        (tester) async {
      FilmGrainValues? captured;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: FilmGrainPicker(onChanged: (v) => captured = v),
        ),
      ));

      await tester.tap(find.byKey(const ValueKey('film-grain-stock')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kodak Portra 400').last);
      await tester.pumpAndSettle();

      expect(captured, isNotNull);
      expect(captured!.stockPreset, 'kodak_portra_400');
      expect(captured!.intensity, 0.12);
      expect(captured!.grainSize, 1.2);
    });
  });

  group('LensCorrectionPanel', () {
    testWidgets('hydrates a saved profile and edits write engine params',
        (tester) async {
      LensCorrectionValues? captured;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LensCorrectionPanel(
              initialValues: LensCorrectionValues.fromParameters(const {
                'k1': -0.268,
                'k2': 0.085,
                'k3': -0.012,
                'ca_red_offset': 0.5,
                'ca_blue_offset': -0.5,
                'vignette_amount': 0.4,
                'vignette_midpoint': 0.3,
              }),
              onChanged: (v) => captured = v,
            ),
          ),
        ),
      ));

      final dropdown = tester.widget<DropdownButton<String>>(
          find.byKey(const ValueKey('lens-profile')));
      expect(dropdown.value, 'gopro_hero_11');
      final k1 = tester.widget<Slider>(find.byKey(const ValueKey('lens-k1')));
      expect(k1.value, closeTo(-0.268, 1e-9));

      tester
          .widget<Slider>(find.byKey(const ValueKey('lens-vignette')))
          .onChanged!(0.9);
      await tester.pump();
      expect(captured, isNotNull);
      expect(captured!.vignetteAmount, 0.9);
      expect(captured!.profileId, 'custom',
          reason: 'changing a value leaves the preset');
      expect(captured!.toParameters()['k1'], -0.268);
      expect(captured!.toParameters()['vignette_amount'], 0.9);
      expect(captured!.toParameters()['ca_red_offset'], 0.5);
    });

    testWidgets('picking a profile writes all of its coefficients',
        (tester) async {
      LensCorrectionValues? captured;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LensCorrectionPanel(onChanged: (v) => captured = v),
          ),
        ),
      ));

      await tester.tap(find.byKey(const ValueKey('lens-profile')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('iPhone 15 Main').last);
      await tester.pumpAndSettle();

      expect(captured, isNotNull);
      expect(captured!.profileId, 'iphone_15_main');
      expect(captured!.k1, -0.045);
      expect(captured!.vignetteAmount, 0.15);
      expect(captured!.toParameters()['k2'], 0.012);
    });
  });

  group('NoiseReductionPanel', () {
    testWidgets('hydrates method, channels, strength and grain-back',
        (tester) async {
      NoiseReductionValues? captured;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: NoiseReductionPanel(
              initialValues: NoiseReductionValues.fromParameters(const {
                'nr_method': 2.0,
                'nr_channel_mode': 0.0,
                'nr_strength': 0.7,
                'nr_grain_back': 0.1,
              }),
              onChanged: (v) => captured = v,
            ),
          ),
        ),
      ));

      final method = tester.widget<SegmentedButton<NoiseReductionMethod>>(
          find.byKey(const ValueKey('nr-method')));
      expect(method.selected, {NoiseReductionMethod.nlm});
      final channels = tester.widget<SegmentedButton<NoiseChannelMode>>(
          find.byKey(const ValueKey('nr-channels')));
      expect(channels.selected, {NoiseChannelMode.luma});
      final strength =
          tester.widget<Slider>(find.byKey(const ValueKey('nr-strength')));
      expect(strength.value, closeTo(0.7, 1e-9));

      method.onSelectionChanged!({NoiseReductionMethod.wiener});
      await tester.pump();
      expect(captured!.method, NoiseReductionMethod.wiener);
      expect(captured!.toParameters()['nr_method'], 1.0);

      strength.onChanged!(0.4);
      await tester.pump();
      expect(captured!.strength, 0.4);
      expect(captured!.toParameters()['nr_strength'], 0.4);
      expect(captured!.toParameters()['nr_grain_back'], 0.1);
    });

    testWidgets('turning grain-back off persists zero grain', (tester) async {
      NoiseReductionValues? captured;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: NoiseReductionPanel(onChanged: (v) => captured = v),
          ),
        ),
      ));

      await tester.tap(find.byKey(const ValueKey('nr-grain-back-toggle')));
      await tester.pump();
      expect(captured, isNotNull);
      expect(captured!.addGrainBack, isFalse);
      expect(captured!.toParameters()['nr_grain_back'], 0.0);
    });
  });

  group('inspector integration', () {
    setUp(() {
      EngineService.instance.dispose();
    });

    tearDown(() {
      EngineService.instance.dispose();
    });

    testWidgets(
        'saved Noise Reduction effect shows its panel and writes params to the editor',
        (tester) async {
      final notifier = await _pumpInspector(tester, effects: const [
        EffectModel(
          id: 'fx-nr',
          name: 'Noise Reduction',
          effectType: 'NoiseReduction',
          parameters: [
            EffectParameterModel(
                name: 'nr_method',
                displayName: 'Method',
                value: 0,
                minValue: 0,
                maxValue: 2,
                defaultValue: 0,
                step: 1),
            EffectParameterModel(
                name: 'nr_strength',
                displayName: 'Strength',
                value: 0.45,
                minValue: 0,
                maxValue: 1,
                defaultValue: 0.3,
                step: 0.01),
            EffectParameterModel(
                name: 'nr_channel_mode',
                displayName: 'Channels',
                value: 2,
                minValue: 0,
                maxValue: 2,
                defaultValue: 2,
                step: 1),
            EffectParameterModel(
                name: 'nr_grain_back',
                displayName: 'Grain Back',
                value: 0,
                minValue: 0,
                maxValue: 0.3,
                defaultValue: 0,
                step: 0.01),
          ],
        ),
      ]);

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('effect-fx-nr')),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byType(NoiseReductionPanel), findsOneWidget);
      expect(find.byType(FilmGrainPicker), findsNothing);

      final strength =
          tester.widget<Slider>(find.byKey(const ValueKey('nr-strength')));
      expect(strength.value, closeTo(0.45, 1e-9),
          reason: 'slider hydrates from the saved effect parameter');

      strength.onChanged!(0.8);
      await tester.pump();
      expect(
        notifier.parameterWrites,
        contains(const ('fx-nr', 'nr_strength', 0.8)),
        reason: 'panel changes must reach setEffectParameter',
      );
    });

    testWidgets('saved Film Grain effect shows the grain picker, not sliders',
        (tester) async {
      await _pumpInspector(tester, effects: const [
        EffectModel(
          id: 'fx-grain',
          name: 'Film Grain',
          effectType: 'Filter',
          parameters: [
            EffectParameterModel(
                name: 'grain',
                displayName: 'Grain',
                value: 0.28,
                minValue: 0,
                maxValue: 1,
                defaultValue: 0.35,
                step: 0.01),
            EffectParameterModel(
                name: 'grain_size',
                displayName: 'Grain Size',
                value: 1.7,
                minValue: 1,
                maxValue: 6,
                defaultValue: 1.5,
                step: 0.5),
          ],
        ),
      ]);

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('effect-fx-grain')),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byType(FilmGrainPicker), findsOneWidget);
      final dropdown = tester.widget<DropdownButton<String>>(
          find.byKey(const ValueKey('film-grain-stock')));
      expect(dropdown.value, 'ilford_hp5');
    });
  });

  group('ColorGradingPanel', () {
    testWidgets('hydrates gray lift and edits write engine params',
        (tester) async {
      ColorGradeValues? captured;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ColorGradingPanel(
              initialValues: ColorGradeValues.fromParameters(const {
                'lift_r': 0.1,
                'lift_g': 0.1,
                'lift_b': 0.1,
              }),
              onChanged: (v) => captured = v,
            ),
          ),
        ),
      ));

      final liftMaster =
          tester.widget<Slider>(find.byKey(const ValueKey('grading-lift-master')));
      expect(liftMaster.value, closeTo(0.4, 1e-9),
          reason: 'lift 0.1 / 0.25 scale = master 0.4');

      liftMaster.onChanged!(0.8);
      await tester.pump();
      expect(captured, isNotNull);
      expect(captured!.liftMaster, 0.8);
      expect(captured!.toParameters()['lift_r'], closeTo(0.2, 1e-9));
      expect(captured!.toParameters()['gamma_r'], 0.0);
      expect(captured!.toParameters()['gain_r'], 0.0);
    });

    testWidgets('tinted gain round-trips through engine params', (tester) async {
      final values = ColorGradeValues.fromParameters(const {
        'gain_r': 0.3,
        'gain_g': 0.0,
        'gain_b': 0.0,
      });
      expect(values.gainMaster, closeTo(0.1 / 0.6, 1e-9));
      expect(values.gainHue, closeTo(0.0, 1.0), reason: 'red tint');
      expect(values.gainSaturation, greaterThan(0.3));
      // Arbitrary per-channel triples are not all representable by a
      // lightness-0.5 wheel, so hydration is a projection (wheel-originated
      // values round-trip exactly; a hand-saved (0.3, 0, 0) grade comes
      // back as the closest red wheel, ~0.02-0.08 off per channel).
      final params = values.toParameters();
      expect(params['gain_r'], closeTo(0.3, 0.03));
      expect(params['gain_g'], closeTo(0.0, 0.09));
      expect(params['gain_b'], closeTo(0.0, 0.09));
    });

    testWidgets('neutral values are exact engine identity params',
        (tester) async {
      expect(ColorGradeValues.neutral.toParameters().values,
          everyElement(0.0));
    });
  });

  group('StabilizationPanel', () {
    testWidgets('hydrates smoothing/crop/strength/mode and edits write params',
        (tester) async {
      StabilizationValues? captured;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StabilizationPanel(
              initialValues: StabilizationValues.fromParameters(const {
                'stab_smoothing': 0.7,
                'stab_crop': 0.2,
                'stab_strength': 0.8,
                'stab_mode': 1.0,
              }),
              onChanged: (v) => captured = v,
            ),
          ),
        ),
      ));

      final smoothing = tester
          .widget<Slider>(find.byKey(const ValueKey('stabilization-smoothing')));
      expect(smoothing.value, closeTo(0.7, 1e-9));
      final strength = tester
          .widget<Slider>(find.byKey(const ValueKey('stabilization-strength')));
      expect(strength.value, closeTo(0.8, 1e-9));
      final mode = tester.widget<SegmentedButton<StabilizationMotionMode>>(
          find.byType(SegmentedButton<StabilizationMotionMode>));
      expect(mode.selected, {StabilizationMotionMode.locked});

      smoothing.onChanged!(0.3);
      await tester.pump();
      expect(captured, isNotNull);
      expect(captured!.toParameters()['stab_smoothing'], 0.3);
      expect(captured!.toParameters()['stab_strength'], 0.8);
      expect(captured!.toParameters()['stab_mode'], 1.0);
    });

    testWidgets('analyze button runs the callback and shows its status',
        (tester) async {
      var calls = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StabilizationPanel(
              onChanged: (_) {},
              onAnalyzeRequested: () async {
                calls++;
                return 'Analysis complete: no measurable camera motion in this clip.';
              },
            ),
          ),
        ),
      ));

      await tester.ensureVisible(find.byKey(const ValueKey('stabilization-analyze')));
      await tester.tap(find.byKey(const ValueKey('stabilization-analyze')));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.textContaining('no measurable camera motion'), findsOneWidget);
    });
  });

  group('inspector grading/stabilization integration', () {
    setUp(() {
      EngineService.instance.dispose();
    });

    tearDown(() {
      EngineService.instance.dispose();
    });

    testWidgets('saved Color Grading effect shows wheels and writes lift',
        (tester) async {
      final notifier = await _pumpInspector(tester, effects: const [
        EffectModel(
          id: 'fx-grade',
          name: 'Color Grading',
          effectType: 'ColorGrading',
          parameters: [
            EffectParameterModel(
                name: 'lift_r',
                displayName: 'Lift R',
                value: 0.1,
                minValue: -0.5,
                maxValue: 0.5,
                defaultValue: 0,
                step: 0.01),
            EffectParameterModel(
                name: 'lift_g',
                displayName: 'Lift G',
                value: 0.1,
                minValue: -0.5,
                maxValue: 0.5,
                defaultValue: 0,
                step: 0.01),
            EffectParameterModel(
                name: 'lift_b',
                displayName: 'Lift B',
                value: 0.1,
                minValue: -0.5,
                maxValue: 0.5,
                defaultValue: 0,
                step: 0.01),
          ],
        ),
      ]);

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('effect-fx-grade')),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byType(ColorGradingPanel), findsOneWidget);

      final liftMaster =
          tester.widget<Slider>(find.byKey(const ValueKey('grading-lift-master')));
      expect(liftMaster.value, closeTo(0.4, 1e-9));

      liftMaster.onChanged!(0.8);
      await tester.pump();
      expect(
        notifier.parameterWrites,
        contains(const ('fx-grade', 'lift_r', 0.2)),
        reason: 'wheel changes must reach setEffectParameter',
      );
    });

    testWidgets('saved Stabilization effect shows panel and analyze reaches editor',
        (tester) async {
      final notifier = await _pumpInspector(tester, effects: const [
        EffectModel(
          id: 'fx-stab',
          name: 'Stabilization',
          effectType: 'Stabilization',
          parameters: [
            EffectParameterModel(
                name: 'stab_smoothing',
                displayName: 'Smoothing',
                value: 0.7,
                minValue: 0,
                maxValue: 1,
                defaultValue: 0.5,
                step: 0.01),
            EffectParameterModel(
                name: 'stab_crop',
                displayName: 'Crop',
                value: 0.1,
                minValue: 0,
                maxValue: 0.3,
                defaultValue: 0.1,
                step: 0.01),
            EffectParameterModel(
                name: 'stab_strength',
                displayName: 'Strength',
                value: 1,
                minValue: 0,
                maxValue: 1,
                defaultValue: 1,
                step: 0.01),
            EffectParameterModel(
                name: 'stab_mode',
                displayName: 'Mode',
                value: 0,
                minValue: 0,
                maxValue: 1,
                defaultValue: 0,
                step: 1),
          ],
        ),
      ]);

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('effect-fx-stab')),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byType(StabilizationPanel), findsOneWidget);

      final smoothing = tester
          .widget<Slider>(find.byKey(const ValueKey('stabilization-smoothing')));
      expect(smoothing.value, closeTo(0.7, 1e-9));
      smoothing.onChanged!(0.4);
      await tester.pump();
      expect(
        notifier.parameterWrites,
        contains(const ('fx-stab', 'stab_smoothing', 0.4)),
      );

      await tester.ensureVisible(find.byKey(const ValueKey('stabilization-analyze')));
      await tester.tap(find.byKey(const ValueKey('stabilization-analyze')));
      await tester.pumpAndSettle();
      expect(notifier.analysisCalls, ['clip1']);
      expect(find.textContaining('no measurable camera motion'), findsOneWidget);
    });
  });

  group('performance overlay', () {
    setUp(() {
      PerformanceMonitor.instance.reset();
    });

    testWidgets('Perf toggle reveals live timings fed by frame requests',
        (tester) async {
      final project = ProjectModel(
        id: 'perf-project',
        name: 'Perf',
        createdAt: 1,
        updatedAt: 1,
        width: 1920,
        height: 1080,
        fps: 30,
        tracks: const [
          TrackModel(
            id: 'video',
            name: 'Video',
            trackType: TrackType.video,
            clips: [
              ClipModel(
                  id: 'clip', assetId: 'source', startMs: 0, durationMs: 1000),
            ],
          ),
        ],
      );
      final projectState = StateProvider<ProjectModel>((ref) => project);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          currentProjectProvider.overrideWith((ref) => ref.watch(projectState)),
          editorProvider.overrideWith((ref) => _PausedEditor(ref)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: PreviewViewport(
                frameLoader: (_) async => base64Decode(_greenPng)),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(PerformanceMonitor.instance.takeSnapshot().totalFrames,
          greaterThan(0),
          reason: 'frame requests must feed the monitor');
      expect(find.byType(PerformanceOverlayWidget), findsNothing);

      await tester.tap(find.text('Perf'));
      await tester.pumpAndSettle();
      expect(find.byType(PerformanceOverlayWidget), findsOneWidget);
      expect(find.textContaining('FPS:'), findsOneWidget);
    });
  });
}

Future<_RecordingEditorNotifier> _pumpInspector(
  WidgetTester tester, {
  required List<EffectModel> effects,
}) async {
  final project = ProjectModel(
    id: 'p1',
    name: 'Test',
    createdAt: 0,
    updatedAt: 0,
    width: 1920,
    height: 1080,
    fps: 30,
    tracks: [
      TrackModel(
        id: 'v1',
        name: 'Video 1',
        trackType: TrackType.video,
        clips: [
          ClipModel(
            id: 'clip1',
            assetId: 'a1',
            startMs: 0,
            durationMs: 5000,
            effects: effects,
          ),
        ],
        orderIndex: 0,
      ),
    ],
  );
  _RecordingEditorNotifier? notifier;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        projectRepositoryProvider
            .overrideWith((ref) => _FakeProjectRepository()),
        editorProvider.overrideWith((ref) {
          notifier = _RecordingEditorNotifier(
            ref,
            const EditorState(selectedClipId: 'clip1', showInspector: true),
          );
          return notifier!;
        }),
        currentProjectProvider.overrideWith((ref) => project),
      ],
      child: const MaterialApp(
        home: Scaffold(body: InspectorPanel()),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
  return notifier!;
}

class _RecordingEditorNotifier extends EditorNotifier {
  _RecordingEditorNotifier(super.ref, EditorState initialState) {
    state = initialState;
  }

  final parameterWrites = <(String, String, double)>[];
  final analysisCalls = <String>[];

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> setEffectParameter(
      String effectId, String paramName, double value) async {
    parameterWrites.add((effectId, paramName, value));
    return true;
  }

  @override
  Future<String> analyzeStabilizationForClip(String clipId) async {
    analysisCalls.add(clipId);
    return 'Analysis complete: no measurable camera motion in this clip.';
  }
}

class _PausedEditor extends EditorNotifier {
  _PausedEditor(super.ref);
}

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
  }) async =>
      throw UnimplementedError();
}
