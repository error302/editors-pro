import 'package:editors_pro/features/editor/widgets/overlay_layout_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('overlay slider commits once and reloads the saved value',
      (tester) async {
    final applied = <(int, String, double)>[];
    final reads = <int>[];
    final values = {
      'position_x': .25,
      'position_y': .25,
      'rotation': 0.0,
      'scale': .4,
      'opacity': 1.0,
    };

    Widget panel(int timeMs, {bool playing = false}) => MaterialApp(
          home: Scaffold(
            body: OverlayLayoutPanel(
              timeMs: timeMs,
              revision: 0,
              enabled: true,
              playing: playing,
              load: (at) async {
                reads.add(at);
                return Map.of(values);
              },
              apply: (at, property, value) async {
                applied.add((at, property, value));
                values[property] = value;
              },
            ),
          ),
        );

    await tester.pumpWidget(panel(1900));
    await tester.pumpAndSettle();
    final slider = find.byKey(const ValueKey('overlay-position_x'));
    tester.widget<Slider>(slider).onChanged!(-.4);
    await tester.pump();
    expect(applied, isEmpty);
    tester.widget<Slider>(slider).onChangeEnd!(-.4);
    await tester.pumpAndSettle();
    expect(applied, [(1900, 'position_x', -.4)]);
    expect(tester.widget<Slider>(slider).value, -.4);

    await tester.pumpWidget(panel(2100, playing: true));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(slider).onChanged, isNull);
    expect(reads, [1900, 1900]);
    await tester.pumpWidget(panel(2300));
    await tester.pumpAndSettle();
    expect(reads, [1900, 1900, 2300]);
  });
}
