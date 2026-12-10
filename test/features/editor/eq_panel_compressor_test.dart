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
