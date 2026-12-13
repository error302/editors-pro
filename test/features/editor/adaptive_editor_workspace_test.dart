import 'dart:async';

import 'package:editors_pro/core/services/engine_service.dart';
import 'package:editors_pro/core/services/openai_edit_client.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/presentation/editor_screen.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/services/openai_smart_edit.dart';
import 'package:editors_pro/features/editor/services/smart_edit_plan.dart';
import 'package:editors_pro/features/editor/widgets/preview_viewport.dart';
import 'package:editors_pro/features/editor/widgets/smart_edit_panel.dart';
import 'package:editors_pro/features/editor/widgets/timeline_panel.dart';
import 'package:editors_pro/features/editor/widgets/transition_picker.dart';
import 'package:editors_pro/features/onboarding/providers/onboarding_provider.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/src/rust/api/bridge_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _project = ProjectModel(
  id: 'adaptive',
  name: 'Adaptive editing',
  createdAt: 0,
  updatedAt: 0,
  width: 1920,
  height: 1080,
  fps: 30,
  tracks: [
    TrackModel(id: 'v1', name: 'Video', trackType: TrackType.video, clips: [
      ClipModel(id: 'clip', assetId: 'video', startMs: 0, durationMs: 10000)
    ]),
  ],
);

void main() {
  late SharedPreferences testPrefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    testPrefs = await SharedPreferences.getInstance();
  });

  testWidgets(
      'OpenAI asks permission and drops a proposal if the timeline changes',
      (tester) async {
    EngineService.instance.dispose();
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final planner = _OpenAiPlanner();
    late _Editor editor;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        editorProvider.overrideWith((ref) => editor = _Editor(ref)),
        currentProjectProvider.overrideWithValue(_project),
        sharedPreferencesProvider.overrideWithValue(testPrefs),
        openAiSmartEditProvider.overrideWithValue(planner),
      ],
      child: const MaterialApp(home: EditorScreen(projectId: 'adaptive')),
    ));
    await tester.pump();
    await tester.tap(find.byTooltip('More clip actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SmartEdit').hitTestable());
    await tester.pumpAndSettle();
    final panel = find.byType(SmartEditPanel);
    final field = find.descendant(of: panel, matching: find.byType(TextField));
    await tester.enterText(field, 'Keep the first few seconds');
    final ask = find.text('Review with OpenAI');
    final scroll =
        find.descendant(of: panel, matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(ask, 40, scrollable: scroll);
    await tester.pumpAndSettle();
    await tester.tap(ask.hitTestable());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Ask OpenAI to suggest an edit?'), findsOneWidget);
    expect(planner.sent, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(planner.sent, 0);
    await tester.tap(ask.hitTestable());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('Send request'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(planner.sent, 1);
    expect(editor.appliedPlan, isNull);
    editor.notifyRenderChanged();
    planner.complete();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.textContaining('timeline changed while waiting'),
      40,
      scrollable: find
          .descendant(of: panel, matching: find.byType(Scrollable))
          .first,
    );
    await tester.pumpAndSettle();
    expect(
        find.textContaining('timeline changed while waiting'), findsOneWidget);
    expect(find.text('Apply edit'), findsNothing);
    expect(editor.appliedPlan, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final size in [
    const Size(360, 640),
    const Size(640, 360),
    const Size(1440, 900),
  ]) {
    testWidgets('SmartEdit review keeps the workspace available at $size',
        (tester) async {
      EngineService.instance.dispose();
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late _Editor editor;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          currentProjectProvider.overrideWithValue(_project),
          sharedPreferencesProvider.overrideWithValue(testPrefs),
          editorProvider.overrideWith((ref) => editor = _Editor(ref)),
        ],
        child: const MaterialApp(home: EditorScreen(projectId: 'adaptive')),
      ));
      await tester.pump();
      if (size.width < 1200) {
        await tester.tap(find.byTooltip('More clip actions'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('SmartEdit').hitTestable());
      } else {
        await tester.tap(find.byTooltip('SmartEdit'));
      }
      await tester.pumpAndSettle();
      final panel = find.byType(SmartEditPanel);
      final field =
          find.descendant(of: panel, matching: find.byType(TextField));
      final batch = size.width == 640;
      final range = size.width >= 1200;
      await tester.enterText(
          field,
          range
              ? 'Keep from 1s to 9s and split at 3.5s'
              : batch
                  ? 'Split at 3.5s and 7s'
                  : 'Split at 00:03.500');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(editor.appliedPlan, isNull);
      expect(find.byType(PreviewViewport), findsOneWidget);
      expect(find.byType(TimelinePanel), findsOneWidget);
      expect(
          find.textContaining(range
              ? 'Keep 00:01 to 00:09 in 2 clips.'
              : batch
                  ? '2 cuts make 3 clips.'
                  : 'Split at 00:03.500 into two clips.'),
          findsOneWidget);
      final scroll =
          find.descendant(of: panel, matching: find.byType(Scrollable)).first;
      final preview = find.text(range
          ? 'View 00:03.500'
          : batch
              ? 'View 00:07'
              : 'View edit point');
      await tester.scrollUntilVisible(preview, 40, scrollable: scroll);
      await tester.pumpAndSettle();
      await tester.tap(preview.hitTestable());
      await tester.pumpAndSettle();
      expect(editor.currentTimeMsForTest, batch ? 7000 : 3500);
      expect(editor.appliedPlan, isNull);
      final apply = find.text('Apply edit');
      await tester.scrollUntilVisible(apply, 40, scrollable: scroll);
      await tester.pumpAndSettle();
      await tester.tap(apply.hitTestable());
      await tester.pumpAndSettle();
      expect(editor.appliedPlan?.target.clipId, 'clip');
      expect(editor.appliedPlan?.timeMs, range ? 1000 : 3500);
      expect(editor.appliedPlan?.timesMs, batch ? [3500, 7000] : [3500]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  for (final size in [const Size(360, 640), const Size(640, 360)]) {
    testWidgets('transition motion controls preserve timeline access at $size',
        (tester) async {
      EngineService.instance.dispose();
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final editingSaved = size.width < size.height;
      final track = _project.tracks.single;
      const next = ClipModel(id: 'next', assetId: 'video', startMs: 10000, durationMs: 2000);
      final project = _project.copyWith(tracks: [
              track.copyWith(clips: [
                track.clips.single.copyWith(
                  transitionOut: !editingSaved ? null : const TransitionModel(
                    id: 'saved',
                    transitionType: 'WipeDown',
                    durationMs: 700,
                    fromClipId: 'clip',
                    toClipId: 'next',
                    easing: 'linear',
                  ),
                ),
                next,
              ]),
            ]);
      late _Editor editor;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          currentProjectProvider.overrideWithValue(project),
          sharedPreferencesProvider.overrideWithValue(testPrefs),
          editorProvider.overrideWith((ref) => editor = _Editor(ref)),
        ],
        child: const MaterialApp(home: EditorScreen(projectId: 'adaptive')),
      ));
      await tester.pump();
      await tester.tap(find.byTooltip('More clip actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Transitions').hitTestable());
      await tester.pumpAndSettle();

      final dockScroll = find
          .descendant(
            of: find.byType(TransitionPicker),
            matching: find.byType(Scrollable),
          )
          .first;
      final motion = find.byType(DropdownButtonFormField<String>);
      await tester.scrollUntilVisible(motion, 40, scrollable: dockScroll);
      await tester.pumpAndSettle();
      expect(find.text(editingSaved ? 'Linear' : 'Default'), findsOneWidget);
      await tester.tap(motion);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ease out').hitTestable());
      await tester.pumpAndSettle();
      final apply = find.text(editingSaved ? 'Apply changes' : 'Wipe Down');
      await tester.scrollUntilVisible(apply, 40, scrollable: dockScroll);
      await tester.pumpAndSettle();
      await tester.tap(apply.hitTestable());
      await tester.pumpAndSettle();

      expect(
        editor.appliedTransition,
        editingSaved
            ? ('WipeDown', 700, 'out', 'ease_out')
            : ('Wipe Down', 500, 'out', 'ease_out'),
      );
      expect(tester.getSize(find.byType(PreviewViewport)).height,
          greaterThanOrEqualTo(150));
      expect(find.byType(TimelinePanel), findsOneWidget);
      expect(find.byTooltip('Timeline zoom').hitTestable(), findsOneWidget);
      // Portrait tool panels replace the single contextual dock.
      expect(find.byTooltip('Split at playhead').hitTestable(),
          size.height < 500 ? findsOneWidget : findsNothing);
      if (size.height >= 500) {
        // Portrait: the panel's close lives in the bottom context
        // strip's Back action (no duplicate X on the panel header).
        expect(find.byTooltip('Back to tools').hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip('Back to tools'));
      } else {
        expect(find.byTooltip('Close effects').hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip('Close effects'));
      }
      await tester.pumpAndSettle();
      expect(find.byTooltip('Split at playhead').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final unavailable in [false, true]) {
      testWidgets(
          'effects dock retains preview at $size, unavailable $unavailable',
          (tester) async {
        EngineService.instance.dispose();
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(ProviderScope(
            overrides: [
              currentProjectProvider.overrideWithValue(_project),
              sharedPreferencesProvider.overrideWithValue(testPrefs),
              editorProvider.overrideWith(
                  (ref) => _Editor(ref, unavailable: unavailable)),
            ],
            child: MaterialApp(
                builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: const TextScaler.linear(1.5)),
                    child: child!),
                home: const EditorScreen(projectId: 'adaptive'))));
        await tester.pump();
        await tester.tap(find
            .byTooltip('Looks, transitions, FX and the effect stack')
            .hitTestable());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(tester.getSize(find.byType(PreviewViewport)).height,
            greaterThanOrEqualTo(150));
        expect(find.byType(TimelinePanel), findsOneWidget);
        expect(find.byTooltip('Timeline zoom').hitTestable(), findsOneWidget);
        expect(find.byTooltip('Split at playhead').hitTestable(),
            size.height < 500 ? findsOneWidget : findsNothing);
        expect(find.byTooltip('Next frame').hitTestable(), findsOneWidget);
        // Portrait panels close via the bottom strip's Back action;
        // side-by-side keeps the panel-header close button.
        final closeTooltip =
            size.height >= 500 ? 'Back to tools' : 'Close tools';
        expect(find.byTooltip(closeTooltip).hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip(closeTooltip));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(TimelinePanel), findsOneWidget);
        expect(
            find.byTooltip('Split at playhead').hitTestable(), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
  testWidgets('phone keyboard leaves Effects search usable and restores editor',
      (tester) async {
    EngineService.instance.dispose();
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        currentProjectProvider.overrideWithValue(_project),
        sharedPreferencesProvider.overrideWithValue(testPrefs),
        editorProvider.overrideWith((ref) => _Editor(ref)),
      ],
      child: const MaterialApp(home: EditorScreen(projectId: 'adaptive')),
    ));
    await tester.pump();
    await tester
        .tap(find.byTooltip('Looks, transitions, FX and the effect stack'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Search effects'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('effect-search'));
    expect(field.hitTestable(), findsOneWidget);
    await tester.enterText(field, 'warm');
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('look-warm')).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Close search'));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.byType(PreviewViewport), findsOneWidget);
    expect(find.byTooltip('Timeline zoom').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final size in [
    const Size(360, 640),
    const Size(640, 360),
    const Size(1024, 768),
    const Size(1440, 900)
  ]) {
    for (final scale in [1.0, 1.5]) {
      testWidgets(
          'workspace preserves preview and timeline at $size, text $scale',
          (tester) async {
        EngineService.instance.dispose();
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(ProviderScope(
            overrides: [
              currentProjectProvider.overrideWithValue(_project),
              sharedPreferencesProvider.overrideWithValue(testPrefs),
              editorProvider.overrideWith((ref) => _Editor(ref)),
            ],
            child: MaterialApp(
                builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      textScaler: TextScaler.linear(scale),
                      padding: scale == 1.5 && size.width < 1200
                          ? const EdgeInsets.symmetric(vertical: 24)
                          : EdgeInsets.zero,
                    ),
                    child: child!),
                home: const EditorScreen(projectId: 'adaptive'))));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(tester.getSize(find.byType(PreviewViewport)).height,
            greaterThanOrEqualTo(size.height < 500 ? 150 : 230));
        expect(tester.getSize(find.byType(TimelinePanel)).height,
            greaterThanOrEqualTo(96));
        expect(
            find.byTooltip('Split at playhead').hitTestable(), findsOneWidget);
        if (size.width < 1200) {
          await tester.tap(find.byTooltip('More clip actions'));
          await tester.pumpAndSettle();
          expect(find.text('Inspector').hitTestable(), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}

class _OpenAiPlanner extends OpenAiSmartEdit {
  _OpenAiPlanner() : super(OpenAiEditClient());
  int sent = 0;
  final _result = Completer<SmartEditPlan>();
  late SmartEditPlan _proposal;

  @override
  Future<String?> configuredModel() async => 'test-model';

  @override
  Future<SmartEditPlan> propose({
    required String prompt,
    required SmartEditTarget target,
    required int playheadMs,
    required int revision,
    required String confirmedModel,
  }) {
    sent++;
    expect(confirmedModel, 'test-model');
    _proposal = SmartEditPlan.fromProvider(
      '{"command":"trim_end","times_ms":[4000],"keep_start_ms":null,"keep_end_ms":null}',
      target: target,
      revision: revision,
    );
    return _result.future;
  }

  void complete() => _result.complete(_proposal);
}

class _Editor extends EditorNotifier {
  _Editor(super.ref, {this.unavailable = false}) {
    state = const EditorState(
        selectedClipId: 'clip', currentTimeMs: 5000, durationMs: 10000);
  }
  final bool unavailable;
  (String, int, String, String)? appliedTransition;
  SmartEditPlan? appliedPlan;
  int get currentTimeMsForTest => state.currentTimeMs;

  @override
  Future<bool> applySmartEdit(SmartEditPlan plan) async {
    appliedPlan = plan;
    return true;
  }

  @override
  Future<List<TransitionTypeInfo>> getTransitionCatalog() async => const [
        TransitionTypeInfo(
          name: 'Wipe Down',
          displayName: 'Wipe Down',
          category: 'Wipe',
          icon: 'wipe_down',
        ),
      ];

  @override
  Future<String?> addTransition(
    String typeName,
    int durationMs,
    String direction, {
    String easing = 'auto',
  }) async {
    appliedTransition = (typeName, durationMs, direction, easing);
    return 'wipe';
  }

  @override
  Future<void> initialize() async {}
  @override
  Future<List<FilterTypeInfo>> getFilterCatalog() async {
    if (unavailable) throw StateError('Test engine unavailable');
    return [
      FilterTypeInfo.fromJson({'name': 'Hue', 'icon': 'hue', 'parameters': []})
    ];
  }

  @override
  Future<List<FilterPresetInfo>> getFilterPresets() async => [
        FilterPresetInfo.fromJson(
            {'id': 'warm', 'name': 'Warm', 'description': 'Warm light'}),
      ];
  @override
  Future<List<EffectInfo>> getSelectedClipEffects() async => [];
}
