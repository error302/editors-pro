import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/widgets/audio_meter_bridge.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

ProjectModel _project() {
  return const ProjectModel(
    id: 'meter-project',
    name: 'Meter project',
    createdAt: 0,
    updatedAt: 0,
    width: 1920,
    height: 1080,
    fps: 30,
    tracks: [
      TrackModel(
        id: 'audio-1',
        name: 'Dialog',
        trackType: TrackType.audio,
      ),
      TrackModel(
        id: 'video-1',
        name: 'Camera',
        trackType: TrackType.video,
      ),
    ],
  );
}

Widget _app(ProjectModel project, AudioMeterReader reader) {
  return ProviderScope(
    overrides: [currentProjectProvider.overrideWithValue(project)],
    child: MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 800,
          height: 120,
          child: AudioMeterBridge(meterReader: reader),
        ),
      ),
    ),
  );
}

/// The state class is private to the widget library, but the painter's
/// `level`, `peak`, and `clipped` fields are public, so dynamic access
/// lets the test inspect exactly what is drawn.
List<dynamic> _vuPainters(WidgetTester tester) {
  return tester
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((paint) => paint.painter)
      .whereType<CustomPainter>()
      .where((painter) => painter.runtimeType.toString() == '_VuMeterPainter')
      .toList();
}

Map<String, dynamic> _reading({
  int sequence = 0,
  double trackPeak = -3.0,
  double trackRms = -9.0,
  double videoPeak = -1.0,
  double videoRms = -12.0,
  double masterPeakL = -2.0,
  double masterPeakR = -4.0,
  double masterRmsL = -10.0,
  double masterRmsR = -11.0,
}) {
  return {
    'sequence': sequence,
    'tracks': [
      {'track_id': 'audio-1', 'peak_db': trackPeak, 'rms_db': trackRms},
      {'track_id': 'video-1', 'peak_db': videoPeak, 'rms_db': videoRms},
    ],
    'master_peak_l_db': masterPeakL,
    'master_peak_r_db': masterPeakR,
    'master_rms_l_db': masterRmsL,
    'master_rms_r_db': masterRmsR,
  };
}

void main() {
  testWidgets('renders real engine levels for tracks and master',
      (tester) async {
    await tester.pumpWidget(_app(_project(), () async => _reading()));
    await tester.pump(const Duration(milliseconds: 300));

    final painters = _vuPainters(tester);
    // Two track meters plus master L/R.
    expect(painters, hasLength(4));

    final levels = painters.map((p) => p.level as double).toList();
    final peaks = painters.map((p) => p.peak as double).toList();

    // Track bars use RMS; master bars use per-channel RMS.
    expect(levels, contains(closeTo(-9.0, 0.01)));
    expect(levels, contains(closeTo(-12.0, 0.01)));
    expect(levels, contains(closeTo(-10.0, 0.01)));
    expect(levels, contains(closeTo(-11.0, 0.01)));

    // Peak holds use the engine's peak values.
    expect(peaks, contains(closeTo(-3.0, 0.01)));
    expect(peaks, contains(closeTo(-1.0, 0.01)));
    expect(peaks, contains(closeTo(-2.0, 0.01)));
    expect(peaks, contains(closeTo(-4.0, 0.01)));
  });

  testWidgets('no engine readings leave the meters at silence', (tester) async {
    await tester.pumpWidget(_app(_project(), () async => null));
    await tester.pump(const Duration(milliseconds: 300));

    final levels = _vuPainters(tester).map((p) => p.level as double);
    expect(levels, everyElement(closeTo(-60.0, 0.01)));
  });

  testWidgets('stale readings decay back to silence', (tester) async {
    var calls = 0;
    await tester.pumpWidget(_app(_project(), () async {
      calls++;
      return calls == 1 ? _reading() : null;
    }));

    await tester.pump(const Duration(milliseconds: 300));
    final liveLevels = _vuPainters(tester).map((p) => p.level as double);
    expect(liveLevels, contains(closeTo(-9.0, 0.01)));

    // The reading ages out after 400ms, then levels release at 2 dB/50ms.
    await tester.pump(const Duration(milliseconds: 1500));
    final silentLevels = _vuPainters(tester).map((p) => p.level as double);
    expect(silentLevels, everyElement(closeTo(-60.0, 0.01)));
  });

  testWidgets('a repeated reading decays instead of freezing', (tester) async {
    // The engine keeps returning its last snapshot while paused; only a new
    // sequence proves fresh audio. A frozen sequence must fall to silence.
    await tester.pumpWidget(
      _app(_project(), () async => _reading(sequence: 42)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      _vuPainters(tester).map((p) => p.level as double),
      contains(closeTo(-9.0, 0.01)),
    );

    await tester.pump(const Duration(milliseconds: 1600));
    expect(
      _vuPainters(tester).map((p) => p.level as double),
      everyElement(closeTo(-60.0, 0.01)),
    );
  });

  testWidgets('new sequences keep the meters live', (tester) async {
    var sequence = 0;
    await tester.pumpWidget(_app(_project(), () async {
      sequence++;
      return _reading(sequence: sequence);
    }));

    await tester.pump(const Duration(milliseconds: 1200));
    expect(
      _vuPainters(tester).map((p) => p.level as double),
      contains(closeTo(-9.0, 0.01)),
    );
  });

  testWidgets('clipping levels latch the clip indicators', (tester) async {
    await tester.pumpWidget(_app(
      _project(),
      () async => _reading(
        trackPeak: 1.5,
        videoPeak: 0.0,
        masterPeakL: 1.5,
        masterPeakR: 0.0,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));

    final clipped = _vuPainters(tester)
        .map((p) => p.clipped as bool)
        .where((value) => value)
        .length;
    expect(clipped, greaterThanOrEqualTo(1));
  });

  testWidgets('shows a placeholder when the project has no tracks',
      (tester) async {
    await tester.pumpWidget(_app(
      const ProjectModel(
        id: 'empty',
        name: 'Empty',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30,
        tracks: [],
      ),
      () async => null,
    ));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('No tracks'), findsOneWidget);
  });
}
