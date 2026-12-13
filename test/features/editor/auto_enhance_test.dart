import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/src/rust/api/bridge_api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Fake engine returning known auto-enhance derivations and recording
/// every effect write, so provider tests can assert the exact param
/// values/order the engine contract produces.
class _FakeAutoEnhanceApi extends EditorsProEngineApi {
  _FakeAutoEnhanceApi({this.storedLoudnessTargetLufs}) : super.noOp();

  double? storedLoudnessTargetLufs;
  final List<double?> pushedLoudnessTargets = [];

  ColorMatchParams matchParams = const ColorMatchParams(
    exposureStops: -0.7,
    brightness: -0.2,
    contrast: 0.1,
    temperature: 0.4,
    saturation: 1.2,
  );
  AutoBalanceParams autoParams = const AutoBalanceParams(
    exposureStops: 1.0,
    brightness: 0.18,
    contrast: -0.1,
    medianLuma: 45,
    clippedBlackFraction: 0.2,
    shadowsLift: true,
  );

  final List<(String, String, String)> matchCalls = [];
  final List<(String, int)> autoBalanceCalls = [];
  final List<(String, String)> addedEffects = [];
  final List<(String, String, String, double)> setParameters = [];
  final List<(String, String)> removedEffects = [];

  @override
  Future<ColorMatchParams> matchClipColor({
    required String referenceClipId,
    required String targetClipId,
    required int atTimeMs,
  }) async {
    matchCalls.add((referenceClipId, targetClipId, atTimeMs.toString()));
    return matchParams;
  }

  @override
  Future<AutoBalanceParams> autoBalanceClip({
    required String clipId,
    required int atTimeMs,
  }) async {
    autoBalanceCalls.add((clipId, atTimeMs));
    return autoParams;
  }

  @override
  Future<EffectInfo> addEffect({
    required String clipId,
    required String filterTypeName,
    double? amount,
  }) async {
    addedEffects.add((clipId, filterTypeName));
    return EffectInfo(
      id: 'fx-$filterTypeName',
      name: filterTypeName,
      effectType: 'Filter',
    );
  }

  @override
  Future<void> setEffectParameter({
    required String clipId,
    required String effectId,
    required String paramName,
    required double value,
  }) async {
    setParameters.add((clipId, effectId, paramName, value));
  }

  @override
  Future<void> removeEffect({
    required String clipId,
    required String effectId,
  }) async {
    removedEffects.add((clipId, effectId));
  }

  @override
  Future<void> setLoudnessTargetLufs({required double? targetLufs}) async {
    pushedLoudnessTargets.add(targetLufs);
    storedLoudnessTargetLufs = targetLufs;
  }

  @override
  Future<double?> getLoudnessTargetLufs() async => storedLoudnessTargetLufs;

  @override
  Future<BigInt> getTimelineDuration() async => BigInt.zero;

  @override
  Future<ProjectInfo?> getProjectInfo() async => ProjectInfo(
        id: 'native-project',
        name: 'Editing',
        width: 1280,
        height: 720,
        fps: 30,
        loudnessTargetLufs: storedLoudnessTargetLufs,
      );

  @override
  Future<bool> isGpuAvailable() async => false;

  @override
  Future<GpuInfo> getGpuInfo() async => const GpuInfo();
}

ProviderContainer _container(_FakeAutoEnhanceApi api) => ProviderContainer(
      overrides: [
        editorProvider
            .overrideWith((ref) => EditorNotifier(ref, engineApi: api)),
      ],
    );

