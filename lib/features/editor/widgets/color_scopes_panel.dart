import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/studio_motion.dart';

/// Phase F: Color Scopes panel.
///
/// Renders four broadcast-grade scopes from the current frame:
/// - Waveform (Y luma distribution per column)
/// - Vectorscope (Cb-Cr chroma plane)
/// - RGB Parade (three waveforms for R, G, B)
/// - Histogram (luma distribution)
///
/// Plus a "legal range" overlay showing the 16–235 luma band.
///
/// All numbers/captions derive from the same full-range BT.709
/// transform the engine uses (Y 0–255 vs the 16–235 legal band; see
/// the pure functions below and engine/src/analysis/scopes.rs).
///
/// The amateur move is to grade by eye on an uncalibrated screen. The pro
/// move is to grade to the scopes. See persona/skills/color-scopes/SKILL.md.
class ColorScopesPanel extends StatefulWidget {
  const ColorScopesPanel({
    required this.onRequestRefresh,
    super.key,
    this.scopes,
    this.autoRefresh = false,
    this.isStale = false,
    this.onAutoBalance,
    this.autoBalanceDisabledReason,
  });

  /// Called when the user wants to refresh the scopes from the current
  /// frame. The parent should call `compute_scopes` via the bridge and
  /// pass the resulting `Scopes` data to this widget via `scopes`.
  /// Awaited by the panel so its loading state always clears, even
  /// when the refresh fails or finds no frame.
  final Future<void> Function() onRequestRefresh;

  /// Pre-computed scopes data (from `compute_scopes` bridge method).
  /// If null, the widget shows a placeholder prompting the user to refresh.
  final ScopesData? scopes;

  /// Compute scopes once when the panel opens instead of waiting for a tap.
  final bool autoRefresh;

  /// True when [scopes] were measured at an older playhead/revision
  /// than the one currently displayed. The panel labels them STALE
  /// instead of presenting them as current; the parent re-measures
  /// automatically while paused.
  final bool isStale;

  /// One-tap auto-balance of the clip at the playhead, derived by
  /// the engine from the measured frame. Null hides the button.
  final Future<void> Function()? onAutoBalance;

  /// Why [onAutoBalance] is currently unavailable (no clip selected,
  /// no frame measured yet, playback running…). Shown as the
  /// button's tooltip while it is disabled; null enables the button.
  final String? autoBalanceDisabledReason;

  @override
  State<ColorScopesPanel> createState() => _ColorScopesPanelState();
}

class _ColorScopesPanelState extends State<ColorScopesPanel> {
  ScopeType _selected = ScopeType.waveform;

