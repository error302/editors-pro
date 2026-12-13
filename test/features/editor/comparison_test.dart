import 'dart:convert';

import 'package:editors_pro/features/editor/widgets/effect_comparison.dart';
import 'package:editors_pro/features/editor/widgets/timeline_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ruler retains hours and distinguishes half seconds', () {
    expect(rulerTimecode(3600500, tenths: true), '1:00:00.5');
    expect(rulerTimecode(60500), '01:00');
  });

  testWidgets(
      'comparison can retry, reveal either side and drag without reloading',
      (tester) async {
    var loads = 0;
    final frame = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');
    await tester.pumpWidget(MaterialApp(home: EffectComparison(load: () async {
      if (++loads == 1) throw StateError('No frame');
      return [frame, frame];
    })));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Frame unavailable. Retry'));
    await tester.pumpAndSettle();
    final divider = find.byKey(const ValueKey('comparison-divider'));
    final handle = find.byIcon(Icons.swap_horiz_rounded);
    final center = tester.getCenter(handle);
    await tester.drag(divider, const Offset(120, 0));
    await tester.pump();
    expect(tester.getCenter(handle).dx, greaterThan(center.dx));
    for (final mode in ['Before', 'After', 'Split']) {
      await tester.tap(find.text(mode));
      await tester.pump();
      expect(handle, mode == 'Split' ? findsOneWidget : findsNothing);
    }
    expect(loads, 2);
  });

  testWidgets('identical frames honestly say there is no visible difference',
      (tester) async {
    final frame = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');
    await tester.pumpWidget(MaterialApp(
        home: EffectComparison(load: () async => [frame, frame])));
    await tester.pumpAndSettle();
    expect(find.textContaining('No visible difference'), findsOneWidget);
  });

  testWidgets('differing frames show no identical-frames notice',
      (tester) async {
    final white = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');
    final transparent = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=');
    await tester.pumpWidget(MaterialApp(
        home: EffectComparison(load: () async => [white, transparent])));
    await tester.pumpAndSettle();
    expect(find.textContaining('No visible difference'), findsNothing);
    expect(find.byIcon(Icons.swap_horiz_rounded), findsOneWidget);
  });

  testWidgets('a short frame list uses the retry state instead of crashing',
      (tester) async {
    var loads = 0;
    final frame = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');
    await tester.pumpWidget(MaterialApp(
        home: EffectComparison(load: () async {
      return ++loads == 1 ? [frame] : [frame, frame];
    })));
    await tester.pumpAndSettle();
    expect(find.text('Frame unavailable. Retry'), findsOneWidget);
    await tester.tap(find.text('Frame unavailable. Retry'));
    await tester.pumpAndSettle();
    expect(loads, 2);
    expect(find.byKey(const ValueKey('comparison-divider')), findsOneWidget);
  });
}