void main() {
  group('EditorNotifier.applyColorMatch', () {
    test('writes derived params as new filters in derivation order',
        () async {
      final api = _FakeAutoEnhanceApi();
      final container = _container(api);
      addTearDown(container.dispose);
      final notifier = container.read(editorProvider.notifier);
      notifier.setDuration(10000);
      notifier.selectClip('target-1');
      notifier.seekTo(1200);

      final params = await notifier.applyColorMatch('ref-1');

      expect(params, isNotNull);
      expect(params!.exposureStops, closeTo(-0.7, 1e-9));
      expect(api.matchCalls, [('ref-1', 'target-1', '1200')]);
      expect(api.addedEffects.map((e) => e.$2), [
        'Temperature',
        'Saturation',
        'Contrast',
        'Brightness',
      ]);
      expect(api.addedEffects.every((e) => e.$1 == 'target-1'), isTrue);
      final written = {
        for (final (_, _, param, value) in api.setParameters) param: value,
      };
      expect(written['temperature'], closeTo(0.4, 1e-9));
      expect(written['saturation'], closeTo(1.2, 1e-9));
      expect(written['contrast'], closeTo(0.1, 1e-9));
      expect(written['brightness'], closeTo(-0.2, 1e-9));
      expect(api.removedEffects, isEmpty);
    });

    test('same reference and target is an error with no writes', () async {
      final api = _FakeAutoEnhanceApi();
      final container = _container(api);
      addTearDown(container.dispose);
      final notifier = container.read(editorProvider.notifier);
      notifier.selectClip('clip-1');

      final params = await notifier.applyColorMatch('clip-1');

      expect(params, isNull);
      expect(container.read(editorProvider).lastError, isNotNull);
      expect(api.matchCalls, isEmpty);
      expect(api.addedEffects, isEmpty);
    });

    test('near-neutral match writes nothing (already matches)', () async {
      final api = _FakeAutoEnhanceApi()
        ..matchParams = const ColorMatchParams(
          exposureStops: 0,
          brightness: 0.001,
          contrast: -0.002,
          temperature: 0.003,
          saturation: 1.002,
        );
      final container = _container(api);
      addTearDown(container.dispose);
      final notifier = container.read(editorProvider.notifier);
      notifier.selectClip('target-1');

      final params = await notifier.applyColorMatch('ref-1');

      expect(params, isNotNull);
      expect(api.addedEffects, isEmpty);
      expect(api.setParameters, isEmpty);
    });
  });

  group('EditorNotifier.applyAutoBalance', () {
    test('shadow lift writes Contrast before Brightness', () async {
      final api = _FakeAutoEnhanceApi();
      final container = _container(api);
      addTearDown(container.dispose);
      final notifier = container.read(editorProvider.notifier);
      notifier.selectClip('clip-9');

      final params = await notifier.applyAutoBalance();

      expect(params, isNotNull);
      expect(params!.shadowsLift, isTrue);
      expect(api.autoBalanceCalls.first.$1, 'clip-9');
      expect(api.addedEffects.map((e) => e.$2), ['Contrast', 'Brightness']);
      final written = {
        for (final (_, _, param, value) in api.setParameters) param: value,
      };
      expect(written['contrast'], closeTo(-0.1, 1e-9));
      expect(written['brightness'], closeTo(0.18, 1e-9));
    });

    test('already balanced writes nothing', () async {
      final api = _FakeAutoEnhanceApi()
        ..autoParams = const AutoBalanceParams(
          exposureStops: 0,
          brightness: 0.001,
          contrast: 0,
          medianLuma: 118,
          clippedBlackFraction: 0,
          shadowsLift: false,
        );
      final container = _container(api);
      addTearDown(container.dispose);
      final notifier = container.read(editorProvider.notifier);
      notifier.selectClip('clip-9');

      final params = await notifier.applyAutoBalance();

      expect(params, isNotNull);
      expect(api.addedEffects, isEmpty);
    });

    test('no selected clip and no project is an honest error', () async {
      final api = _FakeAutoEnhanceApi();
      final container = _container(api);
      addTearDown(container.dispose);
      final notifier = container.read(editorProvider.notifier);

      final params = await notifier.applyAutoBalance();

      expect(params, isNull);
      expect(container.read(editorProvider).lastError, contains('Select a clip'));
      expect(api.autoBalanceCalls, isEmpty);
    });
  });

  group('EditorNotifier loudness target', () {
    test('initialize restores the persisted target from the engine',
        () async {
      final api = _FakeAutoEnhanceApi(storedLoudnessTargetLufs: -16.0);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(editorProvider.notifier).initialize();

      expect(container.read(editorProvider).loudnessTargetLufs, equals(-16.0));
    });

    test('setLoudnessTarget pushes clamped values incl. Off', () async {
      final api = _FakeAutoEnhanceApi(storedLoudnessTargetLufs: -16.0);
      final container = _container(api);
      addTearDown(container.dispose);
      final notifier = container.read(editorProvider.notifier);

      notifier.setLoudnessTarget(-23.0);
      expect(container.read(editorProvider).loudnessTargetLufs, equals(-23.0));

      notifier.setLoudnessTarget(null);
      expect(container.read(editorProvider).loudnessTargetLufs, isNull);

      notifier.setLoudnessTarget(-99.0);
      expect(container.read(editorProvider).loudnessTargetLufs, equals(-40.0));

      await Future<void>.delayed(Duration.zero);
      expect(api.pushedLoudnessTargets, equals([-23.0, null, -40.0]));
    });

    test('state defaults to Off and copyWith can clear it', () {
      const state = EditorState();
      expect(state.loudnessTargetLufs, isNull);
      final set = state.copyWith(loudnessTargetLufs: -14.0);
      expect(set.loudnessTargetLufs, equals(-14.0));
      final cleared = set.copyWith(loudnessTargetLufs: null);
      expect(cleared.loudnessTargetLufs, isNull);
      // Unspecified copyWith preserves the value.
      expect(set.copyWith().loudnessTargetLufs, equals(-14.0));
    });
  });
}
