import 'package:editors_pro/features/editor/widgets/color_scopes_panel.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds one 256-entry scope column with count/total distributed as
/// given by luma value.
List<int> columnWith(Map<int, int> counts) {
  final column = List<int>.filled(256, 0);
  counts.forEach((y, count) => column[y] = count);
  return column;
}

ScopesData scopesWith({
  List<List<int>>? waveformColumns,
  List<int>? histogramBins,
  List<int>? vectorscopeGrid,
}) {
  final bins = histogramBins ?? List<int>.filled(256, 0);
  final columns = waveformColumns ?? [List<int>.filled(256, 0)];
  return ScopesData(
    waveform: WaveformData(width: columns.length, columns: columns),
    vectorscope: VectorscopeData(
      size: 256,
      grid: vectorscopeGrid ?? List<int>.filled(256 * 256, 0),
    ),
    rgbParade: RgbParadeData(
      width: columns.length,
      red: columns,
      green: columns,
      blue: columns,
    ),
    histogram: HistogramData(bins: bins),
  );
}

void main() {
  group('scopesLegalRangeCaption', () {
    test('counts strictly below 16 and strictly above 235', () {
      // 0→below, 16→legal floor (not below), 235→legal ceiling
      // (not above), 255→above. Total 40: 25.0% each side.
      final caption = scopesLegalRangeCaption([
        [
          columnWith({0: 10, 16: 10, 235: 10, 255: 10})
        ],
      ]);
      expect(
        caption,
        'Legal range 16–235 · 25.0% below · 25.0% above',
      );
    });

    test('sums across every column set (parade is not red-only)', () {
      // Red fully legal, green fully below, blue fully above:
      // the combined caption must show both violations at 33.3%.
      final caption = scopesLegalRangeCaption([
        [
          columnWith({128: 30})
        ],
        [
          columnWith({0: 30})
        ],
        [
          columnWith({255: 30})
        ],
      ]);
      expect(caption, contains('33.3% below'));
      expect(caption, contains('33.3% above'));
    });

    test('empty data is reported honestly', () {
      expect(scopesLegalRangeCaption([[]]), 'No frame data yet');
      expect(
        scopesLegalRangeCaption([
          [List<int>.filled(256, 0)],
        ]),
        'No frame data yet',
      );
    });
  });

  group('scopesHistogramCaption', () {
    test('buckets are luma quarters 0–63 / 64–191 / 192–255', () {
      final bins = List<int>.filled(256, 0);
      bins[0] = 10; // shadow
      bins[63] = 15; // shadow (last shadow bin)
      bins[64] = 20; // midtone (first mid bin)
      bins[191] = 5; // midtone (last mid bin)
      bins[192] = 25; // highlight (first highlight bin)
      bins[255] = 25; // highlight
      // Total 100 → shadows 25%, midtones 25%, highlights 50%.
      expect(
        scopesHistogramCaption(bins),
        'Shadows 25% · midtones 25% · highlights 50%',
      );
    });

    test('empty histogram reports no data', () {
      expect(
        scopesHistogramCaption(List<int>.filled(256, 0)),
        'No frame data yet',
      );
    });
  });

  group('scopesChromaPeakPercent / scopesChromaCaption', () {
    List<int> gridWithCell(int cb, int cr) {
      final grid = List<int>.filled(256 * 256, 0);
      grid[cr * 256 + cb] = 16;
      return grid;
    }

    test('neutral grey peaks at 0% (centre)', () {
      final vs = VectorscopeData(size: 256, grid: gridWithCell(128, 128));
      expect(scopesChromaPeakPercent(vs), 0);
      expect(scopesChromaCaption(vs), contains('Chroma peak 0%'));
    });

    test('pure green peaks at 119% of plot radius (not clamped)', () {
      // Full-range BT.709 pure green: Cb=29, Cr=12 → offsets
      // (−99, −116), radius ≈152.5 → 152.5/128 ≈ 119%.
      final vs = VectorscopeData(size: 256, grid: gridWithCell(29, 12));
      expect(scopesChromaPeakPercent(vs), 119);
    });

    test('pure red cell maps to 102% (offsets −29, +127)', () {
      // Cb=99, Cr=255 → offsets (−29, +127), radius ≈130.3 → 102%.
      final vs = VectorscopeData(size: 256, grid: gridWithCell(99, 255));
      expect(scopesChromaPeakPercent(vs), 102);
    });

    test('empty grid reports no data instead of a fake 0%', () {
      final vs =
          VectorscopeData(size: 256, grid: List<int>.filled(256 * 256, 0));
      expect(scopesChromaCaption(vs), 'No frame data yet');
      expect(scopesChromaPeakPercent(vs), 0);
    });
  });

  group('scopesDataIsEmpty', () {
    test('zero-pixel measurement is empty', () {
      expect(scopesDataIsEmpty(scopesWith()), isTrue);
    });

    test('solid black frame is NOT empty (pixels counted at Y=0)', () {
      final bins = List<int>.filled(256, 0);
      bins[0] = 2073600; // 1920×1080 black pixels
      expect(scopesDataIsEmpty(scopesWith(histogramBins: bins)), isFalse);
    });
  });
}
