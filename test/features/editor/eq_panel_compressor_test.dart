import 'package:editors_pro/features/editor/widgets/eq_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app({
  GainReductionReader? reader,
  String? trackId = 'audio-1',
  EqSettings? initialSettings,
  void Function(EqSettings)? onChanged,
}) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: EqPanel(
          trackId: trackId,
          gainReductionReader: reader,
          initialSettings: initialSettings,
          onChanged: onChanged ?? (_) {},
        ),
      ),
    ),
  );
}

Finder _compressorSwitch() {
  return find.descendant(
    of: find
        .ancestor(of: find.text('Compressor'), matching: find.byType(Row))
        .first,
    matching: find.byType(Switch),
  );
}

void main() {
  testWidgets('compressor controls are hidden until the stage is enabled',
      (tester) async {
    EqSettings? latest;
    await tester.pumpWidget(_app(onChanged: (settings) => latest = settings));

    expect(find.text('Threshold'), findsNothing);
    expect(find.text('Reduction'), findsNothing);

    final compressorSwitch = _compressorSwitch();
    await tester.ensureVisible(compressorSwitch);
    await tester.pumpAndSettle();
    await tester.tap(compressorSwitch);
    await tester.pump();

    expect(latest?.compressorEnabled, isTrue);
    expect(find.text('Threshold'), findsOneWidget);
    expect(find.text('Ratio'), findsOneWidget);
    expect(find.text('Attack'), findsOneWidget);
    expect(find.text('Release'), findsOneWidget);
    expect(find.text('Makeup'), findsOneWidget);
    expect(find.text('Reduction'), findsOneWidget);
  });

  testWidgets('shows the measured reduction for the selected track',
      (tester) async {
    await tester.pumpWidget(
      _app(
        initialSettings: EqSettings.flat.copyWith(compressorEnabled: true),
        reader: () async => {
          'sequence': 1,
          'tracks': [
            {'track_id': 'other', 'gain_reduction_db': 20.0},
            {'track_id': 'audio-1', 'gain_reduction_db': 4.5},
          ],
        },
      ),
    );

    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('-4.5 dB'), findsOneWidget);
    expect(find.text('-20.0 dB'), findsNothing);
  });

  testWidgets('a repeated meter snapshot decays instead of freezing',
      (tester) async {
    await tester.pumpWidget(
      _app(
        initialSettings: EqSettings.flat.copyWith(compressorEnabled: true),
        reader: () async => {
          'sequence': 7,
          'tracks': [
            {'track_id': 'audio-1', 'gain_reduction_db': 6.0},
          ],
        },
      ),
    );

    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('-6.0 dB'), findsOneWidget);

    // Same sequence every poll: the engine rendered no new audio, so the
    // readout must fall back to 0 dB instead of showing a frozen value.
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('-0.0 dB'), findsOneWidget);
  });

  test('EqSettings.fromJson parses stored native EQ incl. compressor', () {
    final settings = EqSettings.fromJson({
      'enabled': false,
      'high_pass_hz': 120,
      'low_pass_hz': 18000,
      'bands': [
        {'frequency': 250, 'gain_db': 3.5, 'q': 1.4, 'enabled': true},
        {'frequency': 1000, 'gain_db': -2, 'q': 0.8, 'enabled': false},
      ],
      'compressor': {
        'enabled': true,
        'threshold_db': -14,
        'ratio': 3,
        'attack_ms': 5,
        'release_ms': 80,
        'makeup_gain_db': 2.5,
      },
    });

    expect(settings.enabled, isFalse);
    expect(settings.highPassHz, 120);
    expect(settings.lowPassHz, 18000);
    // Exactly 8 bands: parsed first, flat defaults pad the rest.
    expect(settings.bands, hasLength(8));
    expect(settings.bands[0].gain, 3.5);
    expect(settings.bands[0].q, 1.4);
    expect(settings.bands[0].enabled, isTrue);
    expect(settings.bands[1].gain, -2);
    expect(settings.bands[2].frequency, EqSettings.flat.bands[2].frequency);
    expect(settings.compressorEnabled, isTrue);
    expect(settings.thresholdDb, -14);
    expect(settings.ratio, 3);
    expect(settings.attackMs, 5);
    expect(settings.releaseMs, 80);
    expect(settings.makeupGainDb, 2.5);
  });

  test('EqSettings.fromJson defaults compressor when block is missing', () {
    final settings = EqSettings.fromJson({
      'enabled': true,
      'high_pass_hz': 80,
      'low_pass_hz': 20000,
      'bands': [],
    });

    expect(settings.bands, hasLength(8));
    expect(settings.compressorEnabled, isFalse);
    expect(settings.thresholdDb, -20);
    expect(settings.ratio, 4);
  });

  testWidgets('no polling happens without a track id', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      _app(
        trackId: null,
        initialSettings: EqSettings.flat.copyWith(compressorEnabled: true),
        reader: () async {
          calls++;
          return null;
        },
      ),
    );

    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, 0);
  });
}
