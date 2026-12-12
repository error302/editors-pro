import 'package:editors_pro/features/editor/widgets/color_scopes_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Synthetic mid-grey frame scopes (128×480 px of pure grey):
/// waveform/parade columns peak only at code 128, histogram is a
/// single spike at 128, vectorscope sits at the centre.
ScopesData greyScopes() {
  List<int> columnAt(int code) {
    final column = List<int>.filled(256, 0);
    column[code] = 480;
    return column;
  }

  final columns = List.generate(128, (_) => columnAt(128));
  final bins = List<int>.filled(256, 0);
  bins[128] = 128 * 480;
  final grid = List<int>.filled(256 * 256, 0);
  grid[128 * 256 + 128] = 128 * 480;
  return ScopesData(
    waveform: WaveformData(width: 128, columns: columns),
    vectorscope: VectorscopeData(size: 256, grid: grid),
    rgbParade: RgbParadeData(
      width: 128,
      red: columns,
      green: columns,
      blue: columns,
    ),
    histogram: HistogramData(bins: bins),
  );
}

/// Colour-bars frame scopes: six vertical bars (blue/red/magenta/
/// green/cyan/yellow at their BT.709 full-range luma), mirroring the
/// on-device B2 repro where the waveform canvas stayed pure black.
ScopesData colorBarsScopes() {
  const barLuma = [19, 54, 73, 182, 201, 236];
  final columns = <List<int>>[];
  final bins = List<int>.filled(256, 0);
  for (final y in barLuma) {
    for (var x = 0; x < 32; x++) {
      final column = List<int>.filled(256, 0);
      column[y] = 1080;
      columns.add(column);
    }
    bins[y] += 32 * 1080;
  }
  final grid = List<int>.filled(256 * 256, 0);
  grid[128 * 256 + 128] = 192 * 1080;
  List<List<int>> zeroColumns() =>
      List.generate(192, (_) => List<int>.filled(256, 0));
  return ScopesData(
    waveform: WaveformData(width: 192, columns: columns),
    vectorscope: VectorscopeData(size: 256, grid: grid),
    rgbParade: RgbParadeData(
      width: 192,
      red: zeroColumns(),
      green: zeroColumns(),
      blue: zeroColumns(),
    ),
    histogram: HistogramData(bins: bins),
  );
}

Widget hostPanel({
  required ScopesData? scopes,
  bool isStale = false,
  Future<void> Function()? onRequestRefresh,
  double height = 300,
}) {
  return MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 420,
        height: height,
        child: ColorScopesPanel(
          scopes: scopes,
          isStale: isStale,
          autoRefresh: false,
          onRequestRefresh: onRequestRefresh ?? () async {},
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'waveform paints a mid-grey frame at every panel height (B2 regression)',
    (tester) async {
      // B2 root cause: the old _paintColumns lo formula reached −1
      // on the last canvas row at ANY height, throwing mid-paint
      // after the first column — waveform/parade canvas black on
      // device while the histogram (separate painter) rendered.
      for (final height in [120.0, 256.0, 320.0]) {
        await tester
            .pumpWidget(hostPanel(scopes: greyScopes(), height: height));
        expect(
          tester.takeException(),
          isNull,
          reason: 'paint threw at panel height $height',
        );
        // The caption proves the same data reached the widget:
        // grey is fully inside the legal band.
        expect(
          find.text('Legal range 16–235 · 0.0% below · 0.0% above'),
          findsOneWidget,
        );
      }
    },
  );

  testWidgets('waveform paints every colour-bar column (golden)', (
    tester,
  ) async {
    await tester.pumpWidget(hostPanel(scopes: colorBarsScopes()));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(ColorScopesPanel),
      matchesGoldenFile('goldens/scopes_waveform_colorbars.png'),
    );
  });

  testWidgets('RGB parade paints all three channels', (tester) async {
    await tester.pumpWidget(hostPanel(scopes: greyScopes()));
    await tester.tap(find.text('RGB Parade'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    // Parade caption aggregates R+G+B; grey is legal on all three.
    expect(
      find.text('Legal range 16–235 · 0.0% below · 0.0% above'),
      findsOneWidget,
    );
  });

  testWidgets('vectorscope and histogram paint without throwing', (
    tester,
  ) async {
    await tester.pumpWidget(hostPanel(scopes: greyScopes()));
    await tester.tap(find.text('Vectorscope'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Chroma peak 0%'), findsOneWidget);

    await tester.tap(find.text('Histogram'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      find.text('Shadows 0% · midtones 100% · highlights 0%'),
      findsOneWidget,
    );
  });

  testWidgets('measured-but-empty frame shows the honest empty state', (
    tester,
  ) async {
    final empty = greyScopes();
    // Zero every measured count: a zero-size frame.
    final zeroed = ScopesData(
      waveform: WaveformData(
        width: 0,
        columns: const [],
      ),
      vectorscope: VectorscopeData(
        size: 256,
        grid: List<int>.filled(256 * 256, 0),
      ),
      rgbParade: RgbParadeData(
          width: 0, red: const [], green: const [], blue: const []),
      histogram: HistogramData(bins: List<int>.filled(256, 0)),
    );
    expect(empty.waveform.width, 128); // sanity: helper is non-empty
    await tester.pumpWidget(hostPanel(scopes: zeroed));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('nothing measured'), findsOneWidget);
    // Caption agrees: the same empty data, no fake percentages.
    expect(find.text('No frame data yet'), findsOneWidget);
  });

  testWidgets('stale scopes are labelled, not presented as current', (
    tester,
  ) async {
    await tester.pumpWidget(hostPanel(scopes: greyScopes(), isStale: true));
    await tester.pump();
    expect(find.text('STALE'), findsOneWidget);
    expect(find.textContaining('Stale ·'), findsOneWidget);
  });

  testWidgets('failed refresh clears loading and re-enables Refresh', (
    tester,
  ) async {
    await tester.pumpWidget(
      hostPanel(
        scopes: greyScopes(),
        onRequestRefresh: () async => throw StateError('engine gone'),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Refresh'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Refresh'),
    );
    expect(button.onPressed, isNotNull, reason: 'Refresh must be retryable');
  });
}