  @override
  void initState() {
    super.initState();
    if (widget.autoRefresh && widget.scopes == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(_doRefresh());
      });
    }
  }

  bool _loading = false;
  int _scopesVersion = 0;

  @override
  void didUpdateWidget(ColorScopesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scopes != null && widget.scopes != oldWidget.scopes) {
      _scopesVersion++;
      if (_loading) _loading = false;
    }
  }

  void _requestRefresh() => unawaited(_doRefresh());

  /// Runs one refresh and always clears [_loading] afterwards.
  /// (Previously a failed/empty refresh left the spinner and a
  /// permanently disabled Refresh button, because loading was only
  /// cleared when new non-null scopes arrived via didUpdateWidget.)
  Future<void> _doRefresh() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      await widget.onRequestRefresh();
    } catch (_) {
      // The parent surfaces failures (snackbar); the panel only needs
      // to stop spinning so the user can retry.
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// One-line, numbers-first caption for the selected scope, computed
  /// by the pure top-level functions below from the same DTO the
  /// painters draw.
  String _captionFor(ScopesData data) {
    switch (_selected) {
      case ScopeType.waveform:
        return scopesLegalRangeCaption([data.waveform.columns]);
      case ScopeType.rgbParade:
        // All three channels, not just red: a green/blue clip must
        // not hide behind a red-only caption.
        return scopesLegalRangeCaption([
          data.rgbParade.red,
          data.rgbParade.green,
          data.rgbParade.blue,
        ]);
      case ScopeType.vectorscope:
        return scopesChromaCaption(data.vectorscope);
      case ScopeType.histogram:
        return scopesHistogramCaption(data.histogram.bins);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.scopes;
    // A measured-but-empty frame (zero pixels counted) must render an
    // honest empty state, not graticule lines that look like data.
    // A solid black frame is NOT empty: its histogram total is the
    // full pixel count at Y=0.
    final measuredEmpty = data != null && scopesDataIsEmpty(data);
    final showStale = widget.isStale && data != null && !measuredEmpty;
    return LayoutBuilder(builder: (context, constraints) {
      final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The scope itself is the feature: it gets every spare pixel.
        // Selector and actions sit underneath it, grouped by spacing
        // only — no duplicate dock/panel headings, no filler boxes.
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: Colors.black,
              border: Border.all(
                color: AppTheme.textSecondary.withValues(alpha: 0.3),
              ),
              borderRadius: BorderRadius.circular(10),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (data == null && !_loading)
                    const Center(
                      child: Text(
                        'No frame measured yet',
                        style: TextStyle(color: AppTheme.textSecondary),
                      ),
                    )
                  else if (measuredEmpty)
                    const Center(
                      child: Text(
                        'No frame data — nothing measured at the playhead',
                        style: TextStyle(color: AppTheme.textSecondary),
                      ),
                    )
                  else if (data != null)
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      reverseDuration: const Duration(milliseconds: 140),
                      switchInCurve: Curves.easeOut,
                      switchOutCurve: Curves.easeIn,
                      child: CustomPaint(
                        key: ValueKey(_selected),
                        painter: _ScopePainter(
                          scopeType: _selected,
                          data: data,
                        ),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  if (showStale)
                    const Positioned(
                      left: 10,
                      top: 10,
                      child: Text(
                        'STALE',
                        style: TextStyle(
                          color: Colors.amber,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.2,
                        ),
                      ),
                    ),
                  if (_loading)
                    const Positioned(
                      right: 10,
                      bottom: 10,
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppTheme.scopeTrace,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: AppTheme.spacing8),
        StudioSegmented(
          items: const ['Waveform', 'Vectorscope', 'RGB Parade', 'Histogram'],
          index: _selected.index,
          semanticLabel: 'Scope type',
          onChanged: (i) => setState(() => _selected = ScopeType.values[i]),
        ),
        const SizedBox(height: AppTheme.spacing8),
        Row(
          children: [
            Expanded(
              child: Text(
                _loading
                    ? 'Reading frame…'
                    : (data == null
                        ? 'Refresh reads the frame under the playhead'
                        : (showStale
                            ? 'Stale · ${_captionFor(data)}'
                            : _captionFor(data))),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppTheme.textSecondary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(width: AppTheme.spacing8),
            if (widget.onAutoBalance != null) ...[
              Tooltip(
                message: widget.autoBalanceDisabledReason ??
                    'Balance the clip at the playhead from its measured median luma',
                child: IgnorePointer(
                  ignoring: widget.autoBalanceDisabledReason != null,
                  child: FilledButton.tonalIcon(
                    key: const ValueKey('scopes-auto-balance'),
                    onPressed: widget.autoBalanceDisabledReason == null
                        ? () => unawaited(widget.onAutoBalance!())
                        : null,
                    icon: const Icon(Icons.auto_fix_high, size: 17),
                    label: const Text('Auto balance'),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppTheme.spacing8),
            ],
            TweenAnimationBuilder<double>(
              key: ValueKey(_scopesVersion),
              tween: Tween(begin: 1.18, end: 1.0),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              builder: (context, scale, child) =>
                  Transform.scale(scale: scale, child: child),
              child: FilledButton.tonalIcon(
                onPressed: _loading ? null : _requestRefresh,
                icon: const Icon(Icons.refresh, size: 17),
                label: const Text('Refresh'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ),
          ],
        ),
      ],
    );
      if (constraints.maxHeight >= 186) return content;
      return SingleChildScrollView(child: SizedBox(height: 186, child: content));
    });
  }
}

enum ScopeType { waveform, vectorscope, rgbParade, histogram }

// ── Caption math (pure, unit-tested) ────────────────────────────────────
//
// These functions are the single definition of the numbers in the
// caption line, computed from the same DTO the painters draw. The
// engine emits full-range BT.709 codes (Y and per-channel values
// 0–255); "legal" is the 16–235 band applied to those codes — the
// same band the legal-range overlay lines and the histogram legal
// verticals are drawn at, and the same test the engine's
// count_out_of_range_pixels applies.

/// Legal-range caption over one or more column sets (waveform Y, or
/// R+G+B for the parade). Below = codes 0–15, above = codes 236–255.
String scopesLegalRangeCaption(List<List<List<int>>> columnSets) {
  var total = 0, below = 0, above = 0;
  for (final columns in columnSets) {
    for (final column in columns) {
      for (var y = 0; y < column.length && y < 256; y++) {
        total += column[y];
        if (y < 16) below += column[y];
        if (y > 235) above += column[y];
      }
    }
  }
  if (total == 0) return 'No frame data yet';
  String pct(int v) => '${(v * 100 / total).toStringAsFixed(1)}%';
  return 'Legal range 16–235 · ${pct(below)} below · ${pct(above)} above';
}

/// Chroma peak as a percentage of the plot radius to the edge
/// midpoint (offset 128 CbCr units = 100%). Genuinely saturated
/// colours exceed 100% in full-range BT.709 (pure green peaks at
/// ≈119%, radius ≈152) — that is reported, not clamped away.
/// Returns 0 when the grid holds no measured pixels.
int scopesChromaPeakPercent(VectorscopeData vs) {
  if (vs.size <= 0 || vs.grid.isEmpty) return 0;
  final center = vs.size / 2;
  var peakRadius = 0.0;
  final cells = math.min(vs.grid.length, vs.size * vs.size);
  for (var i = 0; i < cells; i++) {
    if (vs.grid[i] == 0) continue;
    final dx = (i % vs.size) - center;
    final dy = (i ~/ vs.size) - center;
    final r = math.sqrt(dx * dx + dy * dy);
    if (r > peakRadius) peakRadius = r;
  }
  if (center <= 0) return 0;
  return (peakRadius / center * 100).round();
}

/// Vectorscope caption: chroma peak + the skin-tone I-line note.
String scopesChromaCaption(VectorscopeData vs) {
  final hasData = vs.grid.any((v) => v != 0);
  if (!hasData) return 'No frame data yet';
  final pct = scopesChromaPeakPercent(vs);
  return 'Chroma peak $pct% of plot radius · skin tones ride the I-line';
}

/// Histogram bucket caption. Buckets are quarters of the full-range
/// luma scale: shadows 0–63, midtones 64–191, highlights 192–255.
String scopesHistogramCaption(List<int> bins) {
  var shadows = 0, mids = 0, highlights = 0, total = 0;
  for (var i = 0; i < bins.length; i++) {
    final count = bins[i];
    total += count;
    if (i < 64) {
      shadows += count;
    } else if (i < 192) {
      mids += count;
    } else {
      highlights += count;
    }
  }
  if (total == 0) return 'No frame data yet';
  String pct(int v) => '${(v * 100 / total).round()}%';
  return 'Shadows ${pct(shadows)} · midtones ${pct(mids)} · highlights ${pct(highlights)}';
}

/// True when a measured DTO contains no pixels at all (zero-size
/// frame). A solid black frame is not empty by this definition.
bool scopesDataIsEmpty(ScopesData data) =>
    data.histogram.bins.every((v) => v == 0);

/// Plain-Dart representation of the scopes data (mirrors the Rust struct).
/// The bridge call returns JSON; the parent widget parses it into this.
class ScopesData {
  ScopesData({
    required this.waveform,
    required this.vectorscope,
    required this.rgbParade,
    required this.histogram,
  });
  final WaveformData waveform;
  final VectorscopeData vectorscope;
  final RgbParadeData rgbParade;
  final HistogramData histogram;
}

class WaveformData {
  // width × 256
  WaveformData({required this.width, required this.columns});
  final int width;
  final List<List<int>> columns;
}

class VectorscopeData {
  // size × size
  VectorscopeData({required this.size, required this.grid});
  final int size;
  final List<int> grid;
}

class RgbParadeData {
  RgbParadeData({
    required this.width,
    required this.red,
    required this.green,
    required this.blue,
  });
  final int width;
  final List<List<int>> red, green, blue;
}

class HistogramData {
  // 256
  HistogramData({required this.bins});
  final List<int> bins;
}

/// Paints the selected scope on a black canvas.
class _ScopePainter extends CustomPainter {
  _ScopePainter({required this.scopeType, required this.data});
  final ScopeType scopeType;
  final ScopesData data;

  @override
  void paint(Canvas canvas, Size size) {
    switch (scopeType) {
      case ScopeType.waveform:
        _paintWaveform(canvas, size, data.waveform);
        _paintLegalRangeOverlay(canvas, size);
        break;
      case ScopeType.vectorscope:
        _paintVectorscope(canvas, size, data.vectorscope);
        _paintVectorscopeOverlay(canvas, size);
        break;
      case ScopeType.rgbParade:
        _paintRgbParade(canvas, size, data.rgbParade);
        _paintLegalRangeOverlay(canvas, size);
        break;
      case ScopeType.histogram:
        _paintHistogram(canvas, size, data.histogram);
        break;
    }
  }

  void _paintWaveform(Canvas canvas, Size size, WaveformData wf) {
    _paintColumns(canvas, Rect.fromLTWH(0, 0, size.width, size.height),
        wf.columns, AppTheme.scopeTrace);
  }

  /// Bucketed waveform paint: source columns/luma rows are aggregated
  /// (max) into canvas pixel cells instead of drawing one rect per
  /// source cell (1920×256 ≈ 500k rects before, jank on every refresh).
  void _paintColumns(
    Canvas canvas,
    Rect rect,
    List<List<int>> columns,
    Color color,
  ) {
    if (columns.isEmpty || rect.width <= 0 || rect.height <= 0) return;
    final maxCount = columns
        .expand((c) => c)
        .fold(0, (a, b) => a > b ? a : b)
        .toDouble()
        .clamp(1.0, double.infinity);
    final pxW = rect.width.floor().clamp(1, columns.length);
    final pxH = rect.height.floor().clamp(1, 256);
    final paint = Paint()..style = PaintingStyle.fill;
    for (var px = 0; px < pxW; px++) {
      final x0 = (px * columns.length / pxW).floor();
      final x1 = ((px + 1) * columns.length / pxW)
          .ceil()
          .clamp(x0 + 1, columns.length);
      for (var py = 0; py < pxH; py++) {
        // Partition luma 0–255 into pxH contiguous bands, top band =
        // highest luma. Band py covers t ∈ [t0, t1) measured down
        // from the top, i.e. luma [256−t1, 255−t0] inclusive.
        // (The previous lo formula, 255−t1, reached −1 on the last
        // row for every canvas height: the paint threw a RangeError
        // after drawing only the first canvas column, leaving the
        // waveform/parade black and the legal overlay undrawn —
        // the on-device B2 failure. Histogram was unaffected
        // because it uses a separate painter.)
        final t0 = (py * 256 / pxH).floor();
        final t1 = ((py + 1) * 256 / pxH).floor();
        final hi = (255 - t0).clamp(0, 255);
        final lo = (256 - t1).clamp(0, 255);
        if (lo > hi) continue;
        var count = 0;
        for (var x = x0; x < x1; x++) {
          final column = columns[x];
          final yEnd = math.min(hi, column.length - 1);
          for (var y = lo; y <= yEnd; y++) {
            if (column[y] > count) count = column[y];
          }
        }
        if (count == 0) continue;
        final alpha = math.sqrt(count / maxCount).clamp(0.0, 1.0);
        paint.color = color.withValues(alpha: alpha);
        canvas.drawRect(
          Rect.fromLTWH(
            rect.left + px * rect.width / pxW,
            rect.top + py * rect.height / pxH,
            rect.width / pxW + 1,
            rect.height / pxH + 1,
          ),
          paint,
        );
      }
    }
  }

  /// The square plot rect the vectorscope grid is drawn into.
  Rect _vectorscopePlotRect(Size size) {
    final side = size.shortestSide;
    return Rect.fromLTWH(
      (size.width - side) / 2,
      (size.height - side) / 2,
      side,
      side,
    );
  }

  void _paintVectorscope(Canvas canvas, Size size, VectorscopeData vs) {
    if (vs.size <= 0 || vs.grid.length < vs.size * vs.size) return;
    final paint = Paint()..style = PaintingStyle.fill;
    final maxCount = vs.grid
        .fold(0, (a, b) => a > b ? a : b)
        .toDouble()
        .clamp(1.0, double.infinity);
    final plot = _vectorscopePlotRect(size);
    // Bucket source cells into canvas pixel cells (max), like waveforms.
    final px = plot.width.floor().clamp(1, vs.size);
    for (var py = 0; py < px; py++) {
      // The engine grid's row 0 is Cr=-128; broadcast vectorscopes plot
      // +Cr (red) UP, so canvas rows mirror the grid vertically.
      final y1 = vs.size - (py * vs.size / px).floor();
      final y0 = vs.size - ((py + 1) * vs.size / px).ceil().clamp(1, vs.size);
      for (var px2 = 0; px2 < px; px2++) {
        final x0 = (px2 * vs.size / px).floor();
        final x1 = ((px2 + 1) * vs.size / px).ceil().clamp(x0 + 1, vs.size);
        var count = 0;
        for (var y = y0; y < y1; y++) {
          for (var x = x0; x < x1; x++) {
            final v = vs.grid[y * vs.size + x];
            if (v > count) count = v;
          }
        }
        if (count == 0) continue;
        final alpha = math.sqrt(count / maxCount).clamp(0.0, 1.0);
        paint.color = AppTheme.scopeTrace.withValues(alpha: alpha);
        canvas.drawRect(
          Rect.fromLTWH(
            plot.left + px2 * plot.width / px,
            plot.top + py * plot.height / px,
            plot.width / px + 1,
            plot.height / px + 1,
          ),
          paint,
        );
      }
    }
  }

  void _paintVectorscopeOverlay(Canvas canvas, Size size) {
    // Anchored to the actual plot rect (the painted grid is centred
    // there, not at the canvas centre when the canvas is wide).
    //
    // Skin-tone I-line direction, derived from the engine's own
    // full-range BT.709 transform (engine/src/analysis/scopes.rs):
    // reference skin RGB(220,170,140) maps to CbCr offsets
    // (Cb−128, Cr−128) = (−21, +26). The plot uses the broadcast
    // convention (+Cb right, +Cr UP — the painter mirrors the
    // engine grid vertically), so the canvas direction to skin
    // clusters is atan2(−26, −21) ≈ −128.9° (up-left). The I-line
    // is drawn as a full line through the centre along this axis.
    final plot = _vectorscopePlotRect(size);
    final center = plot.center;
    final radius = plot.shortestSide / 2;
    const angle = -128.9 * math.pi / 180.0;
    // Saturation graticule: 100% = plot radius (offset 128, the edge
    // midpoint the caption's chroma-peak % is measured against);
    // saturated colours legitimately plot outside the 100% circle.
    final graticulePaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.18)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawCircle(center, radius * 0.5, graticulePaint);
    canvas.drawCircle(center, radius, graticulePaint);
    // Hue graticule labels at the standard vectorscope positions
    // (math angles from +Cb, +Cr up; canvas y is flipped). Angles
    // are the engine transform's pure-colour directions: R≈102.9°,
    // Mg≈49.5°, B≈−5.4°, Cy≈−77.1°, G≈−130.5°, Yl≈174.6°.
    const hueLabels = [
      ('R', 102.9),
      ('Mg', 49.5),
      ('B', -5.4),
      ('Cy', -77.1),
      ('G', -130.5),
      ('Yl', 174.6),
    ];
    final labelPaint = TextPainter(
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
    );
    for (final (label, degrees) in hueLabels) {
      final radians = degrees * math.pi / 180.0;
      final at = Offset(
        center.dx + radius * 0.82 * math.cos(radians),
        center.dy - radius * 0.82 * math.sin(radians),
      );
      labelPaint.text = TextSpan(
        text: label,
        style: const TextStyle(
          color: Colors.white70,
          fontSize: 9,
          fontWeight: FontWeight.w600,
        ),
      );
      labelPaint.layout();
      labelPaint.paint(
        canvas,
        at - Offset(labelPaint.width / 2, labelPaint.height / 2),
      );
    }
    final paint = Paint()
      ..color = Colors.yellow.withValues(alpha: 0.5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawLine(
      Offset(
        center.dx - radius * math.cos(angle),
        center.dy - radius * math.sin(angle),
      ),
      Offset(
        center.dx + radius * math.cos(angle),
        center.dy + radius * math.sin(angle),
      ),
      paint,
    );
    // Center cross
    final crossPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.3)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawLine(
      Offset(center.dx - 10, center.dy),
      Offset(center.dx + 10, center.dy),
      crossPaint,
    );
    canvas.drawLine(
      Offset(center.dx, center.dy - 10),
      Offset(center.dx, center.dy + 10),
      crossPaint,
    );
  }

  void _paintRgbParade(Canvas canvas, Size size, RgbParadeData parade) {
    final third = size.width / 3;
    _paintSingleParade(
      canvas,
      Rect.fromLTWH(0, 0, third, size.height),
      parade.red,
      Colors.red,
    );
    _paintSingleParade(
      canvas,
      Rect.fromLTWH(third, 0, third, size.height),
      parade.green,
      Colors.green,
    );
    _paintSingleParade(
      canvas,
      Rect.fromLTWH(third * 2, 0, third, size.height),
      parade.blue,
      Colors.blue,
    );
  }

  void _paintSingleParade(
    Canvas canvas,
    Rect rect,
    List<List<int>> data,
    Color color,
  ) {
    _paintColumns(canvas, rect, data, color);
  }

  void _paintHistogram(Canvas canvas, Size size, HistogramData hist) {
    if (hist.bins.isEmpty) return;
    final maxCount = hist.bins
        .fold(0, (a, b) => a > b ? a : b)
        .toDouble()
        .clamp(1.0, double.infinity);
    final paint = Paint()
      ..color = AppTheme.scopeTrace.withValues(alpha: 0.85)
      ..style = PaintingStyle.fill;
    // The x-axis is always the full 0–255 luma scale (256 bins),
    // regardless of how many bins a malformed DTO carries.
    final barWidth = size.width / 256.0;
    final binCount = math.min(256, hist.bins.length);
    for (var i = 0; i < binCount; i++) {
      final h = (hist.bins[i] / maxCount) * size.height;
      canvas.drawRect(
        Rect.fromLTWH(i * barWidth, size.height - h, barWidth + 1, h),
        paint,
      );
    }
    // Legal-range bounds are verticals here: the histogram x-axis IS
    // luma. Bin i spans [i/256, (i+1)/256) of the width, so the
    // legal/illegal boundary below is at bin 16's left edge (16/256)
    // and the one above at bin 236's left edge (236/256 — the first
    // illegal bin). This matches the caption's <16 / >235 test.
    final legalPaint = Paint()
      ..color = AppTheme.scopeTrace.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    for (final legalX in [16 / 256.0, 236 / 256.0]) {
      final x = legalX * size.width;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), legalPaint);
    }
  }

  void _paintLegalRangeOverlay(Canvas canvas, Size size) {
    // The waveform painter maps 256 luma rows into the height with
    // the top band = luma 255. The legal/illegal boundary above is
    // between luma 236 (first illegal) and 235 (last legal), i.e.
    // (256−236)/256 = 20/256 down from the top; below, between 16
    // and 15, i.e. (256−16)/256 = 240/256 down. This matches the
    // caption's <16 / >235 accounting on the same data.
    final top = size.height * (20.0 / 256.0);
    final bottom = size.height * (240.0 / 256.0);
    final paint = Paint()
      ..color = AppTheme.scopeTrace.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawLine(Offset(0, top), Offset(size.width, top), paint);
    canvas.drawLine(Offset(0, bottom), Offset(size.width, bottom), paint);
  }

  @override
  bool shouldRepaint(covariant _ScopePainter oldDelegate) =>
      scopeType != oldDelegate.scopeType || data != oldDelegate.data;
}
